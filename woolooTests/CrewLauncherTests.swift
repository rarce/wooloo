import XCTest
@testable import wooloo

/// A native start against `FakeCore` (a core whose shells start a `claude` that reports its status)
/// and real repositories and files under the temporary directory: starting, starting again,
/// resuming, partial failures, worktrees, and the files and labels a start leaves.
final class CrewLauncherTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Crew")

    private var directories: [URL] = []
    private var connections: [CoreConnection] = []

    override func tearDown() {
        for connection in connections { connection.close() }
        connections = []
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    // MARK: Scaffolding

    /// A project, a core and the tools a start uses, with waits short enough for a test.
    final class Harness {
        let root: String
        let core: FakeCore
        let connection: CoreConnection
        let cli: URL
        let runtime: URL
        var tools: CrewLauncher.Tools
        /// What `git fetch` and `git worktree add` were asked, in order.
        let gitCalls: Locked<[[String]]>
        var cancellation: ProcessCancellation?

        init(root: String, connection: CoreConnection, core: FakeCore, cli: URL, runtime: URL, tools: CrewLauncher.Tools,
             gitCalls: Locked<[[String]]>) {
            self.root = root
            self.connection = connection
            self.core = core
            self.cli = cli
            self.runtime = runtime
            self.tools = tools
            self.gitCalls = gitCalls
            core.tracksShells = true
        }

        var common: String { (try? CrewLauncherTests.git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"])) ?? "" }
        func terminals() -> [CoreTerminal] { core.lock.withLock { core.terminals } }
        func labels(_ role: String) -> [String: String]? { terminals().first { $0.labels["crew.tab"] == role }?.labels }
        func address(_ role: String) -> String? { terminals().first { $0.labels["crew.tab"] == role }?.address }
        func sent(_ role: String) -> [String] {
            guard let address = address(role) else { return [] }
            return core.lock.withLock { core.sent[address] ?? [] }
        }
        func runs() -> [FakeCore.Call] { core.callsTo("terminal.run") }

        func plan(fresh: Bool = false, appSpace: String? = nil) throws -> CrewReply {
            try CrewPlanner.planReply(root: root, appSpace: appSpace, fresh: fresh, on: connection, host: tools.host)
        }

        func start(preview: String? = nil, appSpace: String? = nil) throws -> CrewReply {
            try CrewLauncher.start(root: root, space: "space-1", appSpace: appSpace, preview: preview, revision: nil, on: connection,
                                   hc: "/usr/local/bin/hc", session: "crew-test", crewCLI: cli, runtimeRoot: runtime,
                                   cancellation: cancellation, tools: tools)
        }

        /// Plans, then starts with the plan's own token, as the Crew sheet does.
        func previewAndStart() throws -> CrewReply {
            try start(preview: try XCTUnwrap(plan().preview))
        }
    }

    final class Locked<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        func withValue<Result>(_ body: (inout Value) -> Result) -> Result { lock.withLock { body(&value) } }
        var current: Value { lock.withLock { value } }
    }

    private func makeDirectory() throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-launcher-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return try XCTUnwrap(realpath(url.path, nil).map { String(cString: $0) })
    }

    @discardableResult
    static func git(_ directory: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", directory] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"] { environment[key] = nil }
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let problem = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw CrewBoardReader.Failure("git \(arguments.joined(separator: " ")) failed: \(String(decoding: problem, as: UTF8.self))")
        }
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    /// The manifest of the `start` fixtures: a lead and a dev with an extra instance.
    private func fixtureManifest() throws -> String {
        try String(contentsOf: Self.fixtures.appendingPathComponent("start/files-start/.herdr/crew.toml"), encoding: .utf8)
    }

    private func worktreeManifest() -> String {
        """
        version = 1
        start_message = "Hello."

        [workspace]
        label = "wt"

        [board]
        tab = "wt-status"
        writer = "wt-lead"

        [worktrees]
        dir = ".worktrees"
        base = "origin/main"

        [[roles]]
        name = "wt-lead"
        prompt = "Lead {{NAME}}."

        [[roles]]
        name = "wt-dev"
        prompt = "Dev {{NAME}} in its worktree."
        worktree = true
        """
    }

    private func harness(manifest: String? = nil, remote: Bool = false) throws -> Harness {
        let base = try makeDirectory()
        let root = base + "/repo"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try Self.git(root, ["init", "-q", "-b", "main"])
        try Self.git(root, ["config", "user.email", "t@example.com"])
        try Self.git(root, ["config", "user.name", "T"])
        try Self.git(root, ["commit", "-q", "--allow-empty", "-m", "first"])
        if remote {
            // A reachable `origin`, so that a worktree starts from a fetched branch.
            try Self.git(base, ["init", "-q", "--bare", "-b", "main", "origin.git"])
            try Self.git(root, ["remote", "add", "origin", base + "/origin.git"])
            try Self.git(root, ["push", "-q", "origin", "main"])
            try Self.git(root, ["fetch", "-q", "origin"])
        }
        try FileManager.default.createDirectory(atPath: root + "/.herdr", withIntermediateDirectories: true)
        try (manifest ?? fixtureManifest()).write(toFile: root + "/.herdr/crew.toml", atomically: true, encoding: .utf8)
        let cli = URL(fileURLWithPath: base + "/wooloo-crew")
        try "#!/bin/sh\nexit 0\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)

        let core = FakeCore()
        let connection = CoreConnection(transport: core.connect())
        try connection.open()
        connections.append(connection)
        let gitCalls = Locked<[[String]]>([])
        var tools = CrewLauncher.Tools(
            host: CrewBoardHost(
                validate: { root, relative, kind in
                    switch CrewManifest.validatePath(root: root, relative: relative, kind: kind == .file ? .file : .directory) {
                    case .success(let path): .success(path)
                    case .failure(let problem): .failure(CrewBoardReader.Failure(problem.message))
                    }
                },
                git: { directory, arguments in try Self.git(directory, arguments) },
                parseManifest: { _, _ in .failure(CrewBoardReader.Failure("unused")) }),
            git: { directory, arguments, timeout, _ in
                gitCalls.withValue { $0.append(arguments + ["timeout=\(Int(timeout))"]) }
                do { return try Self.git(directory, arguments) } catch let failure as CrewBoardReader.Failure {
                    throw CrewLauncher.Failure(failure.message)
                }
            },
            shell: { "/bin/zsh" })
        tools.timing = CrewLauncher.Timing(shellWait: 1, readyWait: 2, exitGrace: 0.05, poll: 0.001, lockWait: 0.3, fetch: 20, worktree: 20)
        return Harness(root: try XCTUnwrap(realpath(root, nil).map { String(cString: $0) }), connection: connection, core: core,
                       cli: cli, runtime: URL(fileURLWithPath: base + "/runtime"), tools: tools, gitCalls: gitCalls)
    }

    private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    // MARK: Starting

    func testAStartCreatesATerminalPerRoleAndWritesWhatTheyNeed() throws {
        let h = try harness()
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["create", "create"])
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(reply.actions.map(\.role), ["fx-lead", "fx-dev"])
        XCTAssertEqual(reply.actions.map(\.action), ["create", "create"])
        XCTAssertEqual(reply.instances.map(\.role), ["fx-lead", "fx-dev"])
        XCTAssertEqual(reply.warnings, [])
        XCTAssertEqual(reply.steps, [])
        XCTAssertNil(reply.preview)

        let crew = CrewPlanner.crewID(root: h.root)
        let lead = try XCTUnwrap(h.labels("fx-lead"))
        XCTAssertEqual(lead["crew.project"], crew)
        XCTAssertEqual(lead["herdr.space"], crew, "Without an app Space, the crew's own")
        XCTAssertTrue(try XCTUnwrap(lead["herdr.tab"]).hasPrefix(crew + "-"))
        XCTAssertEqual(lead["wooloo.space"], "space-1")
        XCTAssertEqual(lead["crew.agent"], "fx-lead")
        XCTAssertEqual(lead["crew.kind"], "claude")
        XCTAssertEqual(lead["crew.session"], reply.instances[0].session)
        XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(lead["crew.session"])))
        XCTAssertEqual(try XCTUnwrap(lead["crew.core"]).count, 16)
        XCTAssertNotEqual(lead["crew.core"], h.labels("fx-dev")?["crew.core"])

        // The terminals are kept login shells with the variables the roles' `wooloo-crew` needs.
        let run = try XCTUnwrap(h.runs().first)
        XCTAssertEqual(run.params["keep"] as? Bool, true)
        XCTAssertEqual(run.params["no_parent"] as? Bool, true)
        XCTAssertEqual(run.params["cwd"] as? String, h.root)
        let argv = try XCTUnwrap(run.params["argv"] as? [String])
        XCTAssertEqual(Array(argv.prefix(4)), ["/usr/bin/env", "-u", "HC_SOCKET", "CREW_HC_BIN=/usr/local/bin/hc"])
        XCTAssertEqual(Array(argv.suffix(4)), ["WOOLOO_CREW_INSTANCE=\(lead["crew.core"] ?? "")", "CREW_HOST=herdr-core", "/bin/zsh", "-l"])
        XCTAssertTrue(argv.contains("HC_SESSION=crew-test"))

        // `claude`, its conversation, the name, the prompt, the role's options, and the message last.
        let session = try XCTUnwrap(lead["crew.session"])
        XCTAssertEqual(h.sent("fx-lead"), [
            "claude --session-id \(session) -n fx-lead --append-system-prompt-file \(h.root)/.herdr/prompts/fx-lead.txt "
                + "--effort high 'Confirm your role in one line and wait for instructions from fx-lead.'"])
        let devSession = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        XCTAssertEqual(h.sent("fx-dev"), [
            "claude --session-id \(devSession) -n fx-dev --append-system-prompt-file \(h.root)/.herdr/prompts/fx-dev.txt "
                + "--model sonnet --effort high --fallback-model haiku "
                + "'Confirm your role in one line and wait for instructions from fx-lead.'"])

        // The board and its schema are written, and each conversation is kept.
        let manifest = try CrewPlanner.load(root: h.root).manifest
        XCTAssertEqual(read(h.root + "/.herdr/status.schema.json"), CrewBoardSchema.generate(CrewBoardSchema.Input(manifest)))
        let board = try XCTUnwrap(read(h.root + "/.herdr/status.json"))
        XCTAssertTrue(board.contains("\"updatedBy\": \"fx-lead\""), board)
        XCTAssertEqual(CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file), [
            "fx-lead": .init(agent: "claude", session: session), "fx-dev": .init(agent: "claude", session: devSession)])
        // The roles' prompt tells them which `wooloo-crew` to run: the copy kept by digest.
        let prompt = try XCTUnwrap(read(h.root + "/.herdr/prompts/fx-lead.txt"))
        XCTAssertTrue(prompt.contains(h.runtime.path + "/runtime/crew/"), prompt)
        XCTAssertTrue(prompt.contains("/wooloo-crew --root \(h.root) wooloo-peer ROLE"), prompt)
    }

    func testThePromptsAreTheOnesTheHelperWrites() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let installed = try CrewLauncher.installCLI(h.cli, runtimeRoot: h.runtime)
        for role in ["fx-lead", "fx-dev"] {
            let golden = try String(contentsOf: Self.fixtures.appendingPathComponent("start/files-end/.herdr/prompts/\(role).txt"),
                                    encoding: .utf8)
                .replacingOccurrences(of: "{HELPER}", with: installed.path).replacingOccurrences(of: "{ROOT}", with: h.root)
            // The messaging block is wooloo's: its native skill looks for "Crew command:" and sends a
            // message natively only when the recipient's `nativeName` is unique. Everything else is
            // the helper's, byte for byte.
            let written = try XCTUnwrap(read(h.root + "/.herdr/prompts/\(role).txt"))
            let cli = installed.path + " --root " + h.root
            let have = written.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let want = golden.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            XCTAssertEqual(have.count, want.count, role)
            for (line, expected) in zip(have, want) {
                if expected.hasPrefix("Crew role: ") {
                    XCTAssertEqual(line, expected.replacingOccurrences(of: "Helper command:", with: "Crew command:"), role)
                } else if expected.hasPrefix("You are \(role). Before messaging a peer") {
                    XCTAssertEqual(line, "You are \(role). Before messaging a peer, run \(cli) wooloo-peer ROLE from this role terminal. "
                        + "Use SendMessage only when the recipient's nativeName appears exactly once in ListAgents; "
                        + "otherwise use \(cli) wooloo-send ROLE TOKEN with the body on stdin and the token from discovery. "
                        + "Ask the peer to acknowledge the assignment. A role name or directory alone cannot distinguish two cores.", role)
                } else if expected.hasPrefix("Missing tools alone") {
                    XCTAssertTrue(line.hasPrefix("Missing tools alone may indicate a permission denial. Use the actual instance name"), line)
                    XCTAssertFalse(line.contains("wooloo-send"), line)
                } else {
                    XCTAssertEqual(line, expected, role)
                }
            }
            XCTAssertFalse(written.contains("Helper command"), role)
            XCTAssertFalse(written.contains("Match recipient.nativeName"), role)
        }
    }

    func testAWorktreeRolesPromptNamesItsPeersWhereTheyWork() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        _ = try h.previewAndStart()
        let prompt = try XCTUnwrap(read(h.root + "/.herdr/prompts/wt-lead.txt"))
        XCTAssertTrue(prompt.contains("- wt-dev in \(h.root)/.worktrees/wt-dev\n"), prompt)
        XCTAssertTrue(try XCTUnwrap(read(h.root + "/.herdr/prompts/wt-dev.txt")).contains("- wt-lead in \(h.root)\n"))
    }

    func testStartingAgainStartsNothing() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let terminals = h.terminals().count
        let lines = h.sent("fx-lead")
        let again = try h.previewAndStart()
        XCTAssertEqual(again.actions.map(\.action), ["running", "running"])
        XCTAssertEqual(again.instances.count, 2)
        XCTAssertEqual(h.terminals().count, terminals, "No second terminal for a role")
        XCTAssertEqual(h.sent("fx-lead"), lines, "Nothing typed into a running agent")
        XCTAssertEqual(h.runs().count, 2)
    }

    func testAStartNamesTheSpaceTheCrewWasLaunchedFrom() throws {
        let h = try harness()
        let plan = try h.plan(appSpace: "app-space")
        _ = try h.start(preview: plan.preview, appSpace: "app-space")
        let lead = try XCTUnwrap(h.labels("fx-lead"))
        XCTAssertEqual(lead["herdr.space"], "app-space")
        XCTAssertTrue(try XCTUnwrap(lead["herdr.tab"]).hasPrefix("app-space-"))
        XCTAssertEqual(lead["crew.project"], CrewPlanner.crewID(root: h.root))
    }

    // MARK: Resuming

    private func gone(_ h: Harness) {
        h.core.update { $0.terminals = []; $0.facts = [:]; $0.sent = [:] }
    }

    func testARoleWhoseTerminalIsGoneResumesItsRecordedConversation() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        gone(h)
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(reply.actions.map(\.action), ["resume", "resume"])
        // The conversation resumes under the name it has: no `-n`, and no first message.
        XCTAssertEqual(h.sent("fx-lead"), ["claude --resume \(session) --append-system-prompt-file \(h.root)/.herdr/prompts/fx-lead.txt --effort high"])
        XCTAssertEqual(h.labels("fx-lead")?["crew.session"], session)
        XCTAssertEqual(h.terminals().count, 2)
        XCTAssertEqual(reply.warnings, [])
        XCTAssertEqual(CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file)["fx-lead"]?.session, session)
    }

    func testAConversationThatWasNeverSavedStartsAnewUnderTheSameId() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        gone(h)
        h.core.update { $0.lostConversations = [session] }
        let reply = try h.previewAndStart()
        XCTAssertEqual(h.sent("fx-lead"), [
            "claude --resume \(session) --append-system-prompt-file \(h.root)/.herdr/prompts/fx-lead.txt --effort high",
            "claude --session-id \(session) -n fx-lead --append-system-prompt-file \(h.root)/.herdr/prompts/fx-lead.txt --effort high"])
        XCTAssertEqual(reply.warnings.count, 1)
        XCTAssertTrue(reply.warnings[0].hasPrefix("fx-lead: session \(session) held no conversation to resume"), reply.warnings[0])
        XCTAssertEqual(reply.instances.count, 2)
    }

    func testAFreshPlanCreatesInsteadOfResuming() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        gone(h)
        XCTAssertEqual(try h.plan(fresh: true).actions.map(\.action), ["create", "create"])
    }

    // MARK: Refusals and failures

    func testAStartWhosePlanChangedIsRefusedBeforeAnythingIsDone() throws {
        let h = try harness()
        let token = try XCTUnwrap(h.plan().preview)
        // Another start gets there first.
        _ = try h.start(preview: token)
        let runs = h.runs().count
        XCTAssertThrowsError(try h.start(preview: token)) { error in
            XCTAssertEqual(error.localizedDescription, "The crew plan changed. Preview again before starting.")
        }
        XCTAssertThrowsError(try h.start(preview: "0000000000000000"))
        XCTAssertEqual(h.runs().count, runs)
        // A start with no token takes the plan as it finds it.
        XCTAssertNoThrow(try h.start())
    }

    func testAPartialFailureSaysWhichRolesAreUpAndARetryStartsTheRest() throws {
        let h = try harness()
        let plan = try h.plan()
        // The dev's terminal is the second one the core makes.
        h.core.update { $0.refusedSends = ["t2": "internal"] }
        XCTAssertThrowsError(try h.start(preview: plan.preview)) { error in
            XCTAssertEqual(error.localizedDescription, "could not start fx-dev in t2: internal: refused terminal.send. Up now: fx-lead.")
            XCTAssertTrue(error is CrewLauncher.Failure)
        }
        XCTAssertEqual(h.terminals().count, 2)
        XCTAssertEqual(h.sent("fx-lead").count, 1)
        // Retrying: the lead runs, the dev has a tab and no agent, which resumes its recorded id.
        h.core.update { $0.refusedSends = [:] }
        let retry = try h.plan()
        XCTAssertEqual(retry.actions.map(\.action), ["running", "resume"])
        let reply = try h.start(preview: retry.preview)
        XCTAssertEqual(h.terminals().count, 2, "No duplicate terminal")
        XCTAssertEqual(h.sent("fx-lead").count, 1)
        XCTAssertEqual(reply.actions.map(\.action), ["running", "resume"])
        XCTAssertEqual(reply.instances.count, 2)
        XCTAssertEqual(h.sent("fx-dev").count, 1)
    }

    func testAFailureBeforeAnyTerminalNamesNoRolesUp() throws {
        let h = try harness()
        h.core.update { $0.overrides["terminal.run"] = { _ in nil } }
        XCTAssertThrowsError(try h.previewAndStart()) { error in
            XCTAssertEqual(error.localizedDescription, "could not create tab \"fx-lead\": refused: refused terminal.run. Up now: none.")
        }
        XCTAssertEqual(h.terminals().count, 0)
    }

    func testAnAgentThatExitsAtOnceIsAFailure() throws {
        let h = try harness()
        h.core.update { $0.agentApps = [:] }
        XCTAssertThrowsError(try h.previewAndStart()) { error in
            XCTAssertTrue(error.localizedDescription.hasPrefix("claude exited as soon as it started in t1; see that tab. Up now: none."),
                          error.localizedDescription)
        }
    }

    func testAnAgentWaitingAtADialogIsAWarning() throws {
        let h = try harness()
        h.core.update { $0.agentReadyState = "blocked" }
        let reply = try h.previewAndStart()
        XCTAssertEqual(reply.warnings, ["fx-lead in t1 is waiting for an answer at startup; check that tab",
                                        "fx-dev in t2 is waiting for an answer at startup; check that tab"])
    }

    func testACancelledStartDoesNothing() throws {
        let h = try harness()
        h.cancellation = ProcessCancellation()
        h.cancellation?.cancel()
        XCTAssertThrowsError(try h.start()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(h.terminals().count, 0)
    }

    func testACancelledStartStopsBetweenRolesAndKeepsWhatIsUp() throws {
        let h = try harness()
        let cancellation = ProcessCancellation()
        h.cancellation = cancellation
        // Cancelling when the second terminal is made stops the start before its agent.
        h.core.update {
            $0.overrides["terminal.label"] = { params in
                if params["terminal"] as? String == "t2" { cancellation.cancel() }
                return [:]
            }
        }
        XCTAssertThrowsError(try h.start()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(h.sent("fx-lead").count, 1)
        XCTAssertEqual(h.sent("fx-dev").count, 0)
    }

    func testAnUnsupportedCrewIsRefused() throws {
        let h = try harness()
        let codex = try fixtureManifest().replacingOccurrences(of: "name = \"fx-dev\"", with: "name = \"fx-dev\"\nkind = \"codex\"")
        try codex.write(toFile: h.root + "/.herdr/crew.toml", atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try h.start()) { XCTAssertEqual($0.localizedDescription, CrewPlanner.unsupported) }
        XCTAssertEqual(h.terminals().count, 0)
    }

    func testTwoLiveTerminalsOfOneRoleRefuseTheStart() throws {
        let h = try harness()
        let crew = CrewPlanner.crewID(root: h.root)
        let labels = ["crew.project": crew, "herdr.space": crew, "herdr.tab": "x", "crew.tab": "fx-lead"]
        h.core.update {
            $0.terminals = [CoreTerminal(address: "t1", labels: labels), CoreTerminal(address: "t2", labels: labels)]
        }
        XCTAssertThrowsError(try h.start()) {
            XCTAssertEqual($0.localizedDescription, "multiple live terminals claim the same crew role or tab")
        }
        XCTAssertEqual(h.runs().count, 0)
    }

    func testAnotherCommandHoldingTheProjectLockMakesAStartWaitAndGiveUp() throws {
        let h = try harness()
        let lock = try CrewProjectLock(commonDirectory: h.common, wait: 1)
        defer { lock.release() }
        XCTAssertThrowsError(try h.start()) { XCTAssertTrue($0 is CrewSaveError, "\($0)") }
        XCTAssertEqual(h.terminals().count, 0)
        lock.release()
        XCTAssertNoThrow(try h.start())
    }

    func testAGeneratedFileThatIsALinkRefusesTheStartBeforeAnythingChanges() throws {
        let h = try harness()
        try FileManager.default.createDirectory(atPath: h.root + "/.herdr/prompts", withIntermediateDirectories: true)
        try "elsewhere".write(toFile: h.root + "/elsewhere.txt", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: h.root + "/.herdr/prompts/fx-dev.txt", withDestinationPath: h.root + "/elsewhere.txt")
        XCTAssertThrowsError(try h.start()) { XCTAssertTrue($0.localizedDescription.contains("must not be a symlink"), $0.localizedDescription) }
        XCTAssertEqual(h.terminals().count, 0)
        XCTAssertEqual(read(h.root + "/elsewhere.txt"), "elsewhere")
    }

    // MARK: Worktrees

    func testAWorktreeRoleStartsInANewWorktreeFromTheFetchedBase() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        let plan = try h.plan()
        XCTAssertEqual(plan.steps, ["create the worktree of wt-dev in \(h.root)/.worktrees/wt-dev from origin/main"])
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(reply.steps, plan.steps)
        XCTAssertEqual(reply.warnings, [])
        XCTAssertEqual(h.terminals().first { $0.labels["crew.tab"] == "wt-dev" }?.cwd, h.root + "/.worktrees/wt-dev")
        XCTAssertEqual(h.terminals().first { $0.labels["crew.tab"] == "wt-lead" }?.cwd, h.root)
        XCTAssertTrue(try Self.git(h.root, ["worktree", "list", "--porcelain"]).contains("worktree \(h.root)/.worktrees/wt-dev"))
        // The base is fetched with a time limit, then the worktree is made from it, detached.
        XCTAssertEqual(h.gitCalls.current.map { Array($0.prefix(6)) }.first, ["fetch", "--quiet", "origin", "main", "timeout=20"])
        XCTAssertTrue(h.gitCalls.current.contains { $0.starts(with: ["worktree", "add", "--quiet", "--detach"]) && $0.contains("origin/main") })
        // Starting again finds it.
        XCTAssertEqual(try h.plan().steps, [])
    }

    func testWithoutNetworkTheWorktreeStartsFromTheLocalRef() throws {
        let h = try harness(manifest: worktreeManifest())
        // An `origin` nobody can reach, and the ref a past fetch left.
        try Self.git(h.root, ["remote", "add", "origin", h.root + "/../nowhere.git"])
        try Self.git(h.root, ["update-ref", "refs/remotes/origin/main", "HEAD"])
        let reply = try h.previewAndStart()
        XCTAssertEqual(reply.warnings.count, 1)
        XCTAssertTrue(reply.warnings[0].hasPrefix("could not fetch origin/main; using the local ref ("), reply.warnings[0])
        XCTAssertTrue(FileManager.default.fileExists(atPath: h.root + "/.worktrees/wt-dev/.git"))
        XCTAssertEqual(reply.instances.count, 2)
    }

    func testABaseWithoutItsRemoteRefusesTheStartBeforeAnythingChanges() throws {
        let h = try harness(manifest: worktreeManifest())
        XCTAssertThrowsError(try h.start()) {
            XCTAssertEqual($0.localizedDescription, "worktrees.base \"origin/main\": remote \"origin\" is not configured in this repository")
        }
        XCTAssertEqual(h.terminals().count, 0)
        XCTAssertNil(read(h.root + "/.herdr/prompts/wt-lead.txt"))
    }

    func testAWorktreeThatCannotBeMadeStopsTheStartAndSaysWhoIsUp() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        // The branch the base names was never pushed.
        try Self.git(h.root, ["remote", "set-url", "origin", h.root + "/../nowhere.git"])
        try Self.git(h.root, ["update-ref", "-d", "refs/remotes/origin/main"])
        XCTAssertThrowsError(try h.previewAndStart()) {
            XCTAssertTrue($0.localizedDescription.hasSuffix(". Up now: none."), $0.localizedDescription)
        }
        // The lead's tab was made before the dev's worktree was tried; no agent has started.
        XCTAssertEqual(h.terminals().count, 1)
        XCTAssertEqual(h.sent("wt-lead"), [])
    }

    // MARK: Names in use, stale ids and cancelled fetches

    func testANameInUseIsFoundWhenTheListLeavesOutTheForeground() throws {
        let h = try harness()
        h.core.update {
            $0.terminals = [CoreTerminal(address: "t9", labels: [:]), CoreTerminal(address: "t8", labels: [:])]
            $0.facts["t9"] = ["foreground": ["pid": 5, "argv": ["claude", "-n", "fx-lead"], "cwd": "/x"] as [String: Any]]
            $0.listOmitsFacts = true
        }
        let plan = try h.plan()
        XCTAssertEqual(plan.warnings.count, 1)
        XCTAssertTrue(plan.warnings[0].hasPrefix("another live Claude session in terminal t9 is already named \"fx-lead\""),
                      plan.warnings[0])
        // A start says so too, and goes on.
        XCTAssertEqual(try h.start(preview: plan.preview).warnings, plan.warnings)
        // The list that carries the argv needs no second read.
        h.core.update { $0.listOmitsFacts = false; $0.calls = [] }
        _ = try h.plan()
        XCTAssertEqual(h.core.callsTo("terminal.get").compactMap { $0.params["terminal"] as? String }.sorted(), ["t3", "t4", "t8"],
                       "t9's list entry has its argv: no second read")
    }

    func testAConversationIdThatIsNotSafeToTypeIsNotResumed() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let lead = try XCTUnwrap(h.address("fx-lead"))
        // The agent is gone from its tab, and the label holds text that is no conversation id.
        h.core.update {
            $0.terminals = $0.terminals.map {
                guard $0.address == lead else { return $0 }
                var labels = $0.labels
                labels["crew.session"] = "x; touch /tmp/pwned"
                var changed = CoreTerminal(address: $0.address, argv: $0.argv, cols: $0.cols, rows: $0.rows, cwd: $0.cwd,
                                           labels: labels, name: $0.name, state: $0.state, status: nil, title: $0.title, turn: $0.turn)
                changed.keep = $0.keep
                return changed
            }
            var fact = $0.facts[lead] ?? [:]
            if let pid = fact["pid"] as? Int { fact["foreground"] = ["pid": pid, "argv": ["zsh", "-l"], "cwd": h.root] as [String: Any] }
            fact["status"] = nil
            fact["status_ms"] = nil
            $0.facts[lead] = fact
            $0.sent[lead] = []
        }
        // The plan is the helper's, which resumes any id the label holds; a start does not type it.
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.first { $0.role == "fx-lead" }?.action, "resume")
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(reply.warnings, ["fx-lead: the saved conversation id is not usable; started a new conversation in \(lead)"])
        let lines = h.sent("fx-lead")
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].hasPrefix("claude --session-id "), lines[0])
        XCTAssertFalse(lines[0].contains("pwned"), lines[0])
        // The new conversation is given the role's first message, as 0.17.0 gives a tab it made anew.
        XCTAssertTrue(lines[0].hasSuffix(" 'Confirm your role in one line and wait for instructions from fx-lead.'"), lines[0])
        XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(h.labels("fx-lead")?["crew.session"])), "The label is replaced")
    }

    func testACancelledFetchIsNotAnOfflineOne() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        let cancellation = ProcessCancellation()
        h.cancellation = cancellation
        let seen = Locked<[ProcessCancellation?]>([])
        let real = h.tools.git
        h.tools.git = { directory, arguments, timeout, token in
            seen.withValue { $0.append(token) }
            if arguments.first == "fetch" { cancellation.cancel(); throw CrewLauncher.Failure("git fetch was cancelled") }
            return try real(directory, arguments, timeout, token)
        }
        XCTAssertThrowsError(try h.start()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertTrue(seen.current.allSatisfy { $0 === cancellation }, "Git is given the start's cancellation")
        XCTAssertEqual(seen.current.count, 1, "No worktree after the cancel")
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.root + "/.worktrees/wt-dev"))
    }

    func testACancelledWorktreeAddIsACancellation() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        let cancellation = ProcessCancellation()
        h.cancellation = cancellation
        let real = h.tools.git
        h.tools.git = { directory, arguments, timeout, token in
            if arguments.first == "worktree" {
                cancellation.cancel()
                throw CrewLauncher.Failure("git worktree add failed: terminated")
            }
            return try real(directory, arguments, timeout, token)
        }
        XCTAssertThrowsError(try h.start()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        // Without a cancel, the same failure is the worktree's, with who is up.
        h.cancellation = nil
        XCTAssertThrowsError(try h.start()) {
            XCTAssertTrue($0 is CrewLauncher.Failure, "\($0)")
        }
    }

    func testAGeneratedFileThatIsNotTextDoesNotBlockAStart() throws {
        let h = try harness()
        try FileManager.default.createDirectory(atPath: h.root + "/.herdr/prompts", withIntermediateDirectories: true)
        try Data([0xFF, 0xFE, 0x00, 0x80]).write(to: URL(fileURLWithPath: h.root + "/.herdr/prompts/fx-lead.txt"))
        try Data(count: (16 << 20) + 1).write(to: URL(fileURLWithPath: h.root + "/.herdr/status.schema.json"))
        _ = try h.previewAndStart()
        XCTAssertTrue(try XCTUnwrap(read(h.root + "/.herdr/prompts/fx-lead.txt")).hasPrefix("You are fx-lead"))
        XCTAssertEqual(read(h.root + "/.herdr/status.schema.json"), CrewBoardSchema.generate(CrewBoardSchema.Input(try CrewPlanner.load(root: h.root).manifest)))
        XCTAssertEqual(h.terminals().count, 2)
    }

    func testRoleTerminalsAreStartedWithoutNotesToAParent() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        for run in h.runs() {
            XCTAssertEqual(run.params["no_notify"] as? Bool, true)
            XCTAssertEqual(run.params["no_parent"] as? Bool, true)
        }
    }

    // MARK: Native plan

    func testThePlanReplyHasTheHelpersShape() throws {
        let h = try harness()
        let reply = try h.plan()
        let golden = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: Self.fixtures.appendingPathComponent("start/01-plan.json"))) as? [String: Any])
        let want = try XCTUnwrap(golden["stdout"] as? [String: Any])
        XCTAssertEqual(reply.version, 1)
        XCTAssertEqual(reply.supported, true)
        XCTAssertEqual(reply.exists, true)
        XCTAssertEqual(reply.topology, want["topology"] as? String)
        XCTAssertEqual(reply.memory, want["memory"] as? String)
        XCTAssertEqual(reply.writer, want["writer"] as? String)
        XCTAssertEqual(reply.workers, [])
        XCTAssertEqual(reply.roles.map(\.name), (want["roles"] as? [[String: Any]])?.compactMap { $0["name"] as? String })
        XCTAssertEqual(reply.roles.map(\.model), (want["roles"] as? [[String: Any]])?.map { $0["model"] as? String })
        XCTAssertEqual(reply.roles.map(\.effort), (want["roles"] as? [[String: Any]])?.map { $0["effort"] as? String })
        XCTAssertEqual(reply.roles.map(\.prompt), (want["roles"] as? [[String: Any]])?.map { $0["prompt"] as? String })
        XCTAssertEqual(reply.roles.map(\.checkout), [h.root, h.root])
        XCTAssertEqual(reply.actions.map(\.action), (want["actions"] as? [[String: Any]])?.compactMap { $0["action"] as? String })
        XCTAssertEqual(reply.steps, want["steps"] as? [String])
        XCTAssertEqual(reply.warnings, want["warnings"] as? [String])
        XCTAssertEqual(reply.instances.count, 0)
        XCTAssertEqual(reply.crew, CrewPlanner.crewID(root: h.root))
        XCTAssertEqual(reply.root, h.root)
        XCTAssertNotNil(reply.preview)
        XCTAssertEqual(reply.revision, CrewManifestStore.revision(of: try fixtureManifest()))
    }

    func testAPlanChangesWithTheTerminalsAndNotWithTheClock() throws {
        let h = try harness()
        let first = try h.plan().preview
        XCTAssertEqual(try h.plan().preview, first, "The same plan, the same token")
        _ = try h.start(preview: first)
        XCTAssertNotEqual(try h.plan().preview, first)
    }

    func testRolesInAWorktreeShowTheirCheckout() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        XCTAssertEqual(try h.plan().roles.map(\.checkout), [h.root, h.root + "/.worktrees/wt-dev"])
    }

    // MARK: Launch lines

    func testALaunchLineIsTheHelpersWithTheNameInPlaceOfTheNameAndItsId() throws {
        let calls = try String(contentsOf: Self.fixtures.appendingPathComponent("start/hc-calls-start.jsonl"), encoding: .utf8)
        let sends = try calls.split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] }
            .filter { $0.first == "send" }.map { $0[2] }
        XCTAssertEqual(sends.count, 2)
        let one = "11111111-1111-4111-8111-111111111111", two = "22222222-2222-4222-8222-222222222222"
        let message = "Confirm your role in one line and wait for instructions from fx-lead."
        let lines = [
            CrewLauncher.Run.launchLine(name: "fx-lead", prompt: "/r/.herdr/prompts/fx-lead.txt", args: ["--effort", "high"],
                                        session: one, resume: false, message: message),
            CrewLauncher.Run.launchLine(name: "fx-dev", prompt: "/r/.herdr/prompts/fx-dev.txt",
                                        args: ["--model", "sonnet", "--effort", "high", "--fallback-model", "haiku"],
                                        session: two, resume: false, message: message),
        ]
        XCTAssertEqual(lines, sends.map {
            $0.replacingOccurrences(of: "-n fx-lead-{UUID1}", with: "-n fx-lead").replacingOccurrences(of: "-n fx-dev-{UUID2}", with: "-n fx-dev")
                .replacingOccurrences(of: "{UUID1}", with: one).replacingOccurrences(of: "{UUID2}", with: two)
                .replacingOccurrences(of: "{ROOT}", with: "/r")
        })
        // A message that is not one word, or that looks like an option, stays one argument.
        XCTAssertEqual(CrewLauncher.Run.launchLine(name: "a", prompt: "/p", args: [], session: "s", resume: false, message: "--x 'y'"),
                       "claude --session-id s -n a --append-system-prompt-file /p '--x '\\''y'\\'''")
    }
}
