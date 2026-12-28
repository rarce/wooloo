import XCTest
@testable import wooloo

/// What the tests of `CrewLauncher` share: a native start against `FakeCore` (a core whose shells start a `claude`
/// that reports its status) and real repositories and files under the temporary directory. The tests are in several
/// classes, since a test worker of CI takes a class whole.
class CrewLauncherTestCase: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Crew")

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
        /// As the Crew sheet does: a start presents the plan it made and confirms the Claude options of that plan (every
        /// Claude crew has some: the default mode is Auto, which is confirmed once). Tests of that confirmation turn it off.
        var confirmsOptions = true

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
            // Never this Mac's own conversations: a test that needs one with no turn says so.
            self.tools.conversationSaved = { _ in true }
            self.tools.savedConversation = { _ in .saved(folder: "/claude/projects/-elsewhere") }
            self.tools.conversationRuns = { _, _ in true }
        }

        var common: String { (try? CrewLauncherTestCase.git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"])) ?? "" }
        func terminals() -> [CoreTerminal] { core.lock.withLock { core.terminals } }
        func labels(_ role: String) -> [String: String]? { terminals().first { $0.labels["crew.tab"] == role }?.labels }
        func address(_ role: String) -> String? { terminals().first { $0.labels["crew.tab"] == role }?.address }
        func sent(_ role: String) -> [String] {
            guard let address = address(role) else { return [] }
            return core.lock.withLock { core.sent[address] ?? [] }
        }
        func runs() -> [FakeCore.Call] { core.callsTo("terminal.run") }

        func plan(fresh: Bool = false, freshRoles: Set<String> = [], appSpace: String? = nil) throws -> CrewReply {
            try CrewPlanner.planReply(root: root, appSpace: appSpace, fresh: fresh, freshRoles: freshRoles, session: "crew-test",
                                      on: connection, host: tools.host)
        }

        func start(preview: String? = nil, acceptedOptions: String? = nil, freshRoles: Set<String> = [],
                   appSpace: String? = nil) throws -> CrewReply {
            var token = preview, accepted = acceptedOptions
            if confirmsOptions, token == nil || accepted == nil,
               let plan = try? self.plan(freshRoles: freshRoles, appSpace: appSpace) {
                token = token ?? plan.preview
                accepted = accepted ?? plan.claude?.fingerprint
            }
            return try CrewLauncher.start(root: root, space: "space-1", appSpace: appSpace, preview: token, revision: nil,
                                   acceptedOptions: accepted, freshRoles: freshRoles, on: connection,
                                   hc: "/usr/local/bin/hc", session: "crew-test", crewCLI: cli, runtimeRoot: runtime,
                                   cancellation: cancellation, tools: tools)
        }

        func restart(_ roles: [String]) throws -> CrewLauncher.Restart.Report {
            try CrewLauncher.restart(roles: roles, root: root, space: "space-1", appSpace: nil, on: connection,
                                     hc: "/usr/local/bin/hc", session: "crew-test", crewCLI: cli, runtimeRoot: runtime,
                                     cancellation: cancellation, tools: tools)
        }

        /// What `terminal.read` answers for `role`'s terminal.
        func screen(_ role: String, _ text: String) {
            guard let address = address(role) else { return }
            core.update { $0.screens[address] = text }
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

    func makeDirectory() throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-launcher-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return try XCTUnwrap(realpath(url.path, nil).map { String(cString: $0) })
    }

    @discardableResult
    static func git(_ directory: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: WorkspaceGitSandbox.git)
        process.arguments = ["-C", directory] + arguments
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
        let data = try process.runAndWait()
        let problem = err.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw CrewBoardReader.Failure("git \(arguments.joined(separator: " ")) failed: \(String(decoding: problem, as: UTF8.self))")
        }
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    /// The manifest of the `start` fixtures: a lead and a dev with an extra instance.
    func fixtureManifest() throws -> String {
        try String(contentsOf: Self.fixtures.appendingPathComponent("start/files-start/.herdr/crew.toml"), encoding: .utf8)
    }

    func worktreeManifest() -> String {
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

    func harness(manifest: String? = nil, remote: Bool = false) throws -> Harness {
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
        tools.timing.machineRead = 0.5
        return Harness(root: try XCTUnwrap(realpath(root, nil).map { String(cString: $0) }), connection: connection, core: core,
                       cli: cli, runtime: URL(fileURLWithPath: base + "/runtime"), tools: tools, gitCalls: gitCalls)
    }

    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    // MARK: Shared by several of the classes below

    func gone(_ h: Harness) {
        h.core.update { $0.terminals = []; $0.facts = [:]; $0.sent = [:] }
    }

    let leadSession = "11111111-1111-4111-8111-111111111111"
    let devSession = "22222222-2222-4222-8222-222222222222"

    /// The helper's own terminals (`start/terminals-after-start.json`, the crew it left after `up`) in `h`'s
    /// core: `stopped` roles have their shell back in front, as after their agent exits. `edit` changes a
    /// role's labels, to make a crew of an older version.
    func adopt(_ h: Harness, roles: [String] = ["fx-lead", "fx-dev"], stopped: [String] = [],
               edit: (String, inout [String: String]) -> Void = { _, _ in }) throws {
        let values = ["{ROOT}": h.root, "{CREW1}": CrewRoot.crewID(root: h.root), "{UUID1}": leadSession, "{UUID2}": devSession,
                      "{HEX3}": "aaaaaaaaaaaaaaaa", "{HEX4}": "bbbbbbbbbbbbbbbb", "{TAB1}": "tab1", "{TAB2}": "tab2",
                      "{HC}": "/usr/local/bin/hc"]
        let text = try String(contentsOf: Self.fixtures.appendingPathComponent("start/terminals-after-start.json"), encoding: .utf8)
        let filled = values.reduce(text) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
        let records = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(filled.utf8)) as? [[String: Any]])
        for record in records {
            var labels = try XCTUnwrap(record["labels"] as? [String: String])
            let tab = try XCTUnwrap(labels["crew.tab"])
            guard roles.contains(tab) else { continue }
            edit(tab, &labels)
            let address = try XCTUnwrap(record["address"] as? String)
            var facts = record.filter { ["pid", "foreground", "status", "status_ms", "created_ms"].contains($0.key) }
            if stopped.contains(tab) {
                facts["foreground"] = ["pid": record["pid"] ?? 0, "argv": ["/bin/zsh", "-l"], "cwd": h.root] as [String: Any]
                facts["status"] = nil
                facts["status_ms"] = nil
            }
            h.core.update {
                $0.terminals.append(CoreTerminal(address: address, cwd: h.root, labels: labels))
                $0.facts[address] = facts
            }
        }
    }

    /// Whether the helper's own `wooloo-peer`, which the prompts of its crews cite, trusts the terminal of
    /// `role` now. This is `identify` of `wooloo_messaging.rs` (Vendor/herdr-crew, helper 0.16.1 with
    /// `wooloo-v1.patch`) without its checkout comparison: it needs the crew's terminal to be live Claude
    /// with the labels of `crew.core`, `crew.agent`, `crew.kind` and `crew.session`, and its argv to hold
    /// both `-n <role>-<conversation>` and `--resume|--session-id <conversation>`.
    func helperTrusts(_ h: Harness, _ role: String) throws -> Bool {
        let crew = CrewRoot.crewID(root: h.root)
        guard let t = try CrewPlanTerminal.read(on: h.connection, crew: crew).first(where: { $0.labels["crew.tab"] == role }),
              let conversation = t.labels["crew.session"], !conversation.isEmpty,
              !(t.labels["crew.core"] ?? "").isEmpty, let foreground = t.foreground, let pid = foreground.pid else { return false }
        let argv = foreground.argv ?? []
        let pairs = Array(zip(argv, argv.dropFirst()))
        let named = pairs.contains { ["-n", "--name"].contains($0.0) && $0.1 == "\(role)-\(conversation)" }
        let resumed = pairs.contains { ["--resume", "--session-id"].contains($0.0) && $0.1 == conversation }
        return t.state == "live" && CrewPlanner.crew(of: t) == crew && t.labels["crew.kind"] == "claude"
            && t.labels["crew.agent"] == role && t.statusApp == "claude-code" && pid != t.pid && named && resumed
    }

    func editLeadPrompt(_ h: Harness, to text: String) throws {
        let path = h.root + "/.herdr/crew.toml"
        let old = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertTrue(old.contains("You are {{NAME}}, the lead, in {{REPO}}."))
        try old.replacingOccurrences(of: "You are {{NAME}}, the lead, in {{REPO}}.", with: text)
            .write(toFile: path, atomically: true, encoding: .utf8)
    }

    func promptWarnings(_ plan: CrewReply) -> [String] { plan.warnings.filter { $0.contains("earlier prompt") } }

    static let emptyPrompt = ["● Done.", String(repeating: "─", count: 60), "> ", String(repeating: "─", count: 60),
                              "  ? for shortcuts"].joined(separator: "\n")
    static func prompt(typed: String) -> String { emptyPrompt.replacingOccurrences(of: "\n> \n", with: "\n> \(typed)\n") }

    /// What `hc server stop` and start leave (herdr-core 0.1.23): the same address and labels, and a plain shell that core started, which has
    /// none of the variables of the `env` that created the terminal. `running` leaves Claude in front, as an older wooloo resumed it.
    func coreRestarted(_ h: Harness, only role: String? = nil, running: Bool = false, shell: [String] = ["/bin/zsh", "-l"]) {
        h.core.update { core in
            for terminal in core.terminals where role == nil || terminal.labels["crew.tab"] == role {
                guard var fact = core.facts[terminal.address], let old = fact["pid"] as? Int else { continue }
                let pid = old + 100
                fact["pid"] = pid
                fact["argv"] = shell
                core.shellInstances[terminal.address] = nil
                if !running {
                    fact["foreground"] = ["pid": pid, "argv": shell, "cwd": terminal.cwd] as [String: Any]
                    fact["status"] = nil
                }
                core.facts[terminal.address] = fact
            }
            core.sent = [:]
        }
    }

    func restoring(_ h: Harness, _ role: String) throws -> String {
        "exec /usr/bin/env -u HC_SOCKET 'CREW_HC_BIN=/usr/local/bin/hc' 'HC_SESSION=crew-test' "
            + "'WOOLOO_CREW_INSTANCE=\(try XCTUnwrap(h.labels(role)?["crew.core"]))' 'CREW_HOST=herdr-core' /bin/zsh -l"
    }

    /// The line that has the shell put back say so: its `crew.shell` label is the shell's pid.
    func check(_ h: Harness, _ role: String, hc: String = "/usr/local/bin/hc") throws -> String {
        #"/bin/sh -c 's=none; [ "$WOOLOO_CREW_INSTANCE" = "$1" ] && s=$PPID; exec "$0" label "$HC_TERMINAL_ID" "crew.shell=$s" >/dev/null 2>&1' "#
            + "\(hc) \(try XCTUnwrap(h.labels(role)?["crew.core"]))"
    }

    /// The fixture's `start_message`, as it is typed.
    static let firstMessage = "'Confirm your role in one line and wait for instructions from fx-lead.'"

    /// One line of Claude's was typed in the terminal of `role`: a new conversation, the one its label names, with its first message.
    func assertStartedNew(_ h: Harness, _ role: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let lines = h.sent(role).filter { $0.hasPrefix("claude ") }
        XCTAssertEqual(lines.count, 1, "\(lines)", file: file, line: line)
        let session = try XCTUnwrap(h.labels(role)?["crew.session"], file: file, line: line)
        XCTAssertEqual(h.labels(role)?["crew.agent"], role, file: file, line: line)
        XCTAssertTrue(lines.first?.hasPrefix("claude --session-id \(session) ") == true, "\(lines)", file: file, line: line)
        XCTAssertTrue(lines.first?.hasSuffix(" " + Self.firstMessage) == true, "\(lines)", file: file, line: line)
    }

    func remoteHarness(version: String = "0.1.23", machine: [String: Any]? = nil, root: String = "/home/ci/wooloo") throws -> Harness {
        let h = try harness()
        h.core.update { core in
            core.version = version
            core.machines = [machine ?? ["name": "build-box", "state": "connected", "version": "0.1.23"]]
            core.machineExec = { params in
                let line = params["line"] as? String ?? ""
                if line.contains("hc --version") { return (0, "hc=1\nclaude=1\nroot=\(root)\n", "") }
                // What the machine's own core says of the role's terminal: its parent is the hub, named as the machine names it.
                if line.contains("hc --json get") { return (0, "{\"address\":\"t2\",\"parent\":\"hub-mac/t1\"}\n", "") }
                return (0, "", "")
            }
        }
        let hosts = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: root)
        try hosts.encode().write(toFile: h.common + "/" + CrewHosts.file, atomically: true, encoding: .utf8)
        return h
    }

    /// A start as the Crew sheet makes it once the person accepted both the Claude options and the machine's access.
    func startRemote(_ h: Harness, _ plan: CrewReply, accepting: Bool = true, freshRoles: Set<String> = []) throws -> CrewReply {
        try CrewLauncher.start(root: h.root, space: "space-1", appSpace: nil, preview: plan.preview, revision: nil,
                               acceptedOptions: plan.claude?.fingerprint, acceptedRemote: accepting ? plan.consentsFingerprint : nil,
                               freshRoles: freshRoles, on: h.connection, hc: "/usr/local/bin/hc", session: "crew-test", crewCLI: h.cli,
                               runtimeRoot: h.runtime, cancellation: nil, tools: h.tools)
    }

    /// The crew with its lead on `t1` and its role on `build-box/t2`, on a core that keeps finished records as herdr-core does.
    func remoteStarted() throws -> Harness {
        let h = try remoteHarness()
        h.core.update { $0.keepsFinished = true }
        _ = try startRemote(h, try h.plan())
        XCTAssertEqual(h.address("fx-dev"), "build-box/t2")
        return h
    }

    /// The plan the Crew sheet shows once a launch was accepted: the accepted consents are not asked again.
    func planAgain(_ h: Harness) throws -> CrewReply {
        try CrewPlanner.planReply(root: h.root, appSpace: nil, fresh: false, session: "crew-test", on: h.connection, host: h.tools.host,
                                  hostsAcceptance: .files(in: CrewHostsAcceptance.directory(in: h.runtime)))
    }

    func liveAddress(_ h: Harness, _ role: String) -> String? {
        h.terminals().first { $0.labels["crew.tab"] == role && $0.state == "live" }?.address
    }

    func placement(_ h: Harness) -> CrewHosts.Placement? {
        CrewHostsStore.read(path: h.common + "/" + CrewHosts.file).placement(on: "build-box")
    }

    func relabel(_ h: Harness, _ address: String, _ labels: [String: String]) {
        h.core.update { core in
            if let index = core.terminals.firstIndex(where: { $0.address == address }) { core.relabel(index, labels) }
        }
    }

    func remoteRuns(_ h: Harness) -> Int { h.runs().filter { $0.params["on"] != nil }.count }

    /// The labels that say a role is this one's, taken off: one that was launched before they were written.
    static let unsaid = ["crew.hub.server": "", "crew.hub.session": ""]

    func edit(_ h: Harness, to text: String?) {
        let file = h.common + "/" + CrewHosts.file
        if let text { try? text.write(toFile: file, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(atPath: file) }
    }

    /// The old role on the machine, whose hub ended: idle in its Claude, back at its shell, or ended too.
    enum OldRole: CaseIterable { case idle, atItsShell, ended }

    func remoteWithoutHub(_ old: OldRole) throws -> (h: Harness, role: String, session: String) {
        let h = try remoteStarted()
        let role = try XCTUnwrap(h.address("fx-dev")), session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        h.screen("fx-dev", Self.emptyPrompt)
        switch old {
        case .idle: break
        case .atItsShell:
            h.core.update { core in
                let pid = core.facts[role]?["pid"] ?? 1
                core.facts[role]?["foreground"] = ["pid": pid, "argv": ["-bash"], "cwd": "/home/ci/wooloo"]
                core.facts[role]?["status"] = nil
            }
        case .ended: _ = try h.connection.call("terminal.kill", ["terminal": role], as: CrewLauncher.Accepted.self)
        }
        _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
        return (h, role, session)
    }

    /// The words of a hosts file that is there and cannot be read.
    static let unreadable = "wooloo-crew-hosts.json cannot be read, so wooloo doesn't know which roles run on other machines. "
        + "Fix it. Move it aside only if no role runs on another machine: wooloo would start them all on this Mac."

    func revocation(_ h: Harness) throws -> CrewLauncher.Revocation {
        let acceptance = CrewHostsAcceptance.files(in: CrewHostsAcceptance.directory(in: h.runtime))
        return try CrewLauncher.revocation(root: h.root, appSpace: nil, session: "crew-test", on: h.connection, host: h.tools.host, hostsAcceptance: acceptance)
    }

    func revoke(_ h: Harness, confirmed: String?, expected: [CrewLauncher.Revocation.Role]? = nil, startsAgain: Bool = true, accepting: Bool = true,
                running: CrewRevokesRunning = CrewRevokesRunning(), progress: (String) -> Void = { _ in }) throws -> CrewReply {
        // Not from a plan, which a hosts file that cannot be read refuses.
        let options = accepting ? try? CrewPlanInputs.environment(for: CrewPlanner.load(root: h.root).manifest, host: h.tools.host, freshRoles: []).claude : nil
        return try CrewLauncher.revoke(root: h.root, space: "space-1", appSpace: nil, confirmed: confirmed, expected: expected, startsAgain: startsAgain,
                                       acceptedOptions: options?.fingerprint, on: h.connection, hc: "/usr/local/bin/hc",
                                       session: "crew-test", crewCLI: h.cli, runtimeRoot: h.runtime, cancellation: h.cancellation, tools: h.tools,
                                       running: running, reconnect: { try self.connect(h) }, progress: progress)
    }

    /// Another connection to the harness's core, as the app opens one.
    func connect(_ h: Harness) throws -> CoreConnection {
        let connection = CoreConnection(transport: h.core.connect())
        try connection.open()
        return connection
    }

    func mark(_ h: Harness, _ address: String, _ labels: [String: String] = [:]) {
        h.core.update { core in
            core.terminals.append(CoreTerminal(address: address, argv: ["/bin/zsh"], cwd: h.root, labels: [
                "crew.project": CrewPlanner.crewID(root: h.root), "crew.remote": "1", "herdr.tab": "x-\(address)", "herdr.space": "x"].merging(labels) { $1 }))
        }
    }
}

/// Starting, starting again, resuming, partial failures, worktrees, and the files and labels a start leaves.
final class CrewLauncherTests: CrewLauncherTestCase {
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
                + "--effort high --permission-mode auto 'Confirm your role in one line and wait for instructions from fx-lead.'"])
        let devSession = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        XCTAssertEqual(h.sent("fx-dev"), [
            "claude --session-id \(devSession) -n fx-dev --append-system-prompt-file \(h.root)/.herdr/prompts/fx-dev.txt "
                + "--model sonnet --effort high --fallback-model haiku --permission-mode auto "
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
            // The messaging block is wooloo's (#439): its native skill looks for "Crew command:", a role
            // identifies a peer with `wooloo-peer` and then prefers `SendMessage` (the pure tests of
            // CrewMessagingOrderTests pin the whole text), and each peer's line carries both channels.
            // Everything else is the helper's, byte for byte.
            let written = try XCTUnwrap(read(h.root + "/.herdr/prompts/\(role).txt"))
            let cli = installed.path + " --root " + h.root
            let have = written.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            let want = golden.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            XCTAssertEqual(have.count, want.count, role)
            for (line, expected) in zip(have, want) {
                if expected.hasPrefix("Crew role: ") {
                    XCTAssertEqual(line, expected.replacingOccurrences(of: "Helper command:", with: "Crew command:"), role)
                } else if expected.hasPrefix("You are \(role). Before messaging a peer") {
                    XCTAssertTrue(line.hasPrefix("You are \(role). Before messaging a peer, run \(cli) wooloo-peer ROLE from this role terminal: "
                        + "it verifies the peer and gives its nativeName. Prefer SendMessage: "), line)
                    XCTAssertTrue(line.contains("(select:SendMessage,ListAgents)"), line)
                    XCTAssertTrue(line.contains("Use \(cli) wooloo-send ROLE TOKEN, with the body on stdin"), line)
                } else if expected.hasPrefix("- ") {
                    // A peer of a new crew is named after its role, so its line gives the native name.
                    let peer = role == "fx-lead" ? "fx-dev" : "fx-lead"
                    let native = "SendMessage to @\(peer) after wooloo-peer confirms it "
                        + "(the nativeName wooloo-peer returns wins if it differs)"
                    let fallback = "if SendMessage sends nothing: \(cli) wooloo-send \(peer) TOKEN"
                    XCTAssertEqual(line, "- \(peer) in \(h.root): \(native); \(fallback)", role)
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
        XCTAssertTrue(prompt.contains("- wt-dev in \(h.root)/.worktrees/wt-dev: SendMessage to "), prompt)
        XCTAssertTrue(try XCTUnwrap(read(h.root + "/.herdr/prompts/wt-dev.txt")).contains("- wt-lead in \(h.root): SendMessage to "))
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

    func testARoleWhoseTerminalIsGoneResumesItsRecordedConversation() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        gone(h)
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(reply.actions.map(\.action), ["resume", "resume"])
        // The conversation resumes under the name wooloo gave it, with no first message.
        XCTAssertEqual(h.sent("fx-lead"), ["claude --resume \(session) -n fx-lead --append-system-prompt-file \(h.root)/.herdr/prompts/fx-lead.txt --effort high --permission-mode auto"])
        XCTAssertEqual(h.labels("fx-lead")?["crew.session"], session)
        XCTAssertEqual(h.terminals().count, 2)
        XCTAssertEqual(reply.warnings, [])
        XCTAssertEqual(CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file)["fx-lead"]?.session, session)
    }

    func testAResumedRoleReadsTheCurrentMessagingBlock() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        // A prompt written by an earlier wooloo, before the native channel came first.
        let path = h.root + "/.herdr/prompts/fx-lead.txt"
        try "Use SendMessage only when the recipient's nativeName appears exactly once in ListAgents.\n"
            .write(toFile: path, atomically: true, encoding: .utf8)
        gone(h)
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
        // Only the text of the block changed: the manifest's did not, so the plan has no warning about it.
        XCTAssertFalse(plan.warnings.contains { $0.contains("earlier prompt") }, "\(plan.warnings)")
        _ = try h.start(preview: plan.preview)
        let written = try XCTUnwrap(read(path))
        XCTAssertTrue(written.contains("Prefer SendMessage: it delivers natively"), written)
        XCTAssertFalse(written.contains("Use SendMessage only when"), written)
    }

    func testAConversationThatWasNeverSavedStartsAnewUnderTheSameId() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        gone(h)
        h.core.update { $0.lostConversations = [session] }
        h.tools.savedConversation = { _ in .notFound }
        let reply = try h.previewAndStart()
        XCTAssertEqual(h.sent("fx-lead"), [
            "claude --resume \(session) -n fx-lead --append-system-prompt-file \(h.root)/.herdr/prompts/fx-lead.txt "
                + "--effort high --permission-mode auto",
            "claude --session-id \(session) -n fx-lead --append-system-prompt-file \(h.root)/.herdr/prompts/fx-lead.txt "
                + "--effort high --permission-mode auto \(Self.firstMessage)"], "a new conversation has the first message of one")
        XCTAssertEqual(reply.warnings, ["fx-lead: session \(session) had no saved conversation in this folder; started a new one in \(try XCTUnwrap(h.address("fx-lead")))"])
        XCTAssertEqual(reply.instances.count, 2)
    }

    /// #576: a conversation that is saved, or that may be, is never doubled under its id. The role stays stopped, and the
    /// person can choose a new one.
    func testAConversationThatIsSavedOrMayBeIsNotStartedAnewByBringUp() throws {
        let cases: [(CrewLauncher.SavedConversation, String)] = [
            (.saved(folder: "/claude/projects/-tmp-other"), " is saved in /claude/projects/-tmp-other."),
            (.unreadable, " could not be checked, because Claude's projects folder cannot be read."),
        ]
        for (saved, words) in cases {
            let h = try harness()
            _ = try h.previewAndStart()
            let session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
            gone(h)
            h.core.update { $0.lostConversations = [session] }
            h.tools.savedConversation = { _ in saved }
            XCTAssertThrowsError(try h.previewAndStart()) {
                let text = $0.localizedDescription
                XCTAssertTrue(text.contains(words), text)
                XCTAssertTrue(text.contains("run claude --resume \(session) in the folder it was started from"), text)
                XCTAssertTrue(text.contains("choose Start a new conversation for fx-lead"), text)
            }
            XCTAssertEqual(h.sent("fx-lead").count, 1, "only the --resume: \(h.sent("fx-lead"))")
            // The choice the message names is there, and it starts another conversation.
            let action = try XCTUnwrap(h.plan().actions.first { $0.role == "fx-lead" })
            XCTAssertTrue(CrewPlanWords.canStartFresh(action, roles: ["fx-lead", "fx-dev"], chosen: []), action.action)
            _ = try h.start(freshRoles: ["fx-lead"])
            let last = try XCTUnwrap(h.sent("fx-lead").last)
            XCTAssertTrue(last.hasPrefix("claude --session-id "), last)
            XCTAssertFalse(last.contains(session), last)
        }
    }

    /// #576: one press starts every role it can, and tells every one it left stopped.
    func testRolesLeftStoppedForASavedConversationDoNotHoldUpTheOthers() throws {
        let h = try harness(manifest: fixtureManifest() + "\n[[roles]]\nname = \"fx-two\"\nprompt = \"Two.\"\n")
        _ = try h.previewAndStart()
        let sessions = try ["fx-lead", "fx-dev"].map { try XCTUnwrap(h.labels($0)?["crew.session"]) }
        gone(h)
        h.core.update { $0.lostConversations = Set(sessions) }
        XCTAssertThrowsError(try h.previewAndStart()) {
            let text = $0.localizedDescription
            for (role, session) in zip(["fx-lead", "fx-dev"], sessions) {
                XCTAssertTrue(text.contains("its conversation \(session) is saved in"), text)
                XCTAssertTrue(text.contains("choose Start a new conversation for \(role)."), text)
            }
            XCTAssertTrue(text.hasSuffix("Up now: fx-two."), text)
        }
        XCTAssertEqual(["fx-lead", "fx-dev", "fx-two"].map { h.sent($0).count }, [1, 1, 1])
        // Each keeps its conversation, and both choices.
        for (role, session) in zip(["fx-lead", "fx-dev"], sessions) { XCTAssertEqual(h.labels(role)?["crew.session"], session) }
        let actions = try h.plan().actions
        XCTAssertEqual(actions.map(\.action), ["resume", "resume", "running"])
        XCTAssertTrue(actions.prefix(2).allSatisfy { CrewPlanWords.canStartFresh($0, roles: ["fx-lead", "fx-dev", "fx-two"], chosen: []) })
        XCTAssertEqual(try h.start(freshRoles: ["fx-lead", "fx-dev"]).instances.count, 3, "one press starts both anew")
    }

    /// What the start did with the other roles is told too: the next plan only says that they run.
    func testTheWarningsOfTheOtherRolesAreToldWithTheRoleLeftStopped() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let lead = try XCTUnwrap(h.labels("fx-lead")?["crew.session"]), dev = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        gone(h)
        h.core.update { $0.lostConversations = [lead, dev] }
        h.tools.savedConversation = { $0 == lead ? .saved(folder: "/claude/projects/-tmp-other") : .notFound }
        XCTAssertThrowsError(try h.previewAndStart()) {
            let text = $0.localizedDescription
            XCTAssertTrue(text.contains("choose Start a new conversation for fx-lead. Also, from the rest of the start: "
                + "fx-dev: session \(dev) had no saved conversation in this folder; started a new one in "), text)
            XCTAssertEqual(text.components(separatedBy: "had no saved conversation").count, 2, "once: \(text)")
            XCTAssertTrue(text.hasSuffix(". Up now: fx-dev."), text)
        }
        XCTAssertTrue(h.sent("fx-dev").last?.hasPrefix("claude --session-id \(dev) ") == true, "\(h.sent("fx-dev"))")
    }

    /// Any other failure after it still stops the start, and says both; a cancellation says neither.
    func testAFailureAfterARoleLeftStoppedStopsTheStart() throws {
        for cancelled in [false, true] {
            let h = try harness(manifest: fixtureManifest() + "\n[[roles]]\nname = \"fx-two\"\nprompt = \"Two.\"\n")
            _ = try h.previewAndStart()
            let session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"]), before = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
            gone(h)
            h.tools.savedConversation = { $0 == session ? .saved(folder: "/claude/projects/-tmp-other") : .notFound }
            let cancellation = ProcessCancellation()
            h.cancellation = cancellation
            h.core.update { core in
                core.lostConversations = [session, before]
                core.overrides["terminal.label"] = { params in
                    guard (params["labels"] as? [String: Any])?["crew.agent"] as? String == "fx-two" else { return [:] as [String: Any] }
                    if cancelled { cancellation.cancel() }
                    return cancelled ? [:] as [String: Any] : nil
                }
            }
            XCTAssertThrowsError(try h.previewAndStart()) {
                if cancelled { return XCTAssertTrue($0 is CancellationError, "\($0)") }
                let text = $0.localizedDescription
                XCTAssertTrue(text.contains("choose Start a new conversation for fx-lead. could not start fx-two in "), text)
                XCTAssertTrue(text.contains(" Also, from the rest of the start: fx-dev: session \(before) had no saved conversation"), text)
            }
            XCTAssertEqual(h.sent("fx-two"), [])
        }
    }

    /// #576: a Mac where Claude has no projects folder yet saved nothing, so nothing holds the start.
    func testAConversationIsStartedAnewWhereClaudeHasNoProjectsFolder() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        gone(h)
        h.core.update { $0.lostConversations = [session] }
        let configuration = try makeDirectory()
        h.tools.savedConversation = { CrewLauncher.savedConversation($0, configuration: configuration) }
        _ = try h.previewAndStart()
        XCTAssertTrue(h.sent("fx-lead").last?.hasPrefix("claude --session-id \(session) ") == true, "\(h.sent("fx-lead"))")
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

    /// A dialog a subagent holds open is the person's to answer, whatever the root says (#497).
    func testAnAgentWhoseSubagentAsksIsAWarningToo() throws {
        let h = try harness()
        h.core.update {
            $0.agentReadyState = "working"
            $0.agentReadyRecords = ["sub/1": ["state": "blocked", "kind": "permission"], "bad": ["state": 7]]
        }
        let reply = try h.previewAndStart()
        XCTAssertEqual(reply.warnings, ["fx-lead in t1 is waiting for an answer at startup; check that tab",
                                        "fx-dev in t2 is waiting for an answer at startup; check that tab"])
    }

    func testAnAgentAtItsPromptWithALeftoverBlockedRecordIsReady() throws {
        let h = try harness()
        h.core.update {
            $0.agentReadyState = "idle"
            $0.agentReadyRecords = ["sub/1": ["state": "blocked"]]
        }
        XCTAssertEqual(try h.previewAndStart().warnings, [])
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

    func testAStartThatStopsOnTheWayLeavesNothingThatLooksLikeTheHelpers() throws {
        // Cancelled when the second terminal is labelled for its agent (a), and when the first is, with both
        // tabs made and holding the id the tab starts with (b): the next start names its conversation after the role.
        for (label, address) in [("the second agent", "t2"), ("the first agent", "t1")] {
            let h = try harness()
            let cancellation = ProcessCancellation()
            h.cancellation = cancellation
            h.core.update {
                $0.overrides["terminal.label"] = { params in
                    if params["terminal"] as? String == address { cancellation.cancel() }
                    return [:]
                }
            }
            XCTAssertThrowsError(try h.start(), label) { XCTAssertTrue($0 is CancellationError) }
            h.cancellation = nil
            h.core.update { $0.overrides["terminal.label"] = nil }
            // The id a tab is made with names no conversation, so it is not noted as one wooloo names.
            let names = CrewConversationNames.read(path: h.common + "/" + CrewConversationNames.file)
            for tab in h.terminals() { XCTAssertFalse(names.contains(try XCTUnwrap(tab.labels["crew.session"])), "\(label): \(tab.labels)") }
            _ = try h.previewAndStart()
            for role in ["fx-lead", "fx-dev"] {
                let lines = h.sent(role).filter { $0.hasPrefix("claude ") }
                XCTAssertTrue(lines.last?.contains(" -n \(role) ") == true, "\(label) \(role): \(lines)")
            }
        }
    }

    /// The agent is gone from `address`, which holds its labels: the shell is back in front.
    private func stopAgent(_ h: Harness, at address: String) {
        h.core.update {
            var fact = $0.facts[address] ?? [:]
            if let pid = fact["pid"] as? Int { fact["foreground"] = ["pid": pid, "argv": ["zsh", "-l"], "cwd": h.root] as [String: Any] }
            fact["status"] = nil
            fact["status_ms"] = nil
            $0.facts[address] = fact
            $0.sent[address] = []
        }
    }

    /// A start cancelled when the dev's agent is labelled: its tab exists, a bare shell holding the id it was
    /// made with, and the lead is up.
    private func startCancelledAtTheDevsAgent(_ h: Harness) throws -> String {
        let cancellation = ProcessCancellation()
        h.cancellation = cancellation
        h.core.update {
            $0.overrides["terminal.label"] = { params in
                if params["terminal"] as? String == "t2" { cancellation.cancel() }
                return [:]
            }
        }
        XCTAssertThrowsError(try h.start()) { XCTAssertTrue($0 is CancellationError) }
        h.cancellation = nil
        h.core.update { $0.overrides["terminal.label"] = nil }
        let dev = try XCTUnwrap(h.address("fx-dev"))
        let labels = try XCTUnwrap(h.labels("fx-dev"))
        XCTAssertNil(labels["crew.agent"], "The agent was not launched: \(labels)")
        XCTAssertEqual(h.sent("fx-dev").filter { $0.hasPrefix("claude ") }, [])
        return dev
    }

    private func recordedSession(_ h: Harness, _ role: String) -> String? {
        CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file)[role]?.session
    }

    func testACancelledStartKeepsTheRecordedConversationOfATabItNeverStartedAnAgentIn() throws {
        let h = try harness()
        // An earlier conversation of the dev, recorded when its tab was closed.
        try CrewPlanSessions.record(commonDirectory: h.common, name: "fx-dev", agent: "claude", session: devSession)
        let dev = try startCancelledAtTheDevsAgent(h)
        let provisional = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        XCTAssertNotEqual(provisional, devSession)
        // The plan says what the run does: it resumes the recorded conversation in the same tab.
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.first { $0.role == "fx-dev" }?.action, "resume")
        _ = try h.start(preview: plan.preview)
        XCTAssertEqual(h.address("fx-dev"), dev, "The tab is kept")
        let lines = h.sent("fx-dev").filter { $0.hasPrefix("claude ") }
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].hasPrefix("claude --resume \(devSession) "), lines[0])
        XCTAssertEqual(recordedSession(h, "fx-dev"), devSession, "The record is not replaced")
        // The tab now says which conversation it holds, not the id it was made with.
        XCTAssertEqual(h.labels("fx-dev")?["crew.session"], devSession)
        XCTAssertEqual(h.labels("fx-dev")?["crew.agent"], "fx-dev")
        // And a start later, with the agent gone again, it is still that conversation that resumes.
        stopAgent(h, at: dev)
        let again = try h.plan()
        XCTAssertEqual(again.actions.first { $0.role == "fx-dev" }?.action, "resume")
        _ = try h.start(preview: again.preview)
        let later = h.sent("fx-dev").filter { $0.hasPrefix("claude ") }
        XCTAssertEqual(later.count, 1)
        XCTAssertTrue(later[0].hasPrefix("claude --resume \(devSession) "), later[0])
        XCTAssertFalse(later[0].contains(provisional), later[0])
        XCTAssertEqual(recordedSession(h, "fx-dev"), devSession)
    }

    func testACancelledStartThatLeftATabWithNoConversationStartsANewOneInIt() throws {
        let h = try harness()
        let dev = try startCancelledAtTheDevsAgent(h)
        let provisional = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        XCTAssertNil(recordedSession(h, "fx-dev"))
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.first { $0.role == "fx-dev" }?.action, "new")
        _ = try h.start(preview: plan.preview)
        XCTAssertEqual(h.address("fx-dev"), dev, "The tab is kept")
        let started = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        XCTAssertNotEqual(started, provisional)
        let lines = h.sent("fx-dev").filter { $0.hasPrefix("claude ") }
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].hasPrefix("claude --session-id \(started) "), lines[0])
        XCTAssertEqual(recordedSession(h, "fx-dev"), started)
        // The next time, that conversation resumes, not the id the tab was made with.
        stopAgent(h, at: dev)
        let again = try h.plan()
        XCTAssertEqual(again.actions.first { $0.role == "fx-dev" }?.action, "resume")
        _ = try h.start(preview: again.preview)
        let later = h.sent("fx-dev").filter { $0.hasPrefix("claude ") }
        XCTAssertTrue(later.last?.hasPrefix("claude --resume \(started) ") == true, "\(later)")
        XCTAssertEqual(recordedSession(h, "fx-dev"), started)
    }

    func testAStartThatStopsOnTheWayInAMixedCrewLeavesTheNewTabHelperNamed() throws {
        let h = try harness()
        try adopt(h, roles: ["fx-lead"])
        let cancellation = ProcessCancellation()
        h.cancellation = cancellation
        let lead = try XCTUnwrap(h.address("fx-lead"))
        // Cancelled when the new dev is labelled for its agent, without the label applied.
        h.core.update {
            $0.overrides["terminal.label"] = { params in
                if params["terminal"] as? String != lead { cancellation.cancel() }
                return [:]
            }
        }
        XCTAssertThrowsError(try h.start()) { XCTAssertTrue($0 is CancellationError) }
        h.cancellation = nil
        h.core.update { $0.overrides["terminal.label"] = nil }
        let provisional = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        XCTAssertFalse(CrewConversationNames.read(path: h.common + "/" + CrewConversationNames.file).contains(provisional),
                       "The old prompts must find what this tab becomes")
        _ = try h.previewAndStart()
        // The tab never held a conversation: it starts one, named for the helper, and the tab is relabelled with it.
        let started = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        XCTAssertNotEqual(started, provisional)
        XCTAssertTrue(h.sent("fx-dev").last?.hasPrefix("claude --session-id \(started) -n fx-dev-\(started) --") == true,
                      "\(h.sent("fx-dev"))")
        XCTAssertTrue(try helperTrusts(h, "fx-dev"))
    }

    func testACancellationWhileANameIsBeingNotedEndsTheStart() throws {
        let h = try harness()
        let cancellation = ProcessCancellation()
        h.cancellation = cancellation
        // Another writer holds the sessions lock: noting a name waits for it, and a cancel ends the wait.
        let held = try CrewProjectLock(commonDirectory: h.common, fileName: CrewPlanSessions.lockFile, wait: 1)
        defer { held.release() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { cancellation.cancel() }
        XCTAssertThrowsError(try h.start()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(h.core.callsTo("terminal.send").count, 0)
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

    func testALaunchLineIsTheHelpersWhenTheConversationIsNamedAsTheHelperNamesIt() throws {
        let calls = try String(contentsOf: Self.fixtures.appendingPathComponent("start/hc-calls-start.jsonl"), encoding: .utf8)
        let sends = try calls.split(separator: "\n").compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] }
            .filter { $0.first == "send" }.map { $0[2] }
        XCTAssertEqual(sends.count, 2)
        let one = "11111111-1111-4111-8111-111111111111", two = "22222222-2222-4222-8222-222222222222"
        let message = "Confirm your role in one line and wait for instructions from fx-lead."
        func line(_ role: String, _ session: String, _ args: [String], readable: Bool) -> String {
            CrewLauncher.Run.launchLine(
                conversationName: CrewConversationNames.name(role: role, conversation: session, readable: readable),
                prompt: "/r/.herdr/prompts/\(role).txt", args: args, session: session, resume: false, message: message)
        }
        let dev = ["--model", "sonnet", "--effort", "high", "--fallback-model", "haiku"]
        func golden(_ text: String) -> String {
            text.replacingOccurrences(of: "{UUID1}", with: one).replacingOccurrences(of: "{UUID2}", with: two)
                .replacingOccurrences(of: "{ROOT}", with: "/r")
        }
        // Byte for byte what the helper typed, when the conversation is named as the helper names it
        // (and no option is variadic, which is where the `--` that the helper lacks comes in).
        XCTAssertEqual([line("fx-lead", one, ["--effort", "high"], readable: false), line("fx-dev", two, dev, readable: false)],
                       sends.map(golden))
        // A conversation of wooloo's own is named after its role alone.
        XCTAssertEqual([line("fx-lead", one, ["--effort", "high"], readable: true), line("fx-dev", two, dev, readable: true)],
                       sends.map(golden).map {
                           $0.replacingOccurrences(of: "-n fx-lead-\(one)", with: "-n fx-lead")
                               .replacingOccurrences(of: "-n fx-dev-\(two)", with: "-n fx-dev")
                       })
        // A message that is not one word, or that looks like an option, stays one argument.
        XCTAssertEqual(CrewLauncher.Run.launchLine(conversationName: "a", prompt: "/p", args: [], session: "s", resume: false, message: "--x 'y'"),
                       "claude --session-id s -n a --append-system-prompt-file /p '--x '\\''y'\\'''")
    }

    // MARK: Crews the helper started


    func testTheHelpersOwnCrewIsRunningAndItsOwnPromptTrustsIt() throws {
        let h = try harness()
        try adopt(h)
        // The oracle accepts what the helper itself left, so it is the helper's check that is applied below.
        XCTAssertTrue(try helperTrusts(h, "fx-lead"))
        XCTAssertTrue(try helperTrusts(h, "fx-dev"))
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["running", "running"])
        XCTAssertEqual(plan.instances.map(\.session), [leadSession, devSession])
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(reply.warnings, [])
        XCTAssertEqual(h.core.callsTo("terminal.send").count, 0, "Nothing running is started again")
        XCTAssertEqual(h.terminals().count, 2)
        // What runs is kept for a later resume, though the helper of this version recorded nothing.
        let sessions = CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file)
        XCTAssertEqual(sessions["fx-lead"]?.session, leadSession)
        XCTAssertEqual(sessions["fx-dev"]?.session, devSession)
    }

    func testARunningConversationIsKeptOnlyWhenItsLabelIsTheOneItsClaudeRuns() throws {
        let h = try harness()
        // The dev's label holds another conversation than the one its Claude runs.
        try adopt(h) { tab, labels in if tab == "fx-dev" { labels["crew.session"] = "33333333-3333-4333-8333-333333333333" } }
        XCTAssertEqual(try h.plan().actions.map(\.action), ["running", "running"])
        _ = try h.start()
        let sessions = CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file)
        XCTAssertEqual(sessions["fx-lead"]?.session, leadSession)
        XCTAssertNil(sessions["fx-dev"], "What the label says is not what runs")
        // Starting again writes nothing more.
        let before = try Data(contentsOf: URL(fileURLWithPath: h.common + "/" + CrewPlanSessions.file))
        _ = try h.start()
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: h.common + "/" + CrewPlanSessions.file)), before)
    }

    func testARunningConversationThatCannotBeKeptIsAWarningNotAFailure() throws {
        let h = try harness()
        try adopt(h)
        try FileManager.default.createDirectory(atPath: h.common + "/" + CrewPlanSessions.file, withIntermediateDirectories: false)
        let reply = try h.start()
        XCTAssertEqual(reply.warnings.count, 2)
        XCTAssertTrue(reply.warnings[0].hasPrefix("could not keep the session of fx-lead for a later resume"), reply.warnings[0])
    }

    func testAnAdoptedConversationResumesUnderTheNameItHasSoItsOldPromptStillFindsIt() throws {
        let h = try harness()
        try adopt(h, stopped: ["fx-lead", "fx-dev"])
        XCTAssertFalse(try helperTrusts(h, "fx-lead"), "A shell is nothing to trust")
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(reply.warnings, [])
        let prompts = h.root + "/.herdr/prompts"
        // Under the name the helper gave it, which it keeps because the prompt it recorded cites the helper.
        XCTAssertEqual(h.sent("fx-lead"), [
            "claude --resume \(leadSession) -n fx-lead-\(leadSession) --append-system-prompt-file \(prompts)/fx-lead.txt "
                + "--effort high --permission-mode auto"])
        XCTAssertEqual(h.sent("fx-dev"), [
            "claude --resume \(devSession) -n fx-dev-\(devSession) --append-system-prompt-file \(prompts)/fx-dev.txt "
                + "--model sonnet --effort high --fallback-model haiku --permission-mode auto"])
        // Each is the terminal it was, with its conversation, and the helper's own CLI trusts both.
        XCTAssertEqual(h.terminals().count, 2)
        XCTAssertEqual(h.labels("fx-lead")?["crew.session"], leadSession)
        XCTAssertEqual(h.labels("fx-dev")?["crew.session"], devSession)
        XCTAssertTrue(try helperTrusts(h, "fx-lead"))
        XCTAssertTrue(try helperTrusts(h, "fx-dev"))
        // wooloo did not start them, so neither is noted as its own; the sessions are recorded as 0.17.0 does.
        XCTAssertEqual(CrewConversationNames.read(path: h.common + "/" + CrewConversationNames.file), [])
        XCTAssertEqual(CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file)["fx-dev"]?.session, devSession)
        // Starting again changes nothing, and the next resume keeps the name.
        XCTAssertEqual(try h.plan().actions.map(\.action), ["running", "running"])
    }

    func testAMixedCrewNamesTheNewConversationLikeTheAdoptedOnesSoTheOldPromptReachesIt() throws {
        let h = try harness()
        // The lead is the helper's and runs; the dev's tab is gone.
        try adopt(h, roles: ["fx-lead"])
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["running", "create"])
        XCTAssertEqual(plan.warnings, [])
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(reply.warnings, [])
        let dev = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        XCTAssertEqual(h.sent("fx-dev").count, 1)
        XCTAssertTrue(h.sent("fx-dev")[0].hasPrefix("claude --session-id \(dev) -n fx-dev-\(dev) --append-system-prompt-file "),
                      h.sent("fx-dev")[0])
        // The lead's old prompt asks the helper's `wooloo-peer` for fx-dev, which trusts it and so finds it.
        XCTAssertTrue(try helperTrusts(h, "fx-dev"))
        XCTAssertTrue(try helperTrusts(h, "fx-lead"))
        XCTAssertFalse(CrewConversationNames.read(path: h.common + "/" + CrewConversationNames.file).contains(dev),
                       "The dev's conversation is named as the helper names it, not noted as wooloo's")
        // Both conversations are kept beyond their terminals, the adopted one too: closing its tab resumes it.
        let sessions = CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file)
        XCTAssertEqual(sessions["fx-lead"]?.session, leadSession)
        XCTAssertEqual(sessions["fx-dev"]?.session, dev)
        gone(h)
        XCTAssertEqual(try h.plan().actions.map(\.action), ["resume", "resume"])
        _ = try h.previewAndStart()
        XCTAssertTrue(h.sent("fx-lead")[0].hasPrefix("claude --resume \(leadSession) -n fx-lead-\(leadSession) --"), h.sent("fx-lead")[0])
        XCTAssertTrue(h.sent("fx-dev")[0].hasPrefix("claude --resume \(dev) -n fx-dev-\(dev) --"), h.sent("fx-dev")[0])
    }

    func testANativeCrewKeepsReadableNamesAcrossResumesAndAnUnreadableNamesFileFallsBackToTheHelpersName() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let lead = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        let dev = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        XCTAssertTrue(h.sent("fx-lead")[0].hasPrefix("claude --session-id \(lead) -n fx-lead --"), h.sent("fx-lead")[0])
        // Only the conversations are noted: the ids the tabs held before their agents are no conversation.
        let noted = CrewConversationNames.read(path: h.common + "/" + CrewConversationNames.file)
        XCTAssertEqual(noted, [lead, dev])

        gone(h)
        _ = try h.previewAndStart()
        XCTAssertTrue(h.sent("fx-lead")[0].hasPrefix("claude --resume \(lead) -n fx-lead --"), h.sent("fx-lead")[0])
        XCTAssertTrue(h.sent("fx-dev")[0].hasPrefix("claude --resume \(dev) -n fx-dev --"), h.sent("fx-dev")[0])

        // The same crew with a names file that cannot be read: the helper's name, which never breaks a prompt.
        for broken in ["{", ""] {
            try broken.write(toFile: h.common + "/" + CrewConversationNames.file, atomically: true, encoding: .utf8)
            gone(h)
            let plan = try h.plan()
            XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
            _ = try h.start(preview: plan.preview)
            XCTAssertTrue(h.sent("fx-lead")[0].hasPrefix("claude --resume \(lead) -n fx-lead-\(lead) --"), h.sent("fx-lead")[0])
            XCTAssertTrue(try helperTrusts(h, "fx-lead"))
        }
    }

    // MARK: A prompt that changed since its conversation started

    func testAStartRecordsThePromptItsConversationsStartWith() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let lead = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        let dev = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        let held = CrewConversationNames.contents(path: h.common + "/" + CrewConversationNames.file)
        XCTAssertEqual(Set(held.prompts.map(\.conversation)), [lead, dev])
        XCTAssertEqual(held.prompts.first { $0.conversation == lead }?.digest.count, 16)
        XCTAssertNotEqual(held.prompts.first { $0.conversation == lead }?.digest,
                          held.prompts.first { $0.conversation == dev }?.digest, "Each role's own prompt")
    }

    func testAResumeOfAConversationWhosePromptChangedWarnsAndSuggestsANewOne() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        gone(h)
        XCTAssertEqual(promptWarnings(try h.plan()), [], "Nothing changed")
        try editLeadPrompt(h, to: "You are {{NAME}}, the lead, now in charge of {{REPO}}.")
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
        let warnings = promptWarnings(plan)
        XCTAssertEqual(warnings.count, 1, "\(plan.warnings)")
        XCTAssertTrue(warnings[0].hasPrefix("fx-lead resumes a conversation that was started with an earlier prompt"), warnings[0])
        XCTAssertTrue(warnings[0].contains("Start a new conversation"), warnings[0])
        // The start recomputes the same plan, so the token the sheet showed is still good, and it says so too.
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(promptWarnings(reply), warnings)
        // The conversation still resumes: the person decides to start a new one.
        XCTAssertTrue(h.sent("fx-lead")[0].hasPrefix("claude --resume "), h.sent("fx-lead")[0])
    }

    func testTheWarningIsPartOfThePlanTheTokenStandsFor() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        gone(h)
        let before = try h.plan()
        try editLeadPrompt(h, to: "You are {{NAME}}, the lead, now in charge of {{REPO}}.")
        let after = try h.plan()
        XCTAssertNotEqual(before.preview, after.preview)
        XCTAssertThrowsError(try h.start(preview: before.preview), "A start confirmed from the old plan is refused")
    }
}

/// One role again: a new conversation, other Claude options, a restart to apply an update, and the shells that core
/// replaces or that are slow to start.
final class CrewLauncherRestartTests: CrewLauncherTestCase {
    // MARK: A new conversation for one role

    func testANewConversationForOneRoleLeavesTheOthersResuming() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let dev = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        gone(h)
        try editLeadPrompt(h, to: "You are {{NAME}}, the lead, now in charge of {{REPO}}.")
        let plan = try h.plan(freshRoles: ["fx-lead"])
        XCTAssertEqual(plan.actions.map(\.action), ["create", "resume"])
        XCTAssertEqual(promptWarnings(plan), [], "A new conversation takes the prompt of now")
        // The plan the sheet confirmed is a different one from the plain plan: its token says so.
        XCTAssertNotEqual(plan.preview, try h.plan().preview)
        XCTAssertThrowsError(try h.start(preview: plan.preview), "Started without the choice that made the plan")
        XCTAssertThrowsError(try h.start(preview: plan.preview, freshRoles: ["fx-dev"]), "Started with another choice")
        _ = try h.start(preview: plan.preview, freshRoles: ["fx-lead"])
        let lead = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        XCTAssertTrue(h.sent("fx-lead")[0].hasPrefix("claude --session-id \(lead) -n fx-lead "), h.sent("fx-lead")[0])
        XCTAssertTrue(h.sent("fx-dev")[0].hasPrefix("claude --resume \(dev) "), h.sent("fx-dev")[0])
        // The new conversation is the one recorded: closing the tab resumes it.
        XCTAssertEqual(CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file)["fx-lead"]?.session, lead)
        gone(h)
        XCTAssertEqual(try h.plan().actions.map(\.action), ["resume", "resume"])
        XCTAssertEqual(promptWarnings(try h.plan()), [], "It was started with the prompt of now")
    }

    func testARunningRoleHasNoNewConversationToChoose() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let plan = try h.plan(freshRoles: ["fx-lead"])
        XCTAssertEqual(plan.actions.map(\.action), ["running", "running"])
        XCTAssertEqual(plan.preview, try h.plan().preview, "Nothing to change, nothing in the token")
    }

    func testANewConversationForARoleInAnIdleTabStartsInThatTabNamedAsTheHelpersAre() throws {
        let h = try harness()
        try adopt(h, stopped: ["fx-lead", "fx-dev"])
        let plan = try h.plan(freshRoles: ["fx-lead"])
        XCTAssertEqual(plan.actions.map(\.action), ["new", "resume"])
        let reply = try h.start(preview: plan.preview, freshRoles: ["fx-lead"])
        XCTAssertEqual(reply.warnings, [])
        let lead = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        XCTAssertNotEqual(lead, leadSession)
        // In a crew the helper started, a new conversation is named as the helper names it, so that the other
        // roles' old prompts, which cite that name, still reach it; and it is not noted as wooloo's.
        XCTAssertTrue(h.sent("fx-lead")[0].hasPrefix("claude --session-id \(lead) -n fx-lead-\(lead) --append-system-prompt-file "),
                      h.sent("fx-lead")[0])
        XCTAssertTrue(h.sent("fx-dev")[0].hasPrefix("claude --resume \(devSession) -n fx-dev-\(devSession) --"), h.sent("fx-dev")[0])
        XCTAssertTrue(try helperTrusts(h, "fx-lead"))
        XCTAssertFalse(CrewConversationNames.read(path: h.common + "/" + CrewConversationNames.file).contains(lead))
        XCTAssertEqual(h.terminals().count, 2, "In the terminal it had")
    }

    func testANewConversationInANativeCrewIsNotedAndNamedLikeAnyNewOne() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let before = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        gone(h)
        let plan = try h.plan(freshRoles: ["fx-lead"])
        _ = try h.start(preview: plan.preview, freshRoles: ["fx-lead"])
        let lead = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        XCTAssertNotEqual(lead, before)
        XCTAssertTrue(h.sent("fx-lead")[0].hasPrefix("claude --session-id \(lead) -n fx-lead "), h.sent("fx-lead")[0])
        let noted = CrewConversationNames.read(path: h.common + "/" + CrewConversationNames.file)
        XCTAssertTrue(noted.contains(lead), "wooloo started it, so its name is readable")
    }

    func testANewConversationHasTheNewPromptAndStopsTheWarning() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        gone(h)
        try editLeadPrompt(h, to: "You are {{NAME}}, the lead, now in charge of {{REPO}}.")
        let fresh = try h.plan(fresh: true)
        XCTAssertEqual(fresh.actions.map(\.action), ["create", "create"])
        XCTAssertEqual(promptWarnings(fresh), [], "A new conversation takes the prompt of now")
        // Forgetting the recorded conversations gives the same plan as asking for a new one.
        for role in ["fx-lead", "fx-dev"] { try CrewPlanSessions.forget(commonDirectory: h.common, name: role) }
        let anew = try h.plan()
        XCTAssertEqual(anew.actions.map(\.action), ["create", "create"])
        _ = try h.start(preview: anew.preview)
        gone(h)
        let again = try h.plan()
        XCTAssertEqual(again.actions.map(\.action), ["resume", "resume"])
        XCTAssertEqual(promptWarnings(again), [], "The new conversation was started with the prompt of now")
    }

    func testARoleThatIsRunningWithAnOlderPromptIsWarnedAboutToo() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        try editLeadPrompt(h, to: "You are {{NAME}}, the lead, now in charge of {{REPO}}.")
        let warnings = promptWarnings(try h.plan())
        XCTAssertEqual(warnings.count, 1, "\(warnings)")
        XCTAssertTrue(warnings[0].hasPrefix("fx-lead is running a conversation that was started with an earlier prompt"), warnings[0])
    }

    func testAConversationWithoutARecordedPromptIsNeverWarnedAbout() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        // The names file as it was before the prompts were kept, and the roles' prompts changed since.
        let path = h.common + "/" + CrewConversationNames.file
        let held = CrewConversationNames.contents(path: path)
        try CrewConversationNames.encode(held.native).write(toFile: path, atomically: true, encoding: .utf8)
        try editLeadPrompt(h, to: "You are {{NAME}}, the lead, now in charge of {{REPO}}.")
        XCTAssertEqual(promptWarnings(try h.plan()), [])
        gone(h)
        XCTAssertEqual(promptWarnings(try h.plan()), [], "Nothing says what the conversation was started with")
    }

    func testAnAdoptedConversationIsNeverWarnedAbout() throws {
        let h = try harness()
        try adopt(h, roles: ["fx-lead"])
        try editLeadPrompt(h, to: "You are {{NAME}}, the lead, now in charge of {{REPO}}.")
        XCTAssertEqual(promptWarnings(try h.plan()), [], "The helper started it: its prompt is unknown")
        gone(h)
        XCTAssertEqual(promptWarnings(try h.plan()), [])
    }

    func testTheCommonPromptCountsAsPartOfARolesPrompt() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        gone(h)
        let path = h.root + "/.herdr/crew.toml"
        let old = try String(contentsOfFile: path, encoding: .utf8)
        try old.replacingOccurrences(of: "common_prompt = \'\'\'", with: "common_prompt = \'\'\'\nNew rule for everyone.\n")
            .write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertEqual(promptWarnings(try h.plan()).count, 2, "Both roles' prompts changed")
    }

    func testThePromptsAreKeptBesideTheNamesAndAnOldFileStillReads() throws {
        let one = "11111111-1111-4111-8111-111111111111", two = "22222222-2222-4222-8222-222222222222"
        let contents = CrewConversationNames.Contents(
            native: [one],
            prompts: [.init(conversation: one, digest: "0123456789abcdef"), .init(conversation: two, digest: "fedcba9876543210")])
        XCTAssertEqual(CrewConversationNames.decodeContents(Array(CrewConversationNames.encode(contents).utf8)), contents)
        XCTAssertEqual(CrewConversationNames.decode(Array(CrewConversationNames.encode(contents).utf8)), [one])
        let old = #"{"version": 1, "native": ["\#(one)"]}"#
        XCTAssertEqual(CrewConversationNames.decodeContents(Array(old.utf8)),
                       CrewConversationNames.Contents(native: [one], prompts: []))
        // A prompt that is not what is written is dropped, the conversations kept.
        for bad in [#"[{"conversation": "\#(one)", "digest": "short"}]"#, #"[{"conversation": "x y", "digest": "0123456789abcdef"}]"#,
                    #"[5]"#, #"{}"#] {
            let text = #"{"version": 1, "native": ["\#(one)"], "prompts": \#(bad)}"#
            XCTAssertEqual(CrewConversationNames.decodeContents(Array(text.utf8)),
                           CrewConversationNames.Contents(native: [one], prompts: []), bad)
        }
    }

    func testRecordingAPromptReplacesOneAndKeepsTheNewest() throws {
        let h = try harness()
        let id = "11111111-1111-4111-8111-111111111111"
        let path = h.common + "/" + CrewConversationNames.file
        try CrewConversationNames.recordPrompt(commonDirectory: h.common, conversation: id, digest: "0123456789abcdef")
        try CrewConversationNames.recordPrompt(commonDirectory: h.common, conversation: id, digest: "fedcba9876543210")
        XCTAssertEqual(CrewConversationNames.contents(path: path).prompts, [.init(conversation: id, digest: "fedcba9876543210")])
        XCTAssertThrowsError(try CrewConversationNames.recordPrompt(commonDirectory: h.common, conversation: id, digest: "nope"))
        XCTAssertThrowsError(try CrewConversationNames.recordPrompt(commonDirectory: h.common, conversation: "x; rm", digest: "0123456789abcdef"))
        // Asked for once: each time is a run of git.
        let common = h.common
        for index in 0..<(CrewConversationNames.keep + 3) {
            try CrewConversationNames.recordPrompt(commonDirectory: common, conversation: String(format: "c%04d", index),
                                                   digest: "0123456789abcdef")
        }
        let kept = CrewConversationNames.contents(path: path).prompts
        XCTAssertEqual(kept.count, CrewConversationNames.keep)
        XCTAssertEqual(kept.last?.conversation, String(format: "c%04d", CrewConversationNames.keep + 2))
        // Noting a conversation's name leaves the prompts alone.
        try CrewConversationNames.mark(commonDirectory: h.common, conversation: "named")
        XCTAssertEqual(CrewConversationNames.contents(path: path).prompts, kept)
    }

    func testAPromptThatCannotBeNotedIsAWarningNotAFailure() throws {
        let h = try harness()
        // Where the names go there is something that is not a file: nothing about names or prompts can be kept.
        try FileManager.default.createDirectory(atPath: h.common + "/" + CrewConversationNames.file, withIntermediateDirectories: false)
        let reply = try h.previewAndStart()
        XCTAssertEqual(reply.warnings.filter { $0.contains("could not note the prompt of") }.count, 2, "\(reply.warnings)")
        XCTAssertEqual(h.terminals().count, 2)
    }

    func testAConversationWhoseNameCannotBeNotedIsNamedLikeTheHelpersAndSaysSo() throws {
        let h = try harness()
        // Where the names go there is something that is not a file.
        try FileManager.default.createDirectory(atPath: h.common + "/" + CrewConversationNames.file, withIntermediateDirectories: false)
        let reply = try h.previewAndStart()
        let lead = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        XCTAssertTrue(h.sent("fx-lead")[0].hasPrefix("claude --session-id \(lead) -n fx-lead-\(lead) --"), h.sent("fx-lead")[0])
        // Each role says so for its conversation, then that the prompt of its conversation was not noted either.
        XCTAssertEqual(reply.warnings.count, 4)
        XCTAssertTrue(reply.warnings[0].hasPrefix("could not note the name of fx-lead's conversation ("), reply.warnings[0])
        XCTAssertTrue(reply.warnings[0].contains("it is named fx-lead-\(lead), and the crew keeps names of that form until all roles are started fresh"),
                      reply.warnings[0])
        XCTAssertTrue(try helperTrusts(h, "fx-lead"))
    }

    func testACrewWithoutItsProjectLabelIsFoundByItsSpaceAndResumes() throws {
        let h = try harness()
        try adopt(h, stopped: ["fx-lead", "fx-dev"]) { _, labels in labels["crew.project"] = nil }
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
        XCTAssertEqual(plan.instances.map(\.session), [leadSession, devSession])
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(reply.actions.map(\.action), ["resume", "resume"])
        XCTAssertEqual(h.terminals().count, 2, "No role gets a second tab")
        XCTAssertEqual(h.sent("fx-dev").count, 1)
        XCTAssertEqual(try h.plan().actions.map(\.action), ["running", "running"])
    }

    func testATabThatHasNoKindResumesItsConversationAndOneThatHasNoCoreIsLeftAsItIsWithAWarning() throws {
        let h = try harness()
        try adopt(h, stopped: ["fx-lead", "fx-dev"]) { tab, labels in
            labels["crew.kind"] = nil
            if tab == "fx-dev" { labels["crew.core"] = nil }
        }
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
        let warning = "tab fx-dev is not bound to this core (it has no crew.core label), so fx-dev cannot message its peers; "
            + "close the tab and start again to give fx-dev a new one"
        XCTAssertEqual(plan.warnings, [warning])
        let addresses = h.terminals().map(\.address)
        let reply = try h.start(preview: plan.preview)
        XCTAssertEqual(reply.warnings, [warning])
        XCTAssertEqual(h.terminals().map(\.address), addresses, "No tab is closed or replaced")
        XCTAssertEqual(h.core.callsTo("terminal.kill").count, 0)
        XCTAssertEqual(h.sent("fx-dev"), [
            "claude --resume \(devSession) -n fx-dev-\(devSession) --append-system-prompt-file \(h.root)/.herdr/prompts/fx-dev.txt "
                + "--model sonnet --effort high --fallback-model haiku --permission-mode auto"])
        // The kind is labelled again by the start; a tab without `crew.agent` has nothing to resume.
        XCTAssertEqual(h.labels("fx-lead")?["crew.kind"], "claude")
    }

    func testANewTabJoinsTheWoolooSpaceOfTheCrewsOldestTerminal() throws {
        let h = try harness()
        try adopt(h, roles: ["fx-lead"]) { _, labels in labels["wooloo.space"] = "space-old" }
        _ = try h.start()
        XCTAssertEqual(h.labels("fx-dev")?["wooloo.space"], "space-old", "The start asked for space-1")
        XCTAssertEqual(h.labels("fx-lead")?["wooloo.space"], "space-old")
        // Without an older terminal it goes where it is asked.
        let fresh = try harness()
        _ = try fresh.start()
        XCTAssertEqual(fresh.labels("fx-dev")?["wooloo.space"], "space-1")
    }

    func testTheFirstMessageOfARoleInAWorktreeFollowsADoubleDashAfterItsAddDir() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        try FileManager.default.createDirectory(atPath: h.root + "/.claude/skills/wooloo-crew", withIntermediateDirectories: true)
        try "skill".write(toFile: h.root + "/" + CrewPlanInputs.skillPath, atomically: true, encoding: .utf8)
        _ = try h.previewAndStart()
        let dev = try XCTUnwrap(h.labels("wt-dev")?["crew.session"])
        XCTAssertEqual(h.sent("wt-dev"), [
            "claude --session-id \(dev) -n wt-dev --append-system-prompt-file \(h.root)/.herdr/prompts/wt-dev.txt "
                + "--permission-mode auto --add-dir \(h.root) -- Hello."], "A start's first message is not a value of --add-dir")
        // The role outside a worktree has no variadic option: its line is the helper's.
        let lead = try XCTUnwrap(h.labels("wt-lead")?["crew.session"])
        XCTAssertEqual(h.sent("wt-lead"), ["claude --session-id \(lead) -n wt-lead --append-system-prompt-file "
            + "\(h.root)/.herdr/prompts/wt-lead.txt --permission-mode auto Hello."])
    }
    // MARK: Claude options of `.herdr/wooloo-crew.toml`

    private func writeOptions(_ text: String, _ h: Harness) throws {
        try text.write(toFile: h.root + "/" + CrewClaudeOptions.file, atomically: true, encoding: .utf8)
    }

    private func acceptancePath(_ h: Harness) -> String {
        CrewClaudeAcceptance.directory(in: h.runtime).appendingPathComponent(CrewRoot.crewID(root: h.root) + ".json").path
    }

    /// The base branch gains `path`, a link to `target` or, without a target, a directory.
    private func commitToTheBase(_ h: Harness, _ path: String, linkTo target: String? = nil) throws {
        if let target {
            try FileManager.default.createSymbolicLink(atPath: h.root + "/" + path, withDestinationPath: target)
        } else {
            try FileManager.default.createDirectory(atPath: h.root + "/" + path, withIntermediateDirectories: true)
            try "x".write(toFile: h.root + "/" + path + "/keep", atomically: true, encoding: .utf8)
        }
        try Self.git(h.root, ["add", path])
        try Self.git(h.root, ["commit", "-q", "-m", "add \(path)"])
        try Self.git(h.root, ["push", "-q", "origin", "main"])
        try Self.git(h.root, ["fetch", "-q", "origin"])
    }

    func testTheFirstMessageFollowsADoubleDashAfterTheAllowedToolsAndTheAddDirOfTheOptionsFile() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        let shared = (h.root as NSString).deletingLastPathComponent + "/shared"
        try FileManager.default.createDirectory(atPath: shared, withIntermediateDirectories: true)
        try writeOptions("[roles.wt-lead]\nallowed_tools = [\"Read\"]\n[roles.wt-dev]\nadd_dir = [\"\(shared)\"]\n", h)
        let plan = try h.plan()
        let claude = try XCTUnwrap(plan.claude)
        XCTAssertTrue(claude.needsConfirmation)
        _ = try h.start(preview: plan.preview, acceptedOptions: claude.fingerprint)
        let lead = try XCTUnwrap(h.labels("wt-lead")?["crew.session"])
        let dev = try XCTUnwrap(h.labels("wt-dev")?["crew.session"])
        XCTAssertEqual(h.sent("wt-lead"), ["claude --session-id \(lead) -n wt-lead --append-system-prompt-file "
            + "\(h.root)/.herdr/prompts/wt-lead.txt --permission-mode auto --allowed-tools Read -- Hello."])
        XCTAssertEqual(h.sent("wt-dev"), ["claude --session-id \(dev) -n wt-dev --append-system-prompt-file "
            + "\(h.root)/.herdr/prompts/wt-dev.txt --permission-mode auto --add-dir \(shared) -- Hello."])
    }

    func testTheLauncherRefusesOptionsThatWereNotConfirmedWhoeverCallsIt() throws {
        let h = try harness()
        h.confirmsOptions = false
        try writeOptions("[claude]\npermission_mode = \"acceptEdits\"\n", h)
        let plan = try h.plan()
        let token = try XCTUnwrap(plan.preview)
        let fingerprint = try XCTUnwrap(plan.claude?.fingerprint)
        XCTAssertThrowsError(try h.start(preview: token)) {
            XCTAssertTrue($0.localizedDescription.contains("need your confirmation"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try h.start(preview: token, acceptedOptions: "not it"))
        XCTAssertThrowsError(try h.start(preview: nil, acceptedOptions: fingerprint)) {
            XCTAssertTrue($0.localizedDescription.contains("Preview the crew before starting it"), $0.localizedDescription)
        }
        XCTAssertThrowsError(try h.start(preview: nil), "Not even options that relax nothing start without a plan")
        XCTAssertEqual(h.terminals().count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: acceptancePath(h)))
        // A stale plan is refused before anything is recorded.
        XCTAssertThrowsError(try h.start(preview: "stale", acceptedOptions: fingerprint))
        XCTAssertFalse(FileManager.default.fileExists(atPath: acceptancePath(h)))

        _ = try h.start(preview: token, acceptedOptions: fingerprint)
        XCTAssertEqual(h.terminals().count, 2)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: acceptancePath(h)))) as? [String: Any])
        XCTAssertEqual(record["fingerprint"] as? String, fingerprint)
        XCTAssertTrue(try XCTUnwrap(h.sent("fx-lead").first).contains(" --permission-mode acceptEdits"))
    }

    /// #502: a crew with no options file still has one option, the mode, which starts as Auto.
    func testACrewWithoutAnOptionsFileStartsInAutoOnceItIsConfirmed() throws {
        let h = try harness()
        h.confirmsOptions = false
        XCTAssertThrowsError(try h.start(), "Even with no file, the default mode is part of a plan") {
            XCTAssertTrue($0.localizedDescription.contains("Preview the crew before starting it"), $0.localizedDescription)
        }
        let plan = try h.plan()
        let claude = try XCTUnwrap(plan.claude)
        XCTAssertTrue(claude.needsConfirmation)
        for role in claude.roles {
            let mode = try XCTUnwrap(role.options.first { $0.key == "permission_mode" })
            XCTAssertEqual(mode.values, ["auto"], role.name)
            XCTAssertEqual(mode.origin, "wooloo", role.name)
            XCTAssertNotNil(mode.sensitive, role.name)
        }
        XCTAssertThrowsError(try h.start(preview: plan.preview)) {
            XCTAssertTrue($0.localizedDescription.contains("need your confirmation"), $0.localizedDescription)
        }
        XCTAssertEqual(h.terminals().count, 0)
        _ = try h.start(preview: plan.preview, acceptedOptions: claude.fingerprint)
        XCTAssertEqual(h.terminals().count, 2)
        XCTAssertTrue(try XCTUnwrap(h.sent("fx-lead").first).contains(" --permission-mode auto "), "\(h.sent("fx-lead"))")
        XCTAssertTrue(try XCTUnwrap(h.sent("fx-dev").first).contains(" --permission-mode auto "), "\(h.sent("fx-dev"))")
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: acceptancePath(h)))) as? [String: Any])
        XCTAssertEqual(record["fingerprint"] as? String, claude.fingerprint)
        // Asked once: a start of the same options after that needs no new confirmation.
        gone(h)
        let again = try h.plan()
        _ = try h.start(preview: again.preview)
    }

    /// #505: a `claude` whose help lists no `auto` would exit on the flag, so the default is not passed to it.
    func testAClaudeWithoutAutoStartsAndResumesInItsDefaultModeAndThePlanSaysSo() throws {
        let h = try harness()
        h.tools.host.autoMode = { .notOffered }
        let plan = try h.plan()
        XCTAssertTrue(plan.warnings.contains(CrewClaudeOptions.noAutoNotice), "\(plan.warnings)")
        XCTAssertNil(plan.claude, "Nothing is set and nothing relaxed: there is nothing to confirm")
        _ = try h.start(preview: plan.preview)
        let lead = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        XCTAssertEqual(h.sent("fx-lead"), [
            "claude --session-id \(lead) -n fx-lead --append-system-prompt-file \(h.root)/.herdr/prompts/fx-lead.txt "
                + "--effort high 'Confirm your role in one line and wait for instructions from fx-lead.'"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: acceptancePath(h)), "Nothing was confirmed")
        gone(h)
        _ = try h.start(preview: try h.plan().preview)
        XCTAssertEqual(h.sent("fx-lead"), ["claude --resume \(lead) -n fx-lead --append-system-prompt-file \(h.root)/.herdr/prompts/fx-lead.txt --effort high"])
        // The same crew with a claude that has auto, or whose help could not be read, is started in auto as before.
        for mode in [CrewClaudeOptions.AutoMode.offered, .unknown] {
            let other = try harness()
            other.tools.host.autoMode = { mode }
            let plan = try other.plan()
            XCTAssertFalse(plan.warnings.contains(CrewClaudeOptions.noAutoNotice))
            _ = try other.start(preview: plan.preview, acceptedOptions: plan.claude?.fingerprint)
            XCTAssertTrue(try XCTUnwrap(other.sent("fx-lead").first).contains(" --effort high --permission-mode auto "), "\(mode)")
        }
    }

    func testAnAutoTheFileSetsIsAPlanErrorWithAClaudeWithoutAuto() throws {
        let h = try harness()
        h.tools.host.autoMode = { .notOffered }
        try writeOptions("[roles.fx-dev]\npermission_mode = \"auto\"\n", h)
        XCTAssertThrowsError(try h.plan()) {
            XCTAssertTrue($0.localizedDescription.contains("this claude has no auto mode: update it, or set permission_mode"), $0.localizedDescription)
        }
        h.confirmsOptions = false
        XCTAssertThrowsError(try h.start(preview: "any")) {
            XCTAssertTrue($0.localizedDescription.contains("this claude has no auto mode"), $0.localizedDescription)
        }
        XCTAssertEqual(h.terminals().count, 0, "Nothing started to exit")
        // With another mode written for that role, the plan is back, the other role going without a flag.
        try writeOptions("[roles.fx-dev]\npermission_mode = \"plan\"\n", h)
        let plan = try h.plan()
        XCTAssertTrue(plan.warnings.contains(CrewClaudeOptions.noAutoNotice), "fx-lead still has the default")
        _ = try h.start(preview: plan.preview)
        XCTAssertTrue(try XCTUnwrap(h.sent("fx-dev").first).contains(" --permission-mode plan "))
        XCTAssertFalse(try XCTUnwrap(h.sent("fx-lead").first).contains("--permission-mode"))
    }

    func testAModeThePersonWritesReplacesTheDefaultInTheStartAndTheResumeLine() throws {
        // A project `default` brings Claude's own mode back, by name.
        let h = try harness()
        try writeOptions("[claude]\npermission_mode = \"default\"\n", h)
        let plan = try h.plan()
        XCTAssertFalse(try XCTUnwrap(plan.claude).needsConfirmation, "Nothing relaxed, nothing to confirm")
        _ = try h.start(preview: plan.preview)
        let lead = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        XCTAssertEqual(h.sent("fx-lead"), [
            "claude --session-id \(lead) -n fx-lead --append-system-prompt-file \(h.root)/.herdr/prompts/fx-lead.txt "
                + "--effort high --permission-mode default 'Confirm your role in one line and wait for instructions from fx-lead.'"])
        // A role's own `plan` over the default, the other role keeping Auto; both lines resume with it.
        let other = try harness()
        try writeOptions("[roles.fx-lead]\npermission_mode = \"plan\"\n", other)
        _ = try other.previewAndStart()
        XCTAssertTrue(try XCTUnwrap(other.sent("fx-lead").first).contains(" --effort high --permission-mode plan "), "\(other.sent("fx-lead"))")
        XCTAssertTrue(try XCTUnwrap(other.sent("fx-dev").first).contains(" --fallback-model haiku --permission-mode auto "), "\(other.sent("fx-dev"))")
        gone(other)
        _ = try other.previewAndStart()
        // `gone` clears what was typed, so the one line left is the resume.
        let resumed = other.sent("fx-lead")
        XCTAssertEqual(resumed.count, 1)
        XCTAssertTrue(resumed[0].hasPrefix("claude --resume "), resumed[0])
        XCTAssertTrue(resumed[0].hasSuffix(" --effort high --permission-mode plan"), resumed[0])
        XCTAssertTrue(try XCTUnwrap(other.sent("fx-dev").last).hasSuffix(" --fallback-model haiku --permission-mode auto"), "\(other.sent("fx-dev"))")
    }

    func testALinkCommittedOnTheBaseBranchCannotRedirectARolesAddDir() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        try commitToTheBase(h, "escape", linkTo: "/")
        try writeOptions("[roles.wt-dev]\nadd_dir = [\"escape\"]\n", h)
        let plan = try h.plan()
        let claude = try XCTUnwrap(plan.claude)
        XCTAssertTrue(claude.needsConfirmation, "Its worktree is not there to look at yet")
        let sensitive = try XCTUnwrap(claude.roles.first { $0.name == "wt-dev" }?.options.first { $0.key == "add_dir" }?.sensitive)
        XCTAssertTrue(sensitive.contains("does not exist yet; where it points is checked at start"), sensitive)
        XCTAssertThrowsError(try h.start(preview: plan.preview, acceptedOptions: claude.fingerprint)) {
            let message = $0.localizedDescription
            XCTAssertTrue(message.contains("wt-dev was not started: its add_dir \(h.root)/.worktrees/wt-dev/escape now points to /,"), message)
            XCTAssertTrue(message.contains("Up now:"), message)
        }
        XCTAssertEqual(h.sent("wt-dev"), [], "Nothing was typed in its terminal")
        XCTAssertFalse(h.sent("wt-lead").contains { $0.contains("wt-dev") })
    }

    func testAnAddDirThatTurnsOutAsPlannedStartsTheRole() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        try commitToTheBase(h, "docs")
        // A mode that is set and relaxes nothing, so that only the directory is left to confirm.
        try writeOptions("[claude]\npermission_mode = \"plan\"\n[roles.wt-dev]\nadd_dir = [\"docs\"]\n", h)
        let plan = try h.plan()
        let claude = try XCTUnwrap(plan.claude)
        XCTAssertTrue(claude.needsConfirmation, "It does not exist yet, whatever it will be")
        _ = try h.start(preview: plan.preview, acceptedOptions: claude.fingerprint)
        XCTAssertTrue(try XCTUnwrap(h.sent("wt-dev").first).contains(" --add-dir \(h.root)/.worktrees/wt-dev/docs -- Hello."))
        // Once the worktree is there it is the real path that is looked at, and the plan has nothing to confirm.
        gone(h)
        let again = try h.plan()
        XCTAssertFalse(try XCTUnwrap(again.claude).needsConfirmation, "The directory exists now, inside the repository")
    }

    func testAResumedRolesAddDirIsLookedAtAgainJustBeforeItsLine() throws {
        let h = try harness(manifest: worktreeManifest(), remote: true)
        try commitToTheBase(h, "docs")
        try writeOptions("[claude]\npermission_mode = \"plan\"\n[roles.wt-dev]\nadd_dir = [\"docs\"]\n", h)
        let first = try h.plan()
        _ = try h.start(preview: first.preview, acceptedOptions: first.claude?.fingerprint)
        gone(h)
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
        XCTAssertFalse(try XCTUnwrap(plan.claude).needsConfirmation)
        // Between the plan and the line, the directory becomes a link out of the repository.
        let docs = h.root + "/.worktrees/wt-dev/docs"
        h.tools.shell = {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: docs)) == nil {
                try? FileManager.default.removeItem(atPath: docs)
                try? FileManager.default.createSymbolicLink(atPath: docs, withDestinationPath: "/")
            }
            return "/bin/zsh"
        }
        XCTAssertThrowsError(try h.start(preview: plan.preview)) {
            XCTAssertTrue($0.localizedDescription.contains("wt-dev was not started: its add_dir \(docs) now points to /,"), $0.localizedDescription)
        }
        XCTAssertEqual(h.sent("wt-dev"), [])
    }

    // MARK: Restarting a role to apply an update (#504)

    /// A started crew whose claude was 2.1.69, and a claude that is 2.1.70 now.
    private func startedOnAnOlderClaude() throws -> Harness {
        let h = try harness()
        h.tools.claudeVersion = { "2.1.69" }
        _ = try h.previewAndStart()
        h.tools.claudeVersion = { "2.1.70" }
        for role in ["fx-lead", "fx-dev"] { h.screen(role, Self.emptyPrompt) }
        return h
    }

    // MARK: A shell that core replaced (#520)

    /// Claude ends in every terminal, and what was typed is forgotten.
    private func claudeEnds(_ h: Harness, leaving shell: [String]) {
        h.core.update { core in
            for terminal in core.terminals {
                guard let pid = core.facts[terminal.address]?["pid"] as? Int else { continue }
                core.facts[terminal.address]?["foreground"] = ["pid": pid, "argv": shell, "cwd": terminal.cwd] as [String: Any]
                core.facts[terminal.address]?["status"] = nil
            }
            core.sent = [:]
        }
    }

    private func resumeLine(_ h: Harness, _ role: String) throws -> String {
        "claude --resume \(try XCTUnwrap(h.labels(role)?["crew.session"])) -n \(role) --append-system-prompt-file \(h.root)/.herdr/prompts/\(role).txt "
            + (role == "fx-dev" ? "--model sonnet --effort high --fallback-model haiku" : "--effort high") + " --permission-mode auto"
    }

    func testARoleResumedAfterACoreRestartGetsTheShellItsTerminalWasCreatedWith() throws {
        // On this Mac core's shell is a login shell, whose command line is the one the terminal had; on Linux it is not.
        for shell in [["/bin/zsh", "-l"], ["/bin/sh"]] {
            let h = try harness()
            _ = try h.previewAndStart()
            let created = try XCTUnwrap(h.runs().first?.params["argv"] as? [String])
            coreRestarted(h, shell: shell)
            let addresses = h.terminals().map(\.address)
            let plan = try h.plan()
            XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
            let reply = try h.start(preview: plan.preview)
            XCTAssertEqual(reply.warnings, [])
            XCTAssertEqual(h.terminals().map(\.address), addresses, "in its own terminal")
            for role in ["fx-lead", "fx-dev"] { XCTAssertEqual(h.sent(role), [try restoring(h, role), try check(h, role), try resumeLine(h, role)]) }
            // Nothing that the creating `env` set or unset is left out, whatever it is later.
            XCTAssertEqual(FakeCore.shellWords(try XCTUnwrap(h.sent("fx-lead").first)), ["exec"] + created, "the command of a new terminal, with nothing added")
            XCTAssertEqual(try h.plan().actions.map(\.action), ["running", "running"], "Claude is still the terminal's program")
        }
    }

    func testAShellThatWasPutBackOrThatCoreNeverReplacedIsNotTouchedAgain() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        func stop() {
            h.core.update { core in
                for terminal in core.terminals { core.type("/exit", into: terminal.address) }
                core.sent = [:]
            }
        }
        stop()
        _ = try h.start()
        XCTAssertEqual(h.sent("fx-dev"), [try resumeLine(h, "fx-dev")], "the shell it was created with")
        coreRestarted(h)
        _ = try h.start()
        XCTAssertEqual(h.sent("fx-dev").count, 3)
        // Claude ends: the shell in front is the one put back, though the terminal's record still names core's.
        claudeEnds(h, leaving: ["/bin/zsh", "-l"])
        _ = try h.start()
        XCTAssertEqual(h.sent("fx-dev"), [try check(h, "fx-dev"), try resumeLine(h, "fx-dev")])
        // Core restarts again: another shell, which the label of the last one says nothing of.
        coreRestarted(h)
        _ = try h.start()
        XCTAssertEqual(h.sent("fx-dev"), [try restoring(h, "fx-dev"), try check(h, "fx-dev"), try resumeLine(h, "fx-dev")])
    }

    /// After a reboot core's shell may get the pid that the label holds: it is asked, says that it has no variables, and is put back.
    func testAReusedPidIsNotTakenForARestoredShell() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        _ = try h.start()
        coreRestarted(h)
        h.core.update { core in
            for index in core.terminals.indices {
                guard let pid = core.facts[core.terminals[index].address]?["pid"] as? Int else { continue }
                core.relabel(index, ["crew.shell": String(pid)])
            }
        }
        XCTAssertEqual(try h.start().warnings, [])
        for role in ["fx-lead", "fx-dev"] {
            XCTAssertEqual(h.sent(role), [try check(h, role), try restoring(h, role), try check(h, role), try resumeLine(h, role)])
        }
    }

    /// A shell known only by its pid that never answers: nothing says what it is, so no `exec` is typed, and Claude's line is typed once.
    func testAShellKnownByItsPidThatNeverAnswersGetsOneLine() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        _ = try h.start()
        claudeEnds(h, leaving: ["/bin/zsh", "-l"])
        h.tools.timing.shellWait = 0.2
        h.core.update { core in for terminal in core.terminals { core.unread[terminal.address] = (.distantFuture, []) } }
        let reply = try h.start()
        for role in ["fx-lead", "fx-dev"] {
            XCTAssertEqual(h.sent(role), [try check(h, role), try resumeLine(h, role)])
            XCTAssertTrue(reply.warnings.contains { $0.contains("\(role) may not be able to message its peers") }, "\(reply.warnings)")
            XCTAssertTrue(reply.warnings.contains { $0.contains("\(role) did not start") }, "\(reply.warnings)")
        }
    }

    /// tcsh takes `-l` only as its sole flag: a shell started with one more ends, and core closes its terminal.
    func testAShellThatTakesOnlyLoginIsPutBackAndItsTerminalLives() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        h.core.update { $0.shellRefusesMoreThanLogin = true }
        let addresses = h.terminals().map(\.address)
        let reply = try h.start()
        XCTAssertEqual(reply.warnings, [])
        XCTAssertEqual(h.terminals().map(\.address), addresses)
        XCTAssertEqual(h.sent("fx-dev"), [try restoring(h, "fx-dev"), try check(h, "fx-dev"), try resumeLine(h, "fx-dev")])
    }

    /// A startup file that ends in `exec fish`: another command line with the same pid and the same variables.
    func testAShellWhoseStartupFileStartsAnotherIsPutBackOnceAndWithoutAWarning() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        h.core.update { $0.startupExec = ["fish"] }
        XCTAssertEqual(try h.start().warnings, [])
        XCTAssertEqual(h.sent("fx-dev").count, 3)
        claudeEnds(h, leaving: ["fish"])
        XCTAssertEqual(try h.start().warnings, [])
        XCTAssertEqual(h.sent("fx-dev"), [try check(h, "fx-dev"), try resumeLine(h, "fx-dev")], "known by its pid, and asked")
    }

    /// A shell that is still in its startup files reads what is typed after them: the launch waits for it, and is typed once.
    func testALineIsTypedOnceToAShellThatStartsSlowly() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        h.core.update { $0.shellStartup = 0.4 }
        let reply = try h.start()
        XCTAssertEqual(reply.warnings, [])
        for role in ["fx-lead", "fx-dev"] { XCTAssertEqual(h.sent(role), [try restoring(h, role), try check(h, role), try resumeLine(h, role)]) }
    }

    /// A program of the startup files is in front (`ssh-add` asking for a passphrase): it would take what is typed for its answer. Core tells it
    /// from a shell with job control there (zsh, tcsh), and not from one without (bash, fish).
    func testNothingIsTypedToAProgramThatTheStartupFilesRun() throws {
        for hidden in [false, true] {
            let h = try harness()
            _ = try h.previewAndStart()
            coreRestarted(h)
            h.core.update { core in
                core.startupProgram = ["ssh-add"]
                core.startupProgramIsHidden = hidden
                core.shellStartup = 0.3
            }
            XCTAssertEqual(try h.start().warnings, [], "it ended in time")
            XCTAssertEqual(h.core.lock.withLock { h.core.typedAtPrograms }, [], "hidden: \(hidden)")
            for role in ["fx-lead", "fx-dev"] { XCTAssertEqual(h.sent(role), [try restoring(h, role), try check(h, role), try resumeLine(h, role)]) }
        }
    }

    func testAProgramOfTheStartupFilesThatNeverEndsGetsNothingAndTheStartSaysSo() throws {
        for hidden in [false, true] {
            let h = try harness()
            _ = try h.previewAndStart()
            coreRestarted(h)
            h.tools.timing.shellWait = 0.2
            h.core.update { core in
                core.startupProgram = ["ssh-add"]
                core.startupProgramIsHidden = hidden
                core.shellStartup = 60
            }
            XCTAssertThrowsError(try h.start()) {
                let pid = h.core.lock.withLock { h.core.facts["t1"]?["pid"] as? Int ?? 0 }
                let said = hidden ? "could not start fx-lead: `sleep` (pid \(pid + 1)) or `ssh-add` (pid \(pid + 2)) may be reading the terminal t1; answer it or end it, and press Bring Up again"
                    : "could not start fx-lead in t1: its shell is not in the foreground"
                XCTAssertTrue($0.localizedDescription.contains(said), $0.localizedDescription)
            }
            XCTAssertEqual(h.core.lock.withLock { h.core.typedAtPrograms }, [], "hidden: \(hidden)")
            XCTAssertEqual(h.sent("fx-lead"), [try restoring(h, "fx-lead")])
            XCTAssertEqual(h.sent("fx-dev"), [])
        }
    }

    /// Nothing listed is not nothing there: the line would be the answer to a passphrase that nobody named.
    func testNothingIsTypedInLineModeWhileTheProcessesCannotBeListed() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        h.core.update { core in
            core.startupProgram = ["ssh-add"]
            core.startupProgramIsHidden = true
            core.processListFails = true
            core.shellStartup = 0.3
        }
        XCTAssertEqual(try h.start().warnings, [], "it ended in time, and at a prompt the list doesn't matter")
        XCTAssertEqual(h.core.lock.withLock { h.core.typedAtPrograms }, [])
        for role in ["fx-lead", "fx-dev"] { XCTAssertEqual(h.sent(role), [try restoring(h, role), try check(h, role), try resumeLine(h, role)]) }

        let stuck = try harness()
        stuck.tools.timing.shellWait = 0.2
        stuck.core.update { core in
            core.newShellStartup = 60
            core.startupProgram = ["ssh-add"]
            core.startupProgramIsHidden = true
            core.processListFails = true
        }
        XCTAssertThrowsError(try stuck.previewAndStart()) {
            XCTAssertTrue($0.localizedDescription.contains("could not start fx-lead: a program may be reading the terminal t1, and the processes there could not be listed; "
                + "look at that tab, answer what it asks, and press Bring Up again"), $0.localizedDescription)
        }
        XCTAssertEqual(stuck.core.lock.withLock { stuck.core.typedAtPrograms }, [])
        XCTAssertEqual(stuck.sent("fx-lead"), [])
    }

    func testAProgramOfTheStartupFilesOfAMachineIsAskedAboutThere() throws {
        let h = try remoteStarted()
        coreRestarted(h, only: "fx-dev", shell: ["/bin/bash"])
        h.core.update { core in
            core.startupProgram = ["ssh-add"]
            core.startupProgramIsHidden = true
            core.shellStartup = 0.3
        }
        _ = try startRemote(h, try planAgain(h))
        XCTAssertEqual(h.core.lock.withLock { h.core.typedAtPrograms }, [])
        XCTAssertEqual(h.sent("fx-dev").count, 3, "\(h.sent("fx-dev"))")
    }

    // MARK: A new terminal's shell that is slow to start (#523)

    private func claudeLines(_ h: Harness, _ role: String) -> Int { h.sent(role).filter { $0.hasPrefix("claude ") }.count }

    func testAFirstStartTypesNothingBeforeTheShellIsAtItsPrompt() throws {
        let h = try harness()
        h.tools.timing.exitGrace = 1
        h.core.update { $0.newShellStartup = 0.4 }
        let reply = try h.previewAndStart()
        XCTAssertEqual(reply.warnings, [])
        XCTAssertEqual(h.core.lock.withLock { h.core.typedAhead }, [])
        for role in ["fx-lead", "fx-dev"] { XCTAssertEqual(h.sent(role).count, 1, "\(h.sent(role))") }
    }

    /// One that reads its files for longer than a line is given to show something: it gets the line ahead, once, and nothing says that Claude ended.
    func testAShellSlowerThanTheGraceGetsOneLineAndItsClaudeIsWaitedFor() throws {
        let h = try harness()
        h.core.update { $0.newShellStartup = 0.4 }
        let reply = try h.previewAndStart()
        XCTAssertEqual(reply.warnings, [])
        for role in ["fx-lead", "fx-dev"] {
            XCTAssertEqual(claudeLines(h, role), 1, "\(h.sent(role))")
            XCTAssertNotNil(h.labels(role)?["crew.session"])
        }
    }

    func testAShellThatNeverGetsToItsPromptIsNotSaidToHaveEndedClaude() throws {
        let h = try harness()
        h.tools.timing.shellWait = 0.3
        h.core.update { $0.newShellStartup = 60 }
        let reply = try h.previewAndStart()
        XCTAssertEqual(claudeLines(h, "fx-lead"), 1)
        XCTAssertFalse(reply.warnings.contains { $0.contains("exited") }, "\(reply.warnings)")
        XCTAssertFalse(reply.warnings.isEmpty)
    }

    /// Back at the prompt, a Claude that ended is said after the same time as before.
    func testAClaudeThatEndsAtOnceIsStillReportedByAShellThatStartedSlowly() throws {
        for startup in [0.02, 0.3] {
            let h = try harness()
            h.tools.timing.shellWait = 20
            h.core.update { core in
                core.newShellStartup = startup
                core.agentApps = [:]
            }
            let began = Date()
            XCTAssertThrowsError(try h.previewAndStart()) {
                XCTAssertTrue($0.localizedDescription.contains("claude exited as soon as it started in t1"), $0.localizedDescription)
            }
            XCTAssertLessThan(Date().timeIntervalSince(began), 10)
            XCTAssertEqual(claudeLines(h, "fx-lead"), 1)
        }
    }

    func testAFirstStartTypesNothingToAProgramOfTheStartupFiles() throws {
        let h = try harness()
        h.core.update { core in
            core.newShellStartup = 0.3
            core.startupProgram = ["ssh-add"]
            core.startupProgramIsHidden = true
        }
        XCTAssertEqual(try h.previewAndStart().warnings, [], "answered in time")
        XCTAssertEqual(h.core.lock.withLock { h.core.typedAtPrograms }, [])
        let stuck = try harness()
        stuck.tools.timing.shellWait = 0.2
        stuck.core.update { core in
            core.newShellStartup = 60
            core.startupProgram = ["ssh-add"]
            core.startupProgramIsHidden = true
        }
        XCTAssertThrowsError(try stuck.previewAndStart()) {
            XCTAssertTrue($0.localizedDescription.contains("`ssh-add` (pid "), $0.localizedDescription)
        }
        XCTAssertEqual(stuck.core.lock.withLock { stuck.core.typedAtPrograms }, [])
        XCTAssertEqual(stuck.sent("fx-lead"), [])
    }

    /// oh-my-zsh asks whether to update and reads one key: the first character of a line that wooloo types would answer it, and the shell would run the rest.
    func testAShellThatAsksForAKeyGetsNothingUntilThePersonAnswers() throws {
        let h = try harness()
        h.core.update { $0.startupPhases = [.computes(0.02), .asksForKey, .computes(0.1)] }
        let person = Thread {
            for address in ["t1", "t2"] {
                for _ in 0..<50 {
                    // Later than the time after which a slow shell is typed to.
                    Thread.sleep(forTimeInterval: 0.3)
                    let answered = h.core.lock.withLock { () -> Bool in
                        guard h.core.facts[address] != nil else { return false }
                        let before = h.core.keysTyped.count
                        h.core.pressKey("n", in: address)
                        return h.core.keysTyped.count > before
                    }
                    if answered { break }
                }
            }
        }
        person.start()
        let reply = try h.previewAndStart()
        XCTAssertEqual(reply.warnings, [])
        XCTAssertEqual(h.core.lock.withLock { h.core.keysTyped }, ["n", "n"], "only the person answered")
        for role in ["fx-lead", "fx-dev"] { XCTAssertEqual(claudeLines(h, role), 1, "\(h.sent(role))") }
    }

    func testAShellThatAsksForAKeyAndIsNotAnsweredStopsTheStartAndSaysSo() throws {
        let h = try harness()
        h.tools.timing.shellWait = 0.2
        h.core.update { $0.startupPhases = [.asksForKey] }
        XCTAssertThrowsError(try h.previewAndStart()) {
            let said = "could not start fx-lead: the shell in t1 is asking something and waits for a key; answer it there, and press Bring Up again"
            XCTAssertTrue($0.localizedDescription.contains(said), $0.localizedDescription)
        }
        XCTAssertEqual(h.core.lock.withLock { h.core.keysTyped }, [])
        XCTAssertEqual(h.sent("fx-lead"), [])
    }

    /// No agent ran, so there is no conversation to resume (#540): the next start is a new one, with its first message.
    func testAStartThatAShellStoppedIsANewConversationWithItsFirstMessage() throws {
        let h = try harness()
        h.tools.timing.shellWait = 0.2
        h.core.update { $0.startupPhases = [.asksForKey] }
        XCTAssertThrowsError(try h.previewAndStart())
        XCTAssertNil(h.labels("fx-lead")?["crew.agent"])
        XCTAssertEqual(CrewConversationNames.contents(path: h.common + "/wooloo-crew-names.json"), .init(), "nothing is noted of a conversation that never began")
        h.core.update { core in for address in ["t1", "t2"] { core.pressKey("n", in: address) } }
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["new", "new"])
        XCTAssertEqual(try h.start(preview: plan.preview).warnings, [])
        for role in ["fx-lead", "fx-dev"] { try assertStartedNew(h, role) }
    }

    /// A cut right after the line is typed leaves a role that can be recognised: the labels come before it.
    func testTheLabelsOfANewConversationAreWrittenBeforeItsLineIsTyped() throws {
        let h = try harness()
        var agents: [String?] = []
        h.core.update { core in
            core.onCall = { [unowned core] method, params in
                guard method == "terminal.send", (params["text"] as? String)?.hasPrefix("claude ") == true else { return }
                agents.append(core.terminals.first { $0.address == params["terminal"] as? String }?.labels["crew.agent"])
            }
        }
        _ = try h.previewAndStart()
        XCTAssertEqual(agents, ["fx-lead", "fx-dev"])
    }

    /// Cut between the labels and the line, by a Cancel or because wooloo went away, the tab names a conversation that never began: the plan resumes
    /// it, Claude finds none, and the new one is given the first message, once.
    func testAStartCutBetweenTheLabelsAndTheLineSendsTheFirstMessageOnTheNextOne() throws {
        for cancelled in [true, false] {
            let h = try harness()
            let cancellation = ProcessCancellation()
            h.cancellation = cancellation
            h.core.update { core in
                core.onCall = { method, params in
                    if cancelled, method == "terminal.label", (params["labels"] as? [String: String])?["crew.agent"] == "fx-dev" { cancellation.cancel() }
                }
                // What a wooloo that is gone leaves: the labels, and no line.
                if !cancelled { core.refusedSends["t1"] = "internal" }
            }
            XCTAssertThrowsError(try h.previewAndStart())
            h.cancellation = nil
            h.core.update { $0.onCall = nil; $0.refusedSends = [:] }
            let role = cancelled ? "fx-dev" : "fx-lead"
            XCTAssertEqual(claudeLines(h, role), 0, "\(h.sent(role))")
            XCTAssertEqual(h.labels(role)?["crew.agent"], role)
            let session = try XCTUnwrap(h.labels(role)?["crew.session"])
            h.core.update { $0.lostConversations = [session] }
            h.tools.savedConversation = { _ in .notFound }

            let plan = try h.plan()
            XCTAssertEqual(plan.actions.first { $0.role == role }?.action, "resume")
            let reply = try h.start(preview: plan.preview)
            let lines = h.sent(role).filter { $0.hasPrefix("claude ") }
            XCTAssertEqual(lines.count, 2, "\(lines)")
            XCTAssertTrue(lines.first?.hasPrefix("claude --resume \(session) ") == true, "\(lines)")
            XCTAssertTrue(lines.last?.hasPrefix("claude --session-id \(session) ") == true, "\(lines)")
            XCTAssertEqual(lines.map { $0.hasSuffix(Self.firstMessage) }, [false, true], "\(lines)")
            XCTAssertEqual(reply.warnings, ["\(role): session \(session) had no saved conversation in this folder; started a new one in \(try XCTUnwrap(h.address(role)))"])
            XCTAssertEqual(try h.plan().actions.map(\.action), ["running", "running"])
        }
    }

    /// The conversation exists there, whatever stops the start or the restart that would resume it.
    func testAResumeOrARestartThatTheShellStopsKeepsItsConversation() throws {
        for restarting in [false, true] {
            let h = try startedOnAnOlderClaude()
            let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
            coreRestarted(h, only: "fx-dev", running: restarting)
            let wait = h.tools.timing.shellWait
            h.tools.timing.shellWait = 0.2
            h.core.update { core in
                core.startupProgram = ["ssh-add"]
                core.startupProgramIsHidden = true
                core.shellStartup = 1
            }
            if restarting {
                let report = try h.restart(["fx-dev"])
                guard case .stopped(let why)? = report.entries.first?.outcome else { return XCTFail("\(report.entries)") }
                XCTAssertTrue(why.contains("may be reading the terminal"), why)
            } else {
                XCTAssertThrowsError(try h.start()) { XCTAssertTrue($0.localizedDescription.contains("may be reading the terminal"), $0.localizedDescription) }
            }
            XCTAssertEqual(claudeLines(h, "fx-dev"), 0, "restarting: \(restarting) \(h.sent("fx-dev"))")
            XCTAssertEqual(h.labels("fx-dev")?["crew.session"], session, "restarting: \(restarting)")
            XCTAssertEqual(h.labels("fx-dev")?["crew.agent"], "fx-dev")

            Thread.sleep(forTimeInterval: 1)
            h.tools.timing.shellWait = wait
            h.core.update { $0.startupProgram = nil; $0.shellStartup = 0 }
            _ = try h.start()
            XCTAssertEqual(h.sent("fx-dev").last, try resumeLine(h, "fx-dev"), "restarting: \(restarting)")
            XCTAssertEqual(h.labels("fx-dev")?["crew.session"], session)
        }
    }

    /// The line was typed ahead, and what comes to the front next is the profile's: its end is not Claude's.
    func testProgramsOfASlowProfileAreNotTakenForAClaudeThatEnded() throws {
        let h = try harness()
        h.core.update { $0.startupPhases = [.computes(0.2), .runs(0.05), .computes(0.02), .runs(0.05), .computes(0.02)] }
        let reply = try h.previewAndStart()
        XCTAssertEqual(reply.warnings, [])
        XCTAssertFalse(h.core.lock.withLock { h.core.typedAhead }.isEmpty)
        for role in ["fx-lead", "fx-dev"] { XCTAssertEqual(claudeLines(h, role), 1, "\(h.sent(role))") }
    }

    /// Taken for an end, it would be followed by a second line that starts a new conversation.
    func testAResumeTypedAheadOfASlowProfileIsTypedOnce() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        let sessions = try ["fx-lead", "fx-dev"].map { try XCTUnwrap(h.labels($0)?["crew.session"]) }
        h.core.update { core in
            (core.terminals, core.facts, core.sent) = ([], [:], [:])
            core.startupPhases = [.computes(0.2), .runs(0.05), .computes(0.3)]
        }
        let reply = try h.previewAndStart()
        XCTAssertEqual(reply.warnings, [])
        XCTAssertFalse(h.core.lock.withLock { h.core.typedAhead }.isEmpty)
        for (role, session) in zip(["fx-lead", "fx-dev"], sessions) {
            XCTAssertEqual(claudeLines(h, role), 1, "\(h.sent(role))")
            XCTAssertTrue(h.sent(role).first?.hasPrefix("claude --resume \(session) ") == true, "\(h.sent(role))")
        }
    }

    /// One that does not answer in the time a new shell is given: its line may still be read, so no second one follows it.
    func testAShellThatNeverAnswersGetsOneLineAndTheStartSaysToLook() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        h.tools.timing.shellWait = 0.2
        h.core.update { $0.shellStartup = 60 }
        let reply = try h.start()
        for role in ["fx-lead", "fx-dev"] {
            XCTAssertEqual(h.sent(role), [try restoring(h, role), try check(h, role), try resumeLine(h, role)])
            XCTAssertTrue(reply.warnings.contains { $0.contains("\(role) did not start") && $0.contains("startup files") }, "\(reply.warnings)")
        }
        XCTAssertFalse(reply.warnings.contains { $0.contains("no saved conversation") }, "\(reply.warnings)")
    }

    func testARestartToUpdateClaudeAlsoPutsBackAShellThatCoreReplaced() throws {
        let h = try startedOnAnOlderClaude()
        coreRestarted(h, running: true)
        let report = try h.restart(["fx-dev"])
        XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .restarted(CrewClaudeAvailability.Version(2, 1, 70)))])
        XCTAssertEqual(h.sent("fx-dev"), ["/exit", try restoring(h, "fx-dev"), try check(h, "fx-dev"), try resumeLine(h, "fx-dev")])
    }

    func testAConversationStartedAnewInAReplacedShellPutsItBackOnce() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        h.core.update { $0.lostConversations = [session] }
        h.tools.savedConversation = { _ in .notFound }
        _ = try h.start()
        let resume = try resumeLine(h, "fx-dev")
        XCTAssertEqual(h.sent("fx-dev"), [try restoring(h, "fx-dev"), try check(h, "fx-dev"), resume, try check(h, "fx-dev"), resume.replacingOccurrences(of: "--resume", with: "--session-id") + " " + Self.firstMessage])
    }

    func testANewConversationInAReplacedShellPutsItBackToo() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        _ = try h.start(freshRoles: ["fx-dev"])
        XCTAssertEqual(h.sent("fx-dev").first, try restoring(h, "fx-dev"))
        XCTAssertEqual(h.sent("fx-dev").count, 3)
        XCTAssertTrue(h.sent("fx-dev").last?.hasPrefix("claude --session-id ") == true, "\(h.sent("fx-dev"))")
    }

    func testAReplacedShellOfATerminalWithNoInstanceIsLeftAsItIs() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        h.core.update { core in
            core.terminals = core.terminals.map { terminal in
                var labels = terminal.labels
                labels["crew.core"] = nil
                return CoreTerminal(address: terminal.address, argv: terminal.argv, cwd: terminal.cwd, labels: labels)
            }
        }
        let reply = try h.start()
        XCTAssertEqual(h.sent("fx-dev"), [try resumeLine(h, "fx-dev")])
        XCTAssertTrue(reply.warnings.contains { $0.contains("tab fx-dev is not bound to this core") }, "\(reply.warnings)")
    }

    func testAShellThatCannotBePutBackStillStartsTheRoleAndSaysSo() throws {
        let h = try harness()
        _ = try h.previewAndStart()
        coreRestarted(h)
        h.core.update { $0.ignoresExec = true }
        let reply = try h.start()
        let lines = [try restoring(h, "fx-dev"), try check(h, "fx-dev"), try resumeLine(h, "fx-dev")]
        XCTAssertEqual(h.sent("fx-dev"), lines)
        XCTAssertTrue(reply.warnings.contains { $0.contains("fx-dev may not be able to message its peers") }, "\(reply.warnings)")
        // The next start tries again, and the answer of the last one does not count.
        h.core.update { $0.ignoresExec = false }
        claudeEnds(h, leaving: ["/bin/zsh", "-l"])
        XCTAssertEqual(try h.start().warnings, [])
        XCTAssertEqual(h.sent("fx-dev"), lines)
    }

    func testARoleOnAMachineGetsBackTheShellOfItsMachine() throws {
        // The machine's core was restarted; the lead's was not.
        let h = try remoteStarted()
        coreRestarted(h, only: "fx-dev", shell: ["/bin/bash"])
        let plan = try planAgain(h)
        XCTAssertEqual(plan.actions.map(\.action), ["running", "resume"], "\(plan.warnings)")
        _ = try startRemote(h, plan)
        let instance = try XCTUnwrap(h.labels("fx-dev")?["crew.core"])
        XCTAssertEqual(h.sent("fx-dev").count, 3, "\(h.sent("fx-dev"))")
        // The machine's own `hc`: the path of this Mac's means nothing there.
        XCTAssertEqual(h.sent("fx-dev").dropFirst().first, try check(h, "fx-dev", hc: "hc"))
        XCTAssertEqual(FakeCore.shellWords(try XCTUnwrap(h.sent("fx-dev").first)),
                       ["exec"] + CrewRemoteLaunch.argv(instance: instance))
        XCTAssertTrue(h.sent("fx-dev").last?.hasPrefix("claude --resume ") == true)
        XCTAssertEqual(h.runs().count, 2, "no terminal was made again")
    }

    /// A role on a machine whose Claude ended is resumed in the terminal it has; its prompt used to be looked for only in a tab made by the same start.
    func testARoleOnAMachineWhoseClaudeEndedResumesInItsTerminal() throws {
        let h = try remoteStarted()
        h.core.update { core in
            core.type("/exit", into: "build-box/t2")
            core.sent = [:]
        }
        let plan = try planAgain(h)
        XCTAssertEqual(plan.actions.map(\.action), ["running", "resume"], "\(plan.warnings)")
        _ = try startRemote(h, plan)
        XCTAssertEqual(h.sent("fx-dev").count, 1, "its own shell is still there")
        XCTAssertTrue(h.sent("fx-dev").last?.hasPrefix("claude --resume ") == true, "\(h.sent("fx-dev"))")
        XCTAssertEqual(h.runs().count, 2)
    }

    /// #576: this Mac's Claude folder says nothing of a role on a machine, so it is not read.
    func testARoleOnAMachineIsStartedAnewWithoutReadingThisMacsConversations() throws {
        let h = try remoteStarted()
        let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        h.core.update { core in
            core.type("/exit", into: "build-box/t2")
            core.sent = [:]
            core.lostConversations = [session]
        }
        let asked = Locked<[String]>([])
        h.tools.savedConversation = { id in asked.withValue { $0.append(id) }; return .saved(folder: "/claude/projects/-here") }
        _ = try startRemote(h, planAgain(h))
        XCTAssertEqual(asked.withValue { $0 }, [])
        XCTAssertTrue(h.sent("fx-dev").last?.hasPrefix("claude --session-id \(session) ") == true, "\(h.sent("fx-dev"))")
    }

    /// #576: a role on a machine calls the hub back, so it waits for the hub, in its own terminal if it has one.
    func testARoleOnAMachineIsNotStartedWhenItsHubWasLeftStopped() throws {
        for hubGone in [false, true] {
            let h = try remoteStarted()
            let session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
            h.screen("fx-dev", Self.emptyPrompt)
            h.core.update { core in
                core.type("/exit", into: "t1")
                if !hubGone { core.type("/exit", into: "build-box/t2") }
                core.sent = [:]
                core.lostConversations = [session]
            }
            // The plan then replaces the role's terminal, whose hub is no more.
            if hubGone { _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self) }
            let plan = try planAgain(h)
            XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
            XCTAssertEqual(plan.steps?.contains { $0.hasPrefix("replace fx-dev on build-box") }, hubGone)
            let conversation = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
            XCTAssertThrowsError(try startRemote(h, plan)) {
                let text = $0.localizedDescription
                XCTAssertTrue(text.contains("choose Start a new conversation for fx-lead. "
                    + "fx-dev was not started on build-box, because it calls back fx-lead."), text)
            }
            // A new terminal is made for it before the hub is resumed, as the plan orders them; nothing is typed there.
            let waiting = try XCTUnwrap(liveAddress(h, "fx-dev"))
            XCTAssertEqual(waiting == "build-box/t2", !hubGone)
            XCTAssertEqual(h.core.lock.withLock { h.core.sent[waiting] ?? [] }, [])
            // Once the hub is up, it goes on with its own conversation.
            let again = try CrewPlanner.planReply(root: h.root, appSpace: nil, fresh: false, freshRoles: ["fx-lead"], session: "crew-test",
                                                  on: h.connection, host: h.tools.host,
                                                  hostsAcceptance: .files(in: CrewHostsAcceptance.directory(in: h.runtime)))
            XCTAssertEqual(again.actions.map(\.action), ["new", "resume"])
            _ = try startRemote(h, again, freshRoles: ["fx-lead"])
            XCTAssertEqual(liveAddress(h, "fx-dev"), waiting)
            XCTAssertTrue(h.core.lock.withLock { h.core.sent[waiting] ?? [] }.last?.hasPrefix("claude --resume \(conversation) ") == true)
        }
    }

    func testALaunchNotesTheVersionAndThePidOfItsClaude() throws {
        let h = try harness()
        h.tools.claudeVersion = { "2.1.69" }
        _ = try h.previewAndStart()
        let address = try XCTUnwrap(h.address("fx-dev"))
        let front = h.core.lock.withLock { ((h.core.facts[address]?["foreground"] as? [String: Any])?["pid"] as? Int) ?? -1 }
        let labels = try XCTUnwrap(h.labels("fx-dev"))
        XCTAssertEqual(labels[CrewRestart.versionLabel], "2.1.69")
        XCTAssertEqual(labels[CrewRestart.pidLabel], String(front))
        // No version read, nothing noted.
        let bare = try harness()
        _ = try bare.previewAndStart()
        XCTAssertNil(bare.labels("fx-dev")?[CrewRestart.versionLabel])
    }

    func testARestartExitsAndResumesTheSameConversation() throws {
        let h = try startedOnAnOlderClaude()
        let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        let launch = try XCTUnwrap(h.sent("fx-dev").first)
        let report = try h.restart(["fx-dev"])
        XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .restarted(CrewClaudeAvailability.Version(2, 1, 70)))])
        XCTAssertFalse(report.failed)
        // The launch, `/exit`, and the resume of the same conversation with Bring Up's arguments and no first message.
        XCTAssertEqual(h.sent("fx-dev"), [
            launch, "/exit",
            "claude --resume \(session) -n fx-dev --append-system-prompt-file \(h.root)/.herdr/prompts/fx-dev.txt "
                + "--model sonnet --effort high --fallback-model haiku --permission-mode auto"])
        let labels = try XCTUnwrap(h.labels("fx-dev"))
        XCTAssertEqual(labels["crew.session"], session)
        XCTAssertEqual(labels[CrewRestart.versionLabel], "2.1.70")
        // The other role was not touched.
        XCTAssertEqual(h.sent("fx-lead").count, 1)
        XCTAssertEqual(h.labels("fx-lead")?[CrewRestart.versionLabel], "2.1.69")
        XCTAssertEqual(h.terminals().count, 2, "the same tabs")
        XCTAssertEqual(CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file)["fx-dev"]?.session, session)
    }

    /// #502: every Claude crew has the sensitive Auto by default; a crew that confirmed it at its start restarts without
    /// a preview or a prompt, relaunching with exactly what it was confirmed with, and a crew that did not is refused
    /// before `/exit` with nothing typed.
    func testACrewThatAlreadyConfirmedItsOptionsRestartsWithNoPromptAndOneThatDidNotIsRefusedFirst() throws {
        let h = try startedOnAnOlderClaude()
        let plan = try h.plan()
        let claude = try XCTUnwrap(plan.claude)
        XCTAssertTrue(claude.hasSensitive, "the default mode is Auto, which is sensitive")
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: acceptancePath(h)))) as? [String: Any])
        XCTAssertEqual(record["fingerprint"] as? String, claude.fingerprint, "the start recorded what the person confirmed")
        let entry = try XCTUnwrap(h.restart(["fx-lead"]).entries.first)
        XCTAssertEqual(entry.outcome, .restarted(CrewClaudeAvailability.Version(2, 1, 70)), "no token, no fingerprint, no prompt")
        XCTAssertTrue(try XCTUnwrap(h.sent("fx-lead").last).hasSuffix(" --effort high --permission-mode auto"), "\(h.sent("fx-lead"))")
        let after = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: acceptancePath(h)))) as? [String: Any])
        XCTAssertEqual(after["fingerprint"] as? String, claude.fingerprint, "a restart records nothing")

        // The same crew whose confirmation is gone: Bring Up has to ask again, and nothing is exited.
        try FileManager.default.removeItem(atPath: acceptancePath(h))
        let sends = h.core.callsTo("terminal.send").count
        let refused = try XCTUnwrap(h.restart(["fx-dev"]).entries.first)
        guard case .leftAlone(let why) = refused.outcome else { return XCTFail("\(refused.outcome)") }
        XCTAssertTrue(why.contains("Press Bring Up and confirm them"), why)
        XCTAssertEqual(h.sent("fx-dev").count, 1, "only the launch: no /exit")
        XCTAssertEqual(h.core.callsTo("terminal.send").count, sends, "no terminal.send of any kind reached the core")
    }

    /// #505: the options are read with the same Claude as the plan, so the auto mode it offers does not change a
    /// fingerprint between the first check and the one after the exit.
    func testARestartReadsTheOptionsWithTheSameAutoModeAsTheStart() throws {
        let h = try harness()
        h.tools.host.autoMode = { .notOffered }
        h.tools.claudeVersion = { "2.1.69" }
        let plan = try h.plan()
        XCTAssertNil(plan.claude, "a claude without auto: nothing set, nothing to confirm")
        _ = try h.start(preview: plan.preview)
        h.tools.claudeVersion = { "2.1.70" }
        for role in ["fx-lead", "fx-dev"] { h.screen(role, Self.emptyPrompt) }
        let entry = try XCTUnwrap(h.restart(["fx-lead"]).entries.first)
        XCTAssertEqual(entry.outcome, .restarted(CrewClaudeAvailability.Version(2, 1, 70)))
        XCTAssertFalse(try XCTUnwrap(h.sent("fx-lead").last).contains("--permission-mode"), "\(h.sent("fx-lead"))")
    }

    func testTheIdleRolesRestartOneAfterTheOther() throws {
        let h = try startedOnAnOlderClaude()
        let report = try h.restart(["fx-lead", "fx-dev"])
        XCTAssertEqual(report.entries.map(\.role), ["fx-lead", "fx-dev"])
        XCTAssertEqual(report.entries.map(\.outcome), [.restarted(.init(2, 1, 70)), .restarted(.init(2, 1, 70))])
        for role in ["fx-lead", "fx-dev"] { XCTAssertEqual(h.sent(role).count, 3, role) }
    }

    /// A finished turn that was seen reads `idle` in wooloo and stays `done` in core, whose `if` is compared with its
    /// own word: sending `if: idle` was always refused (0.6.0 Mac checks, 1.6).
    func testARoleWhoseFinishedTurnWasSeenRestarts() throws {
        let h = try startedOnAnOlderClaude()
        let address = try XCTUnwrap(h.address("fx-dev"))
        h.core.update { core in
            core.facts[address]?["status"] = ["app": "claude-code", "state": "done"]
            core.facts[address]?["turn"] = 3
        }
        _ = try h.connection.call("terminal.label", ["terminal": address, "labels": ["herdr.seen": "3"]],
                                  as: CrewLauncher.Accepted.self)
        XCTAssertEqual(try h.restart(["fx-dev"]).entries, [.init(role: "fx-dev", outcome: .restarted(.init(2, 1, 70)))])
        let send = try XCTUnwrap(h.core.callsTo("terminal.send").last { $0.params["text"] as? String == "/exit" })
        XCTAssertNil(send.params["if"], "core takes no `done`")
    }

    /// A role that never had a turn has no saved conversation: it comes back under the same id, as Bring Up does (0.6.0
    /// Mac checks, 1.7).
    func testARoleThatNeverHadATurnComesBackUnderTheSameId() throws {
        let h = try startedOnAnOlderClaude()
        let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        h.core.update { $0.lostConversations = [session] }
        h.tools.conversationSaved = { _ in false }
        let report = try h.restart(["fx-dev"])
        XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .restarted(.init(2, 1, 70)))])
        let sent = h.sent("fx-dev")
        XCTAssertEqual(sent.count, 4, "launch, /exit, --resume and the start under the same id: \(sent)")
        XCTAssertTrue(sent.last?.hasPrefix("claude --session-id \(session) -n fx-dev ") == true, "\(sent)")
        XCTAssertEqual(h.labels("fx-dev")?["crew.session"], session)
        XCTAssertTrue(report.warnings.contains { $0.contains("fx-dev had no turn yet") }, "\(report.warnings)")
    }

    /// #576: a role whose shell sets another CLAUDE_CONFIG_DIR keeps its conversations where wooloo does not look. No
    /// transcript in wooloo's folder then says nothing, so no second conversation is started under the id.
    func testARoleWhoseClaudeIsNotSeenInTheAppsFolderIsNotStartedAgain() throws {
        let h = try startedOnAnOlderClaude()
        let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        let apps = try makeDirectory()
        try FileManager.default.createDirectory(atPath: apps + "/projects/-tmp-other", withIntermediateDirectories: true)
        h.core.update { $0.lostConversations = [session] }
        h.tools.conversationSaved = { CrewLauncher.conversationSaved($0, configuration: apps) }
        h.tools.conversationRuns = { CrewLauncher.conversationRuns($0, front: $1, configuration: apps) }
        let report = try h.restart(["fx-dev"])
        XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .couldNotResume(session))])
        XCTAssertFalse(h.sent("fx-dev").dropFirst().contains { $0.contains("--session-id") }, "\(h.sent("fx-dev"))")
    }

    func testAClaudeIsSeenOnlyByALiveProcessOfThatConversation() throws {
        let configuration = try makeDirectory()
        let own = UInt64(getpid())
        XCTAssertFalse(CrewLauncher.conversationRuns("a", front: own, configuration: configuration), "no records")
        let sessions = configuration + "/sessions"
        try FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true)
        func record(_ file: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: "\(sessions)/\(file)")) }
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        try record("1.json", "not JSON")
        try record("2.json", #"{"sessionId":"a","pid":\#(ended.processIdentifier)}"#)
        try record("3.json", #"{"sessionId":"b","pid":\#(getpid())}"#)
        XCTAssertFalse(CrewLauncher.conversationRuns("a", front: own, configuration: configuration), "its process ended")
        XCTAssertTrue(CrewLauncher.conversationRuns("b", front: own, configuration: configuration))
        try record("4.json", #"{"sessionId":"a","pid":\#(getpid()),"more":1}"#)
        XCTAssertTrue(CrewLauncher.conversationRuns("a", front: own, configuration: configuration))
        XCTAssertFalse(CrewLauncher.conversationRuns("a", front: nil, configuration: configuration), "nothing known in front")
        XCTAssertFalse(CrewLauncher.conversationRuns("a", front: 1, configuration: configuration), "another program is in front")
        // #576: a record left behind, whose pid another live program has now (1 always runs).
        try record("5.json", #"{"sessionId":"c","pid":1}"#)
        XCTAssertFalse(CrewLauncher.conversationRuns("c", front: own, configuration: configuration), "a reused pid")
    }

    /// The restart asks about the program in front in the role's own terminal.
    func testARestartAsksWhetherTheProgramInFrontRunsTheConversation() throws {
        let h = try startedOnAnOlderClaude()
        let address = try XCTUnwrap(h.address("fx-dev"))
        let front = h.core.lock.withLock { ((h.core.facts[address]?["foreground"] as? [String: Any])?["pid"] as? Int).map(UInt64.init) }
        XCTAssertNotNil(front)
        let asked = Locked<[UInt64?]>([])
        h.tools.conversationRuns = { _, pid in asked.withValue { $0.append(pid) }; return true }
        _ = try h.restart(["fx-dev"])
        XCTAssertEqual(asked.withValue { $0 }, [front])
    }

    func testWhereAConversationIsSavedIsToldApartFromWhatCannotBeRead() throws {
        let configuration = try makeDirectory()
        func saved() -> CrewLauncher.SavedConversation { CrewLauncher.savedConversation("a", configuration: configuration) }
        XCTAssertEqual(saved(), .noProjects)
        let projects = configuration + "/projects", other = projects + "/-tmp-other", locked = projects + "/-tmp-locked"
        for folder in [other, locked] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        try Data().write(to: URL(fileURLWithPath: projects + "/a-file"))
        XCTAssertEqual(saved(), .notFound)
        defer { chmod(projects, 0o755); chmod(locked, 0o755) }
        chmod(locked, 0)
        XCTAssertEqual(saved(), .unreadable, "it may be in the folder that can't be read")
        try Data().write(to: URL(fileURLWithPath: other + "/a.jsonl"))
        XCTAssertEqual(saved(), .saved(folder: other), "found, whatever else can't be read")
        chmod(projects, 0)
        XCTAssertEqual(saved(), .unreadable)
    }

    /// Only a conversation Claude saved nowhere counts as none; what can't be told counts as saved.
    func testAConversationCountsAsSavedInAnyFolderAndWhenItCannotBeTold() throws {
        let configuration = try makeDirectory()
        XCTAssertTrue(CrewLauncher.conversationSaved("a", configuration: configuration), "no projects to look in")
        try FileManager.default.createDirectory(atPath: configuration + "/projects/-tmp-other", withIntermediateDirectories: true)
        XCTAssertFalse(CrewLauncher.conversationSaved("a", configuration: configuration))
        try Data().write(to: URL(fileURLWithPath: configuration + "/projects/-tmp-other/a.jsonl"))
        XCTAssertTrue(CrewLauncher.conversationSaved("a", configuration: configuration))
    }

    func testARoleThatWorksOrAsksIsLeftAloneAndNothingIsTyped() throws {
        let h = try startedOnAnOlderClaude()
        let address = try XCTUnwrap(h.address("fx-dev"))
        h.core.update { $0.facts[address]?["status"] = ["app": "claude-code", "state": "working"] }
        var report = try h.restart(["fx-dev"])
        XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .leftAlone("working"))])
        h.core.update { $0.facts[address]?["status"] = ["app": "claude-code", "state": "blocked"] }
        report = try h.restart(["fx-dev"])
        XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .leftAlone("asks a question"))])
        XCTAssertEqual(h.sent("fx-dev").count, 1, "only the launch line")
    }

    func testADraftOnTheScreenRefusesAndAScreenItCannotReadRefuses() throws {
        let h = try startedOnAnOlderClaude()
        h.screen("fx-dev", Self.prompt(typed: "fix the"))
        XCTAssertEqual(try h.restart(["fx-dev"]).entries, [.init(role: "fx-dev", outcome: .leftAlone("has a draft"))])
        h.screen("fx-dev", "$ ")
        XCTAssertEqual(try h.restart(["fx-dev"]).entries, [.init(role: "fx-dev", outcome: .leftAlone(CrewRestart.unreadablePrompt))])
        XCTAssertEqual(h.sent("fx-dev").count, 1)
    }

    /// What Claude suggests after a turn is not a draft; the same words typed are (0.6.0 Mac checks, 1.6). The paints are
    /// real ones (Fixtures/PromptDraft).
    func testASuggestionInThePromptDoesNotStopARestartAndTheSameWordsTypedDo() throws {
        let h = try startedOnAnOlderClaude()
        let address = try XCTUnwrap(h.address("fx-dev"))
        h.core.update {
            $0.facts[address]?["cols"] = 200
            $0.facts[address]?["rows"] = 120
        }
        h.screen("fx-dev", Self.prompt(typed: "yes"))
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/PromptDraft")
        let draft = try Data(contentsOf: fixtures.appendingPathComponent("styled-draft.vt"))
        h.core.update { $0.initialPaint = draft }
        XCTAssertEqual(try h.restart(["fx-dev"]).entries, [.init(role: "fx-dev", outcome: .leftAlone("has a draft"))])
        XCTAssertEqual(h.sent("fx-dev").count, 1, "nothing typed")

        let suggestion = try Data(contentsOf: fixtures.appendingPathComponent("styled-suggestion.vt"))
        h.core.update { $0.initialPaint = suggestion }
        XCTAssertEqual(try h.restart(["fx-dev"]).entries, [.init(role: "fx-dev", outcome: .restarted(.init(2, 1, 70)))])
    }

    func testADraftThatCoreHoldsCancelsTheExitAndNothingIsTyped() throws {
        let h = try startedOnAnOlderClaude()
        h.tools.timing.restartSend = 0.2
        h.tools.timing.restartCancel = 2
        h.core.update { $0.holdsSends = true }
        XCTAssertEqual(try h.restart(["fx-dev"]).entries, [.init(role: "fx-dev", outcome: .leftAlone("has a draft"))])
        XCTAssertEqual(h.sent("fx-dev").count, 1, "the held /exit was cancelled before it typed")
    }

    func testAResumeThatFailsLeavesTheRoleStoppedAndStartsNoNewConversation() throws {
        let h = try startedOnAnOlderClaude()
        let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        h.core.update { $0.lostConversations = [session] }
        let report = try h.restart(["fx-dev"])
        XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .couldNotResume(session))])
        XCTAssertTrue(report.failed)
        XCTAssertEqual(report.lines, ["claude could not resume \(session); see its tab"])
        let sent = h.sent("fx-dev")
        XCTAssertEqual(sent.count, 3, "launch, /exit and one --resume")
        XCTAssertFalse(sent.contains { $0.contains("--session-id") && sent.firstIndex(of: $0) != 0 }, "no new conversation: \(sent)")
        let address = try XCTUnwrap(h.address("fx-dev"))
        let shellInFront = h.core.lock.withLock {
            (h.core.facts[address]?["pid"] as? Int) == ((h.core.facts[address]?["foreground"] as? [String: Any])?["pid"] as? Int)
        }
        XCTAssertTrue(shellInFront, "the role stays stopped")
    }

    func testAClaudeThatDoesNotExitIsNotResumedAndNothingMoreIsTyped() throws {
        let h = try startedOnAnOlderClaude()
        h.tools.timing.exitWait = 0.05
        h.core.update { $0.ignoresExit = true }
        XCTAssertEqual(try h.restart(["fx-dev"]).entries, [.init(role: "fx-dev", outcome: .didNotExit)])
        XCTAssertEqual(h.sent("fx-dev").count, 2, "the launch and /exit: no second Claude, no second Enter")
    }

    func testAnUnusableConversationIdRefusesBeforeExit() throws {
        let h = try startedOnAnOlderClaude()
        let address = try XCTUnwrap(h.address("fx-dev"))
        h.core.update { core in
            if let index = core.terminals.firstIndex(where: { $0.address == address }) {
                var labels = core.terminals[index].labels
                labels["crew.session"] = "not a session; rm"
                let old = core.terminals[index]
                core.terminals[index] = CoreTerminal(address: old.address, argv: old.argv, cwd: old.cwd, labels: labels, state: old.state,
                                                     status: old.status, turn: old.turn)
            }
        }
        let entry = try XCTUnwrap(h.restart(["fx-dev"]).entries.first)
        XCTAssertEqual(entry.outcome, .leftAlone("its conversation id is not usable; exit it by hand and press Bring Up"))
        XCTAssertEqual(h.sent("fx-dev").count, 1, "no /exit")
    }

    func testARoleWithoutATerminalIsNotRunning() throws {
        let h = try startedOnAnOlderClaude()
        gone(h)
        XCTAssertEqual(try h.restart(["fx-dev"]).entries, [.init(role: "fx-dev", outcome: .leftAlone("not running"))])
    }

    func testOptionsThatChangeDuringTheExitAreNotRelaunched() throws {
        let h = try startedOnAnOlderClaude()
        let file = h.root + "/.herdr/wooloo-crew.toml"
        // Swapped between the exit and the resume, as a pull or a branch switch would.
        h.core.update { $0.afterExit = { try? "[claude]\npermission_mode = \"acceptEdits\"\n".write(toFile: file, atomically: true, encoding: .utf8) } }
        let report = try h.restart(["fx-dev"])
        XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .stopped("its Claude options changed during the restart; press Bring Up to confirm them"))])
        XCTAssertTrue(report.failed)
        XCTAssertEqual(h.sent("fx-dev").count, 2, "the launch and /exit: nothing relaunched with options nobody accepted")
    }

    func testACancelAfterTheExitLeavesTheRoleStoppedAndSaysSo() throws {
        let h = try startedOnAnOlderClaude()
        let cancellation = ProcessCancellation()
        h.cancellation = cancellation
        h.core.update { $0.afterExit = { cancellation.cancel() } }
        let report = try h.restart(["fx-dev", "fx-lead"])
        XCTAssertEqual(report.entries, [
            .init(role: "fx-dev", outcome: .stopped("cancelled")),
            .init(role: "fx-lead", outcome: .leftAlone("cancelled"))])
        XCTAssertEqual(report.lines[0], "fx-dev exited but was not resumed (cancelled); press Bring Up to resume it")
        XCTAssertEqual(h.sent("fx-dev").count, 2)
        XCTAssertEqual(h.sent("fx-lead").count, 1, "the next role was not touched")
    }

    func testACancelAfterTheResumeReportedLeavesTheRoleRestarted() throws {
        let h = try startedOnAnOlderClaude()
        let cancellation = ProcessCancellation()
        h.cancellation = cancellation
        let address = try XCTUnwrap(h.address("fx-dev"))
        // The resume's first status is read: the Claude is in front. A Cancel arrives before the version is noted.
        h.core.update { core in
            core.afterGet = { [unowned core] terminal in
                guard terminal == address, core.sent[address]?.count == 3,
                      (core.facts[address]?["status"] as? [String: Any]) != nil else { return }
                cancellation.cancel()
            }
        }
        let report = try h.restart(["fx-dev"])
        XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .restarted(CrewClaudeAvailability.Version(2, 1, 70)))])
        XCTAssertTrue(cancellation.isCancelled)
        XCTAssertEqual(h.labels("fx-dev")?[CrewRestart.versionLabel], "2.1.70", "the version was noted all the same")
    }

    func testACancelWhileClaudeHasNotExitedSaysTheExitWasSentAndNotLeftAlone() throws {
        let h = try startedOnAnOlderClaude()
        let cancellation = ProcessCancellation()
        h.cancellation = cancellation
        let address = try XCTUnwrap(h.address("fx-dev"))
        // Claude ignores `/exit`; the restart is cancelled once it was typed.
        h.core.update { core in
            core.ignoresExit = true
            core.afterGet = { [unowned core] terminal in
                if terminal == address, core.sent[address]?.count == 2 { cancellation.cancel() }
            }
        }
        let entry = try XCTUnwrap(h.restart(["fx-dev"]).entries.first)
        guard case .failed(let why) = entry.outcome else { return XCTFail("\(entry.outcome)") }
        XCTAssertTrue(why.hasPrefix("/exit was sent"), why)
        XCTAssertTrue(why.contains("press Bring Up"), why)
        XCTAssertTrue(entry.outcome.isFailure)
        XCTAssertEqual(h.sent("fx-dev").count, 2, "nothing is typed after /exit")
    }

    func testACoreThatDoesNotAnswerTheExitIsAFailureNotLeftAlone() throws {
        let h = try startedOnAnOlderClaude()
        h.tools.timing.restartSend = 0.1
        h.tools.timing.restartCancel = 0.1
        // The send is held and the core ignores the cancel too: whether /exit was typed is not known.
        h.core.update { $0.holdsSends = true; $0.cancellation = .ignored }
        let entry = try XCTUnwrap(h.restart(["fx-dev"]).entries.first)
        XCTAssertEqual(entry.outcome, .failed("core did not answer the /exit; it may have been typed, so check its tab, then press Bring Up"))
        XCTAssertTrue(entry.outcome.isFailure)
        XCTAssertEqual(h.sent("fx-dev").count, 1, "nothing else is typed")
    }
}

/// A role the hosts file places on a machine: planned with its prerequisites, started with `terminal.run on:`, and a crew
/// with no such role left exactly as it was (`CrewHostsNoChangeTests`).
final class CrewLauncherMachineTests: CrewLauncherTestCase {
    // MARK: Roles on another machine (#440, phase 2a)

    func testAPlanAsksTheMachineAboutItsRoleAndStartsNothing() throws {
        let h = try remoteHarness()
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.role), ["fx-lead", "fx-dev"])
        XCTAssertEqual(plan.actions.map(\.action), ["create", "create"])
        XCTAssertEqual(plan.warnings, [])
        XCTAssertEqual(plan.consents?.map(\.machine), ["build-box"])
        XCTAssertEqual(plan.consents?.first?.hub, "fx-lead")
        XCTAssertNotNil(plan.consentsFingerprint)
        // Two questions to the machine: whether the crew has a terminal there, and then hc, claude and the root.
        let lines = h.core.callsTo("machine.exec").map { $0.params["line"] as? String }
        XCTAssertEqual(lines, [CrewMachines.terminalsLine(crew: CrewPlanner.crewID(root: h.root)), CrewMachines.probeLine(root: "/home/ci/wooloo")])
        XCTAssertTrue(h.core.callsTo("machine.exec").allSatisfy { $0.params["on"] as? String == "build-box" })
        XCTAssertEqual(h.runs().count, 0)
    }

    func testAStartWithoutTheMachinesConsentStartsNothing() throws {
        let h = try remoteHarness()
        let plan = try h.plan()
        XCTAssertThrowsError(try startRemote(h, plan, accepting: false)) {
            XCTAssertTrue($0.localizedDescription.contains("Running a role on build-box needs your confirmation"), $0.localizedDescription)
        }
        XCTAssertEqual(h.runs().count, 0)
        // The plan asked the machine its two questions, and so did the start's own plan, which it compares with the one the person confirmed.
        let questions = [CrewMachines.terminalsLine(crew: CrewPlanner.crewID(root: h.root)), CrewMachines.probeLine(root: "/home/ci/wooloo")]
        XCTAssertEqual(h.core.callsTo("machine.exec").map { $0.params["line"] as? String }, questions + questions)
        XCTAssertTrue(h.core.callsTo("machine.exec").allSatisfy { ($0.params["line"] as? String)?.contains("cat >") != true },
                      "Nothing was written on the machine")
    }

    /// What the person allowed is one machine: not another one where the role goes later, nor another one that has the name by then.
    func testAnAcceptedMachineIsNoOtherOne() throws {
        let h = try remoteHarness(machine: ["name": "build-box", "state": "connected", "version": "0.1.23", "id": "box-1"])
        _ = try startRemote(h, h.plan())
        XCTAssertEqual(h.runs().count, 2)
        func again() throws -> CrewReply {
            try CrewPlanner.planReply(root: h.root, appSpace: nil, fresh: false, session: "crew-test", on: h.connection, host: h.tools.host,
                                      hostsAcceptance: .files(in: CrewHostsAcceptance.directory(in: h.runtime)))
        }
        for (what, name, id) in [("a second machine", "studio", "studio-1"), ("the name of the first", "build-box", "box-2"), ("the first", "build-box", "box-1")] {
            h.core.update { core in
                core.terminals.removeAll { $0.address.contains("/") }
                core.machines = [["name": name, "state": "connected", "version": "0.1.23", "id": id]]
            }
            try CrewHosts().placing(role: "fx-dev", on: name, root: "/home/ci/wooloo").encode()
                .write(toFile: h.common + "/" + CrewHosts.file, atomically: true, encoding: .utf8)
            let plan = try again()
            guard id != "box-1" else {
                XCTAssertNil(plan.consents, what)
                continue
            }
            XCTAssertEqual(plan.consents?.map(\.machine), [name], what)
            XCTAssertThrowsError(try startRemote(h, plan, accepting: false), what) {
                XCTAssertTrue($0.localizedDescription.contains("Running a role on \(name) needs your confirmation"), $0.localizedDescription)
            }
            XCTAssertEqual(h.runs().count, 2, what)
        }
    }

    func testARoleOnAMachineIsLaunchedThereWithTheHubAsItsCaller() throws {
        let h = try remoteHarness()
        let plan = try h.plan()
        let reply = try startRemote(h, plan)
        XCTAssertEqual(reply.actions.map(\.action), ["create", "create"])

        let runs = h.runs()
        XCTAssertEqual(runs.count, 2)
        let local = runs[0].params, remote = runs[1].params
        XCTAssertNil(local["on"])
        XCTAssertEqual(local["no_parent"] as? Bool, true, "The lead's terminal is made as it always was")
        XCTAssertEqual(remote["on"] as? String, "build-box")
        XCTAssertEqual(remote["caller"] as? String, "t1", "The hub's terminal")
        XCTAssertEqual(remote["outlive_parent"] as? Bool, true)
        XCTAssertEqual(remote["keep"] as? Bool, true)
        XCTAssertNil(remote["no_parent"])
        XCTAssertNil(remote["parent"])
        XCTAssertEqual(remote["cwd"] as? String, "/home/ci/wooloo")
        let labels = try XCTUnwrap(remote["labels"] as? [String: String])
        XCTAssertEqual(labels["crew.hub"], "t1")
        XCTAssertEqual(labels["crew.tab"], "fx-dev")
        XCTAssertEqual(labels["crew.project"], CrewPlanner.crewID(root: h.root))
        let argv = try XCTUnwrap(remote["argv"] as? [String])
        XCTAssertFalse(argv.contains { $0.contains("CREW_HC_BIN") || $0.contains("HC_SESSION") }, "\(argv)")

        XCTAssertEqual(h.address("fx-dev"), "build-box/t2")
        let line = try XCTUnwrap(h.sent("fx-dev").first)
        XCTAssertTrue(line.hasPrefix("claude --session-id "), line)
        XCTAssertTrue(line.contains("--append-system-prompt-file /home/ci/wooloo/.herdr/prompts/fx-dev.txt"), line)

        // The prompt is written where the role reads it, on the machine, and not in this checkout.
        let writes = h.core.callsTo("machine.exec").filter { ($0.params["line"] as? String)?.contains("cat >") == true }
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.params["on"] as? String, "build-box")
        XCTAssertEqual(writes.first?.params["line"] as? String, CrewMachines.writeLine(path: "/home/ci/wooloo/.herdr/prompts/fx-dev.txt"))
        XCTAssertTrue((writes.first?.params["line"] as? String)?.hasPrefix("/bin/sh -c ") == true, "Not the account's login shell")
        let text = try XCTUnwrap((writes.first?.params["input"] as? String).flatMap { Data(base64Encoded: $0) })
        XCTAssertFalse(text.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.root + "/.herdr/prompts/fx-dev.txt"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: h.root + "/.herdr/prompts/fx-lead.txt"))

        // What launched it is kept with its placement, and what the person accepted is not asked again.
        let hosts = CrewHostsStore.read(path: h.common + "/" + CrewHosts.file)
        XCTAssertEqual(hosts.placement(on: "build-box")?.session, "crew-test")
        // The plan and the start's own plan each asked the machine (the crew's terminals there, then `hc`, `claude` and the root), the start
        // asked how it names the hub (`hc get` of the role's own terminal) and wrote the prompt.
        let (execs, lists, statuses) = (h.core.callsTo("machine.exec").count, h.core.callsTo("machine.list").count,
                                        h.core.callsTo("server.status").count)
        let lines = h.core.callsTo("machine.exec").compactMap { $0.params["line"] as? String }
        XCTAssertEqual(lines.filter { $0 == CrewMachines.terminalsLine(crew: CrewPlanner.crewID(root: h.root)) }.count, 2)
        XCTAssertEqual(lines.filter { $0 == CrewMachines.probeLine(root: "/home/ci/wooloo") }.count, 2)
        XCTAssertEqual(lines.filter { $0.contains("hc --json get") }.count, 1)
        // Each launch looks once at the terminal of its shell, on the machine it is on (nil is this core's own).
        let looks = h.core.callsTo("machine.exec").filter { ($0.params["line"] as? String)?.contains("stty -a") == true }
        XCTAssertEqual(looks.map { $0.params["on"] as? String }, [nil, "build-box"])
        // The version of the Claude that was started, which only its machine knows.
        XCTAssertEqual(lines.filter { $0 == CrewMachines.claudeVersionLine }.count, 1)
        XCTAssertEqual(execs, 2 + 2 + 1 + writes.count + looks.count + 1, "and nothing else")
        let again = try CrewPlanner.planReply(root: h.root, appSpace: nil, fresh: false, session: "crew-test", on: h.connection, host: h.tools.host,
                                              hostsAcceptance: .files(in: CrewHostsAcceptance.directory(in: h.runtime)))
        XCTAssertNil(again.consents)
        XCTAssertEqual(again.actions.map(\.action), ["running", "running"], "A role that runs on a machine is a running role")
        XCTAssertEqual(h.core.callsTo("machine.exec").count, execs, "A machine whose role runs is not probed again")
        XCTAssertEqual(h.core.callsTo("machine.list").count, lists, "Nor is the list of machines asked for")
        XCTAssertEqual(h.core.callsTo("server.status").count, statuses)
    }

    func testARootWrittenThroughALinkIsAcceptedWhenTheMachineSaysWhereItIs() throws {
        let h = try remoteHarness(root: "/srv/real/wooloo")
        // The hosts file says /home/ci/wooloo; the machine says that is /srv/real/wooloo, where the shell really is.
        h.core.update { $0.reportedCwd["build-box"] = "/srv/real/wooloo" }
        let hosts = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo")
        try hosts.encode().write(toFile: h.common + "/" + CrewHosts.file, atomically: true, encoding: .utf8)
        _ = try startRemote(h, try h.plan())
        XCTAssertEqual(h.sent("fx-dev").count, 1)
    }

    func testARoleWhoseShellIsNotInItsCheckoutIsNotStarted() throws {
        let h = try remoteHarness()
        h.core.update { $0.reportedCwd["build-box"] = "/home/ci" }
        XCTAssertThrowsError(try startRemote(h, try h.plan())) {
            let message = $0.localizedDescription
            XCTAssertTrue(message.contains("fx-dev was not started on build-box"), message)
            XCTAssertTrue(message.contains("is in /home/ci, not in its checkout /home/ci/wooloo"), message)
        }
        XCTAssertEqual(h.sent("fx-dev"), [], "Nothing was typed in a shell that is somewhere else")
    }

    func testAMachineThatIsNotConnectedOrIsOldLeavesItsRoleAloneAndSaysWhy() throws {
        let down = try remoteHarness(machine: ["name": "build-box", "state": "unreachable", "version": "0.1.23", "why": "refused"])
        let plan = try down.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["create", "skip"])
        XCTAssertEqual(plan.warnings, ["build-box is not connected (unreachable: refused)"])
        XCTAssertNil(plan.consents, "Nothing is asked for a role that does not start")
        XCTAssertEqual(down.core.callsTo("machine.exec").count, 0, "A machine that is not connected is not asked")
        _ = try startRemote(down, plan)
        XCTAssertEqual(down.runs().count, 1, "The lead starts; the role on the machine does not")

        let old = try remoteHarness(version: "0.1.22", machine: ["name": "build-box", "state": "connected", "version": "0.1.22"])
        let oldPlan = try old.plan()
        XCTAssertEqual(oldPlan.actions.map(\.action), ["create", "skip"])
        XCTAssertTrue(oldPlan.warnings.contains { $0.contains("herdr-core on build-box is 0.1.22") }, "\(oldPlan.warnings)")
        XCTAssertTrue(oldPlan.warnings.contains { $0.contains("the hub's herdr-core is 0.1.22") }, "\(oldPlan.warnings)")
    }

    // MARK: The hub of a remote role (#440 phase 2b)

    func testTheHubIsMarkedOnItsOwnCoreBeforeTheFirstRunOnAMachine() throws {
        let h = try remoteHarness()
        _ = try startRemote(h, try h.plan())
        let calls = h.core.lock.withLock { h.core.calls }
        let mark = try XCTUnwrap(calls.firstIndex { $0.method == "terminal.label" && $0.params["terminal"] as? String == "t1" })
        let run = try XCTUnwrap(calls.firstIndex { $0.method == "terminal.run" && $0.params["on"] as? String == "build-box" })
        XCTAssertLessThan(mark, run, "the mark is a precondition of the run that gives a machine access")
        XCTAssertEqual((calls[mark].params["labels"] as? [String: String]), ["crew.remote": "1"])
        let hub = try XCTUnwrap(h.terminals().first { $0.address == "t1" })
        XCTAssertEqual(hub.labels["crew.remote"], "1")
        // The role names the hub it was made against: its address and its nonce.
        let role = try XCTUnwrap(h.labels("fx-dev"))
        XCTAssertEqual(role["crew.hub"], "t1")
        XCTAssertEqual(role["crew.hub.core"], hub.labels["crew.core"])
        XCTAssertFalse(try XCTUnwrap(role["crew.hub.core"]).isEmpty)
        // A label written later (a move of its Space) leaves the mark: core merges labels.
        _ = try h.connection.call("terminal.label", ["terminal": "t1", "labels": ["herdr.space": "elsewhere"]], as: CrewLauncher.Accepted.self)
        XCTAssertEqual(h.terminals().first { $0.address == "t1" }?.labels["crew.remote"], "1")
    }

    func testAMarkThatCannotBeWrittenSendsNoRunToTheMachine() throws {
        let h = try remoteHarness()
        h.core.update { $0.overrides["terminal.label"] = { _ in nil } }
        let plan = try h.plan()
        XCTAssertThrowsError(try startRemote(h, plan)) {
            XCTAssertTrue($0.localizedDescription.contains("could not be marked as one that gave access"), $0.localizedDescription)
        }
        XCTAssertEqual(h.runs().count, 1, "Only the lead's own terminal: nothing was sent to build-box")
        XCTAssertNil(h.core.callsTo("terminal.run").first { $0.params["on"] as? String == "build-box" })
    }

    func testARoleIsNotStartedWhenItsMachineDoesNotNameTheHubAsAHubAddress() throws {
        for answer in [(1, ""), (0, "not json"), (0, "{}"), (0, "{\"parent\":\"hub-mac; rm -rf /\"}"), (0, "{\"parent\":\"hub-mac/tx\"}")] {
            let h = try remoteHarness()
            h.core.update { core in
                let before = core.machineExec
                core.machineExec = { params in
                    if (params["line"] as? String)?.contains("hc --json get") == true { return (answer.0, answer.1, "") }
                    return before?(params) ?? (0, "", "")
                }
            }
            XCTAssertThrowsError(try startRemote(h, try h.plan()), "\(answer)") {
                XCTAssertTrue($0.localizedDescription.contains("could not tell how its core names the hub"), $0.localizedDescription)
            }
            XCTAssertEqual(h.sent("fx-dev"), [], "\(answer): nothing is typed in the shell")
            XCTAssertEqual(h.address("fx-dev"), "build-box/t2", "\(answer): the terminal is left as a shell")
        }
    }

    func testARoleWhoseHubEndedIsReplacedByTheSameConversationOnTheNewHub() throws {
        let h = try remoteStarted()
        let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        h.screen("fx-dev", Self.emptyPrompt)
        // The lead's terminal ends: core keeps a finished record of it, and the role still names it.
        _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
        let plan = try planAgain(h)
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "resume"])
        XCTAssertTrue(plan.steps?.contains("replace fx-dev on build-box (build-box/t2): its hub t1 is gone; resume \(session)") == true, "\(plan.steps ?? [])")
        let reply = try startRemote(h, plan)
        XCTAssertEqual(reply.warnings, [])

        XCTAssertNil(h.terminals().first { $0.address == "build-box/t2" }, "the old terminal is ended and its record removed")
        XCTAssertNil(h.terminals().first { $0.address == "t1" }, "the record of the hub that ended is removed by the start that makes a new one")
        XCTAssertEqual(h.core.callsTo("terminal.kill").filter { $0.params["terminal"] as? String == "build-box/t2" }.count, 1)
        let hub = try XCTUnwrap(liveAddress(h, "fx-lead"))
        XCTAssertNotEqual(hub, "t1")
        let replacement = try XCTUnwrap(liveAddress(h, "fx-dev"))
        XCTAssertTrue(replacement.hasPrefix("build-box/"))
        let labels = try XCTUnwrap(h.terminals().first { $0.address == replacement }?.labels)
        XCTAssertEqual(labels["crew.hub"], hub)
        XCTAssertEqual(h.terminals().first { $0.address == hub }?.labels["crew.remote"], "1", "the new hub is marked before it is named")
        XCTAssertTrue(try XCTUnwrap(h.core.lock.withLock { h.core.sent[replacement] }?.first).hasPrefix("claude --resume \(session) "))
        // And it is current now: nothing more to replace.
        let again = try planAgain(h)
        XCTAssertEqual(again.actions.map(\.action), ["running", "running"])
        XCTAssertFalse(again.steps?.contains { $0.hasPrefix("replace ") } == true)
    }

    // MARK: The hub's terminal (#440 phase 4, H4)

    /// Core restarts under the lead, which leaves the role on its machine alone: `t1` keeps its address, its labels and with them the access a
    /// machine has to it. The lead resumes there with its variables back, so it can send to that role again.
    func testAHubAfterACoreRestartIsResumedInItsTerminalAndCanSendToARoleOnAMachine() throws {
        let h = try remoteStarted()
        let labels = try XCTUnwrap(h.labels("fx-lead"))
        coreRestarted(h, only: "fx-lead")
        let calls = h.core.calls.count
        let plan = try planAgain(h)
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "running"], "\(plan.warnings)")
        XCTAssertTrue(plan.warnings.contains { $0.hasPrefix("fx-lead (t1) is at a shell, not Claude: ") }, "\(plan.warnings)")
        let reply = try startRemote(h, plan)
        XCTAssertEqual(reply.warnings, [], "Claude is back: what was said of the shell is no longer true")

        let lines = h.sent("fx-lead")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines.first, try restoring(h, "fx-lead"))
        XCTAssertEqual(lines.dropFirst().first, try check(h, "fx-lead"))
        XCTAssertTrue(lines.last?.hasPrefix("claude --resume \(try XCTUnwrap(labels["crew.session"])) ") == true)
        XCTAssertEqual(h.sent("fx-dev"), [])
        let made = h.core.calls.dropFirst(calls).filter { ["terminal.run", "terminal.kill", "terminal.rm"].contains($0.method) }
        XCTAssertEqual(made.map(\.method), [], "no terminal is made, ended or removed")
        for key in ["crew.core", "crew.remote", "crew.session"] { XCTAssertEqual(h.labels("fx-lead")?[key], labels[key], key) }

        // The variables of the line that was typed are what the lead's `wooloo-crew` sends with.
        var environment = ["HC_TERMINAL_ID": "t1"]
        for word in FakeCore.shellWords(try XCTUnwrap(lines.first)) {
            let parts = word.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { environment[parts[0]] = parts[1] }
        }
        var messaging = CrewMessaging(environment: environment, readInput: { _ in Data("Please review the parser.".utf8) },
                                      git: CrewRoot.processGit, connect: { _, _ in h.core.connect() })
        messaging.sleep = { _ in }
        let peer = messaging.run(["--root", h.root, "peer", "fx-dev"])
        XCTAssertEqual(peer.status, 0, peer.standardError ?? "")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(peer.standardOutput).utf8)) as? [String: Any])
        let token = try XCTUnwrap((object["recipient"] as? [String: Any])?["token"] as? String)
        let sent = messaging.run(["--root", h.root, "send", "fx-dev", token])
        XCTAssertEqual(sent.status, 0, sent.standardError ?? "")
        XCTAssertTrue(h.sent("fx-dev").first?.contains("Please review the parser.") == true, "\(h.sent("fx-dev"))")
        // Without what the restart lost, the same send is refused.
        environment["WOOLOO_CREW_INSTANCE"] = nil
        messaging = CrewMessaging(environment: environment, readInput: { _ in Data("Again.".utf8) }, git: CrewRoot.processGit,
                                  connect: { _, _ in h.core.connect() })
        XCTAssertEqual(messaging.run(["--root", h.root, "peer", "fx-dev"]).status, 1)
    }

    func testAHubWithAnotherProgramInFrontGetsNothingTypedAndNothingStartsOnAMachine() throws {
        let h = try remoteStarted()
        _ = try h.connection.call("terminal.kill", ["terminal": "build-box/t2"], as: CrewLauncher.Accepted.self)
        h.core.update { core in
            core.facts["t1"]?["foreground"] = ["pid": 9999, "argv": ["/usr/bin/vim", "notes.txt"], "cwd": h.root] as [String: Any]
            core.facts["t1"]?["status"] = nil
            core.sent = [:]
        }
        let runs = h.runs().count
        let plan = try planAgain(h)
        XCTAssertEqual(plan.actions.map(\.action), ["skip", "skip"], "\(plan.warnings)")
        let reply = try startRemote(h, plan)
        XCTAssertTrue(reply.warnings.contains { $0.hasPrefix("fx-lead (t1) has vim in front, not Claude: ") }, "\(reply.warnings)")
        XCTAssertTrue(reply.warnings.contains("the hub fx-lead has vim in front, not Claude, so fx-dev would have no one to call back to"), "\(reply.warnings)")
        XCTAssertEqual(h.core.lock.withLock { h.core.sent }, [:])
        XCTAssertEqual(h.runs().count, runs)
        XCTAssertEqual(h.core.callsTo("terminal.kill").count, 1, "only the test's own")
    }

    func testARoleThatIsWorkingIsNotReplacedWhateverItsHub() throws {
        let h = try remoteStarted()
        let old = try XCTUnwrap(h.address("fx-dev"))
        h.core.update { $0.facts[old]?["status"] = ["app": "claude-code", "state": "working"] }
        _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
        let plan = try planAgain(h)
        XCTAssertEqual(plan.actions.map(\.action), ["resume", "skip"])
        XCTAssertTrue(plan.warnings.contains("fx-dev: working; Bring Up replaces it when idle"), "\(plan.warnings)")
        _ = try startRemote(h, plan)
        XCTAssertEqual(h.terminals().first { $0.address == old }?.state, "live", "what is working is not touched")
        XCTAssertEqual(h.core.callsTo("terminal.kill").filter { $0.params["terminal"] as? String == old }.count, 0)
        XCTAssertEqual(h.core.callsTo("terminal.run").filter { $0.params["on"] as? String == "build-box" }.count, 1)
    }

    func testARoleWithSomethingTypedInItsPromptIsNotReplaced() throws {
        let h = try remoteStarted()
        let old = try XCTUnwrap(h.address("fx-dev"))
        h.screen("fx-dev", Self.prompt(typed: "half a thought"))
        _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
        let reply = try startRemote(h, try planAgain(h))
        XCTAssertEqual(h.terminals().first { $0.address == old }?.state, "live")
        XCTAssertTrue(reply.warnings.contains { $0.hasPrefix("fx-dev: left alone: has a draft") }, "\(reply.warnings)")
        XCTAssertEqual(h.core.callsTo("terminal.kill").filter { $0.params["terminal"] as? String == old }.count, 0)
    }

    func testARoleThatChangedBetweenThePlanAndItsDropIsGivenUpAndNothingIsStartedInItsPlace() throws {
        let h = try remoteStarted()
        let old = try XCTUnwrap(h.address("fx-dev"))
        _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
        let plan = try planAgain(h)
        // Between the plan and the drop (as the new lead's terminal is made) the role starts another conversation.
        h.core.update { core in
            core.onCall = { method, params in
                guard method == "terminal.run", params["on"] == nil,
                      let index = core.terminals.firstIndex(where: { $0.address == old }) else { return }
                var labels = core.terminals[index].labels
                labels["crew.session"] = "33333333-3333-4333-8333-333333333333"
                let was = core.terminals[index]
                core.terminals[index] = CoreTerminal(address: was.address, argv: was.argv, cwd: was.cwd, labels: labels, state: was.state,
                                                     status: was.status, turn: was.turn)
            }
        }
        let reply = try startRemote(h, plan)
        XCTAssertTrue(reply.warnings.contains("fx-dev: left alone: it changed since the plan was read; Bring Up replaces it when it is safe"), "\(reply.warnings)")
        XCTAssertEqual(h.terminals().first { $0.address == old }?.state, "live")
        XCTAssertEqual(h.core.callsTo("terminal.kill").filter { $0.params["terminal"] as? String == old }.count, 0)
        XCTAssertEqual(h.core.callsTo("terminal.run").filter { $0.params["on"] as? String == "build-box" }.count, 1, "no second terminal on the machine")
    }

    func testARemoteRolesPromptNamesTheHubAsItsMachineDoesAndTheHubsPromptNamesTheRole() throws {
        let h = try remoteHarness()
        // The machine's core calls the hub something else than the hub calls itself ("fake").
        h.core.update { core in
            let before = core.machineExec
            core.machineExec = { params in
                if (params["line"] as? String)?.contains("hc --json get") == true { return (0, "{\"parent\":\"lead-box~4f2a/t1\"}", "") }
                return before?(params) ?? (0, "", "")
            }
        }
        _ = try startRemote(h, try h.plan())
        let write = try XCTUnwrap(h.core.callsTo("machine.exec").first { ($0.params["line"] as? String)?.contains("cat >") == true })
        let prompt = String(decoding: try XCTUnwrap((write.params["input"] as? String).flatMap { Data(base64Encoded: $0) }), as: UTF8.self)
        XCTAssertTrue(prompt.contains("hc get lead-box~4f2a/t1"), prompt)
        XCTAssertFalse(prompt.contains("wooloo-crew --root"), prompt)
        XCTAssertTrue(prompt.contains("/home/ci/wooloo"), prompt)
        let lead = try XCTUnwrap(read(h.root + "/.herdr/prompts/fx-lead.txt"))
        XCTAssertTrue(lead.contains("Roles on other machines: fx-dev on build-box."), lead)
        XCTAssertTrue(lead.contains("wooloo-peer"), "the lead keeps the local messaging")
        // A crew with no placed role has none of it.
        let plain = try harness()
        _ = try plain.previewAndStart()
        XCTAssertFalse(try XCTUnwrap(read(plain.root + "/.herdr/prompts/fx-lead.txt")).contains("Roles on other machines"))
    }

    // MARK: Which core and session launched a role (#440 phase 4, H5 and H6)

    func testALaunchIsNotedBeforeTheRunAndTheRunSaysWhichCoreAndSessionSentIt() throws {
        let h = try remoteHarness()
        let file = h.common + "/" + CrewHosts.file
        let noted = Locked<CrewHosts?>(nil)
        h.core.update { $0.onCall = { method, params in
            if method == "terminal.run", params["on"] != nil { noted.withValue { $0 = CrewHostsStore.read(path: file) } }
        } }
        _ = try startRemote(h, try h.plan())
        XCTAssertEqual(noted.withValue { $0 }?.placement(on: "build-box"),
                       .init(role: "fx-dev", root: "/home/ci/wooloo", session: "crew-test", core: "core-of-build-box"))
        let labels = try XCTUnwrap(h.runs().last?.params["labels"] as? [String: String])
        XCTAssertEqual(labels["crew.hub.server"], h.core.coreID)
        XCTAssertEqual(labels["crew.hub.session"], "crew-test")
        let local = try XCTUnwrap(h.runs().first?.params["labels"] as? [String: String])
        XCTAssertFalse(local.keys.contains { $0.hasPrefix("crew.hub") })
    }

    func testAHostsFileThatBreaksDuringTheStartSendsNoRunAndMarksNoHub() throws {
        let h = try remoteHarness()
        let file = h.common + "/" + CrewHosts.file
        let plan = try h.plan()
        // The file breaks once the start has read it, as the lead's terminal is made.
        h.core.update { $0.onCall = { method, params in
            if method == "terminal.run", params["on"] == nil { try? "broken".write(toFile: file, atomically: true, encoding: .utf8) }
        } }
        XCTAssertThrowsError(try startRemote(h, plan)) {
            XCTAssertTrue($0.localizedDescription.contains("wooloo-crew-hosts.json cannot be read any more, so the start stopped"), $0.localizedDescription)
        }
        XCTAssertEqual(remoteRuns(h), 0)
        XCTAssertNil(h.labels("fx-lead")?["crew.remote"])
    }

    /// The file says the same, but the launch cannot be written in it: its folder takes no new file.
    func testALaunchThatCannotBeNotedSendsNoRunAndMarksNoHub() throws {
        let h = try remoteHarness()
        let plan = try h.plan(), common = h.common
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: common) }
        h.core.update { $0.onCall = { method, params in
            if method == "terminal.run", params["on"] == nil { try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: common) }
        } }
        XCTAssertThrowsError(try startRemote(h, plan)) {
            XCTAssertTrue($0.localizedDescription.contains("could not note which session starts it"), $0.localizedDescription)
        }
        XCTAssertEqual(remoteRuns(h), 0)
        XCTAssertNil(h.labels("fx-lead")?["crew.remote"])
    }

    func testAStartThatFailsAfterTheRunLeavesTheNote() throws {
        let h = try remoteHarness()
        h.core.update { $0.reportedCwd["build-box"] = "/home/ci" }
        XCTAssertThrowsError(try startRemote(h, try h.plan()))
        XCTAssertEqual(remoteRuns(h), 1)
        XCTAssertEqual(placement(h)?.session, "crew-test")
        XCTAssertEqual(placement(h)?.core, "core-of-build-box")
    }

    func testACoreWithNoIdStartsNoRoleOnAMachine() throws {
        let made = try remoteHarness()
        made.core.update { $0.coreID = "" }
        let connection = CoreConnection(transport: made.core.connect())
        try connection.open()
        defer { connection.close() }
        let h = Harness(root: made.root, connection: connection, core: made.core, cli: made.cli, runtime: made.runtime, tools: made.tools, gitCalls: made.gitCalls)
        let plan = try h.plan()
        XCTAssertEqual(plan.actions.map(\.action), ["create", "skip"])
        XCTAssertEqual(plan.warnings, ["the hub's herdr-core gave no id, so nothing would say that fx-dev is its role on build-box"])
        _ = try startRemote(h, plan)
        XCTAssertEqual(remoteRuns(h), 0)
        XCTAssertNil(h.labels("fx-lead")?["crew.remote"])
    }

    /// Another session (or another Mac with the checkout at the same path) launched the role, which is idle, and its `t1` is not this core's:
    /// the lead ended here and is started again, and nothing happens to the role.
    func testAnIdleRoleOfAnotherSessionIsNeitherDroppedNorStarted() throws {
        let cases: [(labels: [String: String], placed: String?, said: String)] = [
            (["crew.hub.server": "another-core", "crew.hub.session": "crew-test"], "crew-test", "fx-dev was started by another herdr-core (its session is called crew-test; "),
            (["crew.hub.server": "", "crew.hub.session": "a"], "crew-test", "fx-dev was started from session a; "),
            (Self.unsaid, "a", "fx-dev was started from session a; "),
        ]
        for (labels, placed, said) in cases {
            let h = try remoteStarted()
            let role = try XCTUnwrap(h.address("fx-dev"))
            h.screen("fx-dev", Self.emptyPrompt)
            relabel(h, role, labels)
            try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo", session: placed).encode()
                .write(toFile: h.common + "/" + CrewHosts.file, atomically: true, encoding: .utf8)
            _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
            let plan = try planAgain(h)
            XCTAssertEqual(plan.actions.map(\.action), ["resume", "skip"], said)
            XCTAssertTrue(plan.warnings.contains { $0.hasPrefix(said) }, "\(plan.warnings)")
            XCTAssertNil(plan.consents)
            _ = try startRemote(h, plan)
            XCTAssertEqual(h.terminals().first { $0.address == role }?.state, "live", said)
            XCTAssertEqual(remoteRuns(h), 1, said)
            XCTAssertEqual(h.sent("fx-dev").count, 1, "nothing is typed there")
            // With a hub that runs, nothing changes either.
            XCTAssertEqual(try planAgain(h).actions.map(\.action), ["running", "skip"], said)
        }
    }

    /// Another host with the same crew id launched the role that runs on the machine now, and its labels do not say so: the machine dropped
    /// them, or a build that has none launched it. This host launched the role there before, so its placement has the session and the core.
    func testAnIdleRoleOfAnotherCoreThatLostItsLabelsIsLeftAloneWhereThisOneLaunchedTheRoleBefore() throws {
        for labels in [[:], ["crew.hub.session": "crew-test"]] {
            let h = try remoteStarted()
            let ours = try XCTUnwrap(h.address("fx-dev"))
            let theirs = CoreTerminal(address: "build-box/t9", labels: [
                "crew.project": CrewPlanner.crewID(root: h.root), "herdr.space": "their-space", "herdr.tab": "theirs", "crew.tab": "fx-dev", "crew.kind": "claude",
                "crew.agent": "fx-dev", "crew.session": "44444444-4444-4444-8444-444444444444", "crew.hub": "t1", "crew.hub.core": "theirs"].merging(labels) { $1 })
            h.core.update { core in
                core.terminals.removeAll { $0.address == ours }
                core.terminals.append(theirs)
                core.facts["build-box/t9"] = ["pid": 1, "foreground": ["pid": 1, "argv": ["-bash"], "cwd": "/home/ci/wooloo"], "created_ms": 1]
            }
            XCTAssertEqual(placement(h)?.core, "core-of-build-box")
            let plan = try planAgain(h)
            XCTAssertEqual(plan.actions.map(\.action), ["running", "skip"])
            XCTAssertEqual(plan.steps, [], "nothing is done to the role")
            XCTAssertTrue(plan.warnings.contains { $0.hasPrefix("nothing says which session started fx-dev, and its hub t1 is not on this core") }, "\(plan.warnings)")
            _ = try startRemote(h, plan)
            XCTAssertEqual(h.terminals().first { $0.address == "build-box/t9" }?.state, "live")
            XCTAssertEqual(remoteRuns(h), 1)
            XCTAssertEqual(try revocation(h).replaceIfIdle, [])
        }
    }

    func testAPlacementThatChangesDuringTheStartIsNotNotedAndSendsNoRun() throws {
        for change in [try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/other"), CrewHosts()] {
            let h = try remoteHarness()
            let file = h.common + "/" + CrewHosts.file
            let plan = try h.plan()
            // The file is edited once the start has read it, as the lead's terminal is made.
            h.core.update { $0.onCall = { method, params in
                if method == "terminal.run", params["on"] == nil { try? change.encode().write(toFile: file, atomically: true, encoding: .utf8) }
            } }
            XCTAssertThrowsError(try startRemote(h, plan)) {
                XCTAssertTrue($0.localizedDescription.contains("where fx-dev runs was changed since the plan was read, so the start stopped"), $0.localizedDescription)
            }
            XCTAssertEqual(remoteRuns(h), 0)
            XCTAssertNil(h.labels("fx-lead")?["crew.remote"])
            XCTAssertEqual(CrewHostsStore.read(path: file), change, "the file is as it was edited")
        }
    }

    // MARK: The hosts file edited during a start (#440, for 4.2)

    /// What a person may do to the file while a start runs: another root, the role on another machine, on none, a hub, and half a file.
    private func edits() throws -> [(name: String, text: String?)] {
        let hub = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo").encode()
            .replacingOccurrences(of: "\"format\": 1,", with: "\"format\": 1,\n  \"hub\": \"fx-lead\",")
        XCTAssertEqual(CrewHosts.decode(Array(hub.utf8))?.hub, "fx-lead")
        return [("another root", try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/other").encode()),
         ("another machine", try CrewHosts().placing(role: "fx-dev", on: "other-box", root: "/home/ci/wooloo").encode()),
         ("the lead on a machine", try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo")
            .placing(role: "fx-lead", on: "other-box", root: "/home/ci/wooloo").encode()),
         ("a named hub", hub), ("no file", nil), ("half a file", "{\"format\":")]
    }

    func testAnEditBeforeTheFirstChangeStopsTheStartWithNothingEndedNorMade() throws {
        for old in OldRole.allCases {
            for (name, text) in try edits() {
                let (h, role, _) = try remoteWithoutHub(old)
                let plan = try planAgain(h)
                let before = h.terminals().map { "\($0.address) \($0.state)" }, runs = h.runs().count, kills = h.core.callsTo("terminal.kill").count
                // The last thing a start asks of a machine before its first change is what the role's place is like.
                h.core.update { [text] core in core.onCall = { method, params in
                    if method == "machine.exec", (params["line"] as? String)?.contains("hc --version") == true { self.edit(h, to: text) }
                } }
                XCTAssertThrowsError(try startRemote(h, plan), "\(old) \(name)") {
                    XCTAssertTrue($0.localizedDescription.contains(name == "half a file" ? "cannot be read any more, so the start stopped"
                                                                    : "was changed since the plan was read, so the start stopped"), $0.localizedDescription)
                }
                XCTAssertEqual(h.terminals().map { "\($0.address) \($0.state)" }, before, "\(old) \(name)")
                XCTAssertEqual(h.runs().count, runs, "\(old) \(name)")
                XCTAssertEqual(h.core.callsTo("terminal.kill").count, kills, "\(old) \(name)")
                XCTAssertEqual(h.terminals().first { $0.address == role }?.state, old == .ended ? "finished" : "live")
            }
        }
    }

    /// The file is edited as the new hub is made, which is after the first change: the old role is not ended, and its conversation goes on once the file is back.
    func testAnEditWhileTheHubIsMadeEndsNoRole() throws {
        for old in OldRole.allCases {
            for (name, text) in try edits() {
                let (h, role, session) = try remoteWithoutHub(old)
                let plan = try planAgain(h), kills = h.core.callsTo("terminal.kill").count
                let file = h.common + "/" + CrewHosts.file, was = try String(contentsOfFile: file, encoding: .utf8)
                h.core.update { [text] core in core.onCall = { method, params in
                    if method == "terminal.run", params["on"] == nil { self.edit(h, to: text) }
                } }
                XCTAssertThrowsError(try startRemote(h, plan), "\(old) \(name)") {
                    // The role is up where it was, on the hub that ended: only a Claude in front counts.
                    XCTAssertTrue($0.localizedDescription.hasSuffix(old == .idle ? ". Up now: fx-dev." : ". Up now: none."), "\(old) \(name): \($0.localizedDescription)")
                }
                XCTAssertEqual(h.core.callsTo("terminal.kill").count, kills, "\(old) \(name)")
                XCTAssertEqual(h.terminals().first { $0.address == role }?.state, old == .ended ? "finished" : "live", "\(old) \(name)")
                XCTAssertEqual(remoteRuns(h), 1, "\(old) \(name)")

                h.core.update { $0.onCall = nil }
                edit(h, to: was)
                _ = try startRemote(h, try planAgain(h))
                XCTAssertEqual(h.terminals().filter { $0.labels["crew.tab"] == "fx-dev" && $0.state == "live" }.map { $0.labels["crew.session"] }, [session], "\(old) \(name)")
                XCTAssertEqual(remoteRuns(h), 2, "\(old) \(name)")
            }
        }
    }

    /// Two roles on two machines: an edit about the first, once it is made or was left alone, does not stop what the plan says of the second.
    func testAnEditAboutARoleThatIsDoneWithDoesNotStopTheOther() throws {
        let h = try remoteHarness()
        let manifest = h.root + "/.herdr/crew.toml"
        let text = try String(contentsOfFile: manifest, encoding: .utf8)
        try (text + "\n[[roles]]\nname = \"fx-two\"\nprompt = \"Two.\"\n").write(toFile: manifest, atomically: true, encoding: .utf8)
        h.core.update { $0.keepsFinished = true; $0.machines.append(["name": "other-box", "state": "connected", "version": "0.1.23"]) }
        func hosts(_ root: String) throws -> String {
            try CrewHosts().placing(role: "fx-dev", on: "build-box", root: root).placing(role: "fx-two", on: "other-box", root: "/home/ci/wooloo").encode()
        }
        func live() -> [String] { h.terminals().filter { $0.state == "live" }.compactMap { $0.labels["crew.tab"] }.sorted() }
        let was = try hosts("/home/ci/wooloo"), other = try hosts("/srv/other")
        edit(h, to: was)

        // Made: its hub's name is read last.
        let plan = try h.plan()
        h.core.update { core in core.onCall = { method, params in
            if method == "machine.exec", params["on"] as? String == "build-box", (params["line"] as? String)?.contains("hc --json get") == true { self.edit(h, to: other) }
        } }
        _ = try startRemote(h, plan)
        XCTAssertEqual(live(), ["fx-dev", "fx-lead", "fx-two"])

        // Left alone: something is typed in its prompt.
        h.core.update { $0.onCall = nil }
        edit(h, to: was)
        let dev = try XCTUnwrap(liveAddress(h, "fx-dev")), two = try XCTUnwrap(liveAddress(h, "fx-two"))
        h.screen("fx-dev", Self.prompt(typed: "half a thought"))
        h.screen("fx-two", Self.emptyPrompt)
        _ = try h.connection.call("terminal.kill", ["terminal": XCTUnwrap(liveAddress(h, "fx-lead"))], as: CrewLauncher.Accepted.self)
        let again = try planAgain(h)
        h.core.update { core in core.onCall = { method, params in
            if method == "terminal.read", params["terminal"] as? String == dev { self.edit(h, to: other) }
        } }
        let reply = try startRemote(h, again)
        XCTAssertTrue(reply.warnings.contains { $0.hasPrefix("fx-dev: left alone") }, "\(reply.warnings)")
        XCTAssertEqual(liveAddress(h, "fx-dev"), dev)
        XCTAssertNotEqual(liveAddress(h, "fx-two"), two)
        XCTAssertEqual(live(), ["fx-dev", "fx-lead", "fx-two"])
    }

    /// What a stopped start says is up when the role's machine stops answering meanwhile: core refuses the read, does not answer it, or leaves the
    /// machine out of its list; and when another core launched what runs there. It changes with the last read before the hosts file is compared: earlier, only that role is given up.
    func testAStoppedStartSaysWhatItCannotTellOfAMachine() throws {
        let unread = ". Up now on this Mac: none. Whether fx-dev is up on build-box could not be read."
        let ways: [(name: String, says: String, change: (FakeCore) -> Void)] = [
            ("refused", unread, { $0.lostMachines = ["build-box"] }),
            ("hangs", unread, { $0.silentGets = ["build-box/t2"] }),
            ("unreachable", unread, { $0.unreachableMachines = ["build-box"] }),
            ("left out of the list only", ". Up now: fx-dev.", { $0.slowMachines = ["build-box"] }),
            ("gone", ". Up now: none.", { core in core.terminals.removeAll { $0.address == "build-box/t2" } }),
            ("another core's", ". Up now: none.", { core in
                if let index = core.terminals.firstIndex(where: { $0.address == "build-box/t2" }) { core.relabel(index, ["crew.hub.server": "another-core"]) }
            }),
        ]
        let other = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/other").encode()
        for (name, says, change) in ways {
            let (h, role, _) = try remoteWithoutHub(.idle)
            XCTAssertEqual(role, "build-box/t2")
            let plan = try planAgain(h)
            h.core.update { core in core.onCall = { [weak core] method, params in
                if method == "terminal.read", params["terminal"] as? String == role, let core { change(core); self.edit(h, to: other) }
            } }
            let began = Date()
            XCTAssertThrowsError(try startRemote(h, plan), name) {
                XCTAssertTrue($0.localizedDescription.hasSuffix(says), "\(name): \($0.localizedDescription)")
            }
            XCTAssertLessThan(Date().timeIntervalSince(began), 8, name)
        }
    }

    /// The machine did not answer when the plan was made either: its role was left alone, and a start that fails for another reason cannot tell of it.
    func testAStartThatFailsSaysThatAMachineWhichNeverAnsweredCouldNotBeRead() throws {
        for (down, says) in [(true, ". Up now on this Mac: none. Whether fx-dev is up on build-box could not be read."), (false, ". Up now: none.")] {
            let h = try remoteHarness()
            if down { h.core.update { $0.unreachableMachines = ["build-box"] } }
            let plan = try h.plan()
            h.core.update { $0.overrides["terminal.run"] = { _ in nil } }
            XCTAssertThrowsError(try startRemote(h, plan)) {
                XCTAssertTrue($0.localizedDescription.hasSuffix(says), $0.localizedDescription)
            }
        }
    }

    /// A broken file is not "no role runs on a machine": the plan and the start refuse, instead of starting here the conversation that runs there.
    func testAHostsFileThatCannotBeReadStopsThePlanAndTheStart() throws {
        let h = try remoteStarted()
        let file = h.common + "/" + CrewHosts.file, was = try String(contentsOfFile: file, encoding: .utf8)
        h.screen("fx-dev", Self.emptyPrompt)
        _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
        let plan = try planAgain(h)
        let before = h.terminals().map { "\($0.address) \($0.state)" }, runs = h.runs().count
        for broken in ["{\"format\":", "", String(repeating: " ", count: CrewHosts.maxFile + 1)] {
            edit(h, to: broken)
            XCTAssertThrowsError(try planAgain(h)) { XCTAssertEqual($0.localizedDescription, Self.unreadable) }
            XCTAssertThrowsError(try startRemote(h, plan)) { XCTAssertEqual($0.localizedDescription, Self.unreadable) }
        }
        XCTAssertEqual(h.terminals().map { "\($0.address) \($0.state)" }, before)
        XCTAssertEqual(h.runs().count, runs)
        edit(h, to: was)
        _ = try startRemote(h, try planAgain(h))
        XCTAssertEqual(h.terminals().filter { $0.labels["crew.tab"] == "fx-dev" && $0.state == "live" }.map { String($0.address.prefix(10)) }, ["build-box/"])
    }

    /// A role that runs on a machine where the file does not place it (it is gone, or names another machine) is not started a second time. Closing it
    /// there, or placing it there again, is the way on.
    func testARoleThatStillRunsWhereTheFileDoesNotPlaceItIsLeftAlone() throws {
        let moved = try CrewHosts().placing(role: "fx-dev", on: "other-box", root: "/home/ci/wooloo").encode()
        for (name, text) in [("no file", nil), ("another machine", moved)] as [(String, String?)] {
            for hubEnded in [true, false] {
                for placedAgain in [true, false] {
                    let what = "\(name), hub ended \(hubEnded), placed again \(placedAgain)"
                    let h = try remoteStarted()
                    h.core.update { $0.machines.append(["name": "other-box", "state": "connected", "version": "0.1.23"]) }
                    let was = try String(contentsOfFile: h.common + "/" + CrewHosts.file, encoding: .utf8)
                    let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
                    h.screen("fx-dev", Self.emptyPrompt)
                    if hubEnded { _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self) }
                    edit(h, to: text)
                    let plan = try planAgain(h)
                    let why = "build-box has a terminal that says it is fx-dev (build-box/t2) with the conversation that fx-dev would resume, and "
                    XCTAssertEqual(plan.actions.map(\.action), [hubEnded ? "resume" : "running", "skip"], what)
                    XCTAssertTrue(plan.warnings.contains { $0.hasPrefix(why) }, "\(what): \(plan.warnings)")
                    XCTAssertEqual(plan.actions.map(\.freshStartsIt), [nil, true], what)
                    _ = try startRemote(h, plan)
                    func live() -> [String] { h.terminals().filter { $0.labels["crew.tab"] == "fx-dev" && $0.state == "live" }.map(\.address) }
                    XCTAssertEqual(live(), ["build-box/t2"], what)

                    if placedAgain { edit(h, to: was) } else {
                        _ = try h.connection.call("terminal.kill", ["terminal": "build-box/t2"], as: CrewLauncher.Accepted.self)
                    }
                    _ = try startRemote(h, try planAgain(h))
                    let after = h.terminals().filter { $0.labels["crew.tab"] == "fx-dev" && $0.state == "live" }
                    XCTAssertEqual(after.map { $0.labels["crew.session"] }, [session], what)
                    let there = placedAgain ? "build-box" : name == "no file" ? nil : "other-box"
                    XCTAssertEqual(after.first.flatMap { CrewPlanner.machine(of: $0.address) }, there, what)
                }
            }
        }
    }

    /// Taken out of the crew while it runs on its machine, with a Bring Up meanwhile, and added again: the save looks at the roles that the crew had, so
    /// only the plan can notice the old terminal.
    func testARoleThatIsAddedAgainWhileItsOldTerminalRunsIsNotStartedASecondTime() throws {
        for place in ["this Mac", "the same machine", "another machine"] {
            for sameRecord in [true, false] {
                let what = "\(place), the same record \(sameRecord)"
                let h = try remoteStarted()
                h.core.update { $0.machines.append(["name": "other-box", "state": "connected", "version": "0.1.23"]) }
                h.screen("fx-dev", Self.emptyPrompt)
                let manifest = h.root + "/.herdr/crew.toml", sessions = h.common + "/" + CrewPlanSessions.file
                let text = try String(contentsOfFile: manifest, encoding: .utf8)
                let role = try XCTUnwrap(text.range(of: "[[roles]]", options: .backwards))
                XCTAssertTrue(text[role.lowerBound...].contains("name = \"fx-dev\""))
                try String(text[..<role.lowerBound]).write(toFile: manifest, atomically: true, encoding: .utf8)
                edit(h, to: nil)
                let without = try planAgain(h)
                XCTAssertEqual(without.actions.map(\.role), ["fx-lead"], what)
                _ = try startRemote(h, without)
                XCTAssertTrue(try String(contentsOfFile: sessions, encoding: .utf8).contains("fx-dev"), "the record of its conversation stays")
                if !sameRecord { try FileManager.default.removeItem(atPath: sessions) }

                try text.write(toFile: manifest, atomically: true, encoding: .utf8)
                let machine = place == "this Mac" ? nil : place == "the same machine" ? "build-box" : "other-box"
                if let machine { edit(h, to: try CrewHosts().placing(role: "fx-dev", on: machine, root: "/home/ci/wooloo").encode()) }
                let plan = try planAgain(h)
                let seen = "build-box has a terminal that says it is fx-dev (build-box/t2)"
                let action = machine == "build-box" ? "running" : sameRecord ? "skip" : "create"
                XCTAssertEqual(plan.actions.map(\.action), ["running", action], what)
                XCTAssertEqual(plan.warnings.filter { $0.hasPrefix(seen + " with the conversation") }.count, action == "skip" ? 1 : 0, "\(what): \(plan.warnings)")
                XCTAssertEqual(plan.warnings.filter { $0.hasPrefix(seen + ", and") }.count, action == "create" ? 1 : 0, "\(what): \(plan.warnings)")
                _ = try startRemote(h, plan)
                let live = h.terminals().filter { $0.labels["crew.tab"] == "fx-dev" && $0.state == "live" }
                XCTAssertEqual(live.first?.address, "build-box/t2", what)
                XCTAssertEqual(live.dropFirst().map { CrewPlanner.machine(of: $0.address) }, action == "create" ? [machine] : [], what)
                XCTAssertEqual(Set(live.map { $0.labels["crew.session"] }).count, live.count, "\(what): no conversation is open twice")
            }
        }
    }

    /// The conversation is what would be opened twice, whichever core the terminal names. A new one is the way out that needs nothing of the machine.
    func testARoleOfAnotherCoreThatNoFilePlacesKeepsItsConversationAndANewOneStarts() throws {
        let h = try remoteStarted()
        let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        relabel(h, "build-box/t2", ["crew.hub.server": "another-core"])
        edit(h, to: nil)
        XCTAssertEqual(try planAgain(h).actions.last?.action, "skip")
        XCTAssertEqual(try h.plan(freshRoles: ["fx-dev"]).actions.last?.action, "create")
        _ = try h.start(freshRoles: ["fx-dev"])
        let here = h.terminals().filter { $0.labels["crew.tab"] == "fx-dev" && !$0.address.contains("/") }
        XCTAssertEqual(here.count, 1)
        XCTAssertNotEqual(here.first?.labels["crew.session"], session)
        XCTAssertEqual(try planAgain(h).actions.map(\.action), ["running", "running"])
    }

    /// As tried on two real cores (#552): the machine copies every label of its own role, and changes the role, the conversation and the tab.
    func testARoleOfThisMacIsNotStartedInATerminalThatAMachineLabelsAsItsOwn() throws {
        let h = try remoteStarted()
        let manifest = h.root + "/.herdr/crew.toml"
        try (try String(contentsOfFile: manifest, encoding: .utf8) + "\n[[roles]]\nname = \"fx-two\"\nprompt = \"Two.\"\nstart_message = \"Begin.\"\n")
            .write(toFile: manifest, atomically: true, encoding: .utf8)
        let copied = try XCTUnwrap(h.labels("fx-dev"))
        let theirs = ["crew.tab": "fx-two", "crew.agent": "fx-two", "crew.session": "99999999-9999-4999-8999-999999999999"]
        for tab in ["forged-tab", try XCTUnwrap(copied["herdr.tab"]), try XCTUnwrap(h.labels("fx-lead")?["herdr.tab"])] {
            h.core.update { core in
                core.terminals.removeAll { $0.labels["crew.tab"] == "fx-two" }
                core.terminals.append(CoreTerminal(address: "build-box/t9", argv: ["/bin/zsh"], cwd: "/home/ci/wooloo",
                                                   labels: copied.merging(theirs) { $1 }.merging(["herdr.tab": tab]) { $1 }))
            }
            try? FileManager.default.removeItem(atPath: h.common + "/" + CrewPlanSessions.file)
            let plan = try planAgain(h)
            XCTAssertEqual(plan.actions.map(\.action), ["running", "running", "create"], "\(tab): \(plan.warnings)")
            XCTAssertTrue(plan.warnings.contains { $0.hasPrefix("build-box has a terminal that says it is fx-two (build-box/t9), and ") }, "\(plan.warnings)")
            let runs = remoteRuns(h)
            let reply = try startRemote(h, plan)
            XCTAssertEqual(h.core.lock.withLock { h.core.sent["build-box/t9"] ?? [] }, [], "nothing is typed on the machine")
            XCTAssertEqual(remoteRuns(h), runs, tab)
            let started = h.terminals().filter { $0.labels["crew.tab"] == "fx-two" && !$0.address.contains("/") }
            XCTAssertEqual(started.count, 1, tab)
            XCTAssertNotEqual(started.first?.labels["crew.session"], theirs["crew.session"], tab)
            XCTAssertEqual(reply.instances.filter { $0.role == "fx-two" }.map(\.address), started.map(\.address), tab)
        }
    }

    /// The four rows of the review of #552, through a whole start: the lead is closed, and what the machine says of its terminals keeps it from nothing.
    func testTheLeadStartsInItsOwnSpaceWhateverAMachineSaysOfItsTerminals() throws {
        for what in ["a second fx-dev", "the lead's tab", "the lead's agent", "another Space"] {
            let h = try remoteStarted()
            let dev = try XCTUnwrap(h.labels("fx-dev")), space = try XCTUnwrap(h.labels("fx-lead")?["herdr.space"])
            let tab = try XCTUnwrap(h.labels("fx-lead")?["herdr.tab"])
            h.screen("fx-dev", Self.emptyPrompt)
            switch what {
            case "a second fx-dev": h.core.update { $0.terminals.append(CoreTerminal(address: "build-box/t9", argv: ["/bin/zsh"], cwd: "/x", labels: dev)) }
            case "the lead's tab": relabel(h, "build-box/t2", ["herdr.tab": tab])
            case "the lead's agent": relabel(h, "build-box/t2", ["crew.agent": "fx-lead"])
            default: relabel(h, "build-box/t2", ["herdr.space": "theirs", "wooloo.space": "theirs"])
            }
            _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
            let plan = try planAgain(h)
            XCTAssertEqual(plan.actions.first?.action, "resume", "\(what): \(plan.warnings)")
            _ = try startRemote(h, plan)
            let lead = h.terminals().filter { $0.labels["crew.tab"] == "fx-lead" && $0.state == "live" }
            XCTAssertEqual(lead.map { $0.labels["herdr.space"] }, [space], what)
            XCTAssertEqual(lead.map { $0.labels["wooloo.space"] }, ["space-1"], what)
            XCTAssertFalse(lead.contains { $0.address.contains("/") }, what)
        }
    }

    /// The hub is not the board's writer, which only the file says. Broken, the terminals with the mark are the hub, and the writer's is not; one with
    /// no mark is known only from what was confirmed.
    func testARevokeWithAHostsFileThatCannotBeReadEndsOnlyTheHubThatIsNotTheWriter() throws {
        for (when, marked) in [("before it", true), ("before its preview", true), ("before it", false)] {
            let what = "\(when), marked \(marked)"
            let h = try remoteHarness()
            h.core.update { $0.keepsFinished = true }
            let manifest = h.root + "/.herdr/crew.toml"
            try (try String(contentsOfFile: manifest, encoding: .utf8) + "\n[[roles]]\nname = \"fx-two\"\nprompt = \"Two.\"\n")
                .write(toFile: manifest, atomically: true, encoding: .utf8)
            edit(h, to: try CrewHosts(hub: "fx-two").placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo").encode())
            _ = try startRemote(h, try h.plan())
            let writer = try XCTUnwrap(h.address("fx-lead")), hub = try XCTUnwrap(h.address("fx-two"))
            if !marked { relabel(h, hub, ["crew.remote": ""]) }
            if when == "before its preview" { edit(h, to: "{\"format\":") }
            let revocation = try revocation(h)
            XCTAssertEqual(revocation.hubs, [hub], what)
            edit(h, to: "{\"format\":")
            XCTAssertThrowsError(try revoke(h, confirmed: revocation.ends.confirmation), what) {
                XCTAssertTrue($0.localizedDescription.hasPrefix("Revoked: "), "\(what): \($0.localizedDescription)")
            }
            XCTAssertNil(h.terminals().first { $0.address == hub }, what)
            XCTAssertEqual(h.terminals().first { $0.address == writer }?.state, "live", what)
        }
    }

    /// With the file broken nothing notes whose the role is, and its hub's record goes: the Revoke says which role no Bring Up will take over.
    func testARevokeWithAHostsFileThatCannotBeReadNamesTheRoleThatNothingSaysTheSessionOf() throws {
        for unsaid in [true, false] {
            let h = try remoteStarted()
            h.screen("fx-dev", Self.emptyPrompt)
            if unsaid { relabel(h, "build-box/t2", Self.unsaid) }
            let revocation = try revocation(h)
            edit(h, to: "{\"format\":")
            XCTAssertThrowsError(try revoke(h, confirmed: revocation.ends.confirmation)) {
                XCTAssertEqual($0.localizedDescription.contains("Nothing on the terminal of fx-dev (build-box/t2) says which session started it. Unless "
                    + "wooloo-crew-hosts.json does, Bring Up will leave it alone: close it on its machine first."), unsaid, $0.localizedDescription)
            }
        }
    }

    /// A Revoke is there to cut access: it ends the hub it was confirmed for whenever the file broke, and starts nothing, since a role of a machine
    /// would start here. The next Bring Up, with the file fixed, does the rest.
    func testARevokeWithAHostsFileThatCannotBeReadEndsTheHubAndStartsNothing() throws {
        for when in ["before it", "while it reads", "before its preview"] {
            let h = try remoteStarted()
            let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
            let file = h.common + "/" + CrewHosts.file, was = try String(contentsOfFile: file, encoding: .utf8)
            h.screen("fx-dev", Self.emptyPrompt)
            if when == "before its preview" { edit(h, to: "{\"format\":") }
            let revocation = try revocation(h)
            if when == "before it" { edit(h, to: "{\"format\":") }
            if when == "while it reads" {
                h.core.update { core in core.onCall = { method, _ in if method == "machine.exec" { self.edit(h, to: "{\"format\":") } } }
            }
            let runs = h.runs().count
            XCTAssertThrowsError(try revoke(h, confirmed: revocation.ends.confirmation), when) {
                // Read while the file could be read, the preview has the role's name; else the mark alone told which terminal it is.
                XCTAssertTrue($0.localizedDescription.hasPrefix("Revoked: \(when == "before its preview" ? "the lead" : "fx-lead")'s terminal was ended"), "\(when): \($0.localizedDescription)")
                // One that breaks once the start has planned stops it at its next look at the file.
                let why = when == "while it reads" ? "wooloo-crew-hosts.json cannot be read any more, so the start stopped." : "\(Self.unreadable) Press Bring Up to finish."
                XCTAssertTrue($0.localizedDescription.contains("did not start again: \(why)"), "\(when): \($0.localizedDescription)")
            }
            XCTAssertNil(h.terminals().first { $0.address == "t1" }, when)
            XCTAssertEqual(h.runs().count, runs, when)
            XCTAssertEqual(h.terminals().first { $0.address == "build-box/t2" }?.state, "live", when)

            h.core.update { $0.onCall = nil }
            edit(h, to: was)
            _ = try startRemote(h, try planAgain(h))
            XCTAssertEqual(h.terminals().filter { $0.labels["crew.tab"] == "fx-dev" && $0.state == "live" }.map { $0.labels["crew.session"] }, [session], when)
        }
    }

    /// A restart makes no terminal, there or here, and so gives no machine access: only a role that runs in its own is restarted, and one that ended, or
    /// that is not placed there any more, gets nothing typed.
    func testARestartOfARoleOnAMachineMakesNoTerminal() throws {
        for when in ["running", "ended", "its terminal gone", "taken off"] {
            let h = try remoteHarness()
            h.tools.claudeVersion = { "2.1.69" }
            _ = try startRemote(h, try h.plan())
            h.tools.claudeVersion = { "2.1.70" }
            h.screen("fx-dev", Self.emptyPrompt)
            h.core.update { core in
                guard let index = core.terminals.firstIndex(where: { $0.address == "build-box/t2" }) else { return }
                let was = core.terminals[index]
                if when == "ended" { core.terminals[index] = CoreTerminal(address: was.address, argv: was.argv, cwd: was.cwd, labels: was.labels, state: "finished") }
                if when == "its terminal gone" { core.terminals.remove(at: index) }
            }
            if when == "taken off" { edit(h, to: CrewHosts().encode()) }
            let (runs, sent) = (h.runs().count, h.core.callsTo("terminal.send").count)
            let report = try h.restart(["fx-dev"]), restarts = when == "running"
            XCTAssertEqual(report.entries.contains { if case .restarted = $0.outcome { true } else { false } }, restarts, "\(when): \(report.lines)")
            XCTAssertEqual(h.runs().count, runs, when)
            XCTAssertEqual(h.core.callsTo("terminal.send").count, sent + (restarts ? 2 : 0), "\(when): only /exit and the resume, or nothing")
        }
    }

    /// A restart writes the hub's prompt again: it goes on saying which roles run on machines. With a file that cannot be read the hub is left as it is,
    /// with nothing typed, and a role whose prompt does not depend on the file restarts.
    func testARestartOfTheHubKeepsTheRolesOnMachinesInItsPrompt() throws {
        for (when, text, restarts, says) in [("as it was", nil, true, true), ("broken before", "{\"format\":", false, true), ("broken during the wait", "{\"format\":", true, true),
                                             ("no role placed any more", try CrewHosts().encode(), true, false)] as [(String, String?, Bool, Bool)] {
            let h = try remoteHarness()
            let manifest = h.root + "/.herdr/crew.toml"
            try (String(contentsOfFile: manifest, encoding: .utf8) + "\n[[roles]]\nname = \"fx-two\"\nprompt = \"Two.\"\n")
                .write(toFile: manifest, atomically: true, encoding: .utf8)
            h.tools.claudeVersion = { "2.1.69" }
            _ = try startRemote(h, try h.plan())
            h.tools.claudeVersion = { "2.1.70" }
            for role in ["fx-lead", "fx-two"] { h.screen(role, Self.emptyPrompt) }
            let prompt = h.root + "/.herdr/prompts/fx-lead.txt", other = h.root + "/.herdr/prompts/fx-two.txt"
            func machines(_ path: String) throws -> [String] {
                try String(contentsOfFile: path, encoding: .utf8).components(separatedBy: "\n").filter { $0.hasPrefix("Roles on other machines") }
            }
            let before = try machines(prompt)
            XCTAssertEqual(before.count, 1)
            XCTAssertTrue(before.first?.contains("fx-dev") == true, "\(before)")
            let sent = h.sent("fx-lead")
            if when == "broken during the wait" {
                h.core.update { core in core.onCall = { method, params in
                    if method == "terminal.send", (params["text"] as? String)?.hasPrefix("/exit") == true { self.edit(h, to: text) }
                } }
            } else if let text { edit(h, to: text) }
            let report = try h.restart(["fx-lead", "fx-two"])
            XCTAssertEqual(report.entries.map(\.outcome), [restarts ? .restarted(.init(parsing: "2.1.70")) : .leftAlone(Self.unreadable), .restarted(.init(parsing: "2.1.70"))], when)
            if !restarts { XCTAssertEqual(h.sent("fx-lead"), sent, when) }
            XCTAssertEqual(try machines(prompt), says ? before : [], when)
            XCTAssertEqual(try machines(other), [], when)
        }
    }

    /// A file edited by hand may place the hub on a machine, before the restart or while it waits: the hub runs here, so no machine is asked and its prompt
    /// is written here, with the roles that the file places elsewhere.
    func testARestartOfTheHubThatTheFilePlacesOnAMachineIsALocalOne() throws {
        for alone in [true, false] {
            for during in [false, true] {
                let what = "alone \(alone), during the wait \(during)"
                let h = try remoteHarness()
                h.tools.claudeVersion = { "2.1.69" }
                _ = try startRemote(h, try h.plan())
                h.tools.claudeVersion = { "2.1.70" }
                h.screen("fx-lead", Self.emptyPrompt)
                // As the real core does: it has no terminal with an empty name.
                h.core.update { core in core.machineExec = { params in
                    (params["line"] as? String)?.contains("hc --json get") == true ? (7, "", "not found") : (0, "", "")
                } }
                var hosts = try CrewHosts().placing(role: "fx-lead", on: "other-box", root: "/home/ci/wooloo")
                if !alone { hosts = try hosts.placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo") }
                hosts.hub = "fx-lead"
                let text = try hosts.encode()
                if during {
                    h.core.update { core in core.onCall = { method, params in
                        if method == "terminal.send", (params["text"] as? String)?.hasPrefix("/exit") == true { self.edit(h, to: text) }
                    } }
                } else { edit(h, to: text) }
                func asked() -> Int { h.core.callsTo("machine.exec").filter { $0.params["on"] != nil }.count }
                let before = asked(), prompt = h.root + "/.herdr/prompts/fx-lead.txt"
                let report = try h.restart(["fx-lead"])
                XCTAssertEqual(report.entries.map(\.outcome), [.restarted(.init(parsing: "2.1.70"))], what)
                XCTAssertEqual(asked(), before, "\(what): no machine is asked")
                let elsewhere = try String(contentsOfFile: prompt, encoding: .utf8).components(separatedBy: "\n").filter { $0.hasPrefix("Roles on other machines") }
                XCTAssertEqual(elsewhere.count, alone ? 0 : 1, what)
                XCTAssertEqual(elsewhere.first?.contains("fx-dev"), alone ? nil : true, what)
                XCTAssertNotEqual(elsewhere.first?.contains("other-box"), true, what)
            }
        }
    }

    /// A confirmation is good for the crew and the core it was made for, whatever the hosts file says.
    func testARevokeWithTheConfirmationOfAnotherCrewOrCoreEndsNothing() throws {
        for broken in [false, true] {
            let h = try remoteStarted()
            let terminals = try CrewPlanTerminal.known(on: h.connection), crew = CrewPlanner.crewID(root: h.root), core = h.core.coreID
            if broken { edit(h, to: "{\"format\":") }
            let others = [CrewRevokeEnds(terminals: terminals, crew: crew, hubRole: "fx-lead", core: "another-core").confirmation,
                          CrewRevokeEnds(terminals: terminals, crew: "another-crew", hubRole: "fx-lead", core: core).confirmation, "", "x", nil]
            for confirmed in others {
                XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
                    XCTAssertEqual($0.localizedDescription, "A Revoke needs your confirmation of what it will do: nothing was changed. Preview it again and confirm it.")
                }
            }
            XCTAssertEqual(h.core.callsTo("terminal.kill").count, 0)
        }
    }

    /// The one moment left, between the end of the old terminal and the run of the new one: the conversation is kept beyond both.
    func testAnEditBetweenTheEndOfTheOldTerminalAndTheNewOneLosesNoConversation() throws {
        for old in [OldRole.idle, .atItsShell] {
            let (h, role, session) = try remoteWithoutHub(old)
            // As when keeping it at its launch failed.
            try FileManager.default.removeItem(atPath: h.common + "/" + CrewPlanSessions.file)
            let file = h.common + "/" + CrewHosts.file, was = try String(contentsOfFile: file, encoding: .utf8)
            let other = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/other").encode()
            let plan = try planAgain(h)
            h.core.update { core in core.onCall = { method, params in
                if method == "terminal.kill", params["terminal"] as? String == role { self.edit(h, to: other) }
            } }
            XCTAssertThrowsError(try startRemote(h, plan)) {
                XCTAssertTrue($0.localizedDescription.contains("where fx-dev runs was changed since the plan was read, so the start stopped"), $0.localizedDescription)
            }
            XCTAssertNil(h.terminals().first { $0.address == role })
            XCTAssertEqual(remoteRuns(h), 1)

            h.core.update { $0.onCall = nil }
            edit(h, to: was)
            _ = try startRemote(h, try planAgain(h))
            XCTAssertEqual(h.terminals().first { $0.labels["crew.tab"] == "fx-dev" && $0.state == "live" }?.labels["crew.session"], session)
        }
    }

    /// A role that is resumed in the tab it has on its machine, whose hub runs: no tab is made, and nothing is typed there after an edit.
    func testAnEditStopsARoleThatWouldResumeInTheTabItHas() throws {
        for (name, text) in try edits() {
            let h = try remoteStarted()
            let role = try XCTUnwrap(h.address("fx-dev"))
            h.core.update { core in
                let pid = core.facts[role]?["pid"] ?? 1
                core.facts[role]?["foreground"] = ["pid": pid, "argv": ["-bash"], "cwd": "/home/ci/wooloo"]
                core.facts[role]?["status"] = nil
            }
            let plan = try planAgain(h)
            XCTAssertEqual(plan.actions.map(\.action), ["running", "resume"], "\(plan.warnings)")
            let sent = h.sent("fx-dev")
            h.core.update { [text] core in core.onCall = { method, _ in if method == "terminal.list" { self.edit(h, to: text) } } }
            XCTAssertThrowsError(try startRemote(h, plan), name)
            XCTAssertEqual(h.sent("fx-dev"), sent, name)
            XCTAssertEqual(h.terminals().first { $0.address == role }?.state, "live", name)
        }
    }

    /// Once the role runs, an edit is one made after the start.
    func testAnEditAfterTheRoleIsMadeStopsNothing() throws {
        let (h, _, session) = try remoteWithoutHub(.idle)
        let plan = try planAgain(h)
        let other = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/srv/other").encode()
        h.core.update { core in core.onCall = { method, params in
            if method == "machine.exec", (params["line"] as? String)?.contains("hc --json get") == true { self.edit(h, to: other) }
        } }
        XCTAssertEqual(try startRemote(h, plan).warnings, [])
        XCTAssertEqual(h.terminals().first { $0.labels["crew.tab"] == "fx-dev" && $0.state == "live" }?.labels["crew.session"], session)
    }

    /// Whoever can type in the hub can edit these files, so a change of theirs keeps no hub alive. The crew does not start with them, here or on a machine.
    func testARevokeWhoseFilesChangedSinceItWasConfirmedEndsTheHubAndStartsNothing() throws {
        let manifest = "the manifest"
        for (name, text) in try edits() + [(manifest, nil)] {
            for when in ["before it", "during it"] where when == "before it" || name == "another root" || name == "half a file" {
                let what = "\(name), \(when)"
                let h = try remoteStarted()
                h.screen("fx-dev", Self.emptyPrompt)
                let revocation = try revocation(h), runs = h.runs().count
                if name == manifest {
                    let file = h.root + "/.herdr/crew.toml"
                    try (String(contentsOfFile: file, encoding: .utf8) + "\n[[roles]]\nname = \"fx-two\"\nprompt = \"Two.\"\n").write(toFile: file, atomically: true, encoding: .utf8)
                } else if when == "before it" { edit(h, to: text) } else {
                    h.core.update { core in core.onCall = { method, _ in if method == "terminal.kill" { self.edit(h, to: text) } } }
                }
                XCTAssertThrowsError(try revoke(h, confirmed: revocation.ends.confirmation), what) {
                    let said = $0.localizedDescription
                    XCTAssertTrue(said.hasPrefix("Revoked: fx-lead's terminal was ended"), "\(what): \(said)")
                    let why = name == "half a file" ? Self.unreadable : "\(name == manifest ? CrewManifest.file : CrewHosts.file) was changed since you confirmed the Revoke."
                    XCTAssertTrue(said.contains("The crew did not start again: \(why) Press Bring Up to finish."), "\(what): \(said)")
                }
                XCTAssertNil(h.terminals().first { $0.address == "t1" }, what)
                XCTAssertEqual(h.runs().count, runs, what)
                XCTAssertEqual(h.terminals().first { $0.address == "build-box/t2" }?.state, "live", what)
            }
        }
    }

    /// Every terminal is made before any agent starts, so when the hub's shell stops the start, the role's terminal is on the machine already
    /// and the note tells of it.
    func testAHubWhoseShellAsksForAKeyLeavesTheRolesTerminalThatTheNoteTellsOf() throws {
        let h = try remoteHarness()
        let plan = try h.plan()
        h.tools.timing.shellWait = 0.2
        h.core.update { $0.startupPhases = [.asksForKey] }
        XCTAssertThrowsError(try startRemote(h, plan)) {
            XCTAssertTrue($0.localizedDescription.contains("could not start fx-lead: the shell in t1 is asking something"), $0.localizedDescription)
        }
        XCTAssertEqual(remoteRuns(h), 1)
        XCTAssertEqual(placement(h)?.session, "crew-test")
        XCTAssertEqual(h.labels("fx-dev")?["crew.hub.session"], "crew-test")

        h.core.update { core in
            core.pressKey("n", in: "t1")
            core.pressKey("n", in: "build-box/t2")
        }
        _ = try startRemote(h, try planAgain(h))
        XCTAssertEqual(remoteRuns(h), 1, "the terminal that is there is used")
        for role in ["fx-lead", "fx-dev"] { try assertStartedNew(h, role) }
    }

    /// The note comes before the run and the wait for the shell after it: what it tells of is the terminal that is there, with this core's
    /// labels. So the next start uses that terminal, and another session leaves it alone.
    func testAShellOnTheMachineThatAsksForAKeyLeavesATerminalThatTheNextStartUses() throws {
        let h = try remoteHarness()
        let plan = try h.plan()
        h.tools.timing.shellWait = 0.2
        h.core.update { core in
            core.onCall = { [unowned core] method, params in
                if method == "terminal.run", params["on"] != nil { core.startupPhases = [.asksForKey] }
            }
        }
        XCTAssertThrowsError(try startRemote(h, plan)) {
            XCTAssertTrue($0.localizedDescription.contains("could not start fx-dev: the shell in build-box/t2 is asking something"), $0.localizedDescription)
        }
        XCTAssertEqual(remoteRuns(h), 1)
        XCTAssertEqual(h.sent("fx-dev"), [])
        XCTAssertEqual(placement(h)?.session, "crew-test")
        XCTAssertEqual(placement(h)?.core, "core-of-build-box")
        XCTAssertEqual(h.labels("fx-dev")?["crew.hub.session"], "crew-test")
        XCTAssertNotNil(h.labels("fx-dev")?["crew.hub.server"])

        // As another session sees it, whose core has another id: a terminal with no Claude yet is not its to use either.
        let ours = try XCTUnwrap(h.labels("fx-dev")?["crew.hub.server"])
        relabel(h, "build-box/t2", ["crew.hub.server": "another-core"])
        let elsewhere = try planAgain(h)
        XCTAssertEqual(elsewhere.actions.map { [$0.role, $0.action] }, [["fx-lead", "running"], ["fx-dev", "skip"]], "\(elsewhere.warnings)")
        relabel(h, "build-box/t2", ["crew.hub.server": ours])

        h.core.update { core in
            core.onCall = nil
            core.pressKey("n", in: "build-box/t2")
        }
        _ = try startRemote(h, try planAgain(h))
        XCTAssertEqual(remoteRuns(h), 1, "the terminal that is there is used")
        try assertStartedNew(h, "fx-dev")
        XCTAssertEqual(h.core.lock.withLock { h.core.keysTyped }, ["n"])
        XCTAssertEqual(placement(h)?.session, "crew-test")
    }

    func testARoleThatNamesNoSessionIsReplacedOnlyWhileTheRecordOfItsHubIsHere() throws {
        for kept in [true, false] {
            let h = try remoteStarted()
            let role = try XCTUnwrap(h.address("fx-dev"))
            h.screen("fx-dev", Self.emptyPrompt)
            relabel(h, role, Self.unsaid)
            try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo").encode()
                .write(toFile: h.common + "/" + CrewHosts.file, atomically: true, encoding: .utf8)
            _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
            if !kept { _ = try h.connection.call("terminal.rm", ["terminal": "t1"], as: CrewLauncher.Accepted.self) }
            let plan = try planAgain(h)
            XCTAssertEqual(plan.actions.map(\.action), ["resume", kept ? "resume" : "skip"], "\(plan.warnings)")
            let reply = try startRemote(h, plan)
            XCTAssertEqual(h.terminals().contains { $0.address == role }, !kept, "\(reply.warnings)")
            XCTAssertEqual(remoteRuns(h), kept ? 2 : 1)
            XCTAssertEqual(placement(h)?.session, kept ? "crew-test" : nil)
        }
    }

    func testARoleThatAnotherCoreTookBetweenThePlanAndItsDropIsGivenUp() throws {
        let h = try remoteStarted()
        let role = try XCTUnwrap(h.address("fx-dev"))
        h.screen("fx-dev", Self.emptyPrompt)
        _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
        let plan = try planAgain(h)
        h.core.update { core in
            core.onCall = { method, params in
                guard method == "terminal.run", params["on"] == nil, let index = core.terminals.firstIndex(where: { $0.address == role }) else { return }
                core.relabel(index, ["crew.hub.server": "another-core"])
            }
        }
        let reply = try startRemote(h, plan)
        XCTAssertTrue(reply.warnings.contains { $0.hasPrefix("fx-dev: left alone: it changed since the plan was read") }, "\(reply.warnings)")
        XCTAssertEqual(h.terminals().first { $0.address == role }?.state, "live")
        XCTAssertEqual(remoteRuns(h), 1)
    }

    /// Another Mac's roles on the machine: beside another role of that core nothing is started, and its terminals do not decide where this crew's go.
    func testNothingIsStartedBesideARoleOfAnotherCoreNorIsItCountedAsThisCrews() throws {
        for (tab, order) in [("fx-old", 0), ("fx-dev", 0), ("fx-dev", 1)] {
            let h = tab == "fx-old" ? try remoteHarness() : try remoteStarted()
            let theirs = CoreTerminal(address: "build-box/t9", labels: [
                "crew.project": CrewPlanner.crewID(root: h.root), "herdr.space": "their-space", "herdr.tab": "theirs", "crew.tab": tab, "crew.kind": "claude",
                "crew.agent": tab, "wooloo.space": "their-app-space", "crew.hub": "t1", "crew.hub.server": "another-core"])
            h.core.update { core in
                if order == 0 { core.terminals.insert(theirs, at: 0) } else { core.terminals.append(theirs) }
                core.facts["build-box/t9"] = ["pid": 1, "foreground": ["pid": 8, "argv": ["claude"], "cwd": "/home/ci/wooloo"], "created_ms": 1]
            }
            let before = remoteRuns(h)
            let plan = try h.plan()
            XCTAssertEqual(plan.actions.map(\.action), [tab == "fx-old" ? "create" : "running", "skip"])
            let said = tab == "fx-old" ? "fx-dev: build-box still runs fx-old, another role of this crew; stop it first"
                : "fx-dev was started by another herdr-core (it may be on another Mac), so its role is left as it is. "
                    + "Bring it up from the wooloo that started it, or stop it on build-box"
            XCTAssertEqual(plan.warnings, [said])
            _ = try startRemote(h, plan)
            XCTAssertEqual(remoteRuns(h), before)
            XCTAssertEqual(h.labels("fx-lead")?["wooloo.space"], "space-1")
            XCTAssertNotEqual(h.labels("fx-lead")?["herdr.space"], "their-space")
        }
    }

    func testAMachineWithAnotherCoreStartsAndReplacesNothingUntilTheRoleIsPlacedAgain() throws {
        for id: Any in ["another-core", NSNull()] {
            for listed in [true, false] {
                let h = try remoteStarted()
                let role = try XCTUnwrap(h.address("fx-dev"))
                h.screen("fx-dev", Self.emptyPrompt)
                h.core.update { core in
                    core.machines = [["name": "build-box", "state": "connected", "version": "0.1.23", "id": id]]
                    if !listed { core.terminals.removeAll { $0.address == role } }
                }
                _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
                let plan = try planAgain(h)
                XCTAssertEqual(plan.actions.map(\.action), ["resume", "skip"])
                XCTAssertTrue(plan.warnings.contains { $0.hasPrefix("fx-dev was started on another machine that was called build-box; ") }, "\(plan.warnings)")
                _ = try startRemote(h, plan)
                XCTAssertEqual(remoteRuns(h), 1)
                guard !listed, id is String else { continue }
                try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo").encode()
                    .write(toFile: h.common + "/" + CrewHosts.file, atomically: true, encoding: .utf8)
                _ = try startRemote(h, try planAgain(h))
                XCTAssertEqual(remoteRuns(h), 2)
                XCTAssertEqual(placement(h)?.core, "another-core")
            }
        }
    }

    func testAPlacementOfAnotherSessionStartsHereOnceItsMachineSaysThatItIsStopped() throws {
        for (core, starts) in [("core-of-build-box", true), ("another-core", false), (nil, false)] as [(String?, Bool)] {
            let h = try remoteHarness()
            try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo", session: "a", core: core).encode()
                .write(toFile: h.common + "/" + CrewHosts.file, atomically: true, encoding: .utf8)
            let plan = try h.plan()
            XCTAssertEqual(plan.actions.map(\.action), ["create", starts ? "create" : "skip"])
            if core == nil { XCTAssertEqual(h.core.callsTo("machine.exec").count, 0, "no answer could release it") }
            _ = try startRemote(h, plan)
            XCTAssertEqual(remoteRuns(h), starts ? 1 : 0)
            XCTAssertEqual(placement(h)?.session, starts ? "crew-test" : "a")
        }
    }

    func testARevokeLeavesTheRoleOfAnotherCoreAndDoesNotSayThatItReplacesIt() throws {
        let h = try remoteStarted()
        let role = try XCTUnwrap(h.address("fx-dev"))
        h.screen("fx-dev", Self.emptyPrompt)
        relabel(h, role, ["crew.hub.server": "another-core"])
        let revocation = try revocation(h)
        XCTAssertEqual(revocation.hubs, ["t1"])
        XCTAssertEqual(revocation.replaceIfIdle, [])
        let reply = try revoke(h, confirmed: revocation.ends.confirmation)
        XCTAssertTrue(reply.warnings.contains { $0.hasPrefix("fx-dev was started by another herdr-core") }, "\(reply.warnings)")
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertEqual(h.terminals().first { $0.address == role }?.state, "live")
        XCTAssertEqual(remoteRuns(h), 1)
    }

    /// A Revoke removes the record that tells whose the role is, so what the person confirmed is noted before.
    func testARevokeReplacesARoleThatNamesNoSessionAndWhoseHubIsHere() throws {
        let h = try remoteStarted()
        let role = try XCTUnwrap(h.address("fx-dev"))
        h.screen("fx-dev", Self.emptyPrompt)
        relabel(h, role, Self.unsaid)
        try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo").encode()
            .write(toFile: h.common + "/" + CrewHosts.file, atomically: true, encoding: .utf8)
        let revocation = try revocation(h)
        XCTAssertEqual(revocation.replaceIfIdle.map(\.address), [role])
        _ = try revoke(h, confirmed: revocation.ends.confirmation)
        XCTAssertNil(h.terminals().first { $0.address == role })
        XCTAssertEqual(remoteRuns(h), 2)
        XCTAssertEqual(placement(h)?.core, "core-of-build-box")
    }
}

/// A Revoke: the hub and the roles it launched end, and the crew starts again.
final class CrewLauncherRevokeTests: CrewLauncherTestCase {
    // MARK: A tab on a machine where a stopped start launched no agent (#540)

    /// A first start that the shell of the machine, or of the hub, stopped: the tab is on the machine, and no agent was launched in it.
    private func remoteStopped(byTheHub hub: Bool = false) throws -> Harness {
        let h = try remoteHarness()
        let (plan, wait) = (try h.plan(), h.tools.timing.shellWait)
        h.tools.timing.shellWait = 0.2
        h.core.update { core in
            core.keepsFinished = true
            core.onCall = { [unowned core] method, params in
                if method == "terminal.run", hub || params["on"] != nil { core.startupPhases = [.asksForKey] }
            }
        }
        XCTAssertThrowsError(try startRemote(h, plan)) { XCTAssertTrue($0.localizedDescription.contains("is asking something"), $0.localizedDescription) }
        h.tools.timing.shellWait = wait
        h.core.update { core in core.onCall = nil; core.startupPhases = [] }
        XCTAssertNotNil(h.labels("fx-dev"))
        XCTAssertNil(h.labels("fx-dev")?["crew.agent"])
        return h
    }

    private func answer(_ h: Harness) { h.core.update { core in for address in ["t1", "build-box/t2"] { core.pressKey("n", in: address) } } }

    private func closeTheHub(_ h: Harness) throws {
        _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
    }

    private func newLines(_ h: Harness) -> [String] {
        liveAddress(h, "fx-dev").map { address in h.core.lock.withLock { h.core.sent[address] ?? [] } }?.filter { $0.hasPrefix("claude ") } ?? []
    }

    func testATabWhereNoAgentWasLaunchedIsReplacedWhenItsHubIsGone() throws {
        for byTheHub in [false, true] {
            let h = try remoteStopped(byTheHub: byTheHub)
            let provisional = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
            try closeTheHub(h)
            answer(h)
            let plan = try planAgain(h)
            // What the tab was labelled with is no conversation: none is recorded as it ends, or a later start would resume nothing.
            let recorded = Locked<[String?]>([])
            let sessions = h.common + "/" + CrewPlanSessions.file
            h.core.update { $0.onCall = { method, params in
                if method == "terminal.rm", params["terminal"] as? String == "build-box/t2" {
                    recorded.withValue { $0.append(CrewPlanSessions.read(path: sessions)["fx-dev"]?.session) }
                }
            } }
            XCTAssertEqual(plan.actions.last?.action, "create", "\(plan.warnings)")
            XCTAssertTrue(plan.steps?.contains { $0.hasPrefix("replace fx-dev on build-box (build-box/t2): ") && $0.hasSuffix("; start a new conversation") } == true,
                          "\(plan.steps ?? [])")
            let reply = try startRemote(h, plan)
            XCTAssertEqual(recorded.withValue { $0 }, [nil])
            XCTAssertFalse(reply.warnings.contains { $0.contains("fx-dev") }, "\(reply.warnings)")
            XCTAssertNil(h.terminals().first { $0.address == "build-box/t2" })
            XCTAssertEqual(remoteRuns(h), 2)
            let lines = newLines(h)
            XCTAssertEqual(lines.count, 1, "\(lines)")
            XCTAssertTrue(lines.first?.hasPrefix("claude --session-id ") == true && lines.first?.hasSuffix(Self.firstMessage) == true, "\(lines)")
            XCTAssertFalse(lines.joined().contains(provisional))
        }
    }

    /// Someone uses its shell, or it still asks: left alone with the reason, and replaced once it is free.
    func testATabWhereNoAgentWasLaunchedIsLeftAloneWhileItsShellIsInUse() throws {
        for (why, use) in [("its shell is asking something and waits for a key", { _ in }),
                           ("`vim` (pid 77) runs in its terminal", { core in core.pressKey("n", in: "build-box/t2"); core.occupants["build-box/t2"] = ["77 vim"] })]
            as [(String, (FakeCore) -> Void)] {
            let h = try remoteStopped()
            try closeTheHub(h)
            h.core.update(use)
            let reply = try startRemote(h, try planAgain(h))
            XCTAssertTrue(reply.warnings.contains("fx-dev: left alone: \(why); Bring Up replaces it when it is safe"), "\(reply.warnings)")
            XCTAssertEqual(h.terminals().first { $0.address == "build-box/t2" }?.state, "live")
            XCTAssertEqual(remoteRuns(h), 1)
            XCTAssertEqual(newLines(h), [])

            h.core.update { core in core.pressKey("n", in: "build-box/t2"); core.occupants = [:] }
            _ = try startRemote(h, try planAgain(h))
            XCTAssertEqual(remoteRuns(h), 2)
            XCTAssertEqual(newLines(h).count, 1)
        }
    }

    /// Between the plan and the drop a conversation begins in the tab, or another core takes it: neither is what the plan read.
    func testATabWhereNoAgentWasLaunchedThatChangesAfterThePlanIsGivenUp() throws {
        for change in [["crew.agent": "fx-dev", "crew.session": "33333333-3333-4333-8333-333333333333"], ["crew.hub.server": "another-core"]] {
            let h = try remoteStopped()
            try closeTheHub(h)
            answer(h)
            let plan = try planAgain(h)
            XCTAssertEqual(plan.actions.last?.action, "create", "\(plan.warnings)")
            h.core.update { core in
                core.onCall = { method, params in
                    guard method == "terminal.run", params["on"] == nil,
                          let index = core.terminals.firstIndex(where: { $0.address == "build-box/t2" }) else { return }
                    core.relabel(index, change)
                }
            }
            let reply = try startRemote(h, plan)
            XCTAssertTrue(reply.warnings.contains("fx-dev: left alone: it changed since the plan was read; Bring Up replaces it when it is safe"), "\(reply.warnings)")
            XCTAssertEqual(h.terminals().first { $0.address == "build-box/t2" }?.state, "live")
            XCTAssertEqual(remoteRuns(h), 1)
        }
    }

    func testATabOfAnotherCoreWhereNoAgentWasLaunchedIsLeftAlone() throws {
        let h = try remoteStopped()
        relabel(h, "build-box/t2", ["crew.hub.server": "another-core"])
        XCTAssertEqual(try revocation(h).replaceIfIdle, [])
        try closeTheHub(h)
        answer(h)
        let plan = try planAgain(h)
        XCTAssertEqual(plan.actions.last?.action, "skip")
        XCTAssertFalse(plan.steps?.contains { $0.hasPrefix("replace ") } == true)
        let reply = try startRemote(h, plan)
        XCTAssertTrue(reply.warnings.contains { $0.hasPrefix("fx-dev was started by another herdr-core") }, "\(reply.warnings)")
        XCTAssertEqual(h.terminals().first { $0.address == "build-box/t2" }?.state, "live")
        XCTAssertEqual(remoteRuns(h), 1)
    }

    func testARevokeSaysThatATabWhereNoAgentWasLaunchedGetsANewConversationAndDoesIt() throws {
        let h = try remoteStopped()
        let provisional = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        answer(h)
        let revocation = try revocation(h)
        XCTAssertEqual(revocation.replaceIfIdle, [.init(role: "fx-dev", machine: "build-box", address: "build-box/t2", session: nil)])
        XCTAssertTrue(revocation.lines.contains("replace if idle fx-dev on build-box (build-box/t2): start a new conversation"), "\(revocation.lines)")
        XCTAssertFalse(revocation.lines.joined().contains(provisional))
        let reply = try revoke(h, confirmed: revocation.ends.confirmation)
        XCTAssertEqual(reply.warnings.filter { $0.contains("fx-dev") }, ["fx-dev was started again on build-box, which has access to fx-lead's new terminal."])
        XCTAssertNil(h.terminals().first { $0.address == "build-box/t2" })
        XCTAssertEqual(remoteRuns(h), 2)
        XCTAssertEqual(newLines(h).count, 1)
        XCTAssertTrue(newLines(h).first?.hasSuffix(Self.firstMessage) == true, "\(newLines(h))")
    }

    // MARK: A Revoke waits for no machine and no file refuses it (H9)

    func testARevokeEndsTheHubBeforeItAsksAnythingOfAMachine() throws {
        let h = try remoteStarted()
        h.screen("fx-dev", Self.emptyPrompt)
        let ends = try CrewLauncher.revokeEnds(root: h.root, session: "crew-test", on: h.connection, host: h.tools.host).ends
        let before = h.core.lock.withLock { h.core.calls.count }
        _ = try revoke(h, confirmed: ends.confirmation)
        let calls = h.core.lock.withLock { Array(h.core.calls.dropFirst(before)) }
        let removed = try XCTUnwrap(calls.firstIndex { $0.method == "terminal.rm" && $0.params["terminal"] as? String == "t1" })
        XCTAssertEqual(calls.prefix(removed + 1).map(\.method), ["terminal.get", "terminal.kill", "terminal.rm"])
    }

    /// What `CrewLauncher.revokeEnds` reads is on this Mac too.
    func testWhatARevokeEndsIsKnownWithoutAskingAMachine() throws {
        let h = try remoteStarted()
        let before = h.core.lock.withLock { h.core.calls.count }
        let (ends, says) = try CrewLauncher.revokeEnds(root: h.root, session: "crew-test", on: h.connection, host: h.tools.host)
        XCTAssertEqual(h.core.lock.withLock { h.core.calls.dropFirst(before).map(\.method) }, ["events.subscribe"])
        XCTAssertEqual(ends.hubs.map(\.address), ["t1"])
        XCTAssertEqual(says, ["fx-dev is still placed on build-box, so it gets access to fx-lead's new terminal. To keep build-box out, take fx-dev off it first."])
    }

    /// A machine that relabels its own terminal between the preview and the confirmation used to refuse the Revoke.
    func testARevokeIsNotRefusedForWhatAMachineSaysAndTheDifferenceIsTold() throws {
        let h = try remoteStarted()
        h.screen("fx-dev", Self.emptyPrompt)
        let revocation = try revocation(h), other = "99999999-9999-4999-8999-999999999999"
        relabel(h, "build-box/t2", ["crew.session": other])
        let reply = try revoke(h, confirmed: revocation.ends.confirmation, expected: revocation.replaceIfIdle)
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertNil(h.terminals().first { $0.address == "build-box/t2" })
        XCTAssertTrue(reply.warnings.contains { $0.hasPrefix("fx-dev on build-box is replaced (build-box/t2, ") && $0.hasSuffix("although that is not what was confirmed") },
                      "\(reply.warnings)")
    }

    func testARevokeSaysWhichMachineHasAccessAgainAndWhichRoleWasLeftWithoutIt() throws {
        for idle in [true, false] {
            let h = try remoteStarted()
            let old = try XCTUnwrap(h.address("fx-dev"))
            if idle { h.screen("fx-dev", Self.emptyPrompt) } else { h.core.update { $0.facts[old]?["status"] = ["app": "claude-code", "state": "working"] } }
            let revocation = try revocation(h)
            let reply = try revoke(h, confirmed: revocation.ends.confirmation, expected: revocation.replaceIfIdle)
            let again = "fx-dev was started again on build-box, which has access to fx-lead's new terminal."
            let left = "fx-dev was left alone on build-box: it still calls fx-lead's terminal that was ended, and has no access to the new one."
            XCTAssertEqual(reply.warnings.contains(again), idle, "\(reply.warnings)")
            XCTAssertEqual(reply.warnings.contains(left), !idle, "\(reply.warnings)")
            XCTAssertFalse(reply.warnings.contains { $0.hasSuffix("although that is not what was confirmed") }, "\(reply.warnings)")
        }
    }

    func testARevokeThatDoesNotStartAgainMakesNoTerminal() throws {
        let h = try remoteStarted()
        h.screen("fx-dev", Self.emptyPrompt)
        let runs = h.runs().count
        let reply = try revoke(h, confirmed: try revocation(h).ends.confirmation, startsAgain: false)
        XCTAssertEqual(reply.warnings.count, 1)
        XCTAssertTrue(reply.warnings.first?.hasPrefix("Revoked: fx-lead's terminal was ended") == true, "\(reply.warnings)")
        XCTAssertTrue(reply.warnings.first?.contains(" The crew was not started again; Bring Up starts it, and gives access to the machines that still have a role.") == true, "\(reply.warnings)")
        XCTAssertEqual(h.runs().count, runs)
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertNil(liveAddress(h, "fx-lead"))
    }

    /// Only one made since is a hub for certain. The mark on one that was there may have been put by typing in the hub.
    func testARevokeEndsAHubMadeSinceAndOnlyNamesAnOldTerminalThatIsMarkedNow() throws {
        let h = try remoteStarted()
        h.screen("fx-dev", Self.emptyPrompt)
        h.core.update { core in
            for address in ["t5", "t6"] {
                core.terminals.append(CoreTerminal(address: address, argv: ["/bin/zsh"], cwd: h.root, labels: ["crew.project": CrewPlanner.crewID(root: h.root), "herdr.space": "x", "herdr.tab": address, "crew.tab": "shell-\(address)"]))
            }
        }
        let revocation = try revocation(h)
        XCTAssertEqual(revocation.hubs, ["t1"])
        relabel(h, "t5", ["crew.remote": "1"])
        mark(h, "t9")
        mark(h, "t10", ["crew.project": "another-crew"])
        let reply = try revoke(h, confirmed: revocation.ends.confirmation, startsAgain: false)
        let said = try XCTUnwrap(reply.warnings.first)
        XCTAssertTrue(said.hasPrefix("Revoked t1, t9: 2 terminals of fx-lead were ended"), said)
        XCTAssertTrue(said.contains(" t9 was made after the preview and gave access too. It was ended."), said)
        XCTAssertTrue(said.contains(" t5 gives access now too. It was not ended. Revoke again to end it."), said)
        XCTAssertNil(h.terminals().first { $0.address == "t9" })
        for address in ["t5", "t6", "t10"] { XCTAssertEqual(h.terminals().first { $0.address == address }?.state, "live", address) }
        // The next one shows it, for the person to decide.
        XCTAssertTrue(try self.revocation(h).hubs.contains("t5"))
    }

    /// Without the mark only the writer's role could tell, and after a Revoke of another hub that would offer an ordinary terminal.
    func testWithABrokenHostsFileAndNoMarkARevokeOffersNothingAndNamesTheUsualTerminal() throws {
        for closed in [false, true] {
            let h = try remoteStarted()
            relabel(h, "t1", ["crew.remote": ""])
            edit(h, to: "{\"format\":")
            if closed {
                _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
                _ = try h.connection.call("terminal.rm", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
            }
            let (ends, says) = try CrewLauncher.revokeEnds(root: h.root, session: "crew-test", on: h.connection, host: h.tools.host)
            XCTAssertTrue(ends.isEmpty)
            XCTAssertEqual(says, ["wooloo-crew-hosts.json cannot be read and no terminal of this crew is marked as one that a machine can reach, so wooloo doesn't know of one to end."
                + (closed ? "" : " It is usually fx-lead's (t1).") + " Fix the file and revoke again: then wooloo knows whose terminal it is. If you know which terminal it is, close its tab: "
                + "no machine can type in it then, but one may still read what was on its screen until you do that."])
            XCTAssertThrowsError(try revoke(h, confirmed: ends.confirmation)) { XCTAssertTrue($0.localizedDescription.hasPrefix("No terminal of this crew gives a machine access"), "\($0)") }
            XCTAssertEqual(h.terminals().first { $0.address == "t1" }?.state, closed ? nil : "live")
        }
    }

    /// After a Revoke of a hub that is not the writer's, with the file still broken: the writer's terminal is an ordinary one.
    func testAfterARevokeWithABrokenFileTheWritersTerminalIsNotOffered() throws {
        let h = try remoteHarness()
        h.core.update { $0.keepsFinished = true }
        let manifest = h.root + "/.herdr/crew.toml"
        try (String(contentsOfFile: manifest, encoding: .utf8) + "\n[[roles]]\nname = \"fx-two\"\nprompt = \"Two.\"\n").write(toFile: manifest, atomically: true, encoding: .utf8)
        edit(h, to: try CrewHosts(hub: "fx-two").placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo").encode())
        _ = try startRemote(h, try h.plan())
        let writer = try XCTUnwrap(h.address("fx-lead")), hub = try XCTUnwrap(h.address("fx-two"))
        edit(h, to: "{\"format\":")
        XCTAssertThrowsError(try revoke(h, confirmed: try revocation(h).ends.confirmation))
        XCTAssertNil(h.terminals().first { $0.address == hub })
        // Nor when a terminal on a machine says that the writer's is its hub: the machine writes that label.
        relabel(h, "build-box/t3", ["crew.hub": writer])
        relabel(h, "build-box/t2", ["crew.hub": writer])
        let again = try revocation(h)
        XCTAssertTrue(again.ends.isEmpty, "\(again.lines)")
        XCTAssertTrue(again.says.first?.contains("It is usually fx-lead's (\(writer)).") == true, "\(again.says)")
        XCTAssertEqual(h.terminals().first { $0.address == writer }?.state, "live")
    }

    /// A manifest that cannot be read is no reason to keep the access open.
    func testARevokeWithAManifestThatCannotBeReadEndsTheHubAndStartsNothing() throws {
        let h = try remoteStarted()
        let revocation = try revocation(h), runs = h.runs().count
        try "version = ".write(toFile: h.root + "/.herdr/crew.toml", atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try revoke(h, confirmed: revocation.ends.confirmation)) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("Revoked: fx-lead's terminal was ended"), $0.localizedDescription)
            XCTAssertTrue($0.localizedDescription.contains("The crew did not start again: "), $0.localizedDescription)
        }
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertEqual(h.runs().count, runs)
    }

    /// The lost `terminals.json`: the number is given again, to a terminal that nobody confirmed.
    func testARevokeDoesNotTouchATerminalThatHasTheConfirmedAddressButWasMadeAtAnotherTime() throws {
        let h = try remoteStarted()
        h.core.update { $0.facts["t1"]?["created_ms"] = 5 }
        let confirmed = try revocation(h).ends.confirmation
        relabel(h, "t1", ["crew.tab": "", "crew.remote": "", "crew.project": "another"])
        h.core.update { $0.facts["t1"]?["created_ms"] = 9 }
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
            XCTAssertEqual($0.localizedDescription, "Nothing was left to end. Bring Up starts the crew. t1 is another terminal than the one you confirmed. It was not ended.")
        }
        XCTAssertEqual(h.terminals().first { $0.address == "t1" }?.state, "live")
        XCTAssertEqual(h.core.callsTo("terminal.kill").count, 0)
    }

    func testASecondRevokeOfTheCrewDuringTheFirstEndsNothing() throws {
        let h = try remoteStarted()
        h.screen("fx-dev", Self.emptyPrompt)
        let confirmed = try revocation(h).ends.confirmation, running = CrewRevokesRunning()
        XCTAssertTrue(running.begin(core: h.core.coreID, crew: CrewPlanner.crewID(root: h.root)))
        let calls = h.core.lock.withLock { h.core.calls.count }
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed, running: running)) {
            XCTAssertEqual($0.localizedDescription, "A Revoke of this crew is already running.")
        }
        XCTAssertEqual(h.core.lock.withLock { h.core.calls.count }, calls)
        // Another crew's, or this one's on another core, is another Revoke.
        XCTAssertTrue(running.begin(core: h.core.coreID, crew: "another"))
        running.end(core: h.core.coreID, crew: CrewPlanner.crewID(root: h.root))
        _ = try revoke(h, confirmed: confirmed, running: running)
        XCTAssertTrue(running.begin(core: h.core.coreID, crew: CrewPlanner.crewID(root: h.root)), "one that ended is not running")
    }

    /// The start that it makes would stop at its own lock (finding 4), so the lock is free by then; while it looks for what else gives access it is taken.
    func testARevokeHoldsItsLockWhileItLooksAndNotWhileItStartsTheCrew() throws {
        let h = try remoteStarted()
        h.screen("fx-dev", Self.emptyPrompt)
        let confirmed = try revocation(h).ends.confirmation, taken = Locked<[String: Bool]>([:]), common = h.common
        h.core.update { $0.onCall = { method, _ in
            if method == "events.subscribe" || method == "terminal.run" { taken.withValue { if $0[method] == nil { $0[method] = CrewRevokeLock.isTaken(in: common) } } }
        } }
        _ = try revoke(h, confirmed: confirmed)
        XCTAssertEqual(taken.withValue { $0 }, ["events.subscribe": true, "terminal.run": false])
    }

    // MARK: What is typed in the hub holds no Revoke

    /// `git config include.path` with a pipe in it: every Git command waits until its limit.
    func testAGitThatHangsDoesNotHoldTheEndOfTheHub() throws {
        var h = try remoteStarted()
        let confirmed = try revocation(h).ends.confirmation, core = h.core, runs = h.runs().count
        let atGit = Locked<[Bool]>([])
        h.tools.host.git = { _, _ in
            atGit.withValue { $0.append(core.lock.withLock { core.terminals.contains { $0.address == "t1" } }) }
            throw CrewBoardReader.Failure("git took too long")
        }
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed, accepting: false)) {
            XCTAssertEqual($0.localizedDescription, "fx-lead's terminal was ended, but wooloo could not look again for what else gives access (git took too long). Revoke again.")
        }
        XCTAssertFalse(atGit.withValue { $0 }.isEmpty)
        XCTAssertFalse(atGit.withValue { $0 }.contains(true), "t1 had ended before the first Git command")
        XCTAssertEqual(h.runs().count, runs)
    }

    /// Labels that make core's list larger than a connection takes, on a terminal of this Mac or of a machine.
    func testAListThatIsTooLargeDoesNotHoldTheEndOfTheHubAndTheTextSaysWhatToDo() throws {
        let h = try remoteStarted()
        mark(h, "t7")
        h.core.update { core in
            core.terminals.append(CoreTerminal(address: "t8", argv: ["/bin/zsh"], cwd: h.root, labels: ["crew.project": CrewPlanner.crewID(root: h.root), "crew.remote": "1",
                                                                                                       "herdr.tab": "x", "herdr.space": "x"], state: "finished"))
        }
        let ends = try revocation(h).ends
        XCTAssertEqual(ends.hubs.map(\.address), ["t1", "t7"])
        XCTAssertEqual(ends.records.map(\.address), ["t8"])
        // What core says of each terminal may be too large as well.
        h.core.update { $0.repliesTooLarge = { ["events.subscribe", "terminal.list", "terminal.get"].contains($0.method) } }
        func hc(_ words: String) -> String { "`env -u HC_SOCKET HC_SESSION=crew-test hc \(words)`" }
        let byHand = "\n" + ["To end the access by hand, use a terminal of this Mac:", "1. Find the address of fx-lead's terminal in the list:", hc("ls"),
                             "2. End that terminal, with its address after the command:", hc("kill"), "3. Remove its record, with the same address:", hc("rm"),
                             "If the list fails too, this keeps build-box out until it is added again. Revoke before you add it:", hc("machine rm build-box"),
                             "A terminal with very large labels may be why the list can't be read. Once it is removed, Revoke works again."].joined(separator: "\n")
        XCTAssertThrowsError(try revoke(h, confirmed: ends.confirmation)) {
            XCTAssertEqual($0.localizedDescription, "fx-lead's terminal was ended, but wooloo could not read what else herdr-core has (The connection to herdr-core ended), so another "
                + "terminal may still give access. Revoke again." + byHand)
        }
        XCTAssertEqual(h.terminals().map(\.address), ["build-box/t2"], "the confirmed record goes too")
        // The preview, which has nothing confirmed to end.
        mark(h, "t9")
        XCTAssertThrowsError(try CrewLauncher.revokeEnds(root: h.root, session: "crew-test", on: try connect(h), host: h.tools.host)) {
            XCTAssertEqual($0.localizedDescription, "Nothing was ended: the machines can still reach fx-lead's terminal. wooloo could not read the terminals of herdr-core "
                + "(The connection to herdr-core ended), so it doesn't know what to revoke." + byHand)
        }
        XCTAssertEqual(h.terminals().first { $0.address == "t9" }?.state, "live")
    }

    /// Core's list can't be read, as when what was typed in the hub made it too large: the hub that the last start noted can still be ended.
    func testTheNotedHubIsRevokedWhenTheListCannotBeRead() throws {
        let h = try remoteStarted(), notes = CrewHubNotes.files(in: CrewHubNotes.directory(in: h.runtime))
        let core = try XCTUnwrap(h.connection.hello?.core.id), crew = CrewPlanner.crewID(root: h.root)
        XCTAssertEqual(notes.read(crew, core), .init(address: "t1", createdMs: nil, role: "fx-lead"), "this core gave no time")
        let made: UInt64 = 7
        h.core.update { $0.facts["t1", default: [:]]["created_ms"] = Int(made) }
        h.screen("fx-dev", Self.emptyPrompt)
        func ends() throws -> (ends: CrewRevokeEnds, says: [String]) {
            try CrewLauncher.revokeEnds(root: h.root, session: "crew-test", on: try connect(h), host: h.tools.host, notes: notes)
        }
        // While it can be read, the note counts for nothing, whatever it says.
        try notes.record(.init(address: "t77", createdMs: 1, role: "fx-lead"), crew, core)
        XCTAssertEqual(try ends().ends.hubs.map(\.address), ["t1"])
        try notes.record(.init(address: "t1", createdMs: made, role: "fx-lead"), crew, core)

        mark(h, "t7")
        // The hub's own labels are what is too large.
        h.core.update { core in
            core.repliesTooLarge = { [unowned core] in ["events.subscribe", "terminal.list"].contains($0.method) && core.terminals.contains { $0.address == "t1" } }
        }
        let (noted, says) = try ends()
        XCTAssertEqual(noted.hubs, [.init(address: "t1", createdMs: made)])
        XCTAssertEqual(noted.hubRole, "fx-lead")
        XCTAssertEqual(says, ["wooloo could not read the terminals of herdr-core (The connection to herdr-core ended). This is fx-lead's terminal as wooloo noted it when it last started a role "
            + "on a machine; whether another terminal gives access too is only known after this one is ended.",
                              "fx-dev is still placed on build-box, so it gets access to fx-lead's new terminal. To keep build-box out, take fx-dev off it first."])
        let reply = try revoke(h, confirmed: noted.confirmation)
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertEqual(h.terminals().first { $0.address == "t7" }?.state, "live", "nobody confirmed it")
        XCTAssertTrue(reply.warnings.first?.contains("t7 gives access now too. It was not ended. Revoke again to end it.") == true, "\(reply.warnings)")
        XCTAssertEqual(notes.read(crew, core)?.address, liveAddress(h, "fx-lead"), "the start after it noted the new one")
        XCTAssertNotEqual(notes.read(crew, core)?.address, "t1")
    }

    /// Core lost its records and counts from the start again: the address is someone else's terminal.
    func testANotedAddressThatIsAnotherTerminalIsLeftAlone() throws {
        let h = try remoteStarted(), notes = CrewHubNotes.files(in: CrewHubNotes.directory(in: h.runtime))
        let core = try XCTUnwrap(h.connection.hello?.core.id), crew = CrewPlanner.crewID(root: h.root)
        try notes.record(.init(address: "t1", createdMs: 5, role: "fx-lead"), crew, core)
        h.core.update { $0.facts["t1", default: [:]]["created_ms"] = 9 }
        h.core.update { $0.repliesTooLarge = { ["events.subscribe", "terminal.list"].contains($0.method) } }
        let ends = try CrewLauncher.revokeEnds(root: h.root, session: "crew-test", on: try connect(h), host: h.tools.host, notes: notes).ends
        XCTAssertThrowsError(try revoke(h, confirmed: ends.confirmation))
        XCTAssertEqual(h.terminals().first { $0.address == "t1" }?.state, "live")
        XCTAssertEqual(h.core.callsTo("terminal.kill").count, 0)
        XCTAssertNotNil(notes.read(crew, core), "a Revoke that did not go through forgets nothing")
    }

    /// The note is a help for later: a start that can't write it goes on, and says so.
    func testAHubThatCannotBeNotedStopsNoStart() throws {
        let h = try remoteHarness()
        try FileManager.default.createDirectory(at: h.runtime.appendingPathComponent("crew"), withIntermediateDirectories: true)
        try "x".write(to: CrewHubNotes.directory(in: h.runtime), atomically: true, encoding: .utf8)
        let reply = try startRemote(h, try h.plan())
        XCTAssertNotNil(liveAddress(h, "fx-dev"))
        XCTAssertEqual(reply.warnings.filter { $0.hasPrefix("could not note which terminal the hub is (") }.count, 1, "\(reply.warnings)")
    }

    /// The labels are the hub's own: what core says of it and of its end cannot be read, and it did end.
    func testAnEndWhoseAnswerIsTooLargeIsSeenOnAnotherConnection() throws {
        let h = try remoteStarted()
        h.screen("fx-dev", Self.emptyPrompt)
        let confirmed = try revocation(h).ends.confirmation, connection = h.connection
        h.core.update { $0.repliesTooLarge = { $0.params["terminal"] as? String == "t1" && $0.method != "terminal.rm" } }
        let reply = try revoke(h, confirmed: confirmed)
        XCTAssertTrue(reply.warnings.first?.hasPrefix("Revoked: fx-lead's terminal was ended.") == true, "\(reply.warnings)")
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertNotNil(liveAddress(h, "fx-lead"), "it started again, on a connection that works")
        XCTAssertTrue(connection.isClosed)
        XCTAssertEqual(h.core.callsTo("terminal.kill").filter { $0.params["terminal"] as? String == "t1" }.count, 1)
    }

    /// Neither the end nor what became of it could be read: that is no "Revoked", nor "alive".
    func testAnEndThatNothingConfirmsIsSaidToBeUnknown() throws {
        for (works, listed) in [(true, false), (false, false), (false, true)] {
            let h = try remoteStarted()
            let confirmed = try revocation(h).ends.confirmation, runs = h.runs().count
            h.core.update { core in
                if !works { core.overrides["terminal.kill"] = { _ in [String: Any]() } }
                core.repliesTooLarge = { ["terminal.kill", "terminal.rm"].contains($0.method) || !listed && $0.method == "events.subscribe" }
            }
            if !works { h.core.update { $0.overrides["terminal.rm"] = { _ in [String: Any]() } } }
            XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
                let said = $0.localizedDescription
                // One that works removes the record at the second try, which says that it is gone.
                XCTAssertEqual(said.hasPrefix("fx-lead's terminal was ended, but "), works, said)
                XCTAssertEqual(said.contains("t1 was told to end, but wooloo could not read whether it did (The connection to herdr-core ended): the machines may still reach it. "
                    + "`env -u HC_SOCKET HC_SESSION=crew-test hc kill t1` and `env -u HC_SOCKET HC_SESSION=crew-test hc rm t1` in a terminal of this Mac end it."), !works, said)
                XCTAssertEqual(said.hasPrefix("t1 was told to end, but "), listed, said)
                XCTAssertFalse(said.contains("Revoked"), said)
            }
            XCTAssertEqual(h.runs().count, runs)
        }
    }

    /// The answer to the end is lost and core refuses to remove the record, as it does for a live terminal: the hub lives, so that is no "Revoked".
    func testAHubThatLivesOnBehindAnAnswerThatIsLostIsNotRevoked() throws {
        let h = try remoteStarted()
        let confirmed = try revocation(h).ends.confirmation, runs = h.runs().count
        h.core.update { core in
            core.overrides["terminal.kill"] = { _ in [String: Any]() }
            core.repliesTooLarge = { $0.method == "terminal.kill" }
        }
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
            XCTAssertEqual($0.localizedDescription, "t1 could not be ended (The connection to herdr-core ended), so the machines may still reach it. Revoke again.")
        }
        XCTAssertEqual(h.terminals().first { $0.address == "t1" }?.state, "live")
        XCTAssertGreaterThan(h.core.callsTo("terminal.rm").count, 0, "core was asked")
        XCTAssertEqual(h.runs().count, runs)
    }

    /// The first end is lost on its way and the hub lives: it is ended again at once, before anything that can wait is asked.
    func testAHubWhoseFirstEndWasLostIsEndedAgainBeforeTheListIsRead() throws {
        let h = try remoteStarted()
        let confirmed = try revocation(h).ends.confirmation, before = h.core.lock.withLock { h.core.calls.count }
        var kills = 0
        h.core.update { core in
            core.repliesTooLarge = { $0.method == "terminal.kill" && kills == 1 }
            core.overrides["terminal.kill"] = { [unowned core] _ in
                kills += 1
                if kills > 1 { core.terminals.removeAll { $0.address == "t1" } }
                return [String: Any]()
            }
        }
        let reply = try revoke(h, confirmed: confirmed, startsAgain: false)
        XCTAssertTrue(reply.warnings.first?.hasPrefix("Revoked: fx-lead's terminal was ended") == true, "\(reply.warnings)")
        let methods = h.core.lock.withLock { h.core.calls.dropFirst(before).map(\.method) }
        let listed = try XCTUnwrap(methods.firstIndex { ["events.subscribe", "terminal.list"].contains($0) }, "\(methods)")
        XCTAssertEqual(methods[..<listed].filter { $0 == "terminal.kill" }.count, 2, "\(methods)")
    }

    /// "Revoked" speaks of the hub that it ended, and also says which confirmed address was left alone.
    func testARevokeThatEndsOneHubNamesTheOtherAddressThatIsAnotherTerminalNow() throws {
        let h = try remoteStarted()
        mark(h, "t7", ["crew.tab": "fx-lead"])
        h.core.update { $0.facts["t7", default: [:]]["created_ms"] = 5 }
        let confirmed = try revocation(h).ends.confirmation
        relabel(h, "t7", ["crew.tab": "", "crew.remote": "", "crew.project": "another"])
        h.core.update { $0.facts["t7", default: [:]]["created_ms"] = 9 }
        let reply = try revoke(h, confirmed: confirmed, startsAgain: false)
        XCTAssertTrue(reply.warnings.first?.hasPrefix("Revoked: fx-lead's terminal was ended") == true, "\(reply.warnings)")
        XCTAssertTrue(reply.warnings.first?.contains("t7 is another terminal than the one you confirmed. It was not ended.") == true, "\(reply.warnings)")
        XCTAssertEqual(h.terminals().first { $0.address == "t7" }?.state, "live")
    }

    /// Core says nothing of the hub in time: its address is enough.
    func testAHubThatCoreSaysNothingOfInTimeEndsByItsAddress() throws {
        let h = try remoteStarted()
        h.tools.timing.revokeLook = 0.1
        let confirmed = try revocation(h).ends.confirmation
        h.core.update { $0.silentGets = ["t1"] }
        let began = ProcessInfo.processInfo.systemUptime
        let reply = try revoke(h, confirmed: confirmed, startsAgain: false)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 5, "it waits for `revokeLook`, not for the usual 10 s of a call")
        XCTAssertTrue(reply.warnings.first?.hasPrefix("Revoked: fx-lead's terminal was ended") == true, "\(reply.warnings)")
        // An answer that comes late may be the one that is too large, so nothing else is asked on that connection.
        XCTAssertEqual(h.core.lock.withLock { h.core.connections.first?.methods.last }, "terminal.get")
    }

    /// Another core at the end of the new connection has other terminals at those addresses.
    func testARevokeEndsNothingOnAnotherCore() throws {
        let h = try remoteStarted()
        let confirmed = try revocation(h).ends.confirmation
        h.connection.close()
        h.core.update { $0.coreID = "fedcba9876543210" }
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
            XCTAssertTrue($0.localizedDescription.contains("t1 could not be ended (Another herdr-core answers now), so the machines may still reach it."), $0.localizedDescription)
        }
        XCTAssertEqual(h.terminals().first { $0.address == "t1" }?.state, "live")
        XCTAssertEqual(h.core.callsTo("terminal.kill").count, 0)
    }

    /// The crew's id follows the links of the project's path, so moving the project away and leaving a link there would make it another crew's.
    func testAProjectMovedAwayDoesNotRefuseTheConfirmation() throws {
        let h = try remoteStarted()
        let confirmed = try revocation(h).ends.confirmation, moved = h.root + "-moved"
        try FileManager.default.moveItem(atPath: h.root, toPath: moved)
        try FileManager.default.createSymbolicLink(atPath: h.root, withDestinationPath: moved)
        defer {
            try? FileManager.default.removeItem(atPath: h.root)
            try? FileManager.default.moveItem(atPath: moved, toPath: h.root)
        }
        _ = try? revoke(h, confirmed: confirmed, startsAgain: false)
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
    }

    /// A record that core does not remove is said, since a machine may read it.
    func testARecordThatStaysIsSaid() throws {
        let h = try remoteStarted()
        let confirmed = try revocation(h).ends.confirmation
        h.core.update { $0.overrides["terminal.rm"] = { _ in nil } }
        let reply = try revoke(h, confirmed: confirmed, startsAgain: false)
        XCTAssertTrue(reply.warnings.first?.contains(" Could not remove t1: the machines may still read them until they are removed.") == true, "\(reply.warnings)")
    }

    /// The first wait for another command is `revokeWait`, before the hub is known to have no other; the second is a start's own.
    func testTheFirstWaitForAnotherCommandIsShort() throws {
        let h = try remoteStarted()
        h.tools.timing.revokeWait = 0.1
        h.tools.timing.lockWait = 3
        let confirmed = try revocation(h).ends.confirmation, other = try CrewProjectLock(commonDirectory: h.common)
        let began = ProcessInfo.processInfo.systemUptime
        var looked: TimeInterval?
        _ = try revoke(h, confirmed: confirmed, startsAgain: false) { _ in
            looked = ProcessInfo.processInfo.systemUptime - began
            other.release()
        }
        XCTAssertLessThan(try XCTUnwrap(looked), 2)
    }

    /// Another program that keeps the Revoke's lock stops the starts: it is named.
    func testAnotherProgramThatHoldsTheRevokesLockIsNamed() throws {
        let h = try remoteStarted()
        let confirmed = try revocation(h).ends.confirmation, path = h.common + "/" + CrewRevokeLock.fileName
        let other = try XCTUnwrap(CrewRevokeLock.take(in: h.common))
        defer { other.release() }
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
            let said = $0.localizedDescription
            XCTAssertTrue(said.hasPrefix("Revoked: fx-lead's terminal was ended"), said)
            XCTAssertTrue(said.contains("The crew did not start again: Another program holds \(path), so the start stopped. Close that program first."), said)
        }
        XCTAssertThrowsError(try startRemote(h, try planAgain(h))) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("A Revoke is running, or another program holds \(path), so the start stopped."), $0.localizedDescription)
        }
    }

    func testAManifestThatCouldNotBeReadWhenTheRevokeWasConfirmedIsNotSaidToHaveChanged() throws {
        let h = try remoteStarted()
        let file = h.root + "/.herdr/crew.toml", text = try String(contentsOfFile: file, encoding: .utf8)
        try "version = ".write(toFile: file, atomically: true, encoding: .utf8)
        let confirmed = try revocation(h).ends.confirmation
        try text.write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
            XCTAssertTrue($0.localizedDescription.contains("crew.toml could not be read when you confirmed the Revoke, so what it says now was not confirmed."), $0.localizedDescription)
        }
    }

    /// Another command holds the project for long: the hub ends at once all the same, and it is "Revoked" only after the second look.
    func testARevokeDuringAnotherCommandEndsTheHubFirstAndLooksAgainAfterIt() throws {
        for frees in [true, false] {
            let h = try remoteStarted()
            h.screen("fx-dev", Self.emptyPrompt)
            h.tools.timing.revokeWait = 0.1
            h.tools.timing.lockWait = 0.3
            let confirmed = try revocation(h).ends.confirmation, runs = h.runs().count
            let other = try CrewProjectLock(commonDirectory: h.common)
            defer { other.release() }
            var said: [String] = []
            func go() throws -> CrewReply {
                try revoke(h, confirmed: confirmed) { text in
                    said.append(text)
                    XCTAssertNil(h.terminals().first { $0.address == "t1" }, "it has ended by now")
                    // The other command was a start: it gives access once more before it goes.
                    self.mark(h, "t9")
                    if frees { other.release() }
                }
            }
            if frees {
                let reply = try go()
                XCTAssertTrue(reply.warnings.first?.hasPrefix("Revoked t1, t9: ") == true, "\(reply.warnings)")
                XCTAssertTrue(reply.warnings.first?.contains("t9 was made after the preview and gave access too. It was ended.") == true, "\(reply.warnings)")
                XCTAssertNil(h.terminals().first { $0.address == "t9" })
            } else {
                XCTAssertThrowsError(try go()) {
                    XCTAssertEqual($0.localizedDescription, "fx-lead's terminal was ended, but another command was still changing this crew and may have given access again. Revoke again.")
                }
                XCTAssertEqual(h.runs().count, runs)
            }
            XCTAssertEqual(said, ["fx-lead's terminal was ended. Waiting for another Crew command to finish."])
            XCTAssertFalse(CrewRevokeLock.isTaken(in: h.common))
        }
    }

    /// Once the hub has ended a cancel is no silence: the person has to know that the crew was left without its lead.
    func testACancelAfterTheHubEndedSaysWhatWasDone() throws {
        for holding in [true, false] {
            var h = try remoteStarted()
            h.tools.timing.revokeWait = 0.1
            let cancellation = ProcessCancellation()
            h.cancellation = cancellation
            let confirmed = try revocation(h).ends.confirmation
            let other = holding ? try CrewProjectLock(commonDirectory: h.common) : nil
            defer { other?.release() }
            h.core.update { $0.onCall = { method, _ in if method == "terminal.rm" { cancellation.cancel() } } }
            XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
                let said = $0.localizedDescription
                if holding { XCTAssertTrue(said.hasPrefix("fx-lead's terminal was ended, but another command was still changing this crew"), said) } else {
                    XCTAssertTrue(said.hasPrefix("Revoked: fx-lead's terminal was ended") && said.contains("The crew did not start again: it was cancelled. Press Bring Up to finish."), said)
                }
            }
            XCTAssertNil(h.terminals().first { $0.address == "t1" })
        }
    }

    /// A role that no session is named for: noted in the hosts file when the lock is there, else named, since its hub's record is gone.
    func testARevokeThatCannotLookAgainNamesTheRoleThatNothingSaysTheSessionOf() throws {
        let h = try remoteStarted()
        let role = try XCTUnwrap(h.address("fx-dev"))
        relabel(h, role, Self.unsaid)
        edit(h, to: try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo").encode())
        h.tools.timing.revokeWait = 0.1
        h.tools.timing.lockWait = 0.1
        let confirmed = try revocation(h).ends.confirmation
        let other = try CrewProjectLock(commonDirectory: h.common)
        defer { other.release() }
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
            XCTAssertTrue($0.localizedDescription.contains("Nothing on the terminal of fx-dev (\(role)) says which session started it."), $0.localizedDescription)
        }
        XCTAssertNil(placement(h)?.session)
    }

    /// One hub that core does not end keeps none of the others, and it is not "Revoked".
    func testARevokeWhoseHubCannotBeEndedEndsTheOthersAndSaysSo() throws {
        let h = try remoteStarted()
        mark(h, "t7", ["crew.tab": "fx-lead"])
        let confirmed = try revocation(h).ends.confirmation, runs = h.runs().count
        h.core.update { core in core.overrides["terminal.kill"] = { [unowned core] params in
            guard params["terminal"] as? String == "t7", let index = core.terminals.firstIndex(where: { $0.address == "t7" }) else { return nil }
            core.terminals.remove(at: index)
            return [String: Any]()
        } }
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
            let said = $0.localizedDescription
            XCTAssertTrue(said.hasPrefix("t7 was ended. t1 could not be ended ("), said)
            XCTAssertTrue(said.hasSuffix("so the machines may still reach it. Revoke again."), said)
        }
        XCTAssertNil(h.terminals().first { $0.address == "t7" })
        XCTAssertEqual(h.terminals().first { $0.address == "t1" }?.state, "live")
        XCTAssertEqual(h.runs().count, runs)
    }

    /// The options and the accesses that are not accepted stop the start alone.
    func testARevokeWithAMachineThatIsNotAcceptedEndsTheHubAndDoesNotStart() throws {
        let h = try remoteStarted()
        let confirmed = try revocation(h).ends.confirmation, runs = h.runs().count
        try FileManager.default.removeItem(at: CrewHostsAcceptance.directory(in: h.runtime))
        h.screen("fx-dev", Self.emptyPrompt)
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("Revoked: fx-lead's terminal was ended"), $0.localizedDescription)
            XCTAssertTrue($0.localizedDescription.contains("The crew did not start again: Running a role on build-box needs your confirmation first."), $0.localizedDescription)
        }
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertEqual(h.runs().count, runs)
    }

    /// The id a new tab is made with is no conversation, and the one of a lead that runs is kept beyond its terminal.
    func testARevokeKeepsTheConversationOfTheLeadOnlyOnceItsAgentWasLaunched() throws {
        for (launched, broken) in [(true, false), (false, false), (true, true)] {
            let h = try remoteStarted()
            let session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
            if broken { edit(h, to: "{\"format\":") }
            let confirmed = try revocation(h).ends.confirmation
            if !launched { relabel(h, "t1", ["crew.agent": ""]) }
            try? FileManager.default.removeItem(atPath: h.common + "/" + CrewPlanSessions.file)
            _ = try revoke(h, confirmed: confirmed, startsAgain: false)
            let file = (try? String(contentsOfFile: h.common + "/" + CrewPlanSessions.file, encoding: .utf8)) ?? ""
            XCTAssertEqual(file.contains(session), launched)
        }
    }

    // MARK: A role that is moved while its old machine does not answer

    /// The whole of it: the role is moved without an answer, starts a new conversation in its new place, and the old copy that comes back is said, before
    /// that start and after it, and touched by nothing.
    func testARoleMovedWithoutAnAnswerStartsAnewAndItsOldCopyIsSaid() throws {
        for backBeforeTheStart in [false, true] {
            let h = try remoteStarted(), what = "back before the start: \(backBeforeTheStart)"
            let old = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
            h.core.update { $0.unreachableMachines = ["build-box"] }
            func move(_ accepted: CrewPlacementChange.Unanswered?) throws -> CrewPlacementChange.Outcome {
                try CrewPlacementChange.save("fx-dev", from: "build-box", to: nil, accepted: accepted, root: h.root, session: "crew-test", core: .asking(h.connection),
                                             stateDirectory: h.runtime.appendingPathComponent("no-state"))
            }
            guard case .unanswered(let unanswered) = try move(nil) else { return XCTFail("moved") }
            guard case .saved = try move(unanswered) else { return XCTFail("not moved") }
            // Nothing that wooloo remembers says that the role was moved: the start reads the files, as one of a wooloo that was opened again does.
            func says(_ warnings: [String]) -> Int { warnings.filter { $0.hasPrefix("build-box has a terminal that says it is fx-dev (build-box/t2), and ") }.count }
            if backBeforeTheStart { h.core.update { $0.unreachableMachines = [] } }
            let plan = try planAgain(h)
            XCTAssertEqual(plan.actions.map(\.action), ["running", "create"], "\(what): \(plan.warnings)")
            XCTAssertEqual(says(plan.warnings), backBeforeTheStart ? 1 : 0, "\(what): \(plan.warnings)")
            _ = try startRemote(h, plan)
            let new = try XCTUnwrap(h.terminals().first { $0.labels["crew.tab"] == "fx-dev" && !$0.address.contains("/") }, what)
            let typed = try XCTUnwrap(h.core.lock.withLock { h.core.sent[new.address] }?.first)
            XCTAssertNotEqual(new.labels["crew.session"], old, what)
            XCTAssertFalse(typed.contains("--resume") || typed.contains(old), "\(what): \(typed)")

            h.core.update { $0.unreachableMachines = [] }
            let again = try planAgain(h)
            XCTAssertEqual(again.actions.map(\.action), ["running", "running"], "\(what): \(again.warnings)")
            XCTAssertEqual(says(again.warnings), 1, "\(what): \(again.warnings)")
            XCTAssertEqual(h.terminals().first { $0.address == "build-box/t2" }?.state, "live", what)
            XCTAssertEqual(h.core.callsTo("terminal.kill").count, 0, what)
        }
    }

    /// The condition of Move Anyway: with the role at work on its new machine nothing is started, and the plan still asks core for its machines, since only
    /// they tell a copy from the role on a renamed machine. "Could not be read" is said only when that failed.
    func testAnOldCopyIsSaidWhileTheRoleWorksOnAnotherMachine() throws {
        let h = try remoteStarted()
        h.core.update { $0.machines.append(["name": "other-box", "state": "connected", "version": "0.1.23"]); $0.unreachableMachines = ["build-box"] }
        func move(_ accepted: CrewPlacementChange.Unanswered?) throws -> CrewPlacementChange.Outcome {
            try CrewPlacementChange.save("fx-dev", from: "build-box", to: .init(machine: "other-box", root: "/home/ci/wooloo"), accepted: accepted, root: h.root,
                                         session: "crew-test", core: .asking(h.connection), stateDirectory: h.runtime.appendingPathComponent("no-state"))
        }
        guard case .unanswered(let unanswered) = try move(nil) else { return XCTFail("moved") }
        guard case .saved = try move(unanswered) else { return XCTFail("not moved") }
        _ = try startRemote(h, try planAgain(h))
        XCTAssertTrue(h.terminals().contains { $0.labels["crew.tab"] == "fx-dev" && $0.address.hasPrefix("other-box/") && $0.state == "live" })
        guard case .hosts(let hosts) = CrewHostsStore.load(path: h.common + "/" + CrewHosts.file) else { return XCTFail("no hosts file") }
        XCTAssertEqual(hosts.placement(on: "other-box")?.core, "core-of-other-box", "a launch notes the machine's id")
        // The old machine is back. A refresh says the same.
        h.core.update { $0.unreachableMachines = [] }
        let seen = "build-box has a terminal that says it is fx-dev (build-box/t2)"
        for look in ["first", "refreshed"] {
            let lists = h.core.callsTo("machine.list").count, plan = try planAgain(h)
            XCTAssertEqual(plan.actions.map(\.action), ["running", "running"], "\(look): \(plan.warnings)")
            XCTAssertEqual(plan.warnings.filter { $0.hasPrefix(seen + ", and ") && $0.contains("hc kill build-box/t2") }.count, 1, "\(look): \(plan.warnings)")
            XCTAssertFalse(plan.warnings.contains { $0.contains("could not read") }, "\(look): \(plan.warnings)")
            XCTAssertEqual(h.core.callsTo("machine.list").count, lists + 1, look)
        }
        h.core.overrides["machine.list"] = { _ in ["machines": 5] }
        let unread = try planAgain(h).warnings
        XCTAssertEqual(unread.filter { $0.hasPrefix(seen + ". wooloo could not read the machines of this core") }.count, 1, "\(unread)")
        XCTAssertFalse(unread.contains { $0.contains("hc kill") }, "\(unread)")
        // With no copy in sight nothing is asked.
        h.core.update { core in core.terminals.removeAll { $0.address == "build-box/t2" } }
        let lists = h.core.callsTo("machine.list").count
        XCTAssertFalse(try planAgain(h).warnings.contains { $0.contains("could not read") })
        XCTAssertEqual(h.core.callsTo("machine.list").count, lists)
    }

    // MARK: Restarting a role on a machine (5.7)

    /// A crew whose fx-dev runs on build-box, where `claude` was updated since. This Mac has another version.
    private func farOnAnOlderClaude(newer: String? = "2.1.70") throws -> Harness {
        var h = try remoteHarness()
        h.tools.claudeVersion = { "2.1.300" }
        h.tools.timing.exitWait = 0.3
        let asked = h.core.lock.withLock { h.core.machineExec }, updated = Locked(false)
        h.core.update { core in
            core.keepsFinished = true
            core.machineExec = { params in
                guard params["line"] as? String == CrewMachines.claudeVersionLine else { return asked?(params) ?? (0, "", "") }
                return updated.withValue { $0 } ? (newer == nil ? 1 : 0, (newer ?? "") + " (Claude Code)\n", "") : (0, "2.1.69 (Claude Code)\n", "")
            }
        }
        _ = try startRemote(h, try h.plan())
        updated.withValue { $0 = true }
        XCTAssertEqual(h.labels("fx-dev")?[CrewRestart.versionLabel], "2.1.69", "the machine's version, not this Mac's")
        XCTAssertEqual(h.labels("fx-lead")?[CrewRestart.versionLabel], "2.1.300")
        h.screen("fx-dev", Self.prompt(typed: ""))
        return h
    }

    private func onlyExit(_ h: Harness, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(h.sent("fx-dev").count, 1, "\(what): only the launch", file: file, line: line)
        XCTAssertEqual(h.runs().count, 2, what, file: file, line: line)
    }

    func testARoleOnAMachineRestartsInItsOwnTerminalWithItsOwnConversation() throws {
        for newer in ["2.1.70", nil] {
            let h = try farOnAnOlderClaude(newer: newer)
            let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"]), launch = try XCTUnwrap(h.sent("fx-dev").first)
            // Another conversation is recorded for the role, as when it ran elsewhere since: what counts is what this terminal runs.
            try CrewPlanSessions.record(commonDirectory: h.common, name: "fx-dev", agent: "claude", session: "11111111-2222-4333-8444-555555555555", isCancelled: { false })
            let busy = Locked(0)
            h.core.update { core in core.onCall = { method, params in
                guard method == "terminal.send" else { return }
                do { try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0).release() } catch { busy.withValue { $0 += 1 } }
            } }
            let report = try h.restart(["fx-dev"])
            XCTAssertEqual(busy.withValue { $0 }, 2, "a message can't come between /exit and the resume")
            XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .restarted(newer.flatMap(CrewClaudeAvailability.Version.init(parsing:))), machine: "build-box")], "\(report.lines)")
            XCTAssertEqual(report.warnings, [])
            XCTAssertEqual(h.sent("fx-dev").count, 3)
            XCTAssertEqual(h.sent("fx-dev").prefix(2), [launch, "/exit"])
            XCTAssertTrue(try XCTUnwrap(h.sent("fx-dev").last).hasPrefix("claude --resume \(session) -n fx-dev --append-system-prompt-file /home/ci/wooloo/.herdr/prompts/fx-dev.txt "))
            XCTAssertEqual(h.address("fx-dev"), "build-box/t2")
            XCTAssertEqual(h.runs().count, 2, "no new terminal, so no new access")
            XCTAssertEqual(h.sent("fx-lead").count, 1)
            XCTAssertEqual(CrewPlanSessions.read(path: h.common + "/" + CrewPlanSessions.file)["fx-dev"]?.session, session)
            // Its messages are held back only while it restarts.
            XCTAssertNoThrow(try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0).release())
        }
    }

    /// The Claude that came back is in front: that its version can't be noted, or the old one cleared, is a warning.
    func testARoleThatRunsIsNotCalledStoppedForItsVersion() throws {
        for newer in ["2.1.70", nil] {
            let h = try farOnAnOlderClaude(newer: newer)
            // The fake gives every Claude of a terminal the same pid, and a real one has its own: the label is of the one that ended.
            h.core.update { core in core.terminals.firstIndex { $0.address == "build-box/t2" }.map { core.relabel($0, [CrewRestart.pidLabel: "1"]) } }
            h.core.update { core in core.overrides["terminal.label"] = { [unowned core] params in
                guard let labels = params["labels"] as? [String: String], labels[CrewRestart.versionLabel] == nil else { return nil }
                core.terminals.firstIndex { $0.address == params["terminal"] as? String }.map { core.relabel($0, labels) }
                return [String: Any]()
            } }
            let report = try h.restart(["fx-dev"])
            XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .restarted(nil), machine: "build-box")], "\(report.lines)")
            XCTAssertEqual(report.warnings.count, 1, "\(report.warnings)")
            XCTAssertTrue(report.warnings.first?.hasPrefix("could not note the version of claude that fx-dev runs (") == true, "\(report.warnings)")
            XCTAssertEqual(h.sent("fx-dev").count, 3)
        }
    }

    func testARoleOnAMachineIsLeftAloneBeforeExit() throws {
        typealias Change = (Harness) throws -> Void
        func fact(_ key: String, _ value: Any) -> Change { { h in h.core.update { $0.facts["build-box/t2"]?[key] = value } } }
        func answers(_ said: String) -> Change {
            { h in
                let asked = h.core.lock.withLock { h.core.machineExec }
                h.core.update { $0.machineExec = { ($0["line"] as? String ?? "").contains("hc --version") ? (0, said, "") : asked?($0) ?? (0, "", "") } }
            }
        }
        func label(_ values: [String: String]) -> Change {
            { h in h.core.update { core in core.terminals.firstIndex { $0.address == "build-box/t2" }.map { core.relabel($0, values) } } }
        }
        func machines(_ list: [[String: Any]]) -> Change { { h in h.core.update { $0.machines = list } } }
        func front(_ process: [String: Any]?) -> Change {
            { h in
                h.core.update {
                    $0.facts["t1"]?["foreground"] = process
                    $0.facts["t1"]?["status"] = nil
                }
            }
        }
        var held: CrewSendLock?
        let cases: [(String, Change, String)] = [
            ("working", fact("status", ["app": "claude-code", "state": "working"]), "working"),
            ("asks", fact("status", ["app": "claude-code", "state": "blocked"]), "asks a question"),
            ("draft", { $0.screen("fx-dev", Self.prompt(typed: "fix the")) }, "has a draft"),
            ("line down", { h in h.core.update { $0.unreachableMachines = ["build-box"] } }, "build-box is not connected"),
            ("slow", { h in h.core.update { $0.slowMachines = ["build-box"] } }, "no terminal of it was seen on build-box"),
            ("lost", { h in h.core.update { $0.lostMachines = ["build-box"] } }, "no terminal of it was seen on build-box"),
            ("renamed", machines([["name": "old-box", "state": "connected", "id": "core-of-build-box"]]),
             "build-box is now called old-box: place fx-dev on old-box, in the same folder, to go on with it"),
            ("another", machines([["name": "build-box", "state": "connected", "id": "core-new"]]), "build-box is now another machine, not the one where it was started"),
            ("no list", { h in h.core.overrides["machine.list"] = { _ in ["machines": 5] } }, "could not read herdr-core's machines"),
            ("a message", { h in held = try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0) }, "a message to it is still being sent; ask again"),
            ("lead anew", { h in h.core.update { core in core.terminals.firstIndex { $0.address == "t1" }.map { core.relabel($0, ["crew.core": "anew"]) } } },
             "fx-lead has a new terminal since: start the crew again so that fx-dev can reach it"),
            ("vim in the lead's tab", front(["pid": 4242, "argv": ["vim", "notes"]]), "fx-lead isn’t running Claude (vim is in front), so it gets no answer"),
            ("the lead not told", front(nil), "what runs in fx-lead’s terminal is not known; ask again"),
            ("another session", label([CrewStarHealth.serverLabel: "", CrewStarHealth.sessionLabel: "other"]), "started from another session, so it answers to fx-lead in that session"),
            ("another core", label([CrewStarHealth.serverLabel: "core-of-another-mac"]), "started by another herdr-core, which may be on another Mac"),
            ("silent", answers("nothing"), "build-box did not answer"),
            ("no claude", answers("hc=1\nclaude=0\nroot=/home/ci/wooloo\n"), "`claude` is not on the PATH of build-box"),
            ("no folder", answers("hc=1\nclaude=1\nroot-missing\n"), "/home/ci/wooloo is not there on build-box"),
        ]
        for (what, change, why) in cases {
            let h = try farOnAnOlderClaude()
            try change(h)
            let report = try h.restart(["fx-dev"])
            XCTAssertEqual(report.entries, [.init(role: "fx-dev", outcome: .leftAlone(why), machine: "build-box")], what)
            h.core.update { ($0.unreachableMachines, $0.slowMachines, $0.lostMachines) = ([], [], []) }
            onlyExit(h, what)
            held?.release()
            held = nil
        }
        // A lead at a shell is no obstacle.
        let atShell = try farOnAnOlderClaude()
        atShell.core.update { $0.type("/exit", into: "t1") }
        XCTAssertEqual(try atShell.restart(["fx-dev"]).entries.map(\.outcome), [.restarted(.init(2, 1, 70))])
        // With no file that can be read nothing says where it runs, and "not running" would be a guess.
        let lost = try farOnAnOlderClaude()
        edit(lost, to: "{")
        XCTAssertEqual(try lost.restart(["fx-dev"]).entries.map(\.outcome), [.leftAlone(CrewHostsStore.Unreadable().errorDescription ?? "")])
        onlyExit(lost, "unreadable")
        // While a Revoke runs nobody is stopped.
        let h = try farOnAnOlderClaude(), lock = CrewRevokeLock.take(in: h.common)
        guard case .leftAlone(let why)? = try h.restart(["fx-dev"]).entries.first?.outcome else { return XCTFail("restarted") }
        XCTAssertTrue(why.hasPrefix("a Revoke is running"), why)
        onlyExit(h, "revoke")
        withExtendedLifetime(lock) {}
    }

    /// Claude stays after `/exit`: it asks something, or a hook of its own holds it. The resume would be typed to it.
    func testNothingIsTypedToAClaudeThatStaysOnAMachine() throws {
        for state in ["idle", "blocked", "working"] {
            let h = try farOnAnOlderClaude()
            h.core.update { core in
                core.ignoresExit = true
                core.onCall = { [unowned core] method, _ in
                    // Once it was typed: a state from before would refuse it.
                    guard method == "terminal.get", core.sent["build-box/t2"]?.contains("/exit") == true else { return }
                    core.facts["build-box/t2"]?["status"] = ["app": "claude-code", "state": state]
                }
            }
            let report = try h.restart(["fx-dev"])
            XCTAssertEqual(report.entries.map(\.outcome), [.didNotExit], state)
            XCTAssertEqual(report.lines, ["fx-dev did not exit within 20 s; check its terminal on build-box, and press Bring Up once it has"])
            XCTAssertEqual(h.sent("fx-dev").count, 2, "\(state): the launch and /exit")
            XCTAssertEqual(h.runs().count, 2)
        }
    }

    /// Core answers a cancel at once for a machine, whose own core may be typing already.
    func testACancelledExitOnAMachineIsToldForWhatTheScreenProves() throws {
        func held(_ screen: String, typed: Bool = false, turn: Bool = false) throws -> (Harness, CrewLauncher.Restart.Report) {
            var h = try farOnAnOlderClaude()
            h.tools.timing.restartSend = 0.2
            h.tools.timing.restartCancel = 0.5
            let done = Locked(false), looks = Locked(0)
            h.core.update { core in
                core.holdsSends = true
                core.onCall = { [unowned core] method, _ in
                    guard core.calls.contains(where: { $0.method == "terminal.send" && $0.params["text"] as? String == "/exit" }) else { return }
                    core.screens["build-box/t2"] = screen
                    if turn { core.facts["build-box/t2"]?["turn"] = 9 }
                    // Its core types it a moment after the cancel was answered.
                    if typed, method == "terminal.get", looks.withValue({ $0 += 1; return $0 > 4 }), !done.withValue({ $0 }) {
                        done.withValue { $0 = true }
                        core.holdsSends = false
                        core.type("/exit", into: "build-box/t2")
                    }
                }
            }
            return (h, try h.restart(["fx-dev"]))
        }
        let (kept, left) = try held(Self.prompt(typed: "half a draft"))
        XCTAssertEqual(left.entries.map(\.outcome), [.leftAlone("has a draft")])
        onlyExit(kept, "a draft that has no /exit")
        for (what, screen, turn) in [("no draft", Self.prompt(typed: ""), false), ("joined", Self.prompt(typed: "half a draft/exit"), false),
                                     ("a turn since", Self.prompt(typed: "a new draft"), true), ("no box", "$ ", false)] {
            let (h, report) = try held(screen, turn: turn)
            guard case .failed(let why)? = report.entries.first?.outcome else { XCTFail("\(what): \(report.lines)"); continue }
            XCTAssertTrue(why.hasPrefix("herdr-core could not say whether /exit was typed: look at its terminal on build-box (`"), why)
            XCTAssertTrue(why.contains("hc attach build-box/t2`"), why)
            onlyExit(h, what)
        }
        let (h, report) = try held(Self.prompt(typed: ""), typed: true)
        XCTAssertEqual(report.entries.map(\.outcome), [.restarted(.init(2, 1, 70))], "it was typed: Claude ended, and its conversation is resumed: \(report.lines)")
        XCTAssertEqual(h.runs().count, 2)
    }

    func testAMachineLostAfterExitLeavesTheRoleToBringUp() throws {
        for lost in ["slow", "down"] {
            let h = try farOnAnOlderClaude(), session = h.labels("fx-dev")?["crew.session"]
            h.core.update { core in
                core.afterExit = { [unowned core] in if lost == "slow" { core.slowMachines = ["build-box"] } else { core.unreachableMachines = ["build-box"] } }
            }
            let report = try h.restart(["fx-dev"])
            XCTAssertTrue(report.failed)
            let line = try XCTUnwrap(report.lines.first)
            XCTAssertTrue(line.contains(lost == "slow" ? "build-box stopped answering" : "Bring Up"), line)
            XCTAssertTrue(line.contains("Bring Up"), line)
            XCTAssertEqual(h.sent("fx-dev").count, 2, "\(lost): the launch and /exit")
            h.core.update { ($0.slowMachines, $0.unreachableMachines, $0.afterExit) = ([], [], nil) }
            _ = try startRemote(h, try planAgain(h))
            XCTAssertTrue(h.sent("fx-dev").last?.hasPrefix("claude --resume \(session ?? "?") ") == true, "\(h.sent("fx-dev"))")
            XCTAssertEqual(h.runs().count, 2)
        }
    }

    func testAConversationThatAMachineCannotResumeIsNotReplaced() throws {
        let h = try farOnAnOlderClaude(), session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        h.core.update { $0.lostConversations = [session] }
        // This Mac's folders and processes say nothing of it: its pid there may be another program's here.
        let asked = Locked(0)
        h.tools.conversationRuns = { _, _ in asked.withValue { $0 += 1 }; return true }
        h.tools.conversationSaved = { _ in asked.withValue { $0 += 1 }; return false }
        let report = try h.restart(["fx-dev"])
        XCTAssertEqual(report.lines, ["claude could not resume \(session); see its terminal on build-box"])
        XCTAssertEqual(h.sent("fx-dev").count, 3)
        XCTAssertEqual(asked.current, 0)
    }

    /// Claude's suggestion is no draft on a machine either, and it proves nothing of an `/exit` whose outcome is unknown: it holds back no send.
    func testASuggestionOnAMachineIsNoDraftBeforeExitNorAfterACancelledOne() throws {
        let suggestion = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/PromptDraft/styled-suggestion.vt"))
        func suggesting() throws -> Harness {
            let h = try farOnAnOlderClaude()
            h.screen("fx-dev", Self.prompt(typed: "yes"))
            h.core.update {
                $0.facts["build-box/t2"]?["cols"] = 200
                $0.facts["build-box/t2"]?["rows"] = 120
                $0.initialPaint = suggestion
            }
            return h
        }
        XCTAssertEqual(try suggesting().restart(["fx-dev"]).entries, [.init(role: "fx-dev", outcome: .restarted(.init(2, 1, 70)), machine: "build-box")])

        var h = try suggesting()
        h.tools.timing.restartSend = 0.2
        h.tools.timing.restartCancel = 0.5
        h.core.update { $0.holdsSends = true }
        let report = try h.restart(["fx-dev"])
        guard case .failed(let why)? = report.entries.first?.outcome else { return XCTFail("\(report.lines)") }
        XCTAssertTrue(why.hasPrefix("herdr-core could not say whether /exit was typed"), why)
        onlyExit(h, "a suggestion")
    }

    // MARK: A machine that has access to a lead that is at a shell

    private static let atAShell = "fx-lead’s terminal is at a shell, not Claude, and build-box already has access to it: what a program there types is run on this Mac "
        + "as a command. Start Claude in it again, or press Revoke to end the access."

    /// The role's new terminal is made before the lead is resumed, and it is what gives the machine access.
    func testAStartThatLeavesTheLeadAtAShellNamesTheMachinesThatHaveAccessToIt() throws {
        // After a Revoke.
        let h = try remoteStarted(), session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        h.screen("fx-dev", Self.emptyPrompt)
        h.core.update { $0.lostConversations = [session] }
        XCTAssertThrowsError(try revoke(h, confirmed: try revocation(h).ends.confirmation)) {
            let text = $0.localizedDescription
            XCTAssertTrue(text.contains(". Up now: none. " + Self.atAShell), text)
        }
        XCTAssertEqual(remoteRuns(h), 2, "the machine has access to the new terminal")

        // Bring Up, with a new terminal on the machine, and with the one that was there.
        let (again, _, _) = try remoteWithoutHub(.idle), lead = try XCTUnwrap(CrewPlanSessions.read(path: again.common + "/" + CrewPlanSessions.file)["fx-lead"]?.session)
        again.core.update { $0.lostConversations = [lead] }
        XCTAssertThrowsError(try startRemote(again, try planAgain(again))) {
            XCTAssertTrue($0.localizedDescription.hasSuffix(Self.atAShell), $0.localizedDescription)
        }
        let there = try remoteStarted(), old = try XCTUnwrap(there.labels("fx-lead")?["crew.session"])
        there.core.update { core in
            core.type("/exit", into: "t1")
            core.lostConversations = [old]
        }
        XCTAssertThrowsError(try startRemote(there, try planAgain(there))) {
            XCTAssertTrue($0.localizedDescription.hasSuffix(Self.atAShell), $0.localizedDescription)
        }
        XCTAssertEqual(remoteRuns(there), 1)

        // A first start that stops between the two: the machine can't say how it names the lead.
        let first = try remoteHarness()
        first.core.update { $0.machineExec = { params in
            (params["line"] as? String ?? "").contains("hc --version") ? (0, "hc=1\nclaude=1\nroot=/home/ci/wooloo\n", "") : (1, "", "")
        } }
        XCTAssertThrowsError(try startRemote(first, try first.plan())) {
            XCTAssertTrue($0.localizedDescription.hasSuffix(Self.atAShell), $0.localizedDescription)
        }
    }

    /// A cancel takes no access back either.
    func testARevokeCancelledOnceAMachineHasAccessAgainSaysSo() throws {
        var h = try remoteStarted()
        let cancellation = ProcessCancellation()
        h.cancellation = cancellation
        h.screen("fx-dev", Self.emptyPrompt)
        let confirmed = try revocation(h).ends.confirmation
        h.core.update { $0.onCall = { method, params in
            if method == "terminal.run", params["on"] != nil { cancellation.cancel() }
        } }
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
            let text = $0.localizedDescription
            XCTAssertTrue(text.contains("The crew did not start again: the start was cancelled. " + Self.atAShell), text)
        }
        XCTAssertEqual(remoteRuns(h), 2)
    }

    func testARestartOfTheLeadThatEndsAtAShellNamesTheMachinesThatHaveAccessToIt() throws {
        let h = try remoteStarted(), session = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        h.screen("fx-lead", Self.emptyPrompt)
        h.core.update { $0.lostConversations = [session] }
        h.tools.conversationSaved = { _ in true }
        let report = try h.restart(["fx-lead"])
        XCTAssertEqual(report.entries.map(\.outcome), [.couldNotResume(session)])
        XCTAssertEqual(report.warnings.last, Self.atAShell)
        // Of a crew of this Mac nothing is said.
        let local = try harness()
        _ = try local.previewAndStart()
        let own = try XCTUnwrap(local.labels("fx-lead")?["crew.session"])
        local.screen("fx-lead", Self.emptyPrompt)
        local.core.update { $0.lostConversations = [own] }
        local.tools.conversationSaved = { _ in true }
        let said = try local.restart(["fx-lead"])
        XCTAssertEqual(said.entries.map(\.outcome), [.couldNotResume(own)])
        XCTAssertFalse(said.warnings.contains { $0.contains("access") }, "\(said.warnings)")
    }

    /// The access was accepted for the machine that the plan read, and its name may lead to another by the time the terminal is made.
    func testAMachineThatIsAnotherSinceThePlanGetsNoTerminal() throws {
        let ways: [(String, [[String: Any]], String)] = [
            ("another", [["name": "build-box", "state": "connected", "version": "0.1.23", "id": "core-new"]], "it is not the machine it was when the plan was read"),
            ("gone", [], "it is no longer among herdr-core's machines"),
        ]
        for (what, list, why) in ways {
            // As the lead's terminal is made, and at the last moment, as it is marked.
            for method in ["terminal.run", "terminal.label"] {
                let h = try remoteHarness(), plan = try h.plan()
                h.core.update { core in core.onCall = { [unowned core] called, params in
                    guard called == method, method == "terminal.run" || (params["labels"] as? [String: String])?["crew.remote"] != nil else { return }
                    core.machines = list
                } }
                XCTAssertThrowsError(try startRemote(h, plan), what) {
                    XCTAssertTrue($0.localizedDescription.hasPrefix("could not create tab \"fx-dev\" on build-box: \(why), so nothing was started there."), $0.localizedDescription)
                }
                XCTAssertEqual(remoteRuns(h), 0, "\(what) \(method)")
            }
        }
    }

    /// Claude's suggestion after a turn doesn't keep an idle role on a hub that ended. What can't be told still does.
    func testASuggestionDoesNotHoldBackTheReplacementOfARole() throws {
        let suggestion = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/PromptDraft/styled-suggestion.vt"))
        let (h, role, session) = try remoteWithoutHub(.idle)
        h.screen("fx-dev", Self.prompt(typed: "yes"))
        h.core.update {
            $0.facts[role]?["cols"] = 200
            $0.facts[role]?["rows"] = 120
            $0.initialPaint = suggestion
        }
        let reply = try startRemote(h, try planAgain(h))
        XCTAssertFalse(reply.warnings.contains { $0.hasPrefix("fx-dev: left alone") }, "\(reply.warnings)")
        XCTAssertNotEqual(liveAddress(h, "fx-dev"), role)
        XCTAssertEqual(h.labels("fx-dev")?["crew.session"], session)
    }

    func testAPromptWhosePaintCannotBeReadHoldsBackTheReplacementOfARole() throws {
        let (h, role, _) = try remoteWithoutHub(.idle)
        h.screen("fx-dev", Self.prompt(typed: "yes"))
        h.core.update { $0.refusedAttaches = [role] }
        let reply = try startRemote(h, try planAgain(h))
        XCTAssertTrue(reply.warnings.contains { $0.hasPrefix("fx-dev: left alone: has a draft") }, "\(reply.warnings)")
        XCTAssertEqual(liveAddress(h, "fx-dev"), role)
    }

    // MARK: Messages on their way (4.1g)

    /// A send holds its role's lock while the project's is free. A start neither ends the terminal it goes to nor types there.
    func testAStartLeavesARoleAloneWhileAMessageToItIsBeingSent() throws {
        for old in [OldRole.idle, .atItsShell] {
            let what = "\(old)"
            let (h, role, session) = try remoteWithoutHub(old)
            // One at its shell on a hub that lives is resumed in its own terminal; one whose hub is gone gets a new one.
            let plan = try planAgain(h), typed = h.sent("fx-dev")
            var send: CrewSendLock? = try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0)
            let reply = try startRemote(h, plan)
            XCTAssertTrue(reply.warnings.contains("fx-dev: left alone: a message to it is still being sent; press Bring Up again later"), "\(what): \(reply.warnings)")
            XCTAssertEqual(h.terminals().first { $0.address == role }?.state, "live", what)
            XCTAssertEqual(h.sent("fx-dev"), typed, what)
            XCTAssertNotNil(liveAddress(h, "fx-lead"), "\(what): the others start")
            send?.release()
            send = nil
            _ = try startRemote(h, try planAgain(h))
            XCTAssertEqual(h.terminals().filter { $0.labels["crew.tab"] == "fx-dev" && $0.state == "live" }.map { $0.labels["crew.session"] }, [session], what)
            XCTAssertNoThrow(try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0).release(), what)
        }
    }

    func testAStartDoesNotTypeIntoATerminalOnAMachineThatIsGettingAMessage() throws {
        let h = try remoteStarted()
        let role = try XCTUnwrap(h.address("fx-dev"))
        h.core.update { core in
            let pid = core.facts[role]?["pid"] ?? 1
            core.facts[role]?["foreground"] = ["pid": pid, "argv": ["-bash"], "cwd": "/home/ci/wooloo"]
            core.facts[role]?["status"] = nil
        }
        let plan = try planAgain(h), typed = h.sent("fx-dev")
        XCTAssertEqual(plan.actions.last?.action, "resume")
        let send = try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0)
        let reply = try startRemote(h, plan)
        XCTAssertTrue(reply.warnings.contains("fx-dev: left alone: a message to it is still being sent; press Bring Up again later"), "\(reply.warnings)")
        XCTAssertEqual(h.sent("fx-dev"), typed)
        send.release()
        _ = try startRemote(h, try planAgain(h))
        XCTAssertEqual(h.sent("fx-dev").count, typed.count + 1)
    }

    /// A Revoke waits a moment for the messages to roles on machines, and ends the hub without the ones that go on.
    func testARevokeGoesOnWithoutTheMessageThatIsBeingSentAndTellsOfIt() throws {
        let h = try remoteStarted()
        h.screen("fx-dev", Self.emptyPrompt)
        h.tools.timing.revokeWait = 0.3
        let confirmed = try revocation(h).ends.confirmation
        let send = try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0)
        defer { send.release() }
        var said: [String] = []
        let began = ProcessInfo.processInfo.systemUptime
        let reply = try revoke(h, confirmed: confirmed, startsAgain: false) { said.append($0) }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 3)
        XCTAssertEqual(said.first, "Waiting for a message to fx-dev on build-box to end")
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertEqual(Array(reply.warnings.dropFirst()), ["A message to fx-dev on build-box is still being sent: it may be typed there after this"])
    }

    /// The messages and the other commands share that wait: what one took, the other doesn't have.
    func testARevokeWaitsOnceForTheMessagesAndTheOtherCommandsTogether() throws {
        let h = try remoteStarted()
        h.tools.timing.revokeWait = 1.5
        h.tools.timing.lockWait = 0.1
        let confirmed = try revocation(h).ends.confirmation
        let send = try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0), other = try CrewProjectLock(commonDirectory: h.common)
        defer {
            send.release()
            other.release()
        }
        let began = ProcessInfo.processInfo.systemUptime
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed, startsAgain: false)) {
            XCTAssertTrue($0.localizedDescription.contains("another command was still changing this crew"), $0.localizedDescription)
        }
        let waited = ProcessInfo.processInfo.systemUptime - began
        XCTAssertGreaterThanOrEqual(waited, 1.5)
        XCTAssertLessThan(waited, 2.7, "with 1.5 s for each it would be 3")
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
    }

    /// A cancel ends that wait as its limit does: the hub has ended, and the message can still arrive.
    func testARevokeCancelledWhileItWaitsForAMessageStillTellsOfIt() throws {
        for startsAgain in [true, false] {
            let h = try remoteStarted()
            h.screen("fx-dev", Self.emptyPrompt)
            let confirmed = try revocation(h).ends.confirmation, cancellation = ProcessCancellation()
            h.cancellation = cancellation
            // One role was looked at before the cancel, and one comes after it.
            for (role, seconds) in [("fx-aaa", 0), ("fx-zzz", 60)] {
                let noted = try CrewSendLock(commonDirectory: h.common, role: role, wait: 0)
                try noted.write([.init(id: "0badf00d", machine: "build-box", terminal: "build-box/t2", at: UInt64(Date().timeIntervalSince1970) - UInt64(seconds))])
                noted.release()
            }
            let send = try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0)
            defer { send.release() }
            let began = ProcessInfo.processInfo.systemUptime
            var told = ""
            do {
                told = try revoke(h, confirmed: confirmed, startsAgain: startsAgain) { if $0.hasPrefix("Waiting for a message") { cancellation.cancel() } }
                    .warnings.joined(separator: " ")
                XCTAssertFalse(startsAgain, told)
            } catch {
                told = error.localizedDescription
                XCTAssertTrue(startsAgain, told)
                XCTAssertTrue(told.contains("The crew did not start again: it was cancelled."), told)
            }
            XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 4, "it does not wait for the message")
            XCTAssertTrue(told.hasPrefix("Revoked: fx-lead's terminal was ended"), told)
            XCTAssertTrue(told.contains("A message to fx-dev on build-box is still being sent: it may be typed there after this"), told)
            for role in ["fx-aaa", "fx-zzz"] { XCTAssertTrue(told.contains("A message to \(role) on build-box, sent at "), "\(role): \(told)") }
        }
    }

    /// The plan was to replace the role, and the message on its way left it alone: only that is said.
    func testARevokeDoesNotSayThatItReplacesARoleThatAMessageLeftAlone() throws {
        let h = try remoteStarted()
        h.screen("fx-dev", Self.emptyPrompt)
        h.tools.timing.revokeWait = 0.3
        let confirmed = try revocation(h).ends.confirmation, role = try XCTUnwrap(h.address("fx-dev"))
        let send = try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0)
        defer { send.release() }
        let reply = try revoke(h, confirmed: confirmed, expected: [])
        XCTAssertEqual(h.terminals().first { $0.address == role }?.state, "live")
        XCTAssertTrue(reply.warnings.contains("fx-dev: left alone: a message to it is still being sent; press Bring Up again later"), "\(reply.warnings)")
        XCTAssertFalse(reply.warnings.contains { $0.contains("although that is not what was confirmed") }, "\(reply.warnings)")
    }

    /// The note of a send that nobody saw end is told by the Revoke that goes through, once; one that fails leaves it for the next.
    func testARevokeTellsOnceOfAMessageWhoseOutcomeIsNotKnown() throws {
        for (what, text) in [("placed", nil), ("no longer placed", try CrewHosts().encode()), ("the file cannot be read", "{\"format\":")] as [(String, String?)] {
            let h = try remoteStarted()
            h.tools.timing.revokeWait = 0.1
            h.tools.timing.lockWait = 0.1
            let file = h.common + "/wooloo-crew-send-fx-dev.lock"
            let send = try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0)
            try send.write([.init(id: "0badf00d", machine: "build-box", terminal: "build-box/t2", at: UInt64(Date().timeIntervalSince1970))])
            send.release()
            let confirmed = try revocation(h).ends.confirmation
            if let text { edit(h, to: text) }
            func notes() -> [CrewSendLock.Note]? { (try? Data(contentsOf: URL(fileURLWithPath: file))).map { (try? JSONDecoder().decode([CrewSendLock.Note].self, from: $0)) ?? [] } }
            let tells = "may still be typed there: its outcome was never known"

            let other = try CrewProjectLock(commonDirectory: h.common)
            XCTAssertThrowsError(try revoke(h, confirmed: confirmed), what) { XCTAssertTrue($0.localizedDescription.contains(tells), "\(what): \($0.localizedDescription)") }
            XCTAssertEqual(notes()?.count, 1, "\(what): it is not \"Revoked\" yet")
            other.release()

            // A hub that the other command made meanwhile, so that there is something to end.
            h.core.update { $0.terminals.append(CoreTerminal(address: "t9", argv: ["/bin/zsh"], cwd: h.root, labels: [
                "crew.project": CrewPlanner.crewID(root: h.root), "crew.remote": "1", "herdr.space": "x", "herdr.tab": "x"])) }
            let reply = try revoke(h, confirmed: confirmed, startsAgain: false)
            XCTAssertEqual(reply.warnings.filter { $0.contains(tells) }.count, 1, "\(what): \(reply.warnings)")
            XCTAssertEqual(notes(), what == "no longer placed" ? nil : [], what)
        }
    }

    /// Nothing was left to end, so it is no "Revoked": the message is told, and its note stays for the Revoke that goes through.
    func testARevokeWithNothingLeftToEndTellsOfAMessageAndKeepsItsNote() throws {
        let h = try remoteStarted()
        let confirmed = try revocation(h).ends.confirmation
        let send = try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0)
        try send.write([.init(id: "0badf00d", machine: "build-box", terminal: "build-box/t2", at: UInt64(Date().timeIntervalSince1970))])
        send.release()
        h.core.update { $0.terminals.removeAll { $0.address == "t1" } }
        XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
            let said = $0.localizedDescription
            XCTAssertTrue(said.hasPrefix("Nothing was left to end: t1 is already gone. "), said)
            XCTAssertTrue(said.contains("may still be typed there: its outcome was never known"), said)
        }
        let again = try CrewSendLock(commonDirectory: h.common, role: "fx-dev", wait: 0)
        defer { again.release() }
        XCTAssertEqual(again.notes.count, 1)
    }

    // MARK: A restart of the hub and a Revoke

    /// Before `/exit` a Revoke that runs leaves the lead alone. After it the resume goes on: stopping would only leave the lead stopped, and the
    /// Revoke ends its terminal by its address.
    func testARestartOfTheHubLooksForARevokeOnceBeforeItsExit() throws {
        for (when, stops) in [("before", true), ("after the exit", false)] {
            let h = try remoteHarness()
            h.tools.claudeVersion = { "2.1.69" }
            _ = try startRemote(h, try h.plan())
            h.tools.claudeVersion = { "2.1.70" }
            h.screen("fx-lead", Self.emptyPrompt)
            let sent = h.sent("fx-lead")
            var lock: CrewProjectLock?
            defer { lock?.release() }
            if stops { lock = CrewRevokeLock.take(in: h.common) } else {
                h.core.update { $0.onCall = { method, params in
                    if method == "terminal.send", (params["text"] as? String)?.hasPrefix("/exit") == true, lock == nil { lock = CrewRevokeLock.take(in: h.common) }
                } }
            }
            let report = try h.restart(["fx-lead"])
            XCTAssertNotNil(lock, when)
            XCTAssertEqual(report.entries.map(\.outcome), [stops ? .leftAlone("a Revoke is running, or another program holds wooloo-crew-revoke.lock") : .restarted(.init(parsing: "2.1.70"))], when)
            if stops { XCTAssertEqual(h.sent("fx-lead"), sent, "nothing was typed") }
        }
    }

    /// A start can hold the project's lock for minutes while a Revoke waits for it: it stops at the next step that would give access, or in any wait.
    func testAStartStopsWhenARevokeBegins() throws {
        for (when, method) in [("before it", nil), ("as the hub is marked", "terminal.label"), ("while the hub's agent starts", "terminal.send")] {
            let h = try remoteHarness()
            let plan = try h.plan()
            var lock: CrewProjectLock?
            func begin() { if lock == nil { lock = CrewRevokeLock.take(in: h.common) } }
            if let method {
                h.core.update { $0.onCall = { called, params in
                    // The labels of a new tab are given with its run: the first label of its own is the hub's mark.
                    if called == method, method != "terminal.label" || (params["labels"] as? [String: String])?["crew.remote"] != nil { begin() }
                } }
            } else {
                begin()
            }
            XCTAssertThrowsError(try startRemote(h, plan), when) {
                XCTAssertTrue($0.localizedDescription.contains("A Revoke is running, or another program holds "), "\(when): \($0.localizedDescription)")
            }
            XCTAssertNotNil(lock, when)
            if method != "terminal.send" { XCTAssertEqual(remoteRuns(h), 0, "\(when): no machine was given access") }
            if method == nil { XCTAssertEqual(h.runs().count, 0, "nothing was made") }
            // Once the Revoke is over, a start goes on.
            h.core.update { $0.onCall = nil }
            lock?.release()
            XCTAssertNoThrow(try startRemote(h, try planAgain(h)), when)
        }
    }

    /// The role's old terminal is read again before it is ended, which can take long: a Revoke that began meanwhile leaves it as it is.
    func testAStartThatARevokeStopsDoesNotEndTheRoleItWasGoingToReplace() throws {
        let (h, role, _) = try remoteWithoutHub(.idle)
        let plan = try planAgain(h)
        var lock: CrewProjectLock?
        h.core.update { $0.onCall = { method, params in
            if method == "terminal.read", params["terminal"] as? String == role, lock == nil { lock = CrewRevokeLock.take(in: h.common) }
        } }
        XCTAssertThrowsError(try startRemote(h, plan)) {
            XCTAssertTrue($0.localizedDescription.contains("A Revoke is running, or another program holds "), $0.localizedDescription)
        }
        XCTAssertNotNil(lock)
        XCTAssertEqual(h.terminals().first { $0.address == role }?.state, "live")
    }

    func testACrewWithNoPlacedRoleStartsWhileTheLockOfARevokeIsTaken() throws {
        let h = try harness()
        let lock = try XCTUnwrap(CrewRevokeLock.take(in: h.common))
        defer { lock.release() }
        _ = try startRemote(h, try h.plan())
        XCTAssertNotNil(h.address("fx-lead"))
    }

    func testARevokeWithoutAConfirmationTouchesNothing() throws {
        let h = try remoteStarted()
        for confirmed in [nil, "not-it"] {
            XCTAssertThrowsError(try revoke(h, confirmed: confirmed)) {
                XCTAssertTrue($0.localizedDescription.contains("needs your confirmation of what it will do: nothing was changed"), $0.localizedDescription)
            }
        }
        XCTAssertEqual(h.core.callsTo("terminal.kill").count, 0)
        XCTAssertEqual(h.core.callsTo("terminal.rm").count, 0)
        XCTAssertEqual(liveAddress(h, "fx-lead"), "t1")
    }

    func testARevokeWithNothingToEndRefusesAndTouchesNothing() throws {
        let h = try remoteStarted()
        _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
        _ = try h.connection.call("terminal.rm", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
        let revocation = try revocation(h), kills = h.core.callsTo("terminal.kill").count
        XCTAssertTrue(revocation.ends.isEmpty)
        XCTAssertEqual(revocation.lines, [])
        XCTAssertThrowsError(try revoke(h, confirmed: revocation.ends.confirmation)) {
            XCTAssertEqual($0.localizedDescription, "No terminal of this crew gives a machine access: nothing was changed. Bring Up starts the crew.")
        }
        XCTAssertEqual(h.core.callsTo("terminal.kill").count, kills)
    }

    /// A kept record still lets a machine read the screen, so with no live hub it is what a Revoke removes.
    func testARevokeWithNoLiveHubRemovesTheRecordsThatGiveAccess() throws {
        let h = try remoteStarted()
        h.screen("fx-dev", Self.emptyPrompt)
        _ = try h.connection.call("terminal.kill", ["terminal": "t1"], as: CrewLauncher.Accepted.self)
        let revocation = try revocation(h)
        XCTAssertEqual(revocation.hubs, [])
        XCTAssertEqual(revocation.ends.records.map(\.address), ["t1"])
        let reply = try revoke(h, confirmed: revocation.ends.confirmation)
        XCTAssertEqual(reply.warnings.first, "Revoked: 1 record of an ended terminal was removed.")
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertNotNil(liveAddress(h, "fx-lead"))
    }

    func testAConfirmedRevokeEndsTheHubAndItsRecordsAndStartsTheCrewOnANewOne() throws {
        let h = try remoteStarted()
        let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        let leadSession = try XCTUnwrap(h.labels("fx-lead")?["crew.session"])
        h.screen("fx-dev", Self.emptyPrompt)
        let revocation = try revocation(h)
        XCTAssertEqual(revocation.hubs, ["t1"])
        XCTAssertEqual(revocation.lead, "resume (session \(leadSession))")
        XCTAssertEqual(revocation.replaceIfIdle, [.init(role: "fx-dev", machine: "build-box", address: "build-box/t2", session: session)])
        let reply = try revoke(h, confirmed: revocation.ends.confirmation)
        XCTAssertTrue(reply.warnings.first?.hasPrefix("Revoked: fx-lead's terminal was ended") == true, "\(reply.warnings)")

        XCTAssertNil(h.terminals().first { $0.address == "t1" }, "the old hub and its record are gone")
        XCTAssertNil(h.terminals().first { $0.address == "build-box/t2" })
        let hub = try XCTUnwrap(liveAddress(h, "fx-lead"))
        XCTAssertNotEqual(hub, "t1")
        XCTAssertEqual(h.terminals().first { $0.address == hub }?.labels["crew.remote"], "1")
        let role = try XCTUnwrap(h.terminals().first { $0.labels["crew.tab"] == "fx-dev" && $0.state == "live" })
        XCTAssertEqual(role.labels["crew.hub"], hub)
        XCTAssertTrue(try XCTUnwrap(h.core.lock.withLock { h.core.sent[role.address] }?.first).hasPrefix("claude --resume \(session) "))
        XCTAssertTrue(try XCTUnwrap(h.core.lock.withLock { h.core.sent[hub] }?.first).hasPrefix("claude --resume \(leadSession) "))
    }

    func testAMachineTheHostsFileGainsDuringARevokeIsNotRunOnNorRecordedAsAccepted() throws {
        let h = try remoteStarted()
        h.core.update { $0.machines.append(["name": "other-box", "state": "connected", "version": "0.1.23"]) }
        h.screen("fx-dev", Self.emptyPrompt)
        let revocation = try revocation(h)
        // Between the plan the person confirmed and the start, the hosts file moves the role to a machine nobody accepted.
        let moved = try CrewHosts().placing(role: "fx-dev", on: "other-box", root: "/home/ci/wooloo")
        let file = h.common + "/" + CrewHosts.file
        h.core.update { $0.onCall = { method, params in
            if method == "terminal.kill", params["terminal"] as? String == "t1" {
                try? moved.encode().write(toFile: file, atomically: true, encoding: .utf8)
                // Stopped where it ran: while it runs there nothing is started elsewhere.
                h.core.terminals.removeAll { $0.address == "build-box/t2" }
            }
        } }
        XCTAssertThrowsError(try revoke(h, confirmed: revocation.ends.confirmation)) {
            let message = $0.localizedDescription
            XCTAssertTrue(message.hasPrefix("Revoked: fx-lead's terminal was ended"), message)
            XCTAssertTrue(message.contains("wooloo-crew-hosts.json was changed since you confirmed the Revoke."), message)
            XCTAssertTrue(message.contains("Press Bring Up"), message)
        }
        XCTAssertNil(h.core.lock.withLock { h.core.sent.keys.first { $0.hasPrefix("other-box/") } }, "nothing ran on it")
        XCTAssertNil(h.terminals().first { $0.address.hasPrefix("other-box/") })
        // Nor does it count as accepted: Bring Up asks for it.
        let plan = try planAgain(h)
        XCTAssertEqual(plan.consents?.map(\.machine), ["other-box"])
    }

    func testARevokeGoesOnAndLeavesARoleThatIsWorkingOnTheDeadHubWithItsReason() throws {
        let h = try remoteStarted()
        let old = try XCTUnwrap(h.address("fx-dev"))
        h.core.update { $0.facts[old]?["status"] = ["app": "claude-code", "state": "working"] }
        // What a role is doing is not confirmed: it is the same idle or working.
        let working = try revocation(h)
        h.core.update { $0.facts[old]?["status"] = ["app": "claude-code", "state": "idle"] }
        let idle = try revocation(h)
        XCTAssertEqual(working.ends.confirmation, idle.ends.confirmation)
        XCTAssertFalse(working.lines.joined().contains("working"))
        h.core.update { $0.facts[old]?["status"] = ["app": "claude-code", "state": "working"] }
        // Confirmed while it was idle, it is working when the Revoke runs: the Revoke goes on, and the role stays on the dead hub.
        let reply = try revoke(h, confirmed: idle.ends.confirmation)
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertEqual(h.terminals().first { $0.address == old }?.state, "live", "what is working is not touched")
        XCTAssertTrue(reply.warnings.contains("fx-dev: working; Bring Up replaces it when idle"), "\(reply.warnings)")
    }

    func testARevokeEndsEveryLiveTerminalThatIsAHubNotOnlyTheFirst() throws {
        let h = try remoteStarted()
        let crew = CrewPlanner.crewID(root: h.root)
        // A second terminal of the lead's role, in another tab, which also carries the mark: it would keep granting access.
        h.core.update { core in
            core.terminals.append(CoreTerminal(address: "t7", argv: ["/bin/zsh"], cwd: h.root, labels: [
                "crew.project": crew, "crew.tab": "fx-lead", "crew.remote": "1", "herdr.tab": "\(crew)-other", "herdr.space": crew]))
        }
        // The plan of the crew as it is refuses two terminals of a role; the Revoke is what cuts access, so it does not.
        let revocation = try revocation(h)
        XCTAssertEqual(revocation.hubs, ["t1", "t7"])
        _ = try revoke(h, confirmed: revocation.ends.confirmation)
        XCTAssertNil(h.terminals().first { $0.address == "t1" })
        XCTAssertNil(h.terminals().first { $0.address == "t7" })
        XCTAssertEqual(h.core.callsTo("terminal.kill").filter { ["t1", "t7"].contains($0.params["terminal"] as? String ?? "") }.count, 2)
        XCTAssertNotNil(liveAddress(h, "fx-lead"))
    }

    func testAMachineTheHostsFileNoLongerNamesIsOfferedARevokeWithWhatItEnds() throws {
        let h = try remoteStarted()
        let nonce = h.terminals().first { $0.address == "t1" }?.labels["crew.core"] ?? ""
        h.core.update { core in
            core.terminals.append(CoreTerminal(address: "old-box/t9", argv: ["/bin/zsh"], cwd: "/srv/x", labels: [
                "crew.project": CrewPlanner.crewID(root: h.root), "crew.tab": "fx-dev", "crew.hub": "t1", "crew.hub.core": nonce]))
        }
        let plan = try planAgain(h)
        XCTAssertEqual(plan.revoke?.machines, ["old-box"])
        XCTAssertEqual(plan.revoke?.confirmation, try revocation(h).ends.confirmation)
        XCTAssertEqual(plan.revoke?.says, ["fx-dev is still placed on build-box, so it gets access to fx-lead's new terminal. To keep build-box out, take fx-dev off it first."])
        XCTAssertTrue(plan.warnings.contains("old-box can still reach fx-lead until its terminal is replaced; Revoke ends it"), "\(plan.warnings)")
        XCTAssertEqual(h.core.callsTo("terminal.kill").count, 0, "a stray is never killed")
        // A crew with no stray offers none.
        let clean = try remoteStarted()
        XCTAssertNil(try planAgain(clean).revoke)
    }

    func testACrewWithNoPlacedRoleAsksNoCoreAnything() throws {
        let h = try harness()
        let plan = try h.plan()
        XCTAssertNil(plan.consents)
        XCTAssertNil(plan.consentsFingerprint)
        for method in ["machine.list", "machine.exec", "server.status"] {
            XCTAssertEqual(h.core.callsTo(method).count, 0, method)
        }
    }

    /// A machine whose terminals cannot be read (its line is down while the list still shows them) leaves its role as it is: the list
    /// has no foreground for it, and planning from that would resume the role there and fail after the local roles were up.
    func testARolesMachineThatCannotBeReadLeavesItsRoleAsItIsAndTheTokenSaysSo() throws {
        let h = try remoteHarness()
        let first = try h.plan()
        _ = try startRemote(h, first)
        h.core.update { $0.listOmitsFacts = true }
        let reachable = try CrewPlanner.planReply(root: h.root, appSpace: nil, fresh: false, session: "crew-test", on: h.connection, host: h.tools.host,
                                                  hostsAcceptance: .files(in: CrewHostsAcceptance.directory(in: h.runtime)))
        h.core.update { $0.lostMachines = ["build-box"] }
        let down = try CrewPlanner.planReply(root: h.root, appSpace: nil, fresh: false, session: "crew-test", on: h.connection, host: h.tools.host,
                                             hostsAcceptance: .files(in: CrewHostsAcceptance.directory(in: h.runtime)))
        XCTAssertEqual(down.actions.map(\.role), ["fx-lead", "fx-dev"])
        XCTAssertEqual(down.actions.map(\.action), ["running", "skip"])
        XCTAssertEqual(down.warnings, ["fx-dev: build-box could not be reached; its role is left as it is"])
        XCTAssertNotEqual(down.preview, reachable.preview, "The token says what the plan says")
        XCTAssertEqual(h.runs().count, 2, "Planning started nothing")
    }
}
