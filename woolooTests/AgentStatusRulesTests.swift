import XCTest
@testable import wooloo

/// What makes an agent "need you" (#497, `agent-attention`): the pure rules over herdr-core's status records, and how the
/// records decode. Foundation-only, so they run without a Mac.
final class AgentStatusRulesTests: XCTestCase {
    private func status(_ state: String, kind: String? = nil, msg: String? = nil, app: String? = "claude-code") -> CoreStatus {
        CoreStatus(state: state, app: app, msg: msg, title: nil, kind: kind)
    }

    private func state(root: CoreStatus?, records: [String: CoreStatus] = [:], turn: UInt64? = 0, seen: UInt64? = nil) -> String? {
        AgentStatusRules.effective(root: root, records: records, turn: turn, seen: seen)?.state
    }

    // MARK: The rules

    func testABlockedRootNeedsYouWhateverTheSeenLabelAndTheTurnSay() {
        for turn in [UInt64(0), 1, 9, 100] {
            for seen in [nil, 0, 1, 9, 200] as [UInt64?] {
                XCTAssertEqual(state(root: status("blocked"), turn: turn, seen: seen), "blocked", "turn \(turn), seen \(String(describing: seen))")
            }
        }
    }

    /// `blocked`, `working` and `error` never turn into `done` or `idle` by `herdr.seen` or the turn.
    func testBlockedWorkingAndErrorAreNeverReadAsFinished() {
        for word in ["blocked", "working", "error"] {
            for turn in [nil, 0, 1, 5, 99] as [UInt64?] {
                for seen in [nil, 0, 1, 5, 99] as [UInt64?] {
                    XCTAssertEqual(state(root: status(word), turn: turn, seen: seen), word)
                }
            }
        }
    }

    func testAStateWooloodoesNotKnowStaysAsItCame() {
        XCTAssertEqual(state(root: status("waiting"), turn: 7, seen: 1), "waiting", "not read through the seen label")
        XCTAssertEqual(state(root: status("waiting"), turn: 1, seen: 7), "waiting")
        XCTAssertEqual(state(root: status("unknown")), "unknown")
    }

    func testIdleAndDoneGoThroughTheSeenLabel() {
        XCTAssertEqual(state(root: status("done"), turn: 4, seen: 4), "idle")
        XCTAssertEqual(state(root: status("idle"), turn: 5, seen: 4), "done")
        XCTAssertEqual(state(root: status("done"), turn: 4, seen: nil), "done", "the report stands without the label")
        XCTAssertEqual(state(root: status("idle"), turn: 4, seen: nil), "idle")
    }

    func testAnErrorRootStaysAnErrorEvenWithABlockedChild() {
        XCTAssertEqual(state(root: status("error"), records: ["sub": status("blocked")]), "error")
    }

    func testABlockedChildNeedsYouWhileTheRootWorks() {
        XCTAssertEqual(state(root: status("working"), records: ["sub/agent-1": status("blocked", kind: "permission")], turn: 3, seen: 3),
                       "blocked")
    }

    /// A subagent's question happens inside the main turn: a root back at idle or done with a record still blocked is a
    /// leftover, and does not hold "needs you".
    /// The words are the child's: the root's message says what it was doing, not what is asked.
    func testTheBlockedChildSpeaksWithItsOwnWordsNeverTheRoots() {
        let effective = AgentStatusRules.effective(root: status("working", msg: "Editing Foo.swift"),
                                                   records: ["sub": status("blocked", kind: "permission")], turn: 0, seen: nil)
        XCTAssertNil(effective?.msg)
        XCTAssertEqual(effective.flatMap { AgentStatusRules.detail(of: $0, terminalTitle: "title") }, "Waiting for permission")
        let spoken = AgentStatusRules.effective(root: status("working", msg: "Editing Foo.swift"),
                                                records: ["sub": status("blocked", kind: "question", msg: "Which file?")], turn: 0, seen: nil)
        XCTAssertEqual(spoken.flatMap { AgentStatusRules.detail(of: $0, terminalTitle: nil) }, "Which file?")
    }

    func testOneRuleSaysWhoNeedsYou() {
        func needs(_ root: CoreStatus?, _ records: [String: CoreStatus] = [:]) -> Bool {
            AgentStatusRules.needsYou(root: root, records: records)
        }
        XCTAssertTrue(needs(status("blocked")))
        XCTAssertTrue(needs(status("working"), ["a": status("blocked")]))
        XCTAssertTrue(needs(nil, ["a": status("blocked")]))
        XCTAssertFalse(needs(status("idle"), ["a": status("blocked")]))
        XCTAssertFalse(needs(status("done"), ["a": status("blocked")]))
        XCTAssertFalse(needs(status("error"), ["a": status("blocked")]))
        XCTAssertFalse(needs(status("working"), ["a": status("error")]))
        XCTAssertFalse(needs(nil))
        // Always as `effective` says.
        for root in [nil, status("working"), status("idle"), status("done"), status("error"), status("blocked")] as [CoreStatus?] {
            for child in ["working", "blocked", "error"] {
                XCTAssertEqual(needs(root, ["c": status(child)]),
                               AgentStatusRules.effective(root: root, records: ["c": status(child)], turn: 0, seen: nil)?.state == "blocked",
                               "root \(String(describing: root?.state)), child \(child)")
            }
        }
    }

