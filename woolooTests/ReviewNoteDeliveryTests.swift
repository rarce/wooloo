import XCTest
@testable import wooloo

/// Where a review note goes, and when it does not: every rule of `ReviewNoteDelivery` against a
/// fake destination, so order, waiting and refusals run without a terminal.
@MainActor
final class ReviewNoteDeliveryTests: XCTestCase {
    /// The destination's answers, and what was asked of it in order.
    @MainActor
    final class Destination: ReviewNoteDestination {
        var snapshot: HerdrSnapshot?
        var knowsBracketedMode = false
        var hasTypedInputWaiting = false
        /// `surfaceShows` is false for this many asks.
        var showsAfter = 0
        /// What `pasteNow` answers, one per call; the last is repeated.
        var outcomes: [TerminalPasteOutcome] = [.sent] { didSet { pasteCalls = 0 } }
        /// Changes the snapshot when a step happens, to act as the world moving on.
        var onShow: (() -> Void)?
        var onAsk: ((Int) -> Void)?
        private(set) var log: [String] = []
        private(set) var pastes: [(text: String, pane: String, bracketedOnly: Bool)] = []
        private var asks = 0
        private var pasteCalls = 0

        init(snapshot: HerdrSnapshot?) { self.snapshot = snapshot }

        func show(workspaceID: String, tabID: String, paneID: String) {
            log.append("show \(workspaceID) \(tabID) \(paneID)")
            onShow?()
        }

        func surfaceShows(paneID: String) -> Bool {
            asks += 1
            onAsk?(asks)
            log.append("shows?")
            return asks > showsAfter
        }

        func pasteNow(_ text: String, to paneID: String, bracketedOnly: Bool) -> TerminalPasteOutcome {
            pastes.append((text, paneID, bracketedOnly))
            log.append("paste")
            pasteCalls += 1
            return pasteCalls <= outcomes.count ? outcomes[pasteCalls - 1] : outcomes.last ?? .notReady
        }
    }

    static func snapshotJSON(agents: [(pane: String, agent: String?, status: String)] = [("w1:p1", "claude", "idle")],
                             panes: [String] = ["w1:p1", "w1:p2"]) -> [String: Any] {
        [
            "workspaces": [["workspace_id": "w1", "label": "project"]],
            "tabs": [["tab_id": "w1:t1", "workspace_id": "w1", "label": "1"],
                     ["tab_id": "w1:t2", "workspace_id": "w1", "label": "2"]],
            "panes": panes.enumerated().map { index, id in
                ["pane_id": id, "workspace_id": "w1", "tab_id": index == 0 ? "w1:t2" : "w1:t1"]
            },
            "agents": agents.map { entry -> [String: Any] in
                var agent: [String: Any] = ["pane_id": entry.pane, "agent_status": entry.status]
                if let name = entry.agent { agent["agent"] = name }
                return agent
            },
            "layouts": [], "focused_workspace_id": "w1", "focused_tab_id": "w1:t1", "focused_pane_id": "w1:p2",
        ]
    }

    static func snapshot(agents: [(pane: String, agent: String?, status: String)] = [("w1:p1", "claude", "idle")],
                         panes: [String] = ["w1:p1", "w1:p2"]) -> HerdrSnapshot {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(HerdrSnapshot.self,
                                  from: JSONSerialization.data(withJSONObject: snapshotJSON(agents: agents, panes: panes)))
    }

    private var copied: [String] = []

    private var sleeps = 0

    private func deliver(_ note: String = "check this", to pane: String? = "w1:p1", expecting agent: HerdrAgent.Identity? = nil,
                         in destination: Destination) async -> ReviewNoteDelivery.Outcome {
        sleeps = 0
        return await ReviewNoteDelivery.deliver(note, to: pane, expecting: agent, in: destination, copy: { self.copied.append($0) },
                                                sleep: { _ in self.sleeps += 1 })
    }

    // MARK: A live agent

    func testALiveAgentGetsOnePasteAfterItsPaneIsShownAndTheClipboardIsLeftAlone() async {
        let destination = Destination(snapshot: Self.snapshot())
        destination.showsAfter = 2
        let outcome = await deliver("a note", in: destination)
        XCTAssertEqual(outcome, .pasted(agent: "claude"))
        XCTAssertEqual(destination.log, ["show w1 w1:t2 w1:p1", "shows?", "shows?", "shows?", "paste"],
                       "Select first, wait until a surface shows the pane, then paste once")
        XCTAssertEqual(destination.pastes.map(\.text), ["a note"])
        XCTAssertEqual(destination.pastes.map(\.pane), ["w1:p1"])
        XCTAssertEqual(copied, [], "A pasted note leaves the clipboard alone")
    }

