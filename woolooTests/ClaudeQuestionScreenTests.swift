import XCTest
@testable import wooloo

/// Claude Code's question form on a pane's screen (#497). The fixtures are screens of claude 2.1.358, read from Herdr 0.9.5
/// on 2026-12-28 as wooloo reads them (`pane.read`, `detection`), with only their paths changed.
final class ClaudeQuestionScreenTests: XCTestCase {
    private func screen(_ name: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ClaudeQuestion/\(name).txt"), encoding: .utf8)
    }

    private func question(_ name: String) throws -> AgentQuestion? { ClaudeQuestionScreen.question(on: try screen(name)) }

    func testEveryFormOfTheQuestionIsRecognised() throws {
        for name in ["multiple", "named-single", "named-multiple", "two-questions", "named-two", "named-two-second", "named-review",
                     "narrow-wrapped-keys", "named-short-no-header", "named-long", "short-scrolled", "typing-an-answer", "plan-mode",
                     "japanese-wide", "japanese-medium", "japanese-narrow"] {
            XCTAssertEqual(try question(name)?.kind, "question", name)
        }
    }

    func testWhatIsNotAQuestionIsNotTakenForOne() throws {
        for name in ["not-a-draft", "not-a-quoted-form", "not-the-theme-menu", "not-the-model-menu", "not-the-resume-menu",
                     "not-a-permission", "not-a-plan"] {
            XCTAssertNil(try question(name), name)
        }
        XCTAssertNil(ClaudeQuestionScreen.question(on: ""))
        XCTAssertNil(ClaudeQuestionScreen.question(on: "\n\n"))
    }

    /// The words tell one question from the next, so they do not depend on the width; a form of several says none, since it
    /// shows another one as the person moves through it.
    func testTheWordsOfTheQuestion() throws {
        XCTAssertEqual(try question("multiple")?.text, "Toppings Toppings?")
        XCTAssertEqual(try question("named-single")?.text, "Color Red or blue?")
        XCTAssertEqual(try question("narrow-wrapped-keys")?.text, "Colour Which colour do you like best?")
        let long = "Storage Which of these storage engines should the new reporting service use when it is first deployed to "
            + "the staging environment, and why would that be the best choice for the team?"
        XCTAssertEqual(try question("named-long")?.text, long)
        XCTAssertEqual(try question("short-scrolled")?.text, long)
        for name in ["two-questions", "named-two", "named-two-second", "named-review", "named-short-no-header"] {
            XCTAssertNil(try question(name)?.text, name)
        }
    }

    /// Claude breaks Japanese and long paths inside a word: one question at three widths is still one question.
    func testAResizeMakesNoOtherQuestion() throws {
        let widths = try ["japanese-wide", "japanese-medium", "japanese-narrow"].map { try XCTUnwrap(question($0)) }
        for (one, other) in zip(widths, widths.dropFirst() + widths.prefix(1)) {
            XCTAssertNotNil(one.text)
            XCTAssertNotEqual(one.text, other.text, "the lines join in another place")
            XCTAssertFalse(one.isKnownToDiffer(from: other))
        }
        XCTAssertTrue(widths[0].isKnownToDiffer(from: AgentQuestion(kind: "question", text: "DB どのデータベースを使いますか？")))
    }

    /// The form typed or pasted into the prompt, with the status line hidden: the prompt's own mark is what gives it away.
    func testADraftThatCopiesTheFormIsNotAQuestion() throws {
        let rule = String(repeating: "─", count: 60)
        let draft = """
        \(rule)
        ❯   Ask · Color

          Red or blue?
          ❯ 1. Red

          ↑/↓ to navigate · enter to select · esc to cancel
        \(rule)
        """
        XCTAssertNil(ClaudeQuestionScreen.question(on: draft))
        // The same lines as a form: the only difference is what comes under the rule.
        XCTAssertNotNil(ClaudeQuestionScreen.question(on: draft.replacingOccurrences(of: "❯   Ask", with: "  Ask")))
    }

    /// A reply that quotes the form, on a screen with nothing under it: the header is not the first line under a rule.
    func testAHeaderAwayFromItsRuleIsNotAForm() {
        let rule = String(repeating: "─", count: 60)
        let quoted = "\(rule)\n● The form looks like this:\n\n  Ask · Color\n\n  Red or blue?\n  1. Red\n\n  enter to select · esc to cancel\n"
        XCTAssertNil(ClaudeQuestionScreen.question(on: quoted))
        XCTAssertNotNil(ClaudeQuestionScreen.question(on: quoted.replacingOccurrences(of: "● The form looks like this:\n", with: "")))
    }

    func testOnlyTheTaskListMayFollowTheSessionsDivider() throws {
        let named = try screen("named-single")
        XCTAssertNotNil(ClaudeQuestionScreen.question(on: named + "\n  3 tasks (0 done, 1 in progress, 2 open)\n  ◼ one\n  ◻ two\n   … +1 pending\n"))
        XCTAssertNil(ClaudeQuestionScreen.question(on: named + "\n● Something newer\n"))
        XCTAssertNil(ClaudeQuestionScreen.question(on: named + "\n❯\n"))
    }

    func testWhatIsNotSaidProvesNoOtherQuestion() {
        let first = AgentQuestion(kind: "question", text: "Red or blue?")
        XCTAssertFalse(first.isKnownToDiffer(from: nil))
        XCTAssertFalse(first.isKnownToDiffer(from: first))
        XCTAssertFalse(first.isKnownToDiffer(from: AgentQuestion(kind: "question")))
        XCTAssertFalse(AgentQuestion().isKnownToDiffer(from: first))
        XCTAssertTrue(first.isKnownToDiffer(from: AgentQuestion(kind: "question", text: "Cat or dog?")))
        XCTAssertTrue(first.isKnownToDiffer(from: AgentQuestion(kind: "permission")))
        XCTAssertEqual(AgentQuestion(kind: "question").filled(from: first), first)
        XCTAssertEqual(AgentQuestion(kind: "permission").filled(from: first), AgentQuestion(kind: "permission"))
    }
}
