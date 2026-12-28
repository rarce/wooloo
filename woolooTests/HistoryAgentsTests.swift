import XCTest
@testable import wooloo

final class HistoryAgentsTests: XCTestCase {
    private func reading() -> HistoryReading {
        var reading = HistoryReading()
        reading.checkout = "/repo"
        reading.worktrees = [("/repo", "main"), ("/repo/.worktrees/dev", "crew/1"), ("/repo/.worktrees/dev-2", "crew/2"), ("/work/alone", nil)]
            .map { HistoryWorktree(path: $0.0, head: "a", branch: $0.1.map { Data($0.utf8) }) }
        return reading
    }

    private func match(roles: [String: String] = [:], _ panes: ReviewWorktrees.Pane...) -> [String: HistoryAgent] {
        HistoryAgents.byWorktree(reading(), roles: roles, panes: panes, canonical: ReviewWorktrees.normalized)
    }

    /// Each pane is of the innermost worktree that holds its folder.
    func testAPaneNamesTheWorktreeItIsIn() {
        XCTAssertEqual(match(.init(cwd: "/repo/Sources", agent: "lead", agentStatus: "idle"),
                             .init(cwd: "/repo/.worktrees/dev/src/", agent: "claude", agentStatus: "working"),
                             .init(cwd: "/elsewhere", agent: "other", agentStatus: "working")),
                       ["/repo": HistoryAgent(name: "lead", state: .idle),
                        "/repo/.worktrees/dev": HistoryAgent(name: "claude", state: .working)])
    }

    /// The name and the state are of the same agent.
    func testOfSeveralAgentsTheOneThatNeedsThePersonIsNamed() {
        func pane(_ agent: String?, _ status: String) -> ReviewWorktrees.Pane { .init(cwd: "/repo/.worktrees/dev", agent: agent, agentStatus: status) }
        for (states, name) in [(["idle", "blocked", "working"], "agent 1"), (["working", "idle", "error"], "agent 2"), (["idle", "working"], "agent 1"),
                               (["done", "working"], "agent 0"), (["working", "working"], "agent 0")] {
            let panes = states.enumerated().map { pane("agent \($0.offset)", $0.element) }
            let found = HistoryAgents.byWorktree(reading(), roles: [:], panes: panes, canonical: ReviewWorktrees.normalized)
            XCTAssertEqual(found["/repo/.worktrees/dev"]?.name, name, "\(states)")
            XCTAssertEqual(found["/repo/.worktrees/dev"]?.state, AgentState(states[Int(name.suffix(1))!]))
        }
    }

    func testTheRoleOfTheCrewGoesBeforeTheNameOfTheAgent() {
        XCTAssertEqual(match(roles: ["/repo/.worktrees/dev": "dev", "/repo/.worktrees/dev-2": "dev-2"],
                             .init(cwd: "/repo/.worktrees/dev", agent: "claude", agentStatus: "blocked")),
                       ["/repo/.worktrees/dev": HistoryAgent(name: "dev", state: .blocked),
                        "/repo/.worktrees/dev-2": HistoryAgent(name: "dev-2", state: nil)])
    }

    /// A terminal without an agent is nobody, and the branch's name isn't repeated.
    func testAShellIsNotAnAgent() {
        XCTAssertEqual(match(.init(cwd: "/repo/.worktrees/dev", agent: nil, agentStatus: nil), .init(cwd: "/work/alone", agent: nil, agentStatus: nil),
                             .init(cwd: nil, agent: "lost", agentStatus: "working")), [:])
        XCTAssertEqual(match(.init(cwd: "/work/alone", agent: "claude", agentStatus: "done")),
                       ["/work/alone": HistoryAgent(name: "claude", state: .done)])
    }

    func testThePanesAreThoseOfEverySpaceOnThisMachine() {
        func pane(_ id: String, _ space: String, _ state: AgentState?) -> WoolooPane {
            WoolooPane(id: id, spaceID: space, tabID: "t", cwd: "/" + id, state: state)
        }
        func agent(_ pane: String, _ state: AgentState) -> WoolooAgent {
            WoolooAgent(paneID: pane, spaceID: nil, tabID: nil, kind: "claude", name: "agent " + pane, detail: nil, state: state,
                        statusLabel: "Shown", progress: 0)
        }
        let session = WoolooSession(backend: BackendID(kind: .core, context: "test"), capabilities: .herdrTUI, spaces: [], tabs: [],
                                    panes: [pane("a", "one", nil), pane("b", "two", .working), pane("host/c", "one", .working), pane("d", "one", .unknown)],
                                    agents: [agent("a", .other("thinking")), agent("host/c", .working)], layouts: [],
                                    focusedSpaceID: nil, focusedTabID: nil, focusedPaneID: nil)
        XCTAssertEqual(HistoryAgents.panes(of: session), [
            .init(cwd: "/a", agent: "agent a", agentStatus: "thinking"), .init(cwd: "/b", agent: nil, agentStatus: "working"),
            .init(cwd: "/d", agent: nil, agentStatus: nil),
        ])
        XCTAssertEqual(HistoryAgents.panes(of: nil), [])
    }
}
