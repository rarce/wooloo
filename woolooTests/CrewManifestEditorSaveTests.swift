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
                      board: CrewManifestTransition.BoardCheck = { _, _ in nil }, state: URL? = nil,
                      lockWait: TimeInterval = 10) throws -> CrewManifestStore.Saved {
        try CrewManifestStore.saveBlocking(
            CrewManifestEditorTests.draft(roles, writer: writer), in: directory ?? repo,
            revision: expected ?? revision, session: "crew-fixtures", terminals: terminals, board: board,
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

    private func stop(_ holder: Process) {
        kill(holder.processIdentifier, SIGKILL)
        holder.waitUntilExit()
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
        func shows(_ draft: CrewDraft?, engine: CrewEngine = .native, exists: Bool = true) -> Bool {
            CrewManifestTransition.showsStateLimit(engine: engine, exists: exists, draft: draft, saved: saved)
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
        XCTAssertFalse(shows(edited, engine: .helper), "The helper's saves go to herdr-crew")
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