    func testABlockedChildDoesNotCountOnceTheRootIsIdleOrDone() {
        for root in ["idle", "done"] {
            XCTAssertEqual(state(root: status(root), records: ["sub/agent-1": status("blocked")], turn: 3, seen: 3), "idle", "root \(root)")
            XCTAssertEqual(state(root: status(root), records: ["sub/agent-1": status("blocked")], turn: 4, seen: 3), "done", "root \(root)")
        }
    }

    func testAChildThatIsNotBlockedChangesNothing() {
        XCTAssertEqual(state(root: status("working"), records: ["bg": status("working"), "x": status("error")]), "working")
        XCTAssertEqual(state(root: status("done"), records: ["bg": status("idle")], turn: 2, seen: 2), "idle")
    }

    func testWithNoRootOnlyABlockedChildMakesAnAgent() {
        XCTAssertEqual(state(root: nil, records: ["startup/trust": status("blocked", kind: "permission")]), "blocked")
        XCTAssertNil(state(root: nil, records: ["bg": status("working")]), "no agent without a root or a question")
        XCTAssertNil(state(root: nil))
    }

    func testTheBlockedChildThatSpeaksIsTheFirstById() {
        let records = ["z": status("blocked", kind: "auth", msg: "last"), "a": status("blocked", kind: "question", msg: "first"),
                       "m": status("working")]
        let effective = AgentStatusRules.effective(root: status("working", msg: "busy"), records: records, turn: 0, seen: nil)
        XCTAssertEqual(effective?.msg, "first")
        XCTAssertEqual(effective?.kind, "question")
        XCTAssertEqual(effective?.app, "claude-code")
    }

    func testARootThatIsBlockedSpeaksForItselfNotForItsChildren() {
        let effective = AgentStatusRules.effective(root: status("blocked", kind: "permission", msg: "Run rm?"),
                                                   records: ["sub": status("blocked", kind: "question", msg: "other")],
                                                   turn: 0, seen: nil)
        XCTAssertEqual(effective?.msg, "Run rm?")
        XCTAssertEqual(effective?.kind, "permission")
    }

    // MARK: The row's words

    // MARK: The trace of what is dropped

    func testWhatIsDroppedWhileDecodingLeavesATraceOncePerMinute() throws {
        var said: [String] = []
        var clock = Date(timeIntervalSince1970: 1_000)
        CoreDecodeLog.sink = { said.append($0) }
        CoreDecodeLog.now = { clock }
        defer { CoreDecodeLog.reset() }
        let text = """
        {"terminals":[{"address":"t1","argv":[],"cols":80,"rows":24,"cwd":"/","state":"live","labels":{},
         "status":{"state":7},"records":{"bad":{"state":7},"good":{"state":"working"}}}]}
        """
        func decode() throws { _ = try JSONDecoder().decode(CoreListResult.self, from: Data(text.utf8)) }
        try decode()
        XCTAssertEqual(said.count, 2)
        XCTAssertTrue(said.contains { $0.contains("t1") && $0.contains("status") })
        XCTAssertTrue(said.contains { $0.contains("t1") && $0.contains("bad") })
        XCTAssertFalse(said.contains { $0.contains("good") })
        clock = clock.addingTimeInterval(10)
        try decode()
        XCTAssertEqual(said.count, 2, "said again only after a minute")
        clock = clock.addingTimeInterval(61)
        try decode()
        XCTAssertEqual(said.count, 4)
    }

    func testAStatusThatIsAbsentOrNullLeavesNoTrace() throws {
        var said: [String] = []
        CoreDecodeLog.sink = { said.append($0) }
        defer { CoreDecodeLog.reset() }
        let text = """
        {"terminals":[{"address":"t1","state":"live","status":null},{"address":"t2","state":"live"}]}
        """
        _ = try JSONDecoder().decode(CoreListResult.self, from: Data(text.utf8))
        XCTAssertEqual(said, [])
    }

    func testTheRowSaysWhatABlockedAgentWaitsFor() {
        func detail(_ state: String, kind: String?, msg: String?, title: String? = "a title") -> String? {
            let effective = AgentStatusRules.effective(root: status(state, kind: kind, msg: msg), records: [:], turn: 0, seen: nil)!
            return AgentStatusRules.detail(of: effective, terminalTitle: title)
        }
        XCTAssertEqual(detail("blocked", kind: "question", msg: "Which one?"), "Which one?", "the message wins")
        XCTAssertEqual(detail("blocked", kind: "question", msg: ""), "Waiting for your answer")
        XCTAssertEqual(detail("blocked", kind: "permission", msg: nil), "Waiting for permission")
        XCTAssertEqual(detail("blocked", kind: "auth", msg: nil), "Waiting for you to sign in")
        XCTAssertEqual(detail("blocked", kind: "something else", msg: nil), "a title", "an unknown kind adds nothing")
        XCTAssertEqual(detail("blocked", kind: nil, msg: nil), "a title")
        XCTAssertEqual(detail("working", kind: "question", msg: nil), "a title", "only a blocked agent says what it waits for")
    }

