import XCTest
@testable import wooloo

/// What a role's screen says of a send core may or may not have typed (#440, design "Phase 3" M4). Pure.
final class CrewRemoteDeliveryTests: XCTestCase {
    private let nonce = "0badf00d"
    private let before = CrewRemoteDelivery.Snapshot(turn: 4, state: "idle", statusMs: 1000)
    private var header: String { "[crew message \(nonce) from fx-lead (claude), delivered by wooloo-crew send from another session of your team." }
    private var end: String { "[end \(nonce)]" }
    private let rule = String(repeating: "─", count: 40)

    private func screen(_ transcript: [String], box: [String] = [""]) -> String {
        (transcript + [rule, "> " + box[0]] + box.dropFirst().map { "  " + $0 } + [rule, "  ? for shortcuts"]).joined(separator: "\n")
    }

    private func judge(_ text: String, complete: Bool = true, after: CrewRemoteDelivery.Snapshot? = nil) -> CrewRemoteDelivery.Verdict {
        CrewRemoteDelivery.judge(screen: text, complete: complete, nonce: nonce, before: before, after: after ?? before)
    }

    private var advanced: CrewRemoteDelivery.Snapshot { .init(turn: 5, state: "idle", statusMs: 1000) }
    private var working: CrewRemoteDelivery.Snapshot { .init(turn: 4, state: "working", statusMs: 2000) }

    func testTheNonceOutsideTheBoxOnAHeaderFirstLineWithATurnIsDelivered() {
        XCTAssertEqual(judge(screen([header, "│ body", end]), after: advanced), .delivered)
    }

    func testWorkingWithAChangedStatusIsASignOnlyTogetherWithTheHeaderLineOutsideTheBox() {
        XCTAssertEqual(judge(screen([header, end]), after: working), .delivered)
        XCTAssertEqual(judge(screen([], box: [header, end]), after: working), .typed, "in the box")
        let unchanged = CrewRemoteDelivery.Snapshot(turn: 4, state: "working", statusMs: 1000)
        XCTAssertEqual(judge(screen([header, end]), after: unchanged), .typed, "working with the same status_ms is not a sign")
    }

    func testTheEchoMarkIsASignByItself() {
        XCTAssertEqual(judge(screen(["> " + header, end])), .delivered)
        XCTAssertEqual(judge(screen(["❯ " + header, end])), .delivered)
        XCTAssertEqual(judge(screen([header, end])), .typed, "no mark, no turn, no status: nothing says it was submitted")
    }

    func testANonceInTheInputBoxIsTypedWhateverTheTurnDid() {
        XCTAssertEqual(judge(screen(["earlier output"], box: [header, "│ body", end]), after: advanced), .typed)
    }

    func testANonceOnALineThatDoesNotBeginWithTheHeaderIsJoinedToADraft() {
        XCTAssertEqual(judge(screen(["> second draft" + header, end]), after: advanced), .joinedToDraft)
        XCTAssertEqual(judge(screen(["second draft" + header, end]), after: advanced), .joinedToDraft)
    }

    func testAbsentIncompleteOrBoxlessIsUnknown() {
        XCTAssertEqual(judge(screen(["nothing here"]), after: advanced), .unknown(.notFound))
        XCTAssertEqual(judge(screen([header]), complete: false, after: advanced), .unknown(.incomplete))
        XCTAssertEqual(judge([header, end].joined(separator: "\n"), after: advanced), .unknown(.noInputBox))
        // Only the closing line is left: the header has scrolled away.
        XCTAssertEqual(judge(screen([end]), after: advanced), .unknown(.incomplete))
    }

    // MARK: Real screens (Fixtures/PromptDraft)

    /// The lines of a real screen of Claude Code. Its box is lines 115 to 117 of 120; a role's carries the role's name in the top edge.
    private func real(_ name: String) throws -> [String] {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/PromptDraft")
        return PromptDraft.lines(of: try String(contentsOf: dir.appendingPathComponent("prompt-\(name).txt"), encoding: .utf8))
    }

    /// The screen with `lines` in place of the blank ones of the transcript, above the box.
    private func above(_ lines: [String], in name: String) throws -> String {
        var screen = try real(name)
        for (offset, line) in lines.enumerated() {
            XCTAssertEqual(screen[20 + offset], "", name)
            screen[20 + offset] = line
        }
        return screen.joined(separator: "\n")
    }

    /// The screen with `lines` typed after what its input holds.
    private func inBox(_ lines: [String], in name: String) throws -> String {
        var screen = try real(name)
        screen[116] += lines[0]
        screen.insert(contentsOf: lines.dropFirst().map { "  " + $0 }, at: 117)
        return screen.joined(separator: "\n")
    }

    private let roleScreens = ["role-empty", "role-draft"]
    private let screens = ["empty-fresh", "empty-after-turn", "draft", "slash-menu", "role-empty", "role-draft"]

    func testTheBoxOfEveryRealScreenIsFound() throws {
        for name in screens {
            XCTAssertEqual(PromptDraft.box(in: try real(name))?.lines, 115..<118, name)
            XCTAssertEqual(judge(try real(name).joined(separator: "\n"), after: advanced), .unknown(.notFound), name)
        }
    }

