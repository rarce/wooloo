import XCTest
@testable import wooloo

/// The native save: the shared lock, the expected revision, the symlink-free atomic write and the
/// transition checks, with the refusals the pinned helper records in Fixtures/Crew/edit-live.
final class CrewManifestEditorSaveTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: String { sandbox.path("repo") }
    private var manifestPath: String { repo + "/.herdr/crew.toml" }
    private var sessions: URL { URL(fileURLWithPath: sandbox.path("state/herdr-core")) }

    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Crew")

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        try sandbox.sh("""
        git init -q -b main repo
        cd repo
        git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
        """)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: repo + "/.herdr", withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: Self.fixtures.appendingPathComponent("manifests/base.toml").path,
                                         toPath: manifestPath)
    }

    override func tearDown() { sandbox.tearDown() }

    private var content: String { (try? String(contentsOfFile: manifestPath, encoding: .utf8)) ?? "" }
    private var revision: String { CrewManifestStore.revision(of: content) }

    private let lead = CrewDraft.Role(original: "fx-lead", name: "fx-lead", prompt: "You are {{NAME}}, the lead, in {{REPO}}.")
    private let dev = CrewDraft.Role(original: "fx-dev", name: "fx-dev", prompt: "You are {{NAME}}, a developer.")

    private var changedDev: CrewDraft.Role {
        var role = dev
        role.prompt = "Changed."
        return role
    }

    @discardableResult
    private func save(_ roles: [CrewDraft.Role], writer: String = "fx-lead", revision expected: String?? = nil,
                      directory: String? = nil, terminals: () throws -> [CoreTerminal] = { [] },
                      remote: () -> CrewManifestTransition.Remote = { .unasked },
                      board: CrewManifestTransition.BoardCheck = { _, _ in nil }, state: URL? = nil,
                      lockWait: TimeInterval = 10) throws -> CrewManifestStore.Saved {
        try CrewManifestStore.saveBlocking(
            CrewManifestEditorTests.draft(roles, writer: writer), in: directory ?? repo,
            revision: expected ?? revision, session: "crew-fixtures", terminals: terminals, remote: remote, board: board,
            stateDirectory: state ?? sessions, lockWait: lockWait)
    }

    private func assertFails(_ message: String, file: StaticString = #filePath, line: UInt = #line,
                             _ body: () throws -> Void) {
        let before = content
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertTrue(error.localizedDescription.contains(message), error.localizedDescription, file: file, line: line)
        }
        XCTAssertEqual(content, before, "A refused save writes nothing", file: file, line: line)
    }

    /// The helper's words for a refusal, without the program name.
    private func refusal(_ record: String) throws -> String {
        let value = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: Self.fixtures.appendingPathComponent(record))) as? [String: Any])
        let stderr = try XCTUnwrap(value["stderr"] as? String)
        return stderr.replacingOccurrences(of: "herdr-crew: ", with: "").trimmingCharacters(in: .newlines)
    }

    private func terminal(_ role: String, address: String = "t1", state: String = "live",
                          crew: String? = nil) -> CoreTerminal {
        let labels = ["crew.project": crew ?? CrewManifestTransition.crewID(root: repo), "crew.tab": role]
        return CoreTerminal(address: address, labels: labels, state: state)
    }

    // MARK: Revision

    func testSaveWritesTheFileAndReportsItsRevision() throws {
        let saved = try save([dev, lead])
        XCTAssertEqual(saved.text, content)
        XCTAssertEqual(saved.revision, revision)
        XCTAssertEqual(saved.root, repo)
        XCTAssertEqual(saved.manifest.roles.map(\.name), ["fx-dev", "fx-lead"])
        XCTAssertEqual(CrewManifestStore.revision(of: "a"), "af63dc4c8601ec8c", "herdr-crew's fnv64")
    }

    func testAChangeSinceTheDraftWasReadIsAConflict() throws {
        let read = revision
        try (content + "# edited elsewhere\n").write(toFile: manifestPath, atomically: true, encoding: .utf8)
        assertFails(try refusal("save/03-save-stale.json")) { try save([dev, lead], revision: read) }
        assertFails("The manifest changed") { try save([lead], revision: .some(nil)) }
    }

    func testAChangeWhileSavingIsAConflict() throws {
        XCTAssertThrowsError(try save([dev, lead], terminals: {
            try (content + "# meanwhile\n").write(toFile: manifestPath, atomically: true, encoding: .utf8)
            return []
        })) { XCTAssertEqual($0 as? CrewSaveError, .changed) }
        XCTAssertTrue(content.hasSuffix("# meanwhile\n"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: repo + "/.herdr"), ["crew.toml"])
    }

    func testAManifestThatDoesNotParseIsRefusedWithItsErrors() throws {
        try "version = [\n".write(toFile: manifestPath, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try save([lead])) { error in
            guard case .refused(let errors) = error as? CrewSaveError else { return XCTFail("\(error)") }
            XCTAssertTrue(errors.hasPrefix(".herdr/crew.toml:"), errors)
        }
        XCTAssertEqual(content, "version = [\n")
    }

    func testANewManifestIsCreated() throws {
        try FileManager.default.removeItem(atPath: repo + "/.herdr")
        let role = CrewDraft.Role(original: nil, name: "lead", prompt: "Coordinate the crew.")
        let saved = try save([role], writer: "lead", revision: .some(nil))
        XCTAssertEqual(content, saved.text)
        XCTAssertTrue(content.contains("label = \"repo\""))
    }

    // MARK: Lock

    /// Another process holding herdr-crew's lock for `seconds`, as the CLI does.
    private func holdLock(seconds: Int) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-e", """
        use Fcntl qw(:flock); open(my $f, ">>", $ARGV[0]) or die; flock($f, LOCK_EX) or die;
        $| = 1; print "locked\\n"; sleep $ARGV[1];
        """, repo + "/.git/herdr-crew.lock", String(seconds)]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        XCTAssertEqual(output.fileHandleForReading.availableData, Data("locked\n".utf8))
        return process
    }

    /// Without `waitUntilExit()`: an async test may be here on another thread than the one that started the process, and then
    /// that call can wait forever.
    private func stop(_ holder: Process) {
        kill(holder.processIdentifier, SIGKILL)
    }

    func testAHeldLockMakesSaveWaitAndThenFail() throws {
        let holder = try holdLock(seconds: 30)
        defer { stop(holder) }
        let start = ProcessInfo.processInfo.systemUptime
        assertFails("Another Crew command is still editing this project.") { try save([dev, lead], lockWait: 1) }
        XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - start, 1)
    }

    func testSaveGoesOnOnceTheLockIsReleased() throws {
        let holder = try holdLock(seconds: 1)
        defer { holder.waitUntilExit() }
        try save([dev, lead], lockWait: 30)
        XCTAssertTrue(content.contains("fx-dev"))
    }

    func testAWorktreeSharesTheLockOfItsMainCheckout() throws {
        try sandbox.sh("git worktree add -q --detach ../linked", in: "repo")
        let holder = try holdLock(seconds: 30)
        defer { stop(holder) }
        assertFails("still editing") { try save([dev, lead], directory: sandbox.path("linked"), lockWait: 0) }
    }

    func testCancellingStopsTheWaitForTheLock() async throws {
        let holder = try holdLock(seconds: 30)
        defer { stop(holder) }
        let draft = try CrewManifestEditorTests.draft([dev, lead], writer: "fx-lead")
        let (directory, expected, state) = (repo, revision, sessions)
        let task = Task {
            try await CrewManifestStore.save(draft, in: directory, revision: expected, session: "s",
                                             terminals: { [] }, board: { _, _ in nil }, stateDirectory: state)
        }
        try await Task.sleep(nanoseconds: 500_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Saved over a held lock")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    /// Opening a FIFO for writing waits for a reader unless asked not to.
    func testALockThatIsNotARegularFileIsRefusedAtOnce() throws {
        let lock = repo + "/.git/herdr-crew.lock"
        XCTAssertEqual(mkfifo(lock, 0o644), 0)
        let start = ProcessInfo.processInfo.systemUptime
        assertFails("is not a regular file") { try save([dev, lead]) }
        // With a reader the open succeeds, and the file's type refuses it.
        let reader = open(lock, O_RDONLY | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(reader, 0)
        defer { close(reader) }
        assertFails("is not a regular file") { try save([dev, lead]) }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 5)
    }

    // MARK: Files

    func testASymlinkedManifestIsNotFollowed() throws {
        let outside = sandbox.path("outside.toml")
        try FileManager.default.moveItem(atPath: manifestPath, toPath: outside)
        try FileManager.default.createSymbolicLink(atPath: manifestPath, withDestinationPath: outside)
        let before = content
        assertFails("must not be a symlink") { try save([dev, lead]) }
        XCTAssertThrowsError(try CrewManifestStore.replace(".herdr/crew.toml", root: repo, expected: before, with: "x"))
        XCTAssertEqual(try String(contentsOfFile: outside, encoding: .utf8), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: repo + "/.herdr"), ["crew.toml"])
    }

    func testASymlinkedDirectoryIsNotFollowed() throws {
        let outside = sandbox.path("outside")
        try FileManager.default.moveItem(atPath: repo + "/.herdr", toPath: outside)
        try FileManager.default.createSymbolicLink(atPath: repo + "/.herdr", withDestinationPath: outside)
        let before = content
        assertFails("must not be a symlink") { try save([dev, lead]) }
        XCTAssertThrowsError(try CrewManifestStore.replace(".herdr/crew.toml", root: repo, expected: before, with: "x")) {
            XCTAssertTrue($0.localizedDescription.contains("must not be a symlink"), $0.localizedDescription)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside), ["crew.toml"])
        XCTAssertEqual(content, before)
    }

    func testASymlinkedPromptFileRefusesTheSave() throws {
        try FileManager.default.createDirectory(atPath: repo + "/.herdr/prompts", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: repo + "/.herdr/prompts/fx-dev.txt",
                                                   withDestinationPath: sandbox.path("elsewhere"))
        assertFails("must not be a symlink") { try save([dev, lead]) }
    }

    func testTheFileIsReplacedWholeAndKeepsItsPermissions() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifestPath)
        func attributes() throws -> (inode: Int, permissions: Int) {
            let values = try FileManager.default.attributesOfItem(atPath: manifestPath)
            return try (XCTUnwrap(values[.systemFileNumber] as? Int), XCTUnwrap(values[.posixPermissions] as? Int))
        }
        let before = try attributes()
        try save([dev, lead])
        let after = try attributes()
        XCTAssertNotEqual(after.inode, before.inode)
        XCTAssertEqual(after.permissions, 0o600)
        // More than the umask leaves a new file, so it is not merely how the file was created.
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: manifestPath)
        try save([lead, dev])
        XCTAssertEqual(try attributes().permissions, 0o666)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: repo + "/.herdr"), ["crew.toml"])
    }

    // MARK: Transition

    func testRunningRolesRefuseTheHelpersChanges() throws {
        let terminals = [terminal("fx-lead"), terminal("fx-dev", address: "t2")]
        let added = CrewDraft.Role(original: nil, name: "fx-qa", prompt: "Test.")
        assertFails(try refusal("edit-live/04-remove-live.json")) { try save([lead], terminals: { terminals }) }
        assertFails(try refusal("edit-live/05-prompt-live.json")) {
            try save([lead, changedDev], terminals: { terminals })
        }
        assertFails(try refusal("edit-live/06-writer-live.json")) {
            try save([lead, dev], writer: "fx-dev", terminals: { terminals })
        }
        assertFails(try refusal("edit-live/07-add-live.json")) { try save([lead, dev, added], terminals: { terminals }) }
        // Only the order changes, which no running role was told about.
        try save([dev, lead], terminals: { terminals })
    }

    func testFinishedRemoteAndForeignTerminalsDoNotCount() throws {
        try save([lead], terminals: {
            [terminal("fx-dev", state: "exited"), terminal("fx-dev", address: "mac/t1"),
             terminal("fx-dev", crew: "crew-0000000000000000"), terminal("fx-status")]
        })
    }

    private func record(session: String, _ json: String) throws {
        let folder = sessions.appendingPathComponent(session)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try json.write(to: folder.appendingPathComponent("terminals.json"), atomically: true, encoding: .utf8)
    }

    // MARK: Roles on machines (#440, phase 4, T1 and T2)

    /// The fake core and a connection to it; `fx-dev` is placed on build-box, a connected machine, by `declare`.
    private func machine(_ configure: (FakeCore) -> Void = { _ in }) throws -> (core: FakeCore, connection: CoreConnection) {
        let core = FakeCore()
        core.machines = [["name": "build-box", "state": "connected", "version": "0.1.23", "id": "core-box"]]
        configure(core)
        let connection = CoreConnection(transport: core.connect())
        try connection.open()
        return (core, connection)
    }

    private func declare(_ role: String = "fx-dev", on machine: String = "build-box", session: String? = nil, core: String? = nil) throws {
        try write(CrewHosts().placing(role: role, on: machine, root: "/home/ci/wooloo", session: session, core: core))
    }

    private func write(_ hosts: CrewHosts) throws {
        try hosts.encode().write(toFile: repo + "/.git/" + CrewHosts.file, atomically: true, encoding: .utf8)
    }

    /// `fx-dev` with another prompt, saved over `connection` as the app does.
    @discardableResult
    private func edit(_ roles: [CrewDraft.Role]? = nil, writer: String = "fx-lead", over connection: CoreConnection) throws -> CrewManifestStore.Saved {
        try save(roles ?? [lead, changedDev], writer: writer, terminals: { try connection.call("terminal.list", [:], as: CoreTerminalRows<CoreTerminal>.self).terminals },
                 remote: { .asking(connection) })
    }

    /// The role's terminal on build-box, with the labels that a launch gives it.
    private func onTheBox(_ role: String = "fx-dev", labels: [String: String] = [:]) -> CoreTerminal {
        let own = ["crew.project": CrewManifestTransition.crewID(root: repo), "crew.tab": role]
        return CoreTerminal(address: "build-box/t2", labels: own.merging(labels) { $1 })
    }

    private var restore: String { get throws { try String(contentsOf: Self.fixtures.appendingPathComponent("manifests/base.toml"), encoding: .utf8) } }

    func testARoleThatRunsOnAMachineKeepsWhatItWasTold() throws {
        let (core, connection) = try machine()
        defer { connection.close() }
        let what = "before changing its instructions, peers or board writer."
        let ours = [CrewStarHealth.serverLabel: core.coreID, CrewStarHealth.sessionLabel: "crew-fixtures"]
        // The labels of the terminal, the session its placement names, and what is said.
        let cases: [([String: String], String?, String)] = [
            (ours, nil, "Close the terminal for fx-dev on build-box in session crew-fixtures \(what)"),
            ([:], "a", "Close the terminal for fx-dev on build-box in session a \(what)"),
            ([:], nil, "Close the terminal for fx-dev on build-box \(what)"),
            ([CrewStarHealth.serverLabel: "another", CrewStarHealth.sessionLabel: "crew-fixtures"], "crew-fixtures",
             "Another herdr-core started fx-dev on build-box (its session is called crew-fixtures; it may be on another Mac). Stop it on build-box \(what)"),
            ([CrewStarHealth.serverLabel: core.coreID, CrewStarHealth.sessionLabel: "a b\n"], nil, "Close the terminal for fx-dev on build-box \(what)"),
            ([CrewStarHealth.serverLabel: "another", CrewStarHealth.sessionLabel: "a b\n"], nil,
             "Another herdr-core started fx-dev on build-box (it may be on another Mac). Stop it on build-box \(what)"),
        ]
        for (labels, session, text) in cases {
            try declare(session: session)
            core.update { $0.terminals = [self.onTheBox(labels: labels)]; $0.calls = [] }
            assertFails(text) { try edit(over: connection) }
            assertFails(text) { try edit([lead], over: connection) }
            assertFails(text) { try edit([lead, dev, .init(original: nil, name: "fx-qa", prompt: "Test.")], over: connection) }
            XCTAssertEqual(core.callsTo("machine.exec").count, 0, "the list says it: the machine is not asked")
        }
        // Another role's prompt, or the order, is nothing that it was told.
        var changedLead = lead
        changedLead.prompt = "Lead."
        try edit([changedLead, dev], over: connection)
        XCTAssertEqual(core.callsTo("machine.list").count + core.callsTo("machine.exec").count, 0)
        // A finished one, and one of another crew.
        try restore.write(toFile: manifestPath, atomically: true, encoding: .utf8)
        core.update { fake in
            fake.terminals = [CoreTerminal(address: "build-box/t2", labels: self.onTheBox().labels, state: "finished"),
                              self.onTheBox(labels: ["crew.project": "crew-0000000000000000"])]
            fake.terminalsAnswer = ["build-box": (0, #"{"terminals":[]}"#, "")]
        }
        XCTAssertEqual(try edit(over: connection).warnings, [])
    }

    /// The label is the machine's word: it cannot keep out the edits of a role that this Mac did not place there, nor hide the one it did.
    func testATerminalUnderAnotherNameWarnsAndDoesNotRefuse() throws {
        let (core, connection) = try machine { $0.machines += [["name": "other-box", "state": "connected", "id": "core-2"]] }
        defer { connection.close() }
        var changedLead = lead
        changedLead.prompt = "Lead."
        let added = CrewDraft.Role(original: nil, name: "fx-qa", prompt: "Test.")
        func says(_ machine: String, _ other: String?, _ role: String) -> String {
            "\(machine) has a terminal \(other.map { "that says it is \($0)" } ?? "of this crew that is none of its roles"). If \(role) runs there, it keeps its old instructions."
        }
        func edited(_ roles: [CrewDraft.Role], placing hosts: CrewHosts?, _ terminals: [CoreTerminal]) throws -> [String] {
            try restore.write(toFile: manifestPath, atomically: true, encoding: .utf8)
            if let hosts { try write(hosts) } else { try? FileManager.default.removeItem(atPath: repo + "/.git/" + CrewHosts.file) }
            core.update { $0.terminals = terminals; $0.calls = [] }
            return try edit(roles, over: connection).warnings
        }
        let box = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/a", session: "crew-fixtures", core: "core-box")
        let posing = [onTheBox("fx-lead")]
        XCTAssertEqual(try edited([changedLead, dev], placing: box, posing), [says("build-box", "fx-lead", "fx-lead")])
        XCTAssertEqual(core.callsTo("machine.exec").count, 0, "fx-dev was told nothing new")
        XCTAssertEqual(try edited([lead, changedDev], placing: box, posing), [says("build-box", "fx-lead", "fx-dev")])
        XCTAssertEqual(try edited([lead, dev, added], placing: box, posing),
                       [says("build-box", "fx-lead", "fx-dev"), says("build-box", "fx-lead", "fx-lead")])
        // A name that is no role's is not repeated.
        XCTAssertEqual(try edited([lead, changedDev], placing: box, [onTheBox("anything it likes")]), [says("build-box", nil, "fx-dev")])
        // Also when the machine released a role that another session started.
        let released = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/a", session: "a", core: "core-box")
        XCTAssertEqual(try edited([lead, changedDev], placing: released, posing), [says("build-box", "fx-lead", "fx-dev")])
        // Taken off the machine where it runs: with no hosts file, and placed on another machine that does not have it.
        XCTAssertEqual(try edited([lead, changedDev], placing: nil, [onTheBox()]), [says("build-box", "fx-dev", "fx-dev")])
        XCTAssertEqual(core.calls.map(\.method), ["terminal.list"])
        let moved = try CrewHosts().placing(role: "fx-dev", on: "other-box", root: "/srv/a", session: "crew-fixtures")
        XCTAssertEqual(try edited([lead, changedDev], placing: moved, [onTheBox()]), [says("build-box", "fx-dev", "fx-dev")])
        XCTAssertEqual(try edited([changedLead, dev], placing: moved, [onTheBox()]), [], "fx-dev was told nothing new")
    }

    func testARowOfAMachineThatCannotBeReadStopsNoSave() throws {
        let (core, connection) = try machine { fake in
            fake.terminals = [self.onTheBox(), CoreTerminal(address: "t9")]
            fake.facts["build-box/t2"] = ["labels": 5]
            fake.terminalsAnswer = ["build-box": (0, #"{"terminals":[]}"#, "")]
        }
        defer { connection.close() }
        XCTAssertEqual(try edit(over: connection).warnings, [])
        try declare(session: "crew-fixtures")
        try restore.write(toFile: manifestPath, atomically: true, encoding: .utf8)
        XCTAssertEqual(try edit(over: connection).warnings, [])
        try restore.write(toFile: manifestPath, atomically: true, encoding: .utf8)
        core.update { $0.facts["t9"] = ["labels": 5] }
        XCTAssertThrowsError(try edit(over: connection), "a row of this Mac may be a role that runs") { XCTAssertTrue($0 is DecodingError, "\($0)") }
        XCTAssertEqual(content, try restore)
    }

    private final class AskedAt: @unchecked Sendable {
        private let lock = NSLock()
        private var held: [TimeInterval] = []
        func add() { lock.withLock { held.append(ProcessInfo.processInfo.systemUptime) } }
        var times: [TimeInterval] { lock.withLock { held } }
    }

    /// The project's lock is held while they are asked.
    func testMachinesThatHangAreWaitedForTogetherAndNoLongerThanTheLimit() throws {
        XCTAssertEqual(CrewManifestTransition.Remote.limit, 10)
        let (core, connection) = try machine { fake in
            fake.machines += [["name": "third-box", "state": "connected", "id": "core-3"]]
            fake.holdReplyIf = { $0.method == "machine.exec" && $0.params["on"] as? String == "build-box" }
        }
        defer { connection.close() }
        let hosts = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/a").placing(role: "fx-lead", on: "third-box", root: "/srv/a")
        try write(hosts)
        let added = CrewDraft.Role(original: nil, name: "fx-qa", prompt: "Test.")
        func timed(_ hangs: @escaping (FakeCore.Call) -> Bool) throws -> (warnings: [String], seconds: TimeInterval) {
            try restore.write(toFile: manifestPath, atomically: true, encoding: .utf8)
            core.update { $0.holdReplyIf = hangs }
            var seconds: TimeInterval = 0
            let asked = AskedAt()
            core.update { $0.onCall = { method, _ in if method == "machine.exec" { asked.add() } } }
            defer {
                core.update { $0.onCall = nil }
                XCTAssertEqual(asked.times.count, 2)
                XCTAssertLessThan((asked.times.last ?? 9) - (asked.times.first ?? 0), 0.5, "one waits for the other")
            }
            let saved = try save([lead, dev, added], remote: {
                let remote = CrewManifestTransition.Remote.asking(connection, limit: 1)
                return .init(core: remote.core) { placed, crew, listed in
                    let start = ProcessInfo.processInfo.systemUptime
                    defer { seconds = ProcessInfo.processInfo.systemUptime - start }
                    return remote.presence(placed, crew, listed)
                }
            })
            return (saved.warnings, seconds)
        }
        func unchecked(_ machine: String, _ role: String) -> String {
            "\(machine) could not be checked: if \(role) runs there, it keeps its old instructions until it is brought up again"
        }
        let one = try timed { $0.method == "machine.exec" && $0.params["on"] as? String == "third-box" }
        XCTAssertEqual(one.warnings, [unchecked("third-box", "fx-lead")], "the other one, of a later role, answered")
        let both = try timed { $0.method == "machine.exec" }
        XCTAssertEqual(both.warnings, [unchecked("third-box", "fx-lead"), unchecked("build-box", "fx-dev")], "in the manifest's order")
        for seconds in [one.seconds, both.seconds] {
            XCTAssertGreaterThan(seconds, 0.9)
            XCTAssertLessThan(seconds, 1.8)
        }
        XCTAssertEqual(core.callsTo("machine.exec").compactMap { $0.params["timeout"] as? Double }.filter { $0 > 1 }, [])
        core.update { $0.holdReplyIf = nil }
    }

    func testARoleThatNoTerminalShowsIsJudgedByItsMachine() throws {
        enum Machine: CaseIterable { case absent, unlisted, silent, down, another }
        let checked = "The crew places fx-dev on build-box, which cannot be checked"
        let unlisted = "build-box has a terminal of this crew that this core did not list. Close it on build-box before changing the instructions, peers or board writer of fx-dev."
        let old = "build-box could not be checked: if fx-dev runs there, it keeps its old instructions until it is brought up again"
        let other = "fx-dev was started on another machine that was called build-box, which cannot be checked; if it no longer runs there, "
            + "place fx-dev again, there or elsewhere"
        let held = "fx-dev was started from session a; edit from there or stop it first"
        // Nil: the edit goes through with nothing to say.
        func expected(_ session: String?, _ core: String?, _ machine: Machine) -> (refused: Bool, text: String?) {
            switch (session, machine) {
            case (nil, .absent): return (false, nil)
            case (nil, .unlisted): return (true, unlisted)
            case (nil, _): return (false, old)
            case ("a", .absent) where core != nil: return (false, nil)
            case ("a", _): return (true, held)
            case (_, .absent): return (false, nil)
            case (_, .unlisted): return (true, unlisted)
            case (_, .another): return (true, other)
            default: return (true, checked)
            }
        }
        for (session, core) in [(nil, nil), ("a", nil), ("a", "core-box"), ("crew-fixtures", nil), ("crew-fixtures", "core-box")] as [(String?, String?)] {
            for state in Machine.allCases {
                // Without the id that a launch notes, nothing tells another machine from this one.
                if state == .another && core == nil { continue }
                let (fake, connection) = try machine { fake in
                    switch state {
                    case .absent: break
                    case .unlisted:
                        fake.slowMachines = ["build-box"]
                        fake.terminals = [self.onTheBox()]
                    case .silent: fake.terminalsAnswer = ["build-box": (127, "", "hc: not found")]
                    case .down: fake.machines = [["name": "build-box", "state": "unreachable"]]
                    case .another: fake.machines = [["name": "build-box", "state": "connected", "id": "core-other"]]
                    }
                }
                defer { connection.close() }
                try restore.write(toFile: manifestPath, atomically: true, encoding: .utf8)
                try declare(session: session, core: core)
                let (refused, text) = expected(session, core, state)
                let name = "session \(session ?? "none"), core \(core ?? "none"), \(state)"
                if refused {
                    XCTAssertThrowsError(try edit(over: connection), name) { XCTAssertEqual($0.localizedDescription, text, name) }
                    XCTAssertEqual(content, try restore, "a refused save writes nothing")
                } else {
                    XCTAssertEqual(try edit(over: connection).warnings, text.map { [$0] } ?? [], name)
                    XCTAssertTrue(content.contains("Changed."), name)
                }
                XCTAssertLessThanOrEqual(fake.callsTo("machine.list").count, 1, name)
                if state == .down || state == .another || session == "a" && core == nil { XCTAssertEqual(fake.callsTo("machine.exec").count, 0, name) }
            }
        }
    }

    /// Only a new choice is refused: a crew that has such a writer already is still edited, and can go back to one of this Mac.
    func testARoleOnAMachineCannotBeMadeTheBoardsWriter() throws {
        let (core, connection) = try machine()
        defer { connection.close() }
        try declare()
        let refused = "fx-dev runs on build-box, and a role on another machine can't write the board, which stays on this Mac. Choose a board writer that runs on this Mac."
        XCTAssertThrowsError(try edit(writer: "fx-dev", over: connection)) { XCTAssertEqual($0.localizedDescription, refused) }
        XCTAssertEqual(content, try restore)
        XCTAssertEqual(core.callsTo("machine.exec").count, 0, "no machine is asked for what can't be")
        let written = try restore.replacingOccurrences(of: "writer = \"fx-lead\"", with: "writer = \"fx-dev\"")
        XCTAssertNotEqual(written, try restore)
        try written.write(toFile: manifestPath, atomically: true, encoding: .utf8)
        try edit(writer: "fx-dev", over: connection)
        XCTAssertTrue(content.contains("Changed."))
        XCTAssertTrue(content.contains("writer = \"fx-dev\""))
        try edit(over: connection)
        XCTAssertTrue(content.contains("writer = \"fx-lead\""))
    }

    func testAnEditAfterItsMachineWasRenamedSaysHowToGoOn() throws {
        for others in [[], [["name": "build-box", "state": "connected", "id": "core-new"]]] {
            let (_, connection) = try machine { $0.machines = [["name": "old-box", "state": "connected", "id": "core-box"]] + others }
            defer { connection.close() }
            try declare(session: "crew-fixtures", core: "core-box")
            XCTAssertThrowsError(try edit(over: connection)) {
                XCTAssertEqual($0.localizedDescription, "build-box is now called old-box: first place fx-dev on old-box, in the same folder, to go on with it")
            }
        }
    }

    func testOnlyAnEditThatChangesWhatAPlacedRoleWasToldAsksItsMachine() throws {
        let (core, connection) = try machine { $0.machines += [["name": "third-box", "state": "connected", "id": "core-3"]] }
        defer { connection.close() }
        try declare(session: "crew-fixtures")
        var changedLead = lead
        changedLead.prompt = "Lead."
        try edit([dev, changedLead], over: connection)
        XCTAssertEqual(core.calls.filter { $0.method.hasPrefix("machine.") }.count, 0)
        // An unreadable file matters to the same edits, and to no other.
        try "{".write(toFile: repo + "/.git/" + CrewHosts.file, atomically: true, encoding: .utf8)
        try edit([changedLead, dev], over: connection)
        assertFails("wooloo-crew-hosts.json cannot be read, so the roles on other machines cannot be checked. "
                    + "Fix it. Move it aside only if no role runs on another machine: wooloo would start them all on this Mac.") { try edit([changedLead, changedDev], over: connection) }
        // Each placed role that the edit touches is asked about, `machine.list` once; one that is no role of the crew is not.
        try write(CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/a").placing(role: "fx-gone", on: "third-box", root: "/srv/a"))
        try edit([changedLead, changedDev], over: connection)
        XCTAssertEqual(core.callsTo("machine.list").count, 1)
        XCTAssertEqual(core.callsTo("machine.exec").compactMap { $0.params["on"] as? String }, ["build-box"])
        try restore.write(toFile: manifestPath, atomically: true, encoding: .utf8)
        core.update { $0.calls = [] }
        try write(CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/a").placing(role: "fx-lead", on: "third-box", root: "/srv/a"))
        try edit([changedLead, changedDev], over: connection)
        XCTAssertEqual(core.callsTo("machine.list").count, 1)
        XCTAssertEqual(core.callsTo("machine.exec").compactMap { $0.params["on"] as? String }.sorted(), ["build-box", "third-box"])
    }

    func testTheFirstRefusalIsThatOfTheFirstRoleAndALocalOneComesBeforeThem() throws {
        let (core, connection) = try machine { $0.machines += [["name": "a-box", "state": "unreachable"]] }
        defer { connection.close() }
        // In the manifest fx-lead comes first; by the machines' names fx-dev would.
        try write(CrewHosts().placing(role: "fx-dev", on: "a-box", root: "/srv/a", session: "crew-fixtures")
            .placing(role: "fx-lead", on: "build-box", root: "/srv/a", session: "a"))
        let added = CrewDraft.Role(original: nil, name: "fx-qa", prompt: "Test.")
        assertFails("fx-lead was started from session a") { try edit([lead, dev, added], over: connection) }
        XCTAssertEqual(core.callsTo("machine.list").count, 0, "no answer matters after it")
        try write(CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/a", session: "a")
            .placing(role: "fx-lead", on: "a-box", root: "/srv/a", session: "crew-fixtures"))
        assertFails("The crew places fx-lead on a-box, which cannot be checked") { try edit([lead, dev, added], over: connection) }
        core.update { $0.terminals = [self.terminal("fx-dev")] }
        assertFails("Close the terminal for fx-dev in session crew-fixtures") { try edit([lead, dev, added], over: connection) }
    }

    func testACrewWithNoPlacedRoleAsksNothingMore() throws {
        let (core, connection) = try machine { $0.terminals = [self.onTheBox()] }
        defer { connection.close() }
        try edit(over: connection)
        try restore.write(toFile: manifestPath, atomically: true, encoding: .utf8)
        var hubOnly = CrewHosts()
        hubOnly.hub = "fx-lead"
        try write(hubOnly)
        try edit(over: connection)
        XCTAssertEqual(core.calls.map(\.method).filter { $0 != "hello" }, ["terminal.list", "terminal.list"])
    }

    func testAnExtraInstanceInAnotherSessionCounts() throws {
        let crew = CrewManifestTransition.crewID(root: repo)
        try record(session: "other", """
        {"terminals":{"t9":{"state":"live","labels":{"herdr.space":"\(crew)","crew.tab":"fx-dev-2"}}}}
        """)
        assertFails(try refusal("edit-live/09-remove-elsewhere.json")) { try save([lead]) }
        // The session being edited from is answered by its core, not by its records.
        try record(session: "crew-fixtures", "not json")
        try record(session: "other", #"{"terminals":{}}"#)
        try save([lead])
    }

    func testASessionInAnotherStateDirectoryIsNotSeenAndTheEditorSaysSo() throws {
        let crew = CrewManifestTransition.crewID(root: repo)
        let running = """
        {"terminals":{"t9":{"state":"live","labels":{"herdr.space":"\(crew)","crew.tab":"fx-dev-2"}}}}
        """
        // Under the state directory wooloo has, the record refuses the change.
        try record(session: "other", running)
        assertFails(try refusal("edit-live/09-remove-elsewhere.json")) { try save([lead]) }
        // The same record in a core whose XDG_STATE_HOME is not the one wooloo has: nothing tells wooloo about it.
        try record(session: "other", #"{"terminals":{}}"#)
        let alternative = URL(fileURLWithPath: sandbox.path("xdg-alt/herdr-core/other"))
        try FileManager.default.createDirectory(at: alternative, withIntermediateDirectories: true)
        try running.write(to: alternative.appendingPathComponent("terminals.json"), atomically: true, encoding: .utf8)
        try save([lead])
        // What the editor tells the person to do about the first case.
        XCTAssertTrue(CrewManifestTransition.stateLimit.contains("close its terminals by hand"))
        XCTAssertTrue(CrewManifestTransition.stateLimit.contains("XDG_STATE_HOME or HOME wooloo doesn't have"))
    }

    func testTheStateLimitIsSaidOnlyForChangesTheSaveCheckCanRefuse() throws {
        let saved = try CrewManifestEditorTests.draft([lead, dev], writer: "fx-lead")
        func shows(_ draft: CrewDraft?, exists: Bool = true) -> Bool {
            CrewManifestTransition.showsStateLimit(exists: exists, draft: draft, saved: saved)
        }
        XCTAssertFalse(shows(saved), "Nothing changed")
        var edited = saved
        edited.roles[1].worktree.toggle()
        edited.roles[1].extra.toggle()
        edited.roles[1].startMessage = "Go"
        edited.commonPrompt = "Shared"
        XCTAssertFalse(shows(edited), "Options, start messages and common text are not checked")
        edited = saved
        edited.roles[1].prompt += " More."
        XCTAssertTrue(shows(edited), "A role's prompt")
        XCTAssertFalse(shows(edited, exists: false), "A crew being created has nothing running")
        XCTAssertFalse(shows(nil))
        edited = saved
        edited.roles[1].name = "fx-other"
        XCTAssertTrue(shows(edited), "A rename changes the roster")
        edited = saved
        edited.roles.removeLast()
        XCTAssertTrue(shows(edited), "A removed role")
        edited = saved
        edited.writer = edited.roles[1].id
        XCTAssertTrue(shows(edited), "The board writer")
    }

    func testRecordsThatCannotBeReadRefuseTheChange() throws {
        try record(session: "other", "{}")
        assertFails("Unrecognized terminal records at") { try save([lead]) }
        // A state path that is not a directory cannot be inspected.
        let file = sessions.appendingPathComponent("file")
        try Data().write(to: file)
        assertFails("Cannot inspect local sessions") { try save([lead], state: file) }
        // Nothing to inspect when no running role could be affected.
        try save([dev, lead], state: file)
    }

    func testAMissingStateDirectoryMeansNoOtherSessionsRun() throws {
        // herdr-core never ran on this Mac.
        try save([lead], state: sessions.appendingPathComponent("none"))
    }

    func testAChangeThatWouldInvalidateTheBoardIsRefused() throws {
        try Data("board".utf8).write(to: URL(fileURLWithPath: repo + "/.herdr/status.json"))
        let check: CrewManifestTransition.BoardCheck = { data, manifest in
            manifest.role("fx-dev") == nil && data == Data("board".utf8) ? "fx-dev is not a role" : nil
        }
        assertFails("The current board would be invalid: fx-dev is not a role.") { try save([lead], board: check) }
        // A prompt edit leaves the board alone.
        try save([lead, changedDev], board: { _, _ in "never asked" })
    }

    func testTheStateDirectoryFollowsTheEnvironment() {
        XCTAssertEqual(CrewManifestTransition.stateDirectory(environment: ["HOME": "/h"]).path, "/h/.local/state/herdr-core")
        XCTAssertEqual(CrewManifestTransition.stateDirectory(environment: ["HOME": "/h", "XDG_STATE_HOME": "/s"]).path,
                       "/s/herdr-core")
    }
}
