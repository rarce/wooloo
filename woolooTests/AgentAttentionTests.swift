import XCTest
@testable import wooloo

/// What reaches the sidebar from herdr-core's status records (#497, `agent-attention`): the agent rows, the Space's bell,
/// the "Needs you" group and the next-waiting key all use one rule.
@MainActor
final class AgentAttentionTests: XCTestCase {
    private func status(_ state: String, kind: String? = nil, msg: String? = nil) -> CoreStatus {
        CoreStatus(state: state, app: "claude-code", msg: msg, title: nil, kind: kind)
    }

    private let structure = CoreStructure(spaces: [
        .init(id: "s1", name: "api", folder: "/src/api", tabs: [
            .init(id: "a", name: nil, root: .split(.right, ratio: 0.5, first: .terminal("t1"), second: .terminal("t2"))),
            .init(id: "b", name: nil, root: .split(.right, ratio: 0.5, first: .terminal("t3"), second: .terminal("t4"))),
        ]),
        .init(id: "s2", name: "docs", folder: "/src/docs", tabs: [.init(id: "c", name: nil, root: .terminal("t5"))]),
    ])

    private func session(_ terminals: [CoreTerminal]) -> WoolooSession {
        CoreSessionBackend.snapshot(of: structure, terminals: terminals, core: nil)
            .session(backend: .core(coreID: "core", session: "test"), capabilities: CoreSessionBackend.capabilities)
    }

    private var terminals: [CoreTerminal] {
        [
            // A subagent asks while the root works.
            CoreTerminal(address: "t1", argv: ["claude"], cwd: "/src/api", status: status("working"),
                         records: ["agent/1": status("blocked", kind: "permission")]),
            // A startup dialog before any root report.
            CoreTerminal(address: "t2", argv: ["claude"], cwd: "/src/api",
                         records: ["startup/trust": status("blocked", kind: "question", msg: "Trust this folder?")]),
            // A failure.
            CoreTerminal(address: "t3", argv: ["claude"], cwd: "/src/api", status: status("error")),
            // Working, with a record that is not a question.
            CoreTerminal(address: "t4", argv: ["claude"], cwd: "/src/api", status: status("working"),
                         records: ["bg/1": status("working")]),
            // Not an agent: no report at all.
            CoreTerminal(address: "t5", argv: ["/bin/zsh"], cwd: "/src/docs"),
        ]
    }

    func testAChildRecordsQuestionMakesTheAgentNeedYou() throws {
        let agents = session(terminals).agents
        XCTAssertEqual(agents.map(\.paneID), ["t1", "t2", "t3", "t4"], "t5 reported nothing and is no agent")
        XCTAssertEqual(agents.map(\.state), [.blocked, .blocked, .error, .working])
        XCTAssertEqual(agents[0].detail, "Waiting for permission", "no message: what it waits for")
        XCTAssertEqual(agents[1].detail, "Trust this folder?", "the message of the question")
    }

    /// #576: what tells an agent from the next one in its terminal is the program in front.
    func testAnAgentOfTheCoreIsKnownByTheProgramInFront() throws {
        func identity(pid: Int64?, app: String = "claude-code") throws -> HerdrAgent.Identity {
            var terminal = CoreTerminal(address: "t1", argv: ["zsh"], cwd: "/src/api",
                                        status: CoreStatus(state: "idle", app: app, msg: nil, title: nil))
            terminal.foreground = .init(cwd: nil, pid: pid)
            return try XCTUnwrap(CoreSessionBackend.snapshot(of: structure, terminals: [terminal], core: nil).agents.first).identity
        }
        XCTAssertEqual(try identity(pid: 7).processID, 7)
        XCTAssertTrue(try identity(pid: 7).isSame(as: identity(pid: 7)))
        XCTAssertFalse(try identity(pid: 7).isSame(as: identity(pid: 8)))
        XCTAssertFalse(try identity(pid: nil).isSame(as: identity(pid: nil, app: "codex")))
        XCTAssertTrue(try identity(pid: 7).isSame(as: identity(pid: nil)), "what is not known tells nothing apart")
    }

    /// #576: an open tray reads its target again by itself, which must not make another agent in the same pane the one shown.
    func testTheAgentShownInAPaneIsRememberedUntilThePersonIsToldOfAnother() {
        func agent(_ pane: String, _ pid: Int64?, kind: String? = "claude") -> HerdrAgent.Identity {
            HerdrAgent.Identity(paneID: pane, agent: kind, processID: pid)
        }
        var shown = ReviewNoteTargets.Shown()
        XCTAssertFalse(shown.isReplaced(by: agent("p1", 7)), "nobody was shown")
        shown.show(agent("p1", 7), live: ["p1", "p2"])
        shown.show(agent("p1", 8), live: ["p1", "p2"])
        XCTAssertTrue(shown.isReplaced(by: agent("p1", 8)))
        XCTAssertFalse(shown.isReplaced(by: agent("p1", nil)), "what is not known refuses nothing")
        XCTAssertFalse(shown.isReplaced(by: agent("p2", 9)))
        shown.told(of: agent("p1", 8))
        XCTAssertFalse(shown.isReplaced(by: agent("p1", 8)))

        // Between the two there is no agent, or the rules fall back to the one of another pane.
        shown.show(nil, live: [])
        shown.show(agent("p2", 9), live: ["p2"])
        shown.show(agent("p1", 10), live: ["p1", "p2"])
        XCTAssertTrue(shown.isReplaced(by: agent("p1", 10)))

        // The target moved while the first pane still had its agent: that one is no longer waited for.
        shown.show(agent("p2", 9), live: ["p1", "p2"])
        XCTAssertFalse(shown.isReplaced(by: agent("p1", 11)))

        // The program in front is learned later: from then on it tells the next one apart.
        shown.forget()
        shown.show(agent("p1", nil), live: ["p1"])
        shown.show(agent("p1", 7), live: ["p1"])
        XCTAssertTrue(shown.isReplaced(by: agent("p1", 8)))
        shown.forget()
        XCTAssertFalse(shown.isReplaced(by: agent("p1", 8)))
    }

