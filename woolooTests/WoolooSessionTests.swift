import XCTest
@testable import wooloo

/// The Herdr TUI snapshot mapped into the backend-neutral session model, and the neutral
/// move rules checked against the snapshot's own (the ones `HerdrStore` uses today).
final class WoolooSessionTests: XCTestCase {
    private let backend = BackendID.tui(contextID: "agents")

    /// Two Spaces: w1 with a one-pane tab and a zoomed two-pane tab, w2 with one tab.
    private let snapshotJSON = """
    {
      "workspaces": [
        {"workspace_id": "w1", "label": "repo", "agent_status": "working", "active_tab_id": "w1:t1",
         "worktree": {"checkout_path": "/src/repo-feature"}},
        {"workspace_id": "w2", "label": "docs", "agent_status": null, "active_tab_id": "w2:t1"}
      ],
      "tabs": [
        {"tab_id": "w1:t1", "workspace_id": "w1", "label": "one", "agent_status": "blocked"},
        {"tab_id": "w1:t2", "workspace_id": "w1", "label": "two", "agent_status": "idle"},
        {"tab_id": "w2:t1", "workspace_id": "w2", "label": "docs", "agent_status": null}
      ],
      "panes": [
        {"pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "cwd": "/src/repo", "agent_status": "blocked"},
        {"pane_id": "w1:p2", "workspace_id": "w1", "tab_id": "w1:t2", "cwd": "/src/repo", "agent_status": "idle"},
        {"pane_id": "w1:p3", "workspace_id": "w1", "tab_id": "w1:t2", "cwd": null, "agent_status": "paused"},
        {"pane_id": "w2:p1", "workspace_id": "w2", "tab_id": "w2:t1", "cwd": "/src/docs"}
      ],
      "agents": [
        {"pane_id": "w1:p1", "workspace_id": "w1", "tab_id": "w1:t1", "agent": "claude",
         "display_agent": "Claude Code", "title": "fixing tests", "agent_status": "blocked",
         "state_labels": [["blocked", "needs input"]], "tokens": {"summary": "waiting for approval"},
         "state_change_seq": 7}
      ],
      "layouts": [
        {"tab_id": "w1:t1", "area": {"x": 0, "y": 0, "width": 120, "height": 40},
         "panes": [{"pane_id": "w1:p1", "rect": {"x": 0, "y": 0, "width": 120, "height": 40}}]},
        {"tab_id": "w1:t2", "area": {"x": 0, "y": 0, "width": 120, "height": 40}, "zoomed": true,
         "panes": [{"pane_id": "w1:p2", "rect": {"x": 0, "y": 0, "width": 60, "height": 40}},
                   {"pane_id": "w1:p3", "rect": {"x": 61, "y": 0, "width": 59, "height": 40}}]},
        {"tab_id": "w2:t1", "area": {"x": 0, "y": 0, "width": 120, "height": 40},
         "panes": [{"pane_id": "w2:p1", "rect": {"x": 0, "y": 0, "width": 120, "height": 40}}]}
      ],
      "focused_workspace_id": "w1", "focused_tab_id": "w1:t1", "focused_pane_id": "w1:p1"
    }
    """

    private func snapshot() throws -> HerdrSnapshot {
        try JSONDecoder().decode(HerdrSnapshot.self, from: Data(snapshotJSON.utf8))
    }

    func testStructureMapsOneToOne() throws {
        let session = try snapshot().session(backend: backend)
        XCTAssertEqual(session.backend, backend)
        XCTAssertEqual(session.capabilities, .herdrTUI)
        XCTAssertEqual(session.spaces.map(\.id), ["w1", "w2"])
        XCTAssertEqual(session.spaces[0].worktreePath, "/src/repo-feature")
        XCTAssertEqual(session.spaces[0].state, .working)
        XCTAssertNil(session.spaces[1].state)
        XCTAssertEqual(session.spaces[1].activeTabID, "w2:t1")
        XCTAssertEqual(session.tabs(in: "w1").map(\.id), ["w1:t1", "w1:t2"])
        XCTAssertEqual(session.panes(in: "w1:t2").map(\.id), ["w1:p2", "w1:p3"])
        XCTAssertEqual(session.panes[2].state, .other("paused"))
        XCTAssertNil(session.panes[3].state)
        XCTAssertEqual(session.layout(of: "w1:t2")?.zoomed, true)
        XCTAssertEqual(session.layout(of: "w1:t1")?.zoomed, false)
        XCTAssertEqual(session.layout(of: "w1:t2")?.panes.last?.rect, WoolooRect(x: 61, y: 0, width: 59, height: 40))
        XCTAssertEqual(session.focusedSpaceID, "w1")
        XCTAssertEqual(session.focusedTabID, "w1:t1")
        XCTAssertEqual(session.focusedPaneID, "w1:p1")
    }