    func testTheSuccessWordingNeverClaimsDelivery() {
        let message = ReviewNoteDelivery.Outcome.pasted(agent: "Claude").message
        XCTAssertEqual(message, "Pasted into Claude's input; check it before sending")
        XCTAssertFalse(message.localizedCaseInsensitiveContains("deliver"))
    }

    func testTheNoteIsSanitisedBeforeItIsPastedOrCopied() async {
        let destination = Destination(snapshot: Self.snapshot())
        destination.knowsBracketedMode = true
        let note = "quote \u{1b}[201~ \u{1b}[2\u{1b}[201~01~ x\r\ny"
        _ = await deliver(note, in: destination)
        XCTAssertEqual(destination.pastes.first?.text, "quote [201~ [2[201~01~ x\ny")
        XCTAssertEqual(destination.pastes.first?.bracketedOnly, true, "A multi-line note on core must be bracketed")
    }

    // MARK: Who may receive it

    func testOnlyALiveNotBlockedAgentGetsANote() async {
        let cases: [(String?, [(pane: String, agent: String?, status: String)], ReviewNoteDelivery.Reason)] = [
            ("w1:p2", [("w1:p1", "claude", "idle")], .notAnAgent),
            ("w1:p1", [("w1:p1", "claude", "blocked")], .agentBlocked),
            ("w1:p9", [("w1:p1", "claude", "idle")], .paneGone),
            (nil, [("w1:p1", "claude", "idle")], .noTarget),
        ]
        for (pane, agents, reason) in cases {
            copied = []
            let destination = Destination(snapshot: Self.snapshot(agents: agents))
            let outcome = await deliver("a note", to: pane, in: destination)
            XCTAssertEqual(outcome, .clipboard(reason), "\(String(describing: pane))")
            XCTAssertTrue(destination.pastes.isEmpty)
            XCTAssertFalse(destination.log.contains { $0.hasPrefix("show") }, "Nothing is selected for a note that cannot go")
            XCTAssertEqual(copied, ["a note"], "It goes to the clipboard instead")
        }
        for status in ["idle", "working", "done", "unknown"] {
            let destination = Destination(snapshot: Self.snapshot(agents: [("w1:p1", "claude", status)]))
            let outcome = await deliver(in: destination)
            XCTAssertEqual(outcome, .pasted(agent: "claude"), status)
        }
        let gone = Destination(snapshot: nil)
        let outcome = await deliver(in: gone)
        XCTAssertEqual(outcome, .clipboard(.paneGone))
    }

    /// #576: the note is for the agent the person was shown, not for the next one in its pane.
    func testAnotherAgentInThePaneGetsNothingWheneverItCame() async throws {
        func snapshot(pid: Int64?, agent: String = "claude") -> HerdrSnapshot {
            var made = Self.snapshot(agents: [("w1:p1", agent, "idle")])
            made.agents[0].processID = pid
            return made
        }
        let shown = try XCTUnwrap(snapshot(pid: 7).agents.first).identity
        // Before the delivery: nothing is even shown.
        for replaced in [snapshot(pid: 8), snapshot(pid: 7, agent: "codex")] {
            let destination = Destination(snapshot: replaced)
            let outcome = await deliver("a note", expecting: shown, in: destination)
            XCTAssertEqual(outcome, .clipboard(.agentReplaced))
            XCTAssertTrue(destination.log.isEmpty)
        }
        // While its pane comes up, also when nobody said who was expected.
        for expected in [shown, nil] {
            let destination = Destination(snapshot: snapshot(pid: 7))
            destination.showsAfter = 3
            destination.onAsk = { if $0 == 2 { destination.snapshot = snapshot(pid: 8) } }
            let outcome = await deliver("a note", expecting: expected, in: destination)
            XCTAssertEqual(outcome, .clipboard(.agentReplaced))
            XCTAssertTrue(destination.pastes.isEmpty)
        }
        XCTAssertEqual(copied, Array(repeating: "a note", count: 4))
        // The same one gets it, also where its pid is not known.
        for pid in [7, nil] as [Int64?] {
            let outcome = await deliver("a note", expecting: shown, in: Destination(snapshot: snapshot(pid: pid)))
            XCTAssertEqual(outcome, .pasted(agent: "claude"))
        }
    }

    func testAnEmptyNoteGoesNowhereAndCopiesNothing() async {
        let destination = Destination(snapshot: Self.snapshot())
        for note in ["", "  \n\t", "\u{1b}\u{7}"] {
            let outcome = await deliver(note, in: destination)
            XCTAssertEqual(outcome, .clipboard(.emptyNote))
        }
        XCTAssertEqual(copied, [])
        XCTAssertTrue(destination.log.isEmpty)
    }

