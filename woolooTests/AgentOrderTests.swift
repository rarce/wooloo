import XCTest
@testable import wooloo

/// The order of the agent list (#500, `agent-list-order`): Space, tab, pane, and never the state.
final class AgentOrderTests: XCTestCase {
    private func agent(_ pane: String, space: String? = "s1", tab: String? = "t1", _ state: AgentState = .working,
                       pinned: Bool = false) -> WoolooAgent {
        WoolooAgent(paneID: pane, spaceID: space, tabID: tab, kind: "claude", name: pane, detail: nil, state: state,
                    statusLabel: "", progress: 0, pinned: pinned)
    }

    /// s1 has tabs t1 (p1, p2) and t2 (p3); s2 has t3 (p4).
    private func session() -> WoolooSession {
        func space(_ id: String) -> WoolooSpace {
            WoolooSpace(id: id, label: id, state: nil, activeTabID: nil, worktreePath: nil)
        }
        func tab(_ id: String, _ space: String) -> WoolooTab { WoolooTab(id: id, spaceID: space, label: id, state: nil) }
        func pane(_ id: String, _ space: String, _ tab: String) -> WoolooPane {
            WoolooPane(id: id, spaceID: space, tabID: tab, cwd: nil, state: nil)
        }
        return WoolooSession(backend: .tui(contextID: "x"), capabilities: .herdrTUI,
                             spaces: [space("s1"), space("s2")],
                             tabs: [tab("t1", "s1"), tab("t2", "s1"), tab("t3", "s2")],
                             panes: [pane("p1", "s1", "t1"), pane("p2", "s1", "t1"), pane("p3", "s1", "t2"), pane("p4", "s2", "t3")],
                             agents: [], layouts: [], focusedSpaceID: nil, focusedTabID: nil, focusedPaneID: nil)
    }

    private func listed(_ agents: [WoolooAgent]) -> [String] {
        AgentOrder.listed(agents, in: session()).map(\.paneID)
    }

    func testTheListFollowsSpaceThenTabThenPane() {
        let agents = [agent("p4", space: "s2", tab: "t3"), agent("p3", tab: "t2"), agent("p2"), agent("p1")]
        XCTAssertEqual(listed(agents), ["p1", "p2", "p3", "p4"])
    }

    /// Every state of every agent, in every combination: the order never depends on it.
    func testNoChangeOfStateMovesARow() {
        let states: [AgentState] = [.working, .blocked, .done, .idle, .error, .unknown, .other("waiting")]
        let places = [("p4", "s2", "t3"), ("p3", "s1", "t2"), ("p2", "s1", "t1"), ("p1", "s1", "t1")]
        for first in states {
            for second in states {
                let agents = places.enumerated().map { index, place in
                    agent(place.0, space: place.1, tab: place.2, index % 2 == 0 ? first : second)
                }
                XCTAssertEqual(listed(agents), ["p1", "p2", "p3", "p4"], "\(first) \(second)")
            }
        }
    }

    func testTheOrderThatCameIsKeptWhenPlacesAreEqualOrUnknown() {
        // A pane the session does not list has no pane position: it follows those that have one, in tab and Space order.
        let agents = [agent("zz"), agent("p2"), agent("p1"), agent("ghost", space: "gone", tab: "gone"),
                      agent("another", space: "gone", tab: "gone")]
        XCTAssertEqual(listed(agents), ["p1", "p2", "zz", "ghost", "another"])
        XCTAssertEqual(AgentOrder.order([.init(space: 1, tab: 0, pane: 0), .init(space: 1, tab: 0, pane: 0),
                                         .init(space: 0, tab: 5, pane: 9)]), [2, 0, 1], "equal places keep their order")
    }

    func testPinnedAgentsStayFirstEachGroupInTheOrderOfTheTabs() {
        let agents = [agent("p4", space: "s2", tab: "t3"), agent("p3", tab: "t2", pinned: true), agent("p1"),
                      agent("p2", pinned: true)]
        XCTAssertEqual(listed(agents), ["p2", "p3", "p1", "p4"])
    }

    /// An agent that does not say its Space or tab is placed by its pane.
    func testAnAgentWithoutASpaceOrTabTakesThemFromItsPane() {
        let agents = [agent("p4", space: "s2", tab: "t3"), agent("p3", space: nil, tab: nil), agent("p1", space: nil, tab: "t1"),
                      agent("p2", space: "s1", tab: nil)]
        XCTAssertEqual(listed(agents), ["p1", "p2", "p3", "p4"])
    }

    func testAnUnknownSpaceOrTabGoesAfterTheKnownOnes() {
        let places: [AgentOrder.Place] = [.init(space: nil, tab: nil, pane: 0), .init(space: 1, tab: nil, pane: 0),
                                          .init(space: 1, tab: 2, pane: nil), .init(space: 0, tab: 0, pane: 0)]
        XCTAssertEqual(AgentOrder.order(places), [3, 2, 1, 0])
    }

    /// The keys read the one list in its order: a state change in between moves nothing, and they wrap.
    func testTheKeysWalkTheListInTabOrderWhateverTheStates() {
        let arrival = [agent("p4", space: "s2", tab: "t3", .done), agent("p3", tab: "t2", .blocked), agent("p2", .done),
                       agent("p1", .blocked)]
        var groups = AgentListGroups(AgentOrder.listed(arrival, in: session()))
        XCTAssertEqual(groups.all.map(\.paneID), ["p1", "p2", "p3", "p4"])
        XCTAssertEqual(groups.nextWaiting(after: nil)?.paneID, "p1")
        XCTAssertEqual(groups.nextWaiting(after: "p1")?.paneID, "p3")
        XCTAssertEqual(groups.nextWaiting(after: "p3")?.paneID, "p1", "wraps")
        XCTAssertEqual(groups.nextFinished(after: "p2")?.paneID, "p4")
        XCTAssertEqual(groups.nextFinished(after: "p4")?.paneID, "p2")
        // p4 asks and p1 finishes: the rows stay, the keys follow.
        let changed = [agent("p4", space: "s2", tab: "t3", .blocked), agent("p3", tab: "t2", .blocked), agent("p2", .done),
                       agent("p1", .done)]
        groups = AgentListGroups(AgentOrder.listed(changed, in: session()))
        XCTAssertEqual(groups.all.map(\.paneID), ["p1", "p2", "p3", "p4"])
        XCTAssertEqual(groups.nextWaiting(after: "p3")?.paneID, "p4")
        XCTAssertEqual(groups.nextFinished(after: "p1")?.paneID, "p2")
    }

    /// The order is a pure function of the places: a permutation of any input sorts to the same list.
    func testAnyArrivalOrderGivesTheSameList() {
        let all = [agent("p1"), agent("p2"), agent("p3", tab: "t2"), agent("p4", space: "s2", tab: "t3")]
        let expected = ["p1", "p2", "p3", "p4"]
        var seed: UInt64 = 7
        for _ in 0..<50 {
            var shuffled = all
            for index in shuffled.indices.reversed() {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                shuffled.swapAt(index, Int(seed >> 33) % (index + 1))
            }
            XCTAssertEqual(listed(shuffled), expected)
        }
    }
}
