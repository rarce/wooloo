import SwiftUI
import XCTest
@testable import wooloo

/// Find and replace within an open document, in its source and in its rendered Markdown.
@MainActor
final class DocumentFindTests: XCTestCase {
    /// An open find bar with `query` typed in, as a pattern when `regex` is set.
    private func model(_ query: String, regex: Bool = false) -> DocumentFindModel {
        let model = DocumentFindModel()
        model.open(replace: false, query: nil)
        model.options.regex = regex
        model.options.query = query
        return model
    }

    func testIconButtonsSpeakTheirTooltipWithoutTheShortcut() {
        XCTAssertEqual(SpokenName.fromHelp("Next Match (⌘G)"), "Next Match")
        XCTAssertEqual(SpokenName.fromHelp("Show or hide replace (⌥⌘F)"), "Show or hide replace")
        XCTAssertEqual(SpokenName.fromHelp("Select All Matches"), "Select All Matches")
        XCTAssertEqual(SpokenName.fromHelp("Match (a) here"), "Match (a) here")
    }

    func testMatchesAndNavigationWrapAround() {
        let find = model("foo")
        find.update(text: "foo bar foo baz foo", target: .source, anchor: nil)
        XCTAssertEqual(find.count, 3)
        XCTAssertEqual(find.current, 0)
        find.move(1); find.move(1)
        XCTAssertEqual(find.current, 2)
        find.move(1)
        XCTAssertEqual(find.current, 0)
        find.move(-1)
        XCTAssertEqual(find.current, 2)
    }

    /// ⌘G steps from the editor's selection, so a match ⌘U returned to, or a click elsewhere,
    /// is where the next step starts rather than the match the find bar stepped to last.
    func testStepsFromTheEditorSelection() {
        let find = model("foo")
        let text = "foo bar foo baz foo qux foo" // matches at 0, 8, 16, 24
        find.update(text: text, target: .source, anchor: nil)
        var selection = NSRange(location: 16, length: 3)
        find.selection = { selection }
        find.move(1)
        XCTAssertEqual(find.current, 3, "After the selected third match")
        selection = NSRange(location: 8, length: 3)
        find.move(1)
        XCTAssertEqual(find.current, 2, "⌘U went back to the second match; the next is the third, none skipped")
        find.move(-1)
        XCTAssertEqual(find.current, 0)
        selection = NSRange(location: 10, length: 0)
        find.move(1)
        XCTAssertEqual(find.current, 2, "From a cursor inside the second match, the next starts after it")
        find.move(-1)
        XCTAssertEqual(find.current, 0, "and the previous ends before it")
        selection = NSRange(location: 27, length: 0)
        find.move(1)
        XCTAssertEqual(find.current, 0, "Past the last match, wraps to the first")
        selection = NSRange(location: 0, length: 0)
        find.move(-1)
        XCTAssertEqual(find.current, 3, "Before the first match, wraps to the last")
        selection = NSRange(location: 24, length: 3)
        find.move(1)
        XCTAssertEqual(find.current, 0)
    }

    func testStepWithoutASelectionKeepsTheFindBarIndex() {
        let find = model("foo")
        find.update(text: "foo foo foo", target: .source, anchor: nil)
        find.selection = { nil }
        find.move(1); find.move(1)
        XCTAssertEqual(find.current, 2)
        XCTAssertNil(DocumentFindModel.step(1, from: NSRange(location: 0, length: 0), in: []))
    }

    /// The count shows the match ⌘U or ⇧⌘U selected; a selection that is no match keeps it.
    func testCountFollowsASelectedMatch() {
        let find = model("foo")
        find.update(text: "foo bar foo baz foo", target: .source, anchor: nil)
        find.move(1); find.move(1)
        XCTAssertEqual(find.current, 2)
        find.follow(selection: NSRange(location: 8, length: 3))
        XCTAssertEqual(find.current, 1)
        find.follow(selection: NSRange(location: 9, length: 1))
        XCTAssertEqual(find.current, 1)
        find.close()
        find.follow(selection: NSRange(location: 0, length: 3))
        XCTAssertNil(find.current, "A closed find bar follows nothing")
    }

    func testAnchorSelectsTheNextMatchAfterTheCursor() {
        let find = model("foo")
        find.update(text: "foo bar foo baz foo", target: .source, anchor: 5)
        XCTAssertEqual(find.current, 1)
        find.update(text: "foo bar foo baz foo", target: .source, anchor: 100)
        XCTAssertEqual(find.current, 0, "Past the last match, find wraps to the first")
    }

    /// After replacing the current match the index stays, so it points at the next one.
    func testCurrentIndexSurvivesAReplacement() {
        let find = model("foo")
        find.update(text: "foo foo foo", target: .source, anchor: nil)
        find.move(1); find.move(1)
        find.update(text: "foo foo bar", target: .source, anchor: nil)
        XCTAssertEqual(find.current, 1)
    }

