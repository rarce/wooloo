import XCTest
@testable import wooloo

/// A role on another machine is started only when its own machine says that it does not run there (#440, phase 4, H1): herdr-core's
/// list leaves out, with no error, the terminals of a machine that did not answer in time. The plan, and the start's own plan, against
/// a fake core that does the same.
final class CrewRemotePresenceTests: XCTestCase {
    private typealias Harness = CrewLauncherTestCase.Harness
    private var directories: [URL] = []
    private var connections: [CoreConnection] = []

    override func tearDown() {
        for connection in connections { connection.close() }
        connections = []
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    /// A crew of `fx-lead` and `fx-dev` whose hosts file places `fx-dev` on build-box, a connected machine.
    private func harness() throws -> Harness {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-presence-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        let base = try XCTUnwrap(realpath(url.path, nil).map { String(cString: $0) })
        let root = base + "/repo"
        try FileManager.default.createDirectory(atPath: root + "/.herdr", withIntermediateDirectories: true)
        for arguments in [["init", "-q", "-b", "main"], ["config", "user.email", "t@example.com"], ["config", "user.name", "T"],
                          ["commit", "-q", "--allow-empty", "-m", "first"]] {
            try CrewLauncherTestCase.git(root, arguments)
        }
        try """
        version = 1
        start_message = "Hello."

        [workspace]
        label = "fx"

        [board]
        tab = "fx-status"
        writer = "fx-lead"

        [[roles]]
        name = "fx-lead"
        prompt = "Lead {{NAME}}."

        [[roles]]
        name = "fx-dev"
        prompt = "Dev {{NAME}}."
        """.write(toFile: root + "/.herdr/crew.toml", atomically: true, encoding: .utf8)
        let cli = URL(fileURLWithPath: base + "/wooloo-crew")
        try "#!/bin/sh\nexit 0\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)

        let core = FakeCore()
        core.version = "0.1.23"
        core.machines = [["name": "build-box", "state": "connected", "version": "0.1.23"]]
        core.machineExec = { params in
            let line = params["line"] as? String ?? ""
            if line.contains("hc --version") { return (0, "hc=1\nclaude=1\nroot=/home/ci/wooloo\n", "") }
            if line.contains("hc --json get") { return (0, "{\"address\":\"t2\",\"parent\":\"hub-mac/t1\"}\n", "") }
            return (0, "", "")
        }
        let connection = CoreConnection(transport: core.connect())
        try connection.open()
        connections.append(connection)
        var tools = CrewLauncher.Tools(
            host: CrewBoardHost(
                validate: { root, relative, kind in
                    switch CrewManifest.validatePath(root: root, relative: relative, kind: kind == .file ? .file : .directory) {
                    case .success(let path): .success(path)
                    case .failure(let problem): .failure(CrewBoardReader.Failure(problem.message))
                    }
                },
                git: { directory, arguments in try CrewLauncherTestCase.git(directory, arguments) },
                parseManifest: { _, _ in .failure(CrewBoardReader.Failure("unused")) }),
            git: { directory, arguments, _, _ in try CrewLauncherTestCase.git(directory, arguments) },
            shell: { "/bin/zsh" })
        tools.timing = CrewLauncher.Timing(shellWait: 1, readyWait: 2, exitGrace: 0.05, poll: 0.001, lockWait: 0.3, fetch: 20, worktree: 20)
        let h = Harness(root: root, connection: connection, core: core, cli: cli, runtime: URL(fileURLWithPath: base + "/runtime"),
                        tools: tools, gitCalls: .init([]))
        let hosts = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo")
        try hosts.encode().write(toFile: h.common + "/" + CrewHosts.file, atomically: true, encoding: .utf8)
        return h
    }

    private func plan(_ h: Harness) throws -> CrewReply {
        try CrewPlanner.planReply(root: h.root, appSpace: nil, fresh: false, session: "crew-test", on: h.connection, host: h.tools.host,
                                  hostsAcceptance: .files(in: CrewHostsAcceptance.directory(in: h.runtime)))
    }

    @discardableResult
    private func start(_ h: Harness, _ plan: CrewReply) throws -> CrewReply {
        try CrewLauncher.start(root: h.root, space: "space-1", appSpace: nil, preview: plan.preview, revision: nil,
                               acceptedOptions: plan.claude?.fingerprint, acceptedRemote: plan.consentsFingerprint,
                               freshRoles: [], on: h.connection, hc: "/usr/local/bin/hc", session: "crew-test", crewCLI: h.cli,
                               runtimeRoot: h.runtime, cancellation: nil, tools: h.tools)
    }

    /// The crew up, with `fx-dev` running on build-box and its conversation recorded.
    private func started() throws -> Harness {
        let h = try harness()
        try start(h, try plan(h))
        XCTAssertEqual(remoteRuns(h), 1)
        XCTAssertEqual(try plan(h).actions.map(\.action), ["running", "running"])
        return h
    }

    private func remoteRuns(_ h: Harness) -> Int { h.runs().filter { $0.params["on"] != nil }.count }

    /// The lines that asked build-box for terminals.
    private func questions(_ h: Harness) -> [String] {
        h.core.callsTo("machine.exec").compactMap { $0.params["line"] as? String }.filter { $0.contains("hc --json ls") }
    }

    /// `fx-dev`'s terminal leaves the machine: Claude and its shell ended.
    private func endRole(_ h: Harness) { h.core.update { $0.terminals.removeAll { $0.address.hasPrefix("build-box/") } } }

    /// Another terminal of this crew, live on build-box.
    private func addOther(_ h: Harness, tab: String? = "fx-old") {
        var labels = ["crew.project": CrewPlanner.crewID(root: h.root), "herdr.space": "space-1", "herdr.tab": "old", "crew.kind": "claude"]
        labels["crew.tab"] = tab
        let terminal = CoreTerminal(address: "build-box/t9", labels: labels)
        h.core.update { $0.terminals.append(terminal) }
    }

    private static let unlisted = "fx-dev: build-box has a terminal of this crew that this core did not list; its role is left as it is. Preview again"
    private static let unread = "fx-dev: the terminals of build-box could not be read, so nothing says whether it runs there; its role is left as it is"
    private static let other = "fx-dev: build-box still runs fx-old, another role of this crew; stop it first"

    private func assertLeftAlone(_ h: Harness, _ warning: String, lead: String = "running", file: StaticString = #filePath, line: UInt = #line) throws {
        let before = remoteRuns(h)
        let plan = try plan(h)
        XCTAssertEqual(plan.actions.map(\.action), [lead, "skip"], file: file, line: line)
        XCTAssertTrue(plan.warnings.contains(warning), "\(plan.warnings)", file: file, line: line)
        XCTAssertNil(plan.consents, file: file, line: line)
        try start(h, plan)
        XCTAssertEqual(remoteRuns(h), before, "nothing is started on the machine", file: file, line: line)
    }

    // MARK: The machine that the list leaves out

    func testARoleThatRunsOnASlowMachineIsNotStartedAgain() throws {
        let h = try started()
        h.core.update { $0.slowMachines = ["build-box"] }
        try assertLeftAlone(h, Self.unlisted)
        // It is listed again: a running role, and nothing is asked of the machine.
        let asked = questions(h).count
        h.core.update { $0.slowMachines = [] }
        XCTAssertEqual(try plan(h).actions.map(\.action), ["running", "running"])
        XCTAssertEqual(questions(h).count, asked, "a listed role asks nothing")
    }

    func testEveryAnswerThatIsNotAListOfTerminalsLeavesTheRoleAlone() throws {
        let h = try started()
        h.core.update { $0.slowMachines = ["build-box"] }
        let answers: [(Int, String)] = [(1, ""), (0, ""), (0, "{\"terminals\":["), (0, "{\"terminals\":null}"), (0, "Permission denied\n"),
                                        (127, "{\"hidden_finished\":0,\"terminals\":[]}\n")]
        for (code, output) in answers {
            h.core.update { $0.terminalsAnswer = ["build-box": (code, output, "")] }
            try assertLeftAlone(h, Self.unread)
        }
    }

    func testAMachineWithoutHcIsNamedAsSuch() throws {
        let h = try harness()
        h.core.update { core in
            core.terminalsAnswer = ["build-box": (127, "", "sh: hc: not found")]
            core.machineExec = { params in
                (params["line"] as? String ?? "").contains("hc --version") ? (0, "hc=0\nclaude=1\nroot=/home/ci/wooloo\n", "") : (127, "", "")
            }
        }
        let plan = try plan(h)
        XCTAssertEqual(plan.warnings, ["`hc` is not on the PATH of build-box"])
        try assertLeftAlone(h, "`hc` is not on the PATH of build-box", lead: "create")
    }

    func testAMachineThatDoesNotAnswerIsAskedOnce() throws {
        let h = try harness()
        h.core.update { $0.overrides["machine.exec"] = { _ in nil } }
        let plan = try plan(h)
        XCTAssertEqual(plan.actions.map(\.action), ["create", "skip"])
        XCTAssertEqual(plan.warnings, [Self.unread])
        XCTAssertEqual(h.core.callsTo("machine.exec").count, 1, "each question can take seconds")
        XCTAssertEqual(questions(h).count, 1)
        try assertLeftAlone(h, Self.unread, lead: "create")
    }

    func testAMachineThatIsDownKeepsItsOwnSentenceAndIsNotAsked() throws {
        let h = try started()
        h.core.update { $0.unreachableMachines = ["build-box"] }
        let asked = h.core.callsTo("machine.exec").count
        try assertLeftAlone(h, "build-box is not connected (unreachable: timed out)")
        XCTAssertEqual(h.core.callsTo("machine.exec").count, asked)
    }

    func testOnlyARoleThatItsMachineSaysIsAbsentIsResumedThere() throws {
        let h = try started()
        let session = try XCTUnwrap(h.labels("fx-dev")?["crew.session"])
        endRole(h)
        let again = try plan(h)
        XCTAssertEqual(again.actions.map(\.action), ["running", "resume"])
        try start(h, again)
        XCTAssertEqual(remoteRuns(h), 2)
        XCTAssertEqual(h.labels("fx-dev")?["crew.session"], session)
    }

    func testTheMachineIsAskedByCrewAndNotByRole() throws {
        let h = try harness()
        _ = try plan(h)
        let question = try XCTUnwrap(questions(h).first)
        XCTAssertTrue(question.contains("crew.project=" + CrewPlanner.crewID(root: h.root)), question)
        XCTAssertFalse(question.contains("crew.tab"), question)
    }

    // MARK: Between the plan and the start

    func testAMachineThatTurnsSlowBetweenThePlanAndTheStartGetsNoSecondTerminal() throws {
        let h = try started()
        let terminal = try XCTUnwrap(h.terminals().first { $0.address.hasPrefix("build-box/") })
        endRole(h)
        let confirmed = try plan(h)
        XCTAssertEqual(confirmed.actions.map(\.action), ["running", "resume"])
        // The role runs there again (its machine came back, or another session started it) and this core's list misses it.
        h.core.update { $0.terminals.append(terminal); $0.slowMachines = ["build-box"] }
        XCTAssertThrowsError(try start(h, confirmed)) {
            XCTAssertTrue($0.localizedDescription.contains("The crew plan changed"), $0.localizedDescription)
        }
        // Nor when the machine says nothing.
        h.core.update { $0.terminalsAnswer = ["build-box": (1, "", "")] }
        XCTAssertThrowsError(try start(h, confirmed))
        XCTAssertEqual(remoteRuns(h), 1)
    }

    func testARoleThatIsUnreadInThePlanAndAbsentInTheStartNeedsANewPlan() throws {
        let h = try started()
        endRole(h)
        h.core.update { $0.terminalsAnswer = ["build-box": (1, "", "")] }
        let confirmed = try plan(h)
        h.core.update { $0.terminalsAnswer = [:] }
        XCTAssertThrowsError(try start(h, confirmed))
        XCTAssertEqual(remoteRuns(h), 1)
    }

    // MARK: Another role of the crew on the machine

    func testAnotherRoleThatTheListShowsLeavesThePlacedOneAloneInThePlanAndTheStart() throws {
        let h = try harness()
        addOther(h)
        try assertLeftAlone(h, Self.other, lead: "create")
        XCTAssertEqual(h.core.callsTo("machine.exec").filter { $0.params["on"] != nil }.count, 0, "the list already says it")
        XCTAssertNotNil(h.address("fx-lead"), "the local role starts")
    }

    func testAnotherRoleThatOnlyTheMachineTellsOfLeavesThePlacedOneAlone() throws {
        let h = try harness()
        addOther(h)
        h.core.update { $0.slowMachines = ["build-box"] }
        try assertLeftAlone(h, Self.unlisted, lead: "create")
    }

    func testATerminalOfTheCrewWithNoRoleDoesNotMakeTheMachineFree() throws {
        let h = try harness()
        addOther(h, tab: nil)
        try assertLeftAlone(h, Self.unlisted, lead: "create")
    }

    func testAnotherRoleThatAppearsBetweenThePlanAndTheStartStopsTheStart() throws {
        let h = try harness()
        let confirmed = try plan(h)
        XCTAssertEqual(confirmed.actions.map(\.action), ["create", "create"])
        addOther(h)
        XCTAssertThrowsError(try start(h, confirmed))
        XCTAssertEqual(h.runs().count, 0)
    }

    // MARK: A tab of the role here

    /// A role that ran here before it was placed left its stopped tab: resuming it would open twice a conversation that runs on the machine.
    func testAStoppedTabHereIsNotResumedWhileTheMachineDoesNotSayThatTheRoleIsAbsent() throws {
        let h = try started()
        let labels = try XCTUnwrap(h.labels("fx-dev")).merging(["herdr.tab": "here"]) { $1 }
        h.core.update {
            $0.terminals.append(CoreTerminal(address: "t7", labels: labels))
            $0.slowMachines = ["build-box"]
        }
        try assertLeftAlone(h, Self.unlisted)
        XCTAssertNil(h.core.lock.withLock { h.core.sent["t7"] }, "nothing is typed in the tab that is here")
    }
}