    func testAgentKeepsWhatTheUIShows() throws {
        let source = try snapshot()
        let agent = try XCTUnwrap(source.session(backend: backend).agents.first)
        let tui = source.agents[0]
        XCTAssertEqual(agent.name, tui.displayName)
        XCTAssertEqual(agent.detail, tui.detail)
        XCTAssertEqual(agent.statusLabel, tui.displayStatus)
        XCTAssertEqual(agent.statusLabel, "needs input")
        XCTAssertEqual(agent.kind, "claude")
        XCTAssertEqual(agent.state, .blocked)
        XCTAssertTrue(agent.state.needsAttention)
        XCTAssertEqual(agent.progress, 7)
    }

    func testAgentStateVocabulary() {
        XCTAssertEqual(AgentState("working"), .working)
        XCTAssertEqual(AgentState("blocked"), .blocked)
        XCTAssertEqual(AgentState("error"), .error)
        XCTAssertEqual(AgentState("done"), .done)
        XCTAssertEqual(AgentState("idle"), .idle)
        XCTAssertEqual(AgentState("unknown"), .unknown)
        XCTAssertEqual(AgentState(nil), .unknown)
        XCTAssertEqual(AgentState("thinking"), .other("thinking"))
        XCTAssertTrue(AgentState.error.needsAttention)
        XCTAssertFalse(AgentState.done.needsAttention)
    }

    func testTUIBackendKeysKeepTheirFormat() throws {
        XCTAssertEqual(backend.persistentKey, "agents")
        XCTAssertEqual(try snapshot().session(backend: backend).spaceKey("w1"), "agents|w1")
        let remote = BackendID.tui(contextID: "ssh:box-1|agents|target:af5b478ea0f82ad4e0d63d3cf518cbb6")
        XCTAssertEqual(remote.persistentKey, remote.context)
        let core = BackendID.core(coreID: "0cb444fcc416473805fbe432ac9aaa8c", session: "default")
        XCTAssertEqual(core.persistentKey, "core:0cb444fcc416473805fbe432ac9aaa8c|default")
        XCTAssertNotEqual(core, BackendID.tui(contextID: core.context))
    }

    func testMoveRulesMatchTheSnapshotRules() throws {
        let source = try snapshot()
        let session = source.session(backend: backend)
        let tabIDs = source.tabs.map(\.tabID) + ["missing"]
        for from in tabIDs {
            for into in tabIDs + [nil] as [String?] {
                XCTAssertEqual(session.paneToSplit(fromTab: from, into: into),
                               source.paneToSplit(fromTab: from, into: into), "paneToSplit \(from) → \(into ?? "nil")")
            }
            for space in ["w1", "w2", "missing", nil] as [String?] {
                XCTAssertEqual(session.tabSpaceMoveRefusal(from, to: space),
                               source.tabSpaceMoveRefusal(from, to: space), "tabSpaceMoveRefusal \(from) → \(space ?? "nil")")
            }
        }
        for space in ["w1", "w2", "missing"] {
            for anchor in ["w1", "w2", "missing"] {
                for after in [false, true] {
                    XCTAssertEqual(session.spaceMoveIndex(space, beside: anchor, after: after),
                                   source.workspaceMoveIndex(space, beside: anchor, after: after))
                }
            }
        }
    }

    func testAReorderAnchorIsTheNeighbourOnTheSideMovedTo() throws {
        let session = try snapshot().session(backend: backend)
        XCTAssertEqual(session.spaces.map(\.id), ["w1", "w2"])
        XCTAssertNil(session.spaceReorderAnchor("w1", offset: -1), "Nothing above the first Space")
        XCTAssertEqual(session.spaceReorderAnchor("w1", offset: 1)?.anchor, "w2")
        XCTAssertEqual(session.spaceReorderAnchor("w1", offset: 1)?.after, true)
        XCTAssertEqual(session.spaceReorderAnchor("w2", offset: -1)?.anchor, "w1")
        XCTAssertEqual(session.spaceReorderAnchor("w2", offset: -1)?.after, false)
        XCTAssertNil(session.spaceReorderAnchor("w2", offset: 1), "Nothing below the last Space")
        XCTAssertNil(session.spaceReorderAnchor("missing", offset: 1))
        XCTAssertNil(session.spaceReorderAnchor("w1", offset: 0))
        // Each anchor really moves the Space, as dragging beside it does.
        for (space, offset) in [("w1", 1), ("w2", -1)] {
            let move = try XCTUnwrap(session.spaceReorderAnchor(space, offset: offset))
            XCTAssertNotNil(session.spaceMoveIndex(space, beside: move.anchor, after: move.after))
        }
    }