    func testANonceInTheBoxOfARealScreenIsTypedAndNeverMore() throws {
        for name in screens {
            for after in [before, advanced, working] {
                XCTAssertEqual(judge(try inBox([header, "│ body", end], in: name), after: after), .typed, name)
            }
        }
    }

    func testANonceAboveTheBoxOfARealScreenIsJudgedAsOnAnyScreen() throws {
        for name in screens {
            XCTAssertEqual(judge(try above(["❯ " + header, "  │ body", "  " + end], in: name)), .delivered, name)
            XCTAssertEqual(judge(try above(["  " + header, end], in: name), after: advanced), .delivered, name)
            XCTAssertEqual(judge(try above(["  " + header, end], in: name)), .typed, "\(name): nothing says it was submitted")
            XCTAssertEqual(judge(try above(["❯ fix" + header, end], in: name)), .joinedToDraft, name)
            XCTAssertEqual(judge(try above([end], in: name), after: advanced), .unknown(.incomplete), name)
        }
    }

    /// A role's screen is read now, and what the sender is told is still that nothing is confirmed.
    func testNoReplyConfirmsAMessageFromARolesScreen() throws {
        for name in roleScreens {
            for text in [try above(["❯ " + header, end], in: name), try above(["❯ fix" + header, end], in: name), try inBox([header, end], in: name)] {
                let reply = CrewRemoteDelivery.resolution(for: judge(text, after: advanced), id: nonce, role: "fx-dev", address: "m/t2")
                guard case .uncertain(let words) = reply else { return XCTFail("\(name): \(reply)") }
                XCTAssertTrue(words.contains("was typed, not confirmed submitted"), words)
                XCTAssertFalse(words.contains("shows no input box"), words)
            }
        }
    }

    /// What the copy of the rule took for a box, and `PromptDraft` does not read: the place of the message cannot be told.
    func testABoxThatPromptDraftDoesNotReadIsNoBox() {
        let wide = String(repeating: "─", count: 60)
        XCTAssertEqual(judge([header, end, wide, "> ", rule].joined(separator: "\n"), after: advanced), .unknown(.noInputBox), "edges of two widths")
        XCTAssertEqual(judge([header, end, rule, "│ > ", rule].joined(separator: "\n"), after: advanced), .unknown(.noInputBox), "a border on one side")
    }

    func testNoReplyConfirmsOrSaysSubmittedFromAReadingWhileTheSwitchIsOff() {
        XCTAssertFalse(CrewRemoteDelivery.deliveredByReading, "until live check 7")
        let verdicts: [CrewRemoteDelivery.Verdict] = [.delivered, .joinedToDraft, .typed, .unknown(.notFound), .unknown(.incomplete),
                                                      .unknown(.noInputBox), .unknown(.unread)]
        for verdict in verdicts {
            switch CrewRemoteDelivery.resolution(for: verdict, id: nonce, role: "fx-dev", address: "m/t2") {
            case .confirmed(let text): XCTFail("\(verdict) was confirmed: \(text)")
            case .uncertain(let text):
                XCTAssertFalse(text.contains("confirmed by reading"), text)
                XCTAssertTrue(text.contains("not resent") || text.contains("it was not resent"), text)
            }
        }
        let delivered = CrewRemoteDelivery.resolution(for: .delivered, id: nonce, role: "fx-dev", address: "m/t2")
        XCTAssertEqual(delivered, .uncertain(
            "Message 0badf00d to fx-dev (m/t2) was typed, not confirmed submitted (the check of its screen is not validated yet). "
                + "Ask fx-dev, or send again yourself; it was not resent."))
        XCTAssertEqual(CrewRemoteDelivery.resolution(for: .joinedToDraft, id: nonce, role: "fx-dev", address: "m/t2"), delivered)
    }

    func testWithTheSwitchOnOnlyDeliveredIsConfirmed() {
        func resolve(_ verdict: CrewRemoteDelivery.Verdict) -> CrewRemoteDelivery.Resolution {
            CrewRemoteDelivery.resolution(for: verdict, id: nonce, role: "fx-dev", address: "m/t2", switchOn: true)
        }
        XCTAssertEqual(resolve(.delivered), .confirmed("confirmed by reading m/t2"))
        for verdict in [CrewRemoteDelivery.Verdict.joinedToDraft, .typed, .unknown(.notFound)] {
            guard case .uncertain = resolve(verdict) else { return XCTFail("\(verdict)") }
        }
        guard case .uncertain(let joined) = resolve(.joinedToDraft) else { return XCTFail() }
        XCTAssertTrue(joined.contains("submitted joined to text that was already in its input"), joined)
    }

    func testAWeakerReadingNeverReplacesAStrongerOne() {
        let weakestFirst: [CrewRemoteDelivery.Verdict] = [.unknown(.unread), .unknown(.incomplete), .unknown(.notFound), .unknown(.noInputBox),
                                                          .typed, .joinedToDraft, .delivered]
        for (index, weaker) in weakestFirst.enumerated() {
            for stronger in weakestFirst[index...] {
                XCTAssertEqual(CrewRemoteDelivery.stronger(weaker, stronger), stronger)
                XCTAssertEqual(CrewRemoteDelivery.stronger(stronger, weaker), stronger)
            }
        }
    }
}