    func testANoteOverTheCapIsCopiedBeforeAnythingIsSelected() async {
        let cap = ReviewNoteDelivery.maximumBytes
        let destination = Destination(snapshot: Self.snapshot())
        let exact = String(repeating: "a", count: cap)
        let atCap = await deliver(exact, in: destination)
        XCTAssertEqual(atCap, .pasted(agent: "claude"), "At the cap it goes")
        let over = await deliver(exact + "a", in: destination)
        XCTAssertEqual(over, .clipboard(.tooLong))
        XCTAssertEqual(copied, [exact + "a"])
        XCTAssertEqual(destination.pastes.count, 1)
        // The cap counts UTF-8 bytes, not characters.
        let wide = String(repeating: "é", count: cap / 2 + 1)
        let tooWide = await deliver(wide, in: destination)
        XCTAssertEqual(tooWide, .clipboard(.tooLong))
    }

    // MARK: A line break needs a bracketed paste

    func testASingleLineGoesOnBothBackendsWhateverTheAgent() async {
        for knows in [false, true] {
            for agent in ["claude", "aider", nil] as [String?] {
                let destination = Destination(snapshot: Self.snapshot(agents: [("w1:p1", agent, "idle")]))
                destination.knowsBracketedMode = knows
                let outcome = await deliver("one line", in: destination)
                XCTAssertEqual(outcome, .pasted(agent: agent ?? "w1:p1"), "\(knows) \(String(describing: agent))")
                XCTAssertEqual(destination.pastes.first?.bracketedOnly, false)
            }
        }
    }

    func testMultipleLinesOnClassicGoOnlyToAKnownAgent() async {
        for (agent, goes) in [("claude", true), ("codex", true), ("pi", true), ("claude-code", true), ("codex-cli", true),
                              ("Claude", true), (" pi ", true), ("/usr/bin/claude", true),
                              ("aider", false), ("gemini", false), ("omp", false), ("", false)] as [(String, Bool)] {
            copied = []
            let destination = Destination(snapshot: Self.snapshot(agents: [("w1:p1", agent, "idle")]))
            let outcome = await deliver("one\ntwo", in: destination)
            if goes {
                XCTAssertEqual(outcome, .pasted(agent: agent), agent)
                XCTAssertEqual(destination.pastes.first?.bracketedOnly, false, "Classic does not know the mode")
            } else {
                XCTAssertEqual(outcome, .clipboard(.multilineNeedsBracketedPaste), agent)
                XCTAssertTrue(destination.pastes.isEmpty, agent)
                XCTAssertEqual(copied, ["one\ntwo"])
            }
        }
        let none = Destination(snapshot: Self.snapshot(agents: [("w1:p1", nil, "idle")]))
        let outcome = await deliver("one\ntwo", in: none)
        XCTAssertEqual(outcome, .clipboard(.multilineNeedsBracketedPaste), "No reported agent name")
    }

    func testMultipleLinesOnCoreAskTheTerminalAndItsModeDecides() async {
        let destination = Destination(snapshot: Self.snapshot(agents: [("w1:p1", "aider", "idle")]))
        destination.knowsBracketedMode = true
        destination.outcomes = [.notBracketed]
        let outcome = await deliver("one\ntwo", in: destination)
        XCTAssertEqual(outcome, .clipboard(.multilineNeedsBracketedPaste))
        XCTAssertEqual(copied, ["one\ntwo"])
        XCTAssertEqual(destination.pastes.count, 1)
        XCTAssertEqual(destination.pastes.first?.bracketedOnly, true)
        XCTAssertEqual(ReviewNoteDelivery.Reason.multilineNeedsBracketedPaste.message,
                       "Multi-line notes need bracketed paste. Copied to the clipboard.")
        // A bracketed program gets it whatever its agent is called.
        destination.outcomes = [.sent]
        let sent = await deliver("one\ntwo", in: destination)
        XCTAssertEqual(sent, .pasted(agent: "aider"))
    }

    func testTheBracketedAgentsAreExactlyClaudeCodexAndPi() {
        XCTAssertEqual(ReviewNoteDelivery.bracketedAgents, ["claude", "codex", "pi"])
        XCTAssertTrue(ReviewNoteDelivery.isBracketedAgent("claude-code"))
        XCTAssertFalse(ReviewNoteDelivery.isBracketedAgent("claudette"))
        XCTAssertFalse(ReviewNoteDelivery.isBracketedAgent("pip"))
        XCTAssertFalse(ReviewNoteDelivery.isBracketedAgent(nil))
    }