    // MARK: Decoding

    private func effective(of terminal: CoreTerminal) -> AgentStatusRules.Effective? {
        AgentStatusRules.effective(root: terminal.status, records: terminal.records, turn: terminal.turn,
                                   seen: terminal.labels["herdr.seen"].flatMap(UInt64.init))
    }

    private func agentState(_ terminal: CoreTerminal) -> String? { effective(of: terminal)?.state }

    /// A terminal of core 0.1.23's `terminal.list`: `status.kind` and `records` are in its schema.
    private let list0123 = """
    {"terminals":[{"address":"t7","argv":["claude"],"cols":120,"rows":40,"cwd":"/src","state":"live","labels":{},
     "turn":3,"reported":true,"status_ms":1766300000000,
     "status":{"state":"working","app":"claude-code","title":"","msg":""},
     "records":{"agent/1":{"state":"blocked","kind":"permission","app":"claude-code","msg":"Run the tests?","title":""},
                "bg/2":{"state":"working","app":"claude-code","title":"","msg":""}}}]}
    """

    /// Core 0.1.22 (the pin before 0.1.23) has neither `kind` nor `records` in the list.
    private let list0122 = """
    {"terminals":[{"address":"t7","argv":["claude"],"cols":120,"rows":40,"cwd":"/src","state":"live","labels":{},
     "turn":3,"status":{"state":"blocked","app":"claude-code","title":"","msg":"Allow?"}}]}
    """

    func testCore0123RecordsDecodeAndNeedYou() throws {
        let terminal = try XCTUnwrap(JSONDecoder().decode(CoreListResult.self, from: Data(list0123.utf8)).terminals.first)
        XCTAssertEqual(terminal.records.keys.sorted(), ["agent/1", "bg/2"])
        XCTAssertEqual(terminal.records["agent/1"]?.kind, "permission")
        XCTAssertEqual(agentState(terminal), "blocked", "the root works, a subagent asks")
        let effective = try XCTUnwrap(effective(of: terminal))
        XCTAssertEqual(effective.msg, "Run the tests?")
    }

    func testCore0122ListDecodesWithoutRecords() throws {
        let terminal = try XCTUnwrap(JSONDecoder().decode(CoreListResult.self, from: Data(list0122.utf8)).terminals.first)
        XCTAssertEqual(terminal.records, [:])
        XCTAssertNil(terminal.status?.kind)
        XCTAssertEqual(agentState(terminal), "blocked")
    }

    /// One record of the wrong shape is dropped; the terminal, the root and the other records stay.
    /// A `kind` of another shape is no kind: the record that says the person is asked stays.
    func testAStrangeKindDoesNotDiscardTheRecord() throws {
        let text = """
        {"terminals":[{"address":"t1","argv":[],"cols":80,"rows":24,"cwd":"/","state":"live","labels":{},"turn":1,
         "status":{"state":"working","app":"claude-code","kind":["x"]},
         "records":{"a":{"state":"blocked","kind":7,"msg":"Run it?"},"b":{"state":"blocked","kind":{"deep":1}},
                    "c":{"state":"blocked","kind":"permission"},"d":{"state":"blocked","kind":null}}}]}
        """
        let terminal = try XCTUnwrap(JSONDecoder().decode(CoreListResult.self, from: Data(text.utf8)).terminals.first)
        XCTAssertEqual(terminal.records.keys.sorted(), ["a", "b", "c", "d"])
        XCTAssertNil(terminal.records["a"]?.kind)
        XCTAssertEqual(terminal.records["a"]?.msg, "Run it?")
        XCTAssertEqual(terminal.records["c"]?.kind, "permission")
        XCTAssertEqual(terminal.status?.state, "working")
        XCTAssertNil(terminal.status?.kind)
        XCTAssertEqual(effective(of: terminal)?.msg, "Run it?", "the first by id")
    }

    func testABadRecordNeverLosesTheTerminal() throws {
        let text = """
        {"terminals":[{"address":"t1","argv":[],"cols":80,"rows":24,"cwd":"/","state":"live","labels":{},"turn":1,
         "status":{"state":"working","app":"claude-code"},
         "records":{"bad":{"state":7},"worse":"text","good":{"state":"blocked","kind":"question"}}},
         {"address":"t2","argv":[],"cols":80,"rows":24,"cwd":"/","state":"live","labels":{},"status":{"state":false},"records":[1,2]}]}
        """
        let terminals = try JSONDecoder().decode(CoreListResult.self, from: Data(text.utf8)).terminals
        XCTAssertEqual(terminals.map(\.address), ["t1", "t2"])
        XCTAssertEqual(terminals[0].records.keys.sorted(), ["good"])
        XCTAssertEqual(agentState(terminals[0]), "blocked")
        XCTAssertNil(terminals[1].status, "a status that does not decode reads as absent")
        XCTAssertEqual(terminals[1].records, [:])
        XCTAssertNil(agentState(terminals[1]))
    }
}