    /// A rootless record with no app, in an unnamed terminal, is still named for its program: never for what it waits for.
    func testARowWithoutAnAppIsNamedForItsProgramNotItsWaitPhrase() throws {
        let terminal = CoreTerminal(address: "t1", argv: ["claude"], cwd: "/src/api",
                                    records: ["startup/trust": CoreStatus(state: "blocked", app: nil, msg: nil, title: nil, kind: "permission")])
        let snapshot = CoreSessionBackend.snapshot(of: structure, terminals: [terminal], core: nil)
        let agent = try XCTUnwrap(snapshot.agents.first)
        XCTAssertEqual(agent.detail, "Waiting for permission")
        XCTAssertEqual(agent.displayName, CoreProgram(terminal).name)
        XCTAssertNotEqual(agent.displayName, "Waiting for permission")
        let named = CoreTerminal(address: "t1", argv: ["claude"], cwd: "/src/api", name: "build",
                                 records: ["q": CoreStatus(state: "blocked", app: nil, msg: nil, title: nil)])
        XCTAssertEqual(CoreSessionBackend.snapshot(of: structure, terminals: [named], core: nil).agents.first?.displayName, "build")
    }

    func testAPaneKeepsTheStateOfItsAgent() {
        let panes = session(terminals).panes
        XCTAssertEqual(panes.first { $0.id == "t2" }?.state, .blocked)
        XCTAssertNil(panes.first { $0.id == "t5" }?.state)
    }

    func testTheWiringReadsTheRecordsAndTheSeenLabel() {
        // A subagent asks while the root works: the seen label of an earlier finished turn does not hide the question.
        let asking = CoreTerminal(address: "t", labels: ["herdr.seen": "9"], status: status("working"), turn: 9,
                                  records: ["q": status("blocked")])
        XCTAssertEqual(CoreSessionBackend.agentState(asking), "blocked", "the seen label does not hide a question")
        // The root itself asks: seen and turn do not matter either.
        let blockedRoot = CoreTerminal(address: "t", labels: ["herdr.seen": "9"], status: status("blocked"), turn: 9)
        XCTAssertEqual(CoreSessionBackend.agentState(blockedRoot), "blocked")
        // A record left blocked under a root at its prompt is a leftover, not a question (S2).
        let leftover = CoreTerminal(address: "t", labels: ["herdr.seen": "9"], status: status("done"), turn: 9,
                                    records: ["q": status("blocked")])
        XCTAssertEqual(CoreSessionBackend.agentState(leftover), "idle")
        let finished = CoreTerminal(address: "t", labels: ["herdr.seen": "9"], status: status("done"), turn: 9)
        XCTAssertEqual(CoreSessionBackend.agentState(finished), "idle")
        XCTAssertEqual(CoreSessionBackend.agentState(CoreTerminal(address: "t", status: status("waiting"), turn: 9)), "waiting")
    }

    func testTheBellTheGroupAndTheKeyCountTheSameAgents() throws {
        let session = session(terminals)
        XCTAssertEqual(SpaceAttention.blockedAgents(in: session.agents), ["s1": 2], "the error and the worker are not counted")
        let groups = AgentListGroups(session.agents)
        XCTAssertEqual(groups.needsYou.map(\.paneID), ["t1", "t2"])
        XCTAssertEqual(groups.all.map(\.paneID), ["t1", "t2", "t3", "t4"])
        XCTAssertEqual(groups.nextWaiting(after: nil)?.paneID, "t1")
        XCTAssertEqual(groups.nextWaiting(after: "t1")?.paneID, "t2")
        XCTAssertEqual(groups.nextWaiting(after: "t2")?.paneID, "t1")
        XCTAssertEqual(session.agents.filter { $0.state.needsYou }.count, 2)
        XCTAssertEqual(AgentState.mostUrgent(session.agents.map(\.state)), .blocked)
    }

    /// What tells one question from the next reaches the row (#497), and only while the agent is blocked.
    func testABlockedAgentCarriesWhatItAsks() {
        let agents = session([
            CoreTerminal(address: "t1", argv: ["claude"], cwd: "/src/api", status: status("blocked", kind: "question", msg: "answer: Tea or coffee?")),
            CoreTerminal(address: "t2", argv: ["claude"], cwd: "/src/api", status: status("working", msg: "Editing"),
                         records: ["agent/1": status("blocked", kind: "permission", msg: "approve Bash: ls")]),
            CoreTerminal(address: "t3", argv: ["claude"], cwd: "/src/api", status: status("working", msg: "Editing")),
        ]).agents
        XCTAssertEqual(agents.map(\.question), [AgentQuestion(kind: "question", text: "answer: Tea or coffee?"),
                                                AgentQuestion(kind: "permission", text: "approve Bash: ls"), nil])
    }

    func testAnErrorIsUrgentButNotAQuestion() {
        XCTAssertTrue(AgentState.error.needsAttention)
        XCTAssertFalse(AgentState.error.needsYou)
        XCTAssertTrue(AgentState.blocked.needsYou)
        for state in [AgentState.working, .done, .idle, .unknown, .other("waiting")] { XCTAssertFalse(state.needsYou) }
        XCTAssertEqual(AgentState.mostUrgent([.working, .error]), .error)
    }
}