    func testCapabilitiesDriveTheMoveRules() throws {
        var open = BackendCapabilities.herdrTUI
        open.zoomedTabsRefuseMoves = false
        open.onlySinglePaneTabsMove = false
        let session = try snapshot().session(backend: backend, capabilities: open)
        XCTAssertEqual(session.paneToSplit(fromTab: "w1:t2", into: "w1:t1"), "w1:p2")
        XCTAssertEqual(session.paneToSplit(fromTab: "w1:t1", into: "w1:t2"), "w1:p1")
        XCTAssertNil(session.tabSpaceMoveRefusal("w1:t2", to: "w2"))
        open.movesTabsBetweenSpaces = false
        XCTAssertEqual(try snapshot().session(backend: backend, capabilities: open).tabSpaceMoveRefusal("w1:t1", to: "w2"),
                       "This server cannot move tabs between Spaces.")
    }

    /// The list is one list in the order it was given (#500): the waiting and the finished agents are read from it in that
    /// order, so the keys walk the list and pins stay first.
    func testTheWaitingAndFinishedAgentsAreReadFromTheListInItsOrder() {
        func agent(_ id: String, _ state: AgentState, pinned: Bool = false) -> WoolooAgent {
            WoolooAgent(paneID: id, spaceID: "w1", tabID: "w1:t1", kind: "claude", name: id, detail: nil,
                        state: state, statusLabel: "", progress: 0, pinned: pinned)
        }
        let groups = AgentListGroups([agent("pinned", .working, pinned: true), agent("a", .working),
                                      agent("b", .blocked), agent("c", .done), agent("d", .blocked),
                                      agent("e", .error)])
        XCTAssertEqual(groups.needsYou.map(\.paneID), ["b", "d"])
        XCTAssertEqual(groups.readyToReview.map(\.paneID), ["c"])
        XCTAssertEqual(groups.all.map(\.paneID), ["pinned", "a", "b", "c", "d", "e"], "No section moves a row")
        XCTAssertEqual(groups.nextFinished(after: "c")?.paneID, "c", "A single finished agent wraps to itself")
        XCTAssertNil(AgentListGroups([agent("a", .working)]).nextFinished(after: nil))
        let calm = AgentListGroups([agent("a", .working), agent("c", .idle)])
        XCTAssertEqual(calm.needsYou, [], "Without a blocked agent the list is unchanged")
        XCTAssertEqual(calm.all.map(\.paneID), ["a", "c"])
        XCTAssertFalse(calm.isEmpty)
        XCTAssertTrue(AgentListGroups([]).isEmpty)

        XCTAssertEqual(groups.nextWaiting(after: "a")?.paneID, "b", "From an agent that does not wait: the first")
        XCTAssertEqual(groups.nextWaiting(after: nil)?.paneID, "b")
        XCTAssertEqual(groups.nextWaiting(after: "b")?.paneID, "d")
        XCTAssertEqual(groups.nextWaiting(after: "d")?.paneID, "b", "Wraps around")
        XCTAssertNil(calm.nextWaiting(after: "a"))
    }

    /// A Space shows its most urgent agent, so one waiting agent outranks others at work.
    func testMostUrgentStateRanksWaitingOverWorkingOverDone() {
        XCTAssertEqual(AgentState.mostUrgent([.working, .blocked, .done]), .blocked)
        XCTAssertEqual(AgentState.mostUrgent([.done, .working, .idle]), .working)
        XCTAssertEqual(AgentState.mostUrgent([.idle, .done]), .done)
        XCTAssertEqual(AgentState.mostUrgent([.error, .working]), .error)
        XCTAssertNil(AgentState.mostUrgent([.unknown, .other("paused")]))
        XCTAssertNil(AgentState.mostUrgent([AgentState]()))
    }

    /// A Space with one tab is named alone; Herdr's numbered tabs read as "tab 2".
    func testAgentLocationNamesTabsOnlyWhenTheyHelp() {
        XCTAssertEqual(AgentLocation.text(space: "wooloo", tab: "1", tabsInSpace: 1), "wooloo")
        XCTAssertEqual(AgentLocation.text(space: "wooloo", tab: "2", tabsInSpace: 3), "wooloo · tab 2")
        XCTAssertEqual(AgentLocation.text(space: "wooloo", tab: "server", tabsInSpace: 2), "wooloo · server")
        XCTAssertEqual(AgentLocation.text(space: "wooloo", tab: nil, tabsInSpace: 2), "wooloo")
    }

    /// Space rows and badges say in words what their marks draw.
    func testSpokenStateAndAlertCounts() {
        XCTAssertEqual(AgentState.blocked.spokenName, "needs you")
        XCTAssertEqual(AgentState.done.spokenName, "done")
        XCTAssertEqual(HerdrAttentionBadge.spokenCounts(requests: 2, done: 1), "2 requests, 1 finished")
        XCTAssertEqual(HerdrAttentionBadge.spokenCounts(requests: 1, done: 0), "1 request")
        XCTAssertEqual(HerdrAttentionBadge.spokenCounts(requests: 0, done: 0), "")
    }
}