    // MARK: Waiting, and the world moving on

    func testASurfaceThatNeverComesGivesTheClipboardAndSendsNothing() async {
        let destination = Destination(snapshot: Self.snapshot())
        destination.showsAfter = .max
        let outcome = await deliver(in: destination)
        XCTAssertEqual(outcome, .clipboard(.surfaceUnavailable))
        XCTAssertEqual(sleeps, ReviewNoteDelivery.attempts - 1)
        XCTAssertEqual(Double(ReviewNoteDelivery.attempts) * 0.05, 3, accuracy: 0.001, "Three seconds")
        XCTAssertTrue(destination.pastes.isEmpty)
        XCTAssertEqual(copied, ["check this"])
    }

    func testATerminalThatCannotTakeItNowGivesTheClipboardAndNothingIsHeld() async {
        // The window loses focus between the wait and the paste: pasteNow writes nothing.
        let destination = Destination(snapshot: Self.snapshot())
        destination.outcomes = [.notReady]
        let outcome = await deliver(in: destination)
        XCTAssertEqual(outcome, .clipboard(.notReady))
        XCTAssertEqual(destination.pastes.count, ReviewNoteDelivery.attempts, "Tried until the time ran out, never queued")
        XCTAssertEqual(copied, ["check this"])
        // It came back in time: the same note goes then.
        let back = Destination(snapshot: Self.snapshot())
        back.outcomes = [.notReady, .notReady, .sent]
        copied = []
        let later = await deliver(in: back)
        XCTAssertEqual(later, .pasted(agent: "claude"))
        XCTAssertEqual(back.pastes.count, 3)
        XCTAssertEqual(copied, [])
    }

    func testTypedInputStillWaitingIsNotOvertakenAndGivesUpOnlyWhenTheTimeRunsOut() async {
        let destination = Destination(snapshot: Self.snapshot())
        destination.hasTypedInputWaiting = true
        let outcome = await deliver(in: destination)
        XCTAssertEqual(outcome, .clipboard(.notReady))
        XCTAssertTrue(destination.pastes.isEmpty, "Never ahead of the keys")
        XCTAssertEqual(sleeps, ReviewNoteDelivery.attempts - 1, "It waited the whole time before copying")
        XCTAssertEqual(copied, ["check this"])
    }

    func testTypedInputThatIsSentInTimeLetsTheNoteGoAfterIt() async {
        let destination = Destination(snapshot: Self.snapshot())
        destination.hasTypedInputWaiting = true
        destination.onAsk = { [unowned destination] ask in if ask == 5 { destination.hasTypedInputWaiting = false } }
        let outcome = await deliver(in: destination)
        XCTAssertEqual(outcome, .pasted(agent: "claude"))
        XCTAssertEqual(destination.pastes.count, 1)
        XCTAssertEqual(copied, [])
    }

    func testTheAgentIsCheckedAgainAfterTheWait() async {
        let after: [(String, (Destination) -> Void, ReviewNoteDelivery.Reason)] = [
            ("starts waiting for an answer", { $0.snapshot = Self.snapshot(agents: [("w1:p1", "claude", "blocked")]) }, .agentBlocked),
            ("is gone", { $0.snapshot = Self.snapshot(agents: []) }, .notAnAgent),
            ("pane closed", { $0.snapshot = Self.snapshot(panes: ["w1:p2"]) }, .paneGone),
            ("is replaced by an unknown program", { $0.snapshot = Self.snapshot(agents: [("w1:p1", "aider", "idle")]) },
             .multilineNeedsBracketedPaste),
        ]
        for (name, change, reason) in after {
            copied = []
            let destination = Destination(snapshot: Self.snapshot())
            destination.showsAfter = 1
            destination.onAsk = { [unowned destination] ask in if ask == 1 { change(destination) } }
            let outcome = await deliver("one\ntwo", in: destination)
            XCTAssertEqual(outcome, .clipboard(reason), name)
            XCTAssertTrue(destination.pastes.isEmpty, name)
            XCTAssertEqual(copied, ["one\ntwo"], name)
        }
    }

    func testNothingElseIsEverSentToThePane() async {
        let destination = Destination(snapshot: Self.snapshot())
        _ = await deliver("one\ntwo", in: destination)
        XCTAssertEqual(destination.log.filter { $0 == "paste" }.count, 1, "One paste, and nothing else")
        XCTAssertEqual(destination.pastes.first?.text.last, "o", "No trailing Enter or line feed")
    }
}
