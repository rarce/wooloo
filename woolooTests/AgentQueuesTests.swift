import XCTest
@testable import wooloo

/// The counters of the AGENTS header and the line of what the list hides (`agent-list-order`).
final class AgentQueuesTests: XCTestCase {
    private let agents = [("a", AgentState.working), ("b", .blocked), ("c", .done), ("d", .blocked), ("e", .idle), ("f", .error)]
        .map { WoolooAgent(paneID: $0.0, spaceID: "s", tabID: "t", kind: "claude", name: $0.0, detail: nil, state: $0.1,
                           statusLabel: "", progress: 0) }

    private func queues(listed panes: Set<String>) -> AgentQueues {
        AgentQueues(all: AgentListGroups(agents), listed: agents.filter { panes.contains($0.paneID) })
    }

    func testTheCountersCountEveryAgentTheKeysReach() {
        let all = queues(listed: ["a", "b", "c", "d", "e", "f"])
        XCTAssertEqual(all.needsYou, 2, "an error asks nothing")
        XCTAssertEqual(all.ready, 1)
        XCTAssertNil(all.hiddenLine)
        let filtered = queues(listed: ["a"])
        XCTAssertEqual(filtered.needsYou, 2, "the filters change the list, not who waits")
        XCTAssertEqual(filtered.ready, 1)
    }

    func testALineSaysWhatTheFiltersHide() {
        XCTAssertEqual(queues(listed: ["a"]).hiddenLine, "2 waiting hidden · 1 done hidden")
        XCTAssertEqual(queues(listed: ["b", "c"]).hiddenLine, "1 waiting hidden")
        XCTAssertEqual(queues(listed: ["b", "d"]).hiddenLine, "1 done hidden")
        XCTAssertNil(queues(listed: ["b", "c", "d"]).hiddenLine, "nobody waits for a person among the others")
    }

    func testNothingIsCountedWithoutAgents() {
        let none = AgentQueues(all: AgentListGroups([]), listed: [])
        XCTAssertEqual(none, AgentQueues(all: AgentListGroups([agents[0]]), listed: [agents[0]]))
        XCTAssertEqual(none.needsYou, 0)
    }
}
