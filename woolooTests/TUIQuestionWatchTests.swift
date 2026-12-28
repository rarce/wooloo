import XCTest
@testable import wooloo

/// When wooloo reads a pane to find the question Herdr missed, and what it makes of the snapshot (#497).
final class TUIQuestionWatchTests: XCTestCase {
    private struct Unreadable: Error {}

    private var clock = Date(timeIntervalSince1970: 1_000)
    /// What each pane shows; a pane that is not here cannot be read.
    private var screens: [String: String] = [:]
    private var reads: [String] = []
    private var cost: TimeInterval = 0
    private lazy var watch = TUIQuestionWatch(now: { [unowned self] in clock })

    private let prompt = "● Done.\n\n────────────────────────\n❯\n────────────────────────\n  ? for shortcuts\n"

    private func form(_ question: String) -> String {
        "────────────────────────\n  Ask · Pick\n\n  \(question)\n  ❯ 1. [ ] A\n    2. [ ] B\n\n  ↑/↓ to navigate · space to toggle · esc to cancel\n"
    }

    private func snapshot(_ agents: [(pane: String, status: String, seq: Int)], kind: String = "claude") throws -> HerdrSnapshot {
        let object: [String: Any] = [
            "workspaces": [["workspace_id": "w1", "label": "a", "agent_status": "done"], ["workspace_id": "w2", "label": "b", "agent_status": "idle"]],
            "tabs": [["tab_id": "w1:t1", "workspace_id": "w1", "label": "1", "agent_status": "done"],
                     ["tab_id": "w2:t1", "workspace_id": "w2", "label": "1", "agent_status": "idle"]],
            "panes": agents.map { ["pane_id": $0.pane, "workspace_id": String($0.pane.prefix(2)), "tab_id": String($0.pane.prefix(2)) + ":t1",
                                   "agent_status": $0.status] },
            "agents": agents.map { ["pane_id": $0.pane, "workspace_id": String($0.pane.prefix(2)), "tab_id": String($0.pane.prefix(2)) + ":t1",
                                    "agent": kind, "agent_status": $0.status, "state_change_seq": $0.seq] as [String: Any] },
            "layouts": []
        ]
        return try JSONDecoder().decode(HerdrSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func resolve(_ snapshot: HerdrSnapshot, path: String = "/a.sock") -> HerdrSnapshot {
        watch.resolve(snapshot, path: path) { pane in
            reads.append(pane)
            clock.addTimeInterval(cost)
            guard let text = screens[pane] else { throw Unreadable() }
            return text
        }
    }

    private func status(_ snapshot: HerdrSnapshot, _ pane: String = "w1:p1") -> String? {
        snapshot.agents.first { $0.paneID == pane }?.agentStatus
    }

    func testAMissedQuestionBlocksItsAgentPaneTabAndSpace() throws {
        screens = ["w1:p1": form("Red or blue?"), "w2:p1": prompt]
        let session = resolve(try snapshot([("w1:p1", "done", 3), ("w2:p1", "idle", 4)])).session(backend: .tui(contextID: ""))
        XCTAssertEqual(session.agents.map(\.state), [.blocked, .idle])
        XCTAssertEqual(session.agents.map(\.statusLabel), ["blocked", "idle"])
        XCTAssertEqual(session.agents[0].question, AgentQuestion(kind: "question", text: "Pick Red or blue?"))
        XCTAssertEqual(session.panes.map(\.state), [.blocked, .idle])
        XCTAssertEqual(session.tabs.map(\.state), [.blocked, .idle])
        XCTAssertEqual(session.spaces.map(\.state), [.blocked, .idle])
        XCTAssertEqual(AgentListGroups(session.agents).needsYou.map(\.paneID), ["w1:p1"])
    }

    func testOnlyClaudeAtRestIsRead() throws {
        screens = ["w1:p1": form("Red or blue?")]
        for state in ["working", "blocked", "unknown"] {
            let reported = try snapshot([("w1:p1", state, 3)])
            XCTAssertEqual(resolve(reported), reported, "Herdr's own word stands")
        }
        let codex = try snapshot([("w1:p1", "done", 3)], kind: "codex")
        XCTAssertEqual(resolve(codex), codex)
        XCTAssertEqual(reads, [])
        XCTAssertNil(watch.nextLook)
    }

    /// An agent at rest costs two reads for each time it stops, and none after them, however many events arrive.
    func testAnAgentAtRestIsReadTwiceAndNoMore() throws {
        screens = ["w1:p1": prompt]
        let done = try snapshot([("w1:p1", "done", 3)])
        for _ in 0..<5 { XCTAssertEqual(resolve(done), done) }
        XCTAssertEqual(reads.count, 1)
        XCTAssertEqual(watch.nextLook, clock.addingTimeInterval(TUIQuestionWatch.openInterval))
        clock.addTimeInterval(TUIQuestionWatch.openInterval)
        _ = resolve(done)
        XCTAssertEqual(reads.count, 2)
        XCTAssertNil(watch.nextLook)
        clock.addTimeInterval(3600)
        _ = resolve(done)
        XCTAssertEqual(reads.count, 2)
        _ = resolve(try snapshot([("w1:p1", "done", 5)]))
        XCTAssertEqual(reads.count, 3, "it worked again and stopped")
    }

    /// The form can appear just after Herdr says the agent stopped.
    func testTheSecondLookFindsAFormThatCameLate() throws {
        screens = ["w1:p1": prompt]
        let done = try snapshot([("w1:p1", "done", 3)])
        XCTAssertEqual(status(resolve(done)), "done")
        screens = ["w1:p1": form("Red or blue?")]
        clock.addTimeInterval(TUIQuestionWatch.openInterval)
        XCTAssertEqual(status(resolve(done)), "blocked")
    }

    /// Esc closes a form and Herdr reports nothing. One look that misses it is not enough: between an answer and `working`
    /// the form is gone and Herdr still says `done`, which would read as a finished turn.
    func testAClosedFormEndsAfterTwoLooks() throws {
        screens = ["w1:p1": form("Red or blue?")]
        let done = try snapshot([("w1:p1", "done", 3)])
        XCTAssertEqual(status(resolve(done)), "blocked")
        screens = ["w1:p1": prompt]
        XCTAssertEqual(status(resolve(done)), "blocked", "not due yet")
        clock.addTimeInterval(TUIQuestionWatch.openInterval)
        XCTAssertEqual(status(resolve(done)), "blocked")
        clock.addTimeInterval(TUIQuestionWatch.closeInterval)
        XCTAssertEqual(status(resolve(done)), "done")
        XCTAssertNil(watch.nextLook)
        // Answered instead: `working` ends it at once.
        screens = ["w1:p1": form("Cat or dog?")]
        XCTAssertEqual(status(resolve(try snapshot([("w1:p1", "done", 5)]))), "blocked")
        XCTAssertEqual(status(resolve(try snapshot([("w1:p1", "working", 6)]))), "working")
        XCTAssertNil(watch.nextLook)
    }

    func testTheNextQuestionOfATurnIsTheOneShown() throws {
        screens = ["w1:p1": form("Red or blue?")]
        let done = try snapshot([("w1:p1", "done", 3)])
        let first = resolve(done).agents[0].question
        screens = ["w1:p1": form("Cat or dog?")]
        clock.addTimeInterval(TUIQuestionWatch.openInterval)
        let second = try XCTUnwrap(resolve(done).agents[0].question)
        XCTAssertTrue(second.isKnownToDiffer(from: first))
    }

    /// An unreadable screen says nothing: an open question stays open, and the other panes are not tried one by one.
    func testAFailedReadKeepsWhatWasKnownAndWaits() throws {
        screens = ["w1:p1": form("Red or blue?")]
        let both = try snapshot([("w1:p1", "done", 3), ("w1:p2", "done", 4), ("w1:p3", "done", 5)])
        let resolved = resolve(both)
        XCTAssertEqual(resolved.agents.map(\.agentStatus), ["blocked", "done", "done"])
        XCTAssertEqual(reads, ["w1:p1", "w1:p2"])
        screens = [:]
        clock.addTimeInterval(TUIQuestionWatch.openInterval)
        XCTAssertEqual(status(resolve(both)), "blocked")
        XCTAssertEqual(reads, ["w1:p1", "w1:p2", "w1:p1"])
        _ = resolve(both)
        XCTAssertEqual(reads.count, 3, "not again at once")
        screens = ["w1:p1": prompt, "w1:p2": prompt, "w1:p3": form("Cat or dog?")]
        clock.addTimeInterval(TUIQuestionWatch.retryInterval)
        XCTAssertEqual(status(resolve(both), "w1:p3"), "blocked")
    }

    /// Many agents behind a slow connection do not hold the snapshot: the rest are read right after it.
    func testReadsPastTheBudgetWaitForTheNextLook() throws {
        cost = 0.8
        let panes = (1...5).map { "w1:p\($0)" }
        for pane in panes { screens[pane] = form("Red or blue?") }
        let all = try snapshot(panes.enumerated().map { ($0.element, "done", $0.offset + 1) })
        XCTAssertEqual(resolve(all).agents.filter { $0.agentStatus == "blocked" }.count, 2)
        XCTAssertLessThanOrEqual(try XCTUnwrap(watch.nextLook), clock)
        cost = 0
        XCTAssertEqual(resolve(all).agents.filter { $0.agentStatus == "blocked" }.count, 5)
    }

    func testAnotherServerOrALostConnectionStartsAgain() throws {
        screens = ["w1:p1": prompt]
        let done = try snapshot([("w1:p1", "done", 3)])
        _ = resolve(done)
        _ = resolve(done, path: "/b.sock")
        XCTAssertEqual(reads.count, 2, "the same pane ID in another session")
        watch.reset()
        XCTAssertNil(watch.nextLook)
        _ = resolve(done, path: "/b.sock")
        XCTAssertEqual(reads.count, 3)
    }
}
