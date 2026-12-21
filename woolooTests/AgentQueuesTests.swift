import XCTest
@testable import wooloo

/// The counters and the hidden line of the agent list without sections (#500).
final class AgentQueuesTests: XCTestCase {
    private func agent(_ pane: String, _ state: AgentState) -> WoolooAgent {
        WoolooAgent(paneID: pane, spaceID: "s", tabID: "t", kind: "claude", name: pane, detail: nil, state: state,
                    statusLabel: "", progress: 0)
    }

    private let list = [("a", AgentState.working), ("b", .blocked), ("c", .done), ("d", .blocked), ("e", .idle), ("f", .done)]
        .map { WoolooAgent(paneID: $0.0, spaceID: "s", tabID: "t", kind: "claude", name: $0.0, detail: nil, state: $0.1,
                           statusLabel: "", progress: 0) }

    private func queues(shown: Bool = true, out: Set<String> = [], waiting: Int = 0, finished: Int = 0,
                        of agents: [WoolooAgent]? = nil) -> AgentQueues {
        AgentQueues(listed: agents ?? list, listShown: shown, notFullyInView: out, hiddenWaiting: waiting, hiddenFinished: finished)
    }

    func testNoCounterWhileEveryWaitingRowIsInView() {
        let all = queues()
        XCTAssertNil(all.needsYou)
        XCTAssertNil(all.ready)
        XCTAssertNil(all.hiddenLine)
    }

    /// (a): any waiting row, not only the first, out of view shows the counter; (b): it goes to the first one out of view.
    func testTheCounterShowsWhenAnyWaitingRowIsOutOfViewAndGoesToTheFirstOne() {
        let second = queues(out: ["d"])
        XCTAssertEqual(second.needsYou, .init(count: 2, target: "d"), "b is in view, d is not")
        let both = queues(out: ["d", "b", "zz"])
        XCTAssertEqual(both.needsYou, .init(count: 2, target: "b"))
        XCTAssertNil(both.ready, "a row that is not asked about does not make the other counter show")
    }

    func testTheCounterShowsWhenCrewOrBoardHidesTheListAndGoesToTheFirstRow() {
        let hidden = queues(shown: false)
        XCTAssertEqual(hidden.needsYou, .init(count: 2, target: "b"))
        XCTAssertEqual(hidden.ready, .init(count: 2, target: "c"))
        XCTAssertNil(queues(shown: false, of: [agent("a", .working)]).needsYou, "nothing waits: no counter")
    }

    /// (f): the same rules for the finished agents.
    func testTheReadyCounterFollowsTheSameRules() {
        XCTAssertEqual(queues(out: ["f"]).ready, .init(count: 2, target: "f"))
        XCTAssertEqual(queues(out: ["c", "f"]).ready, .init(count: 2, target: "c"))
        XCTAssertNil(queues(out: ["b"]).ready)
    }

    /// (c) and (d): N counts the listed rows; agents the filters hide are in the line, and no counter shows for them.
    func testWaitingAgentsHiddenByTheFiltersMakeTheLineNotTheCounter() {
        let none = [agent("a", .working), agent("e", .idle)]
        let hidden = queues(out: ["a"], waiting: 3, finished: 1, of: none)
        XCTAssertNil(hidden.needsYou)
        XCTAssertNil(hidden.ready)
        XCTAssertEqual(hidden.hiddenLine, "3 waiting hidden · 1 ready hidden")
        XCTAssertEqual(queues(waiting: 2).hiddenLine, "2 waiting hidden")
        XCTAssertEqual(queues(finished: 1).hiddenLine, "1 ready hidden")
    }

    /// (e)
    func testNoLineWhenNothingIsHidden() {
        XCTAssertNil(queues(waiting: 0, finished: 0).hiddenLine)
    }

    func testTheCountIsTheListedRowsWhateverTheyShow() {
        XCTAssertEqual(queues(out: ["b"], waiting: 4).needsYou?.count, 2, "the four hidden elsewhere are in the line")
    }
}