    /// Opening with selected text searches for that text, escaped when regex mode is on.
    func testOpeningWithASelectionEscapesItInRegexMode() {
        let regex = DocumentFindModel()
        regex.options.regex = true
        regex.open(replace: false, query: "a.b")
        XCTAssertEqual(regex.options.query, "a\\.b")
        let plain = DocumentFindModel()
        plain.open(replace: false, query: "a.b")
        XCTAssertEqual(plain.options.query, "a.b")
        let multiline = DocumentFindModel()
        multiline.open(replace: true, query: "two\nlines")
        XCTAssertEqual(multiline.options.query, "")
        XCTAssertTrue(multiline.showsReplace)
    }

    func testInvalidExpressionsAndClosingClearMatches() {
        let find = model("(", regex: true)
        find.update(text: "(((", target: .source, anchor: nil)
        XCTAssertEqual(find.error, "Invalid regular expression")
        XCTAssertEqual(find.matchStatus, "Invalid")
        XCTAssertEqual(find.count, 0)
        XCTAssertNil(find.current)
        find.options.query = "(("
        find.update(text: "(((", target: .source, anchor: nil)
        XCTAssertEqual(find.error, "Invalid regular expression",
                       "The reason does not follow the query, so typing on does not announce it again")

        let open = model("x")
        open.update(text: "x x", target: .source, anchor: nil)
        open.close()
        XCTAssertEqual(open.count, 0)
        XCTAssertFalse(open.isVisible)
    }

    /// The find bar grows a line for the reason only while the query cannot be searched.
    func testAnInvalidExpressionAddsALineToTheFindBar() {
        func height(_ query: String) -> CGFloat {
            let find = model(query, regex: true)
            find.update(text: "x", target: .source, anchor: nil)
            let bar = DocumentFindBar(model: find, allowsReplace: true, onReplace: {}, onReplaceAll: {})
            return NSHostingView(rootView: bar.frame(width: 480)).fittingSize.height
        }
        let searchable = height("x")
        XCTAssertEqual(height(""), searchable)
        XCTAssertGreaterThan(height("("), searchable)
    }

    func testRegexReplacementExpandsCaptures() throws {
        let find = model("(\\w+)@(\\w+)", regex: true)
        find.replacement = "$2 at $1"
        let text = "user@host"
        find.update(text: text, target: .source, anchor: nil)
        let match = try XCTUnwrap(find.sourceMatches.first)
        XCTAssertEqual(find.replacementText(for: match, in: text), "host at user")
    }

    func testMatchesAreCappedAndReportedAsTruncated() {
        let find = model("a")
        find.update(text: String(repeating: "a", count: DocumentFindModel.maximumMatches + 5), target: .source, anchor: nil)
        XCTAssertEqual(find.count, DocumentFindModel.maximumMatches)
        XCTAssertTrue(find.isTruncated)
    }

    func testPreviewMatchesStopWithinOneLargeParagraph() {
        let find = model("a")
        find.update(text: String(repeating: "a", count: DocumentFindModel.maximumMatches * 4),
                    target: .preview, anchor: nil)
        XCTAssertEqual(find.count, DocumentFindModel.maximumMatches)
        XCTAssertTrue(find.isTruncated)
        XCTAssertEqual(find.previewMatches.last?.range, 9_999..<10_000)
    }

    func testPreviewMatchLimitIsSharedAcrossTextAndInlineCodeNodes() {
        let find = model("a")
        let first = String(repeating: "a", count: DocumentFindModel.maximumMatches - 2)
        find.update(text: first + " `aaaa` **aaaa**\n\nMore aaaa", target: .preview, anchor: nil)
        XCTAssertEqual(find.count, DocumentFindModel.maximumMatches)
        XCTAssertEqual(find.previewMatches.suffix(2).map(\.range), [0..<1, 1..<2])
        XCTAssertTrue(find.previewMatches.allSatisfy { $0.block == 0 })
    }

    func testPreviewIgnoresZeroLengthMatchesWithoutConsumingTheLimit() {
        let find = model("(?=b)|a", regex: true)
        find.update(text: "b a `a` **a**", target: .preview, anchor: nil)
        XCTAssertEqual(find.count, 3)
        XCTAssertTrue(find.previewMatches.allSatisfy { $0.range.count == 1 })
    }

    /// The preview searches rendered text: headings, paragraphs and inline code, not image
    /// descriptions or code blocks. Each match records its top-level block for scrolling.
    func testPreviewSearchesRenderedText() {
        let find = model("foo")
        let markdown = "# Title foo\n\nSome `foo` and foo.\n\n![foo](x.png)\n\n```\nfoo\n```\n"
        find.update(text: markdown, target: .preview, anchor: nil)
        XCTAssertEqual(find.count, 3)
        XCTAssertEqual(find.previewMatches.map(\.block), [0, 1, 1])
        XCTAssertTrue(find.sourceMatches.isEmpty)
    }
}
