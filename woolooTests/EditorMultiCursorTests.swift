import XCTest
import SwiftUI
import Carbon.HIToolbox
import CodeEditSourceEditor
@testable import CodeEditTextView
@testable import wooloo

/// Multi-cursor commands as in Zed: the range logic alone, then the shortcuts, typing, undo and
/// copy/paste on a real CodeEditSourceEditor hosted offscreen.
final class EditorMultiCursorTests: XCTestCase {
    private final class ControllerSpy: TextViewCoordinator {
        weak var controller: TextViewController?
        func prepareCoordinator(controller: TextViewController) { self.controller = controller }
    }

    private var window: NSWindow?

    override func tearDown() {
        window?.close()
        window = nil
        super.tearDown()
    }

    private func range(_ location: Int, _ length: Int = 0) -> NSRange { NSRange(location: location, length: length) }

    private func cursor(_ location: Int) -> MultiCursorSelection {
        MultiCursorSelection(ranges: [range(location)], newest: range(location))
    }

    // MARK: - Ranges

    func testSelectNextFromACursorSelectsTheWordThenWholeWordOccurrencesWrappingAround() throws {
        let text = "foo foobar Foo foo\nfoo" as NSString
        var selection = try XCTUnwrap(MultiCursor.selectNext(cursor(16), in: text, wordwise: false))
        XCTAssertEqual(selection.ranges, [range(15, 3)])

        selection = try XCTUnwrap(MultiCursor.selectNext(selection, in: text, wordwise: true))
        XCTAssertEqual(selection.ranges, [range(15, 3), range(19, 3)])
        XCTAssertEqual(selection.newest, range(19, 3))

        // Wraps to the start, skipping "foobar" and "Foo".
        selection = try XCTUnwrap(MultiCursor.selectNext(selection, in: text, wordwise: true))
        XCTAssertEqual(selection.ranges, [range(0, 3), range(15, 3), range(19, 3)])
        XCTAssertNil(MultiCursor.selectNext(selection, in: text, wordwise: true))
    }

    func testSelectNextFromASelectionMatchesInsideWordsAndIsCaseSensitive() throws {
        let text = "foo foobar Foo" as NSString
        let start = MultiCursorSelection(ranges: [range(0, 3)], newest: range(0, 3))
        let selection = try XCTUnwrap(MultiCursor.selectNext(start, in: text, wordwise: false))
        XCTAssertEqual(selection.ranges, [range(0, 3), range(4, 3)])
        XCTAssertNil(MultiCursor.selectNext(selection, in: text, wordwise: false))
    }

    func testSkipReplacesTheNewestSelectionWithTheNextOccurrence() throws {
        let text = "a x a x a" as NSString
        let start = MultiCursorSelection(ranges: [range(0, 1), range(4, 1)], newest: range(4, 1))
        let selection = try XCTUnwrap(MultiCursor.selectNext(start, in: text, wordwise: true, replaceNewest: true))
        XCTAssertEqual(selection.ranges, [range(0, 1), range(8, 1)])
        XCTAssertEqual(selection.newest, range(8, 1))
    }

    func testSelectAllSelectsEveryOccurrenceOfTheWordUnderTheCursor() throws {
        let text = "let beta = beta + betamax\nbeta" as NSString
        let selection = try XCTUnwrap(MultiCursor.selectAll(cursor(13), in: text, wordwise: false))
        XCTAssertEqual(selection.ranges, [range(4, 4), range(11, 4), range(26, 4)])
        XCTAssertEqual(selection.newest, range(11, 4))
        XCTAssertNil(MultiCursor.selectAll(cursor(9), in: text, wordwise: false), "no word under the cursor")
    }

    func testAddingCursorsBelowKeepsTheGoalColumnAcrossShortLines() throws {
        let text = "0123456789\nab\n0123456789\n" as NSString
        var selection = try XCTUnwrap(MultiCursor.addCursor(cursor(7), in: text, above: false, goalColumn: 7))
        XCTAssertEqual(selection.newest, range(13), "clamped to the end of \"ab\"")
        selection = try XCTUnwrap(MultiCursor.addCursor(selection, in: text, above: false, goalColumn: 7))
        XCTAssertEqual(selection.ranges, [range(7), range(13), range(21)])
        selection = try XCTUnwrap(MultiCursor.addCursor(selection, in: text, above: false, goalColumn: 7))
        XCTAssertEqual(selection.newest, range(25), "the empty last line")
        XCTAssertNil(MultiCursor.addCursor(selection, in: text, above: false, goalColumn: 7))
        XCTAssertNil(MultiCursor.addCursor(cursor(3), in: text, above: true, goalColumn: 3), "already on the first line")
    }

    func testAddingASelectionAboveSkipsLinesTooShortForIt() throws {
        let text = "0123456789\nab\n0123456789" as NSString
        let start = MultiCursorSelection(ranges: [range(18, 3)], newest: range(18, 3))
        let selection = try XCTUnwrap(MultiCursor.addCursor(start, in: text, above: true, goalColumn: 4))
        XCTAssertEqual(selection.ranges, [range(4, 3), range(18, 3)])
    }

    func testAGivenWidthKeepsTheFirstSelectionsWidthPastAShortLine() throws {
        let text = "0123456789\nabcde\n0123456789" as NSString
        let start = MultiCursorSelection(ranges: [range(3, 4)], newest: range(3, 4))
        let first = try XCTUnwrap(MultiCursor.addCursor(start, in: text, above: false, goalColumn: 3))
        XCTAssertEqual(first.newest, range(14, 2), "the part of columns 3–7 that \"abcde\" holds")
        let narrowed = try XCTUnwrap(MultiCursor.addCursor(first, in: text, above: false, goalColumn: 3))
        XCTAssertEqual(narrowed.newest, range(20, 2), "without a width, the short part is the base")
        let kept = try XCTUnwrap(MultiCursor.addCursor(first, in: text, above: false, goalColumn: 3, width: 4))
        XCTAssertEqual(kept.newest, range(20, 4))
        XCTAssertEqual(MultiCursor.displayWidth(of: range(3, 4), in: text, tabWidth: 4), 4)
        XCTAssertEqual(MultiCursor.displayWidth(of: range(8, 5), in: text, tabWidth: 4), 0, "spans lines")
    }

    func testSelectPreviousWalksBackwardsAndWrapsToTheEnd() throws {
        let text = "foo bar foo foobar foo" as NSString
        var selection = try XCTUnwrap(MultiCursor.selectPrevious(cursor(20), in: text, wordwise: false))
        XCTAssertEqual(selection.ranges, [range(19, 3)], "an empty selection takes the word first")
        selection = try XCTUnwrap(MultiCursor.selectPrevious(selection, in: text, wordwise: true))
        XCTAssertEqual(selection.ranges, [range(8, 3), range(19, 3)], "skipping \"foobar\"")
        XCTAssertEqual(selection.newest, range(8, 3))
        selection = try XCTUnwrap(MultiCursor.selectPrevious(selection, in: text, wordwise: true))
        XCTAssertEqual(selection.newest, range(0, 3))
        XCTAssertNil(MultiCursor.selectPrevious(selection, in: text, wordwise: true))

        let first = MultiCursorSelection(ranges: [range(0, 3)], newest: range(0, 3))
        let wrapped = try XCTUnwrap(MultiCursor.selectPrevious(first, in: text, wordwise: false))
        XCTAssertEqual(wrapped.newest, range(19, 3), "wraps around to the last occurrence")
        let skipped = try XCTUnwrap(MultiCursor.selectPrevious(
            MultiCursorSelection(ranges: [range(8, 3), range(19, 3)], newest: range(8, 3)),
            in: text, wordwise: true, replaceNewest: true))
        XCTAssertEqual(skipped.ranges, [range(0, 3), range(19, 3)], "⌘K ⌃⌘D replaces the newest")
    }

    func testColumnSelectionSkipsLinesShorterThanItsLeftColumn() throws {
        // Lines: "abcdef" 0, "ab" 7, "a" 10, "\tabcd" 12, "abcdefgh" 18.
        let text = "abcdef\nab\na\n\tabcd\nabcdefgh" as NSString
        let down = try XCTUnwrap(MultiCursor.columnSelection(in: text, anchor: 2, anchorColumn: 2,
                                                             head: 23, headColumn: 5))
        XCTAssertEqual(down.ranges, [range(2, 3), range(9), range(13, 1), range(20, 3)],
                       "\"ab\" gets a cursor at its end, \"a\" none, and the tab counts its 4 columns")
        XCTAssertEqual(down.newest, range(20, 3), "the line under the mouse")

        let up = try XCTUnwrap(MultiCursor.columnSelection(in: text, anchor: 23, anchorColumn: 5,
                                                           head: 2, headColumn: 2))
        XCTAssertEqual(up.ranges, down.ranges, "dragged either way")
        XCTAssertEqual(up.newest, range(2, 3))

        let cursors = try XCTUnwrap(MultiCursor.columnSelection(in: text, anchor: 1, anchorColumn: 1,
                                                                head: 19, headColumn: 1))
        XCTAssertEqual(cursors.ranges, [range(1), range(8), range(11), range(12), range(19)],
                       "one column: a cursor on every line long enough, before a tab nearer its start")
        XCTAssertNil(MultiCursor.columnSelection(in: "a\nb" as NSString, anchor: 0, anchorColumn: 5,
                                                 head: 2, headColumn: 7), "every line is too short")
        let wide = try XCTUnwrap(MultiCursor.columnSelection(in: "日本語\nabcdef" as NSString, anchor: 1,
                                                             anchorColumn: 2, head: 8, headColumn: 4))
        XCTAssertEqual(wide.ranges, [range(1, 1), range(6, 2)], "display columns line up wide characters")
        let trailing = try XCTUnwrap(MultiCursor.columnSelection(in: "ab\n" as NSString, anchor: 0, anchorColumn: 0,
                                                                 head: 3, headColumn: 1))
        XCTAssertEqual(trailing.ranges, [range(0, 1), range(3)], "the empty last line")
    }

    func testColumnSelectionOverDisplayRowsCountsColumnsFromEachRowsStart() throws {
        // "abcdef ghij" wraps after "abcdef " (row 0, 0–7) to "ghij" (row 1, 7–11); then "xy" (12)
        // and "\tz" (15).
        let text = "abcdef ghij\nxy\n\tz" as NSString
        let rows = [
            MultiCursor.DisplayRow(range: range(0, 7), endsLine: false),
            MultiCursor.DisplayRow(range: range(7, 4), endsLine: true),
            MultiCursor.DisplayRow(range: range(12, 2), endsLine: true),
            MultiCursor.DisplayRow(range: range(15, 2), endsLine: true),
        ]
        let block = try XCTUnwrap(MultiCursor.columnSelection(in: text, rows: rows, anchorColumn: 1,
                                                              headRow: 3, headColumn: 3))
        XCTAssertEqual(block.ranges, [range(1, 2), range(8, 2), range(13, 1), range(15, 1)],
                       "columns 1–3 of each row, counted from the row's start, to the end of \"xy\"")
        XCTAssertEqual(block.newest, range(15, 1), "the head's row")

        let up = try XCTUnwrap(MultiCursor.columnSelection(in: text, rows: rows, anchorColumn: 3,
                                                           headRow: 0, headColumn: 1))
        XCTAssertEqual(up.ranges, block.ranges)
        XCTAssertEqual(up.newest, range(1, 2), "the head's row at the top")

        // Column 4: a cursor inside "abcdef " and at the end of "ghij", exactly that long; "xy" is
        // too short.
        let end = try XCTUnwrap(MultiCursor.columnSelection(in: text, rows: Array(rows.prefix(3)),
                                                            anchorColumn: 4, headRow: 2, headColumn: 4))
        XCTAssertEqual(end.ranges, [range(4), range(11)])
        let wrapEnd = MultiCursor.columnSelection(in: text, rows: [rows[0]], anchorColumn: 7, headRow: 0,
                                                  headColumn: 7)
        XCTAssertNil(wrapEnd, "no cursor at the end of a wrapped row, which would show on the next one")

        // Whole lines as rows give the same block as the line-based selection.
        let lines = try XCTUnwrap(MultiCursor.columnSelection(in: text, anchor: 0, anchorColumn: 1,
                                                              head: 15, headColumn: 3))
        let lineRows = [range(0, 11), range(12, 2), range(15, 2)].map {
            MultiCursor.DisplayRow(range: $0, endsLine: true)
        }
        XCTAssertEqual(MultiCursor.columnSelection(in: text, rows: lineRows, anchorColumn: 1, headRow: 2,
                                                   headColumn: 3), lines)
    }

    func testDisplayColumnsMatchUTF16ColumnsForPlainASCII() {
        let text = "let x = 1\n    return x\n" as NSString
        for offset in 0...text.length {
            let line = text.lineRange(for: range(min(offset, text.length)))
            XCTAssertEqual(DisplayColumns.column(of: offset, in: text, tabWidth: 4), offset - line.location)
        }
        XCTAssertEqual(DisplayColumns.offset(forColumn: 6, in: "    return x", tabWidth: 4), 6)
        XCTAssertEqual(DisplayColumns.offset(forColumn: 40, in: "    return x", tabWidth: 4), 12, "clamped")
    }

    func testAddingCursorsKeepsTheDisplayColumnAcrossTabs() throws {
        let text = "\tx\n    abcd\n\t\tz\nab" as NSString
        XCTAssertEqual(DisplayColumns.column(of: 1, in: text, tabWidth: 4), 4, "after the tab")
        var selection = try XCTUnwrap(MultiCursor.addCursor(cursor(1), in: text, above: false,
                                                            goalColumn: 4, tabWidth: 4))
        XCTAssertEqual(selection.newest, range(7), "under the tab's end, not after one space")
        selection = try XCTUnwrap(MultiCursor.addCursor(selection, in: text, above: false, goalColumn: 4, tabWidth: 4))
        XCTAssertEqual(selection.newest, range(13), "between the two tabs")
        selection = try XCTUnwrap(MultiCursor.addCursor(selection, in: text, above: false, goalColumn: 4, tabWidth: 4))
        XCTAssertEqual(selection.newest, range(18), "clamped to the shorter last line")

        // A column inside a tab goes to the nearer tab stop, the later one on a tie.
        XCTAssertEqual(DisplayColumns.offset(forColumn: 1, in: "\tx", tabWidth: 4), 0)
        XCTAssertEqual(DisplayColumns.offset(forColumn: 2, in: "\tx", tabWidth: 4), 1)
        XCTAssertEqual(DisplayColumns.offset(forColumn: 3, in: "\tx", tabWidth: 4), 1)
        XCTAssertEqual(DisplayColumns.offset(forColumn: 2, in: "\tx", tabWidth: 8), 0, "the editor's tab width")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 3, in: "ab\tx", tabWidth: 4), 4, "tab stops, not tab widths")
    }

    func testAddingCursorsKeepsTheDisplayColumnAcrossWideCharacters() throws {
        let text = "日本語x\nabcdefgh" as NSString
        XCTAssertEqual(DisplayColumns.column(of: 2, in: text, tabWidth: 4), 4)
        let below = try XCTUnwrap(MultiCursor.addCursor(cursor(2), in: text, above: false, goalColumn: 4))
        XCTAssertEqual(below.newest, range(9))
        let above = try XCTUnwrap(MultiCursor.addCursor(cursor(12), in: text, above: true, goalColumn: 3))
        XCTAssertEqual(above.newest, range(2), "column 3 is inside 本; the later boundary on a tie")
        XCTAssertEqual(DisplayColumns.offset(forColumn: 5, in: "日本語x", tabWidth: 4), 3, "inside 語")

        // A selection keeps its display width.
        let selected = MultiCursorSelection(ranges: [range(1, 1)], newest: range(1, 1))
        let added = try XCTUnwrap(MultiCursor.addCursor(selected, in: text, above: false, goalColumn: 2))
        XCTAssertEqual(added.newest, range(7, 2), "本 covers columns 2–4, \"cd\" below")
    }

    func testEmojiAndCombiningMarksAreWholeClustersOfTheirWidth() throws {
        let family = "👨‍👩‍👧"
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 2, in: "👍x", tabWidth: 4), 2)
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: family.utf16.count, in: family + "x", tabWidth: 4), 2,
                       "a ZWJ sequence is one wide cluster")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 2, in: "❤️x", tabWidth: 4), 2, "text emoji with U+FE0F")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 4, in: "🇨🇱x", tabWidth: 4), 2, "a flag")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 2, in: "e\u{301}x", tabWidth: 4), 1, "e + combining acute")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 1, in: "\u{301}x", tabWidth: 4), 0, "a lone combining mark")

        let text = "\(family)x\nabcdef\ne\u{301}xy" as NSString
        let familyEnd = family.utf16.count
        let secondLine = familyEnd + 2
        let below = try XCTUnwrap(MultiCursor.addCursor(cursor(familyEnd), in: text, above: false, goalColumn: 2))
        XCTAssertEqual(below.newest, range(secondLine + 2))
        let into = try XCTUnwrap(MultiCursor.addCursor(cursor(secondLine + 1), in: text, above: true, goalColumn: 1))
        XCTAssertEqual(into.newest, range(familyEnd), "never inside the ZWJ sequence")
        let third = secondLine + 7
        let combining = try XCTUnwrap(MultiCursor.addCursor(cursor(secondLine + 1), in: text, above: false,
                                                            goalColumn: 1))
        XCTAssertEqual(combining.newest, range(third + 2), "after the whole é, not between e and its accent")
        let fromAccent = try XCTUnwrap(MultiCursor.addCursor(cursor(third + 3), in: text, above: true, goalColumn: 2))
        XCTAssertEqual(fromAccent.newest, range(secondLine + 2))
    }

    func testTabsAfterWideCharactersAdvanceToTheNextTabStop() {
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 2, in: "日\tx", tabWidth: 4), 4)
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 4, in: "日本語\tx", tabWidth: 4), 8, "from 6 to 8")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 3, in: "日本\tx", tabWidth: 4), 8, "a full tab from a stop")
        XCTAssertEqual(DisplayColumns.offset(forColumn: 7, in: "日本語\tx", tabWidth: 4), 4, "a tie inside the tab goes to its end")
    }

    func testVariationSelectorsKeycapsAndPrependedCharacters() {
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 2, in: "❤\u{FE0E}x", tabWidth: 4), 1, "U+FE0E: text style")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 2, in: "⌚\u{FE0E}x", tabWidth: 4), 1,
                       "U+FE0E narrows an emoji-default watch too")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 1, in: "⌚x", tabWidth: 4), 2)
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 3, in: "1\u{FE0F}\u{20E3}x", tabWidth: 4), 2, "a keycap")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 3, in: "✌\u{1F3FB}x", tabWidth: 4), 2,
                       "a skin tone makes a text-default emoji wide")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 1, in: "✌x", tabWidth: 4), 1)
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 2, in: "\u{0600}1x", tabWidth: 4), 1,
                       "a prepended format character leads a visible cluster")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 1, in: "\u{200B}x", tabWidth: 4), 0, "a lone format character")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 3, in: "a\u{7}b", tabWidth: 4), 2, "a control character")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 3, in: "a\u{7}bé", tabWidth: 4), 2,
                       "the same outside the all-ASCII path")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 1, in: "\u{3248}", tabWidth: 4), 1,
                       "ambiguous-width circled numbers stay narrow")
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: 2, in: "\u{1AFF0}", tabWidth: 4), 2, "Kana Extended-B")
    }

    func testColumnsInsideAClusterCountFromItsStart() {
        let text = "ae\u{301}b\n👍x" as NSString
        XCTAssertEqual(DisplayColumns.column(of: 2, in: text, tabWidth: 4), 1, "between e and its accent")
        XCTAssertEqual(DisplayColumns.column(of: 3, in: text, tabWidth: 4), 2)
        XCTAssertEqual(DisplayColumns.column(of: 6, in: text, tabWidth: 4), 0, "between the surrogates of 👍")
        XCTAssertEqual(DisplayColumns.column(of: 7, in: text, tabWidth: 4), 2)
        XCTAssertEqual(DisplayColumns.column(of: 99, in: text, tabWidth: 4), 3, "clamped to the text")
        XCTAssertEqual(DisplayColumns.offset(forColumn: 3, in: "", tabWidth: 4), 0, "an empty line")
    }

    func testAddingCursorsAcrossCRLFLinesStaysOutOfTheLineBreaks() throws {
        let text = "a\tb\r\nxy\r\n12345" as NSString
        var selection = try XCTUnwrap(MultiCursor.addCursor(cursor(2), in: text, above: false, goalColumn: 4))
        XCTAssertEqual(selection.newest, range(7), "clamped before the CR of \"xy\"")
        selection = try XCTUnwrap(MultiCursor.addCursor(selection, in: text, above: false, goalColumn: 4))
        XCTAssertEqual(selection.newest, range(13))
        XCTAssertNil(MultiCursor.addCursor(selection, in: text, above: false, goalColumn: 4), "the last line")
        let above = try XCTUnwrap(MultiCursor.addCursor(cursor(13), in: text, above: true, goalColumn: 3))
        XCTAssertEqual(above.newest, range(7))
    }

    func testAddingACursorBelowASelectionSpanningLinesStartsAfterItsEnd() throws {
        let text = "abc\ndef\nghi\njkl" as NSString
        let start = MultiCursorSelection(ranges: [range(1, 5)], newest: range(1, 5))
        let below = try XCTUnwrap(MultiCursor.addCursor(start, in: text, above: false, goalColumn: 1))
        XCTAssertEqual(below.ranges, [range(1, 5), range(9)], "on \"ghi\", not inside the selection on \"def\"")
        let above = try XCTUnwrap(MultiCursor.addCursor(
            MultiCursorSelection(ranges: [range(5, 5)], newest: range(5, 5)), in: text, above: true, goalColumn: 1))
        XCTAssertEqual(above.newest, range(1), "above its start")
    }

    func testLongASCIILinesMapColumnsBothWays() {
        let line = String(repeating: "abc\t", count: 50_000)
        XCTAssertEqual(DisplayColumns.column(ofUTF16Offset: line.utf16.count, in: line, tabWidth: 4), 200_000)
        XCTAssertEqual(DisplayColumns.offset(forColumn: 4_002, in: line, tabWidth: 4), 4_002)
        XCTAssertEqual(DisplayColumns.offset(forColumn: 4_004, in: "日" + line, tabWidth: 4), 4_001,
                       "behind a wide character, through grapheme breaking")
    }

    // MARK: - Editor

    func testCommandDTwiceThenTypingReplacesBothOccurrencesAsOneUndoStep() throws {
        let (coordinator, textView) = try makeEditor(text: "let foo = foo + 1\n")
        textView.selectionManager.setSelectedRange(range(5))

        XCTAssertTrue(coordinator.handle(key("d", .command)))
        XCTAssertTrue(coordinator.handle(key("d", .command)))
        XCTAssertEqual(selectedRanges(textView), [range(4, 3), range(10, 3)])

        textView.insertText("barbaz")
        XCTAssertEqual(textView.string, "let barbaz = barbaz + 1\n")
        XCTAssertEqual(selectedRanges(textView), [range(10), range(19)])

        textView.insertText("!")
        XCTAssertEqual(textView.string, "let barbaz! = barbaz! + 1\n")

        textView._undoManager?.undo()
        textView._undoManager?.undo()
        XCTAssertEqual(textView.string, "let foo = foo + 1\n")
    }

    func testSelectAllEscapeAndUndoSelection() throws {
        let (coordinator, textView) = try makeEditor(text: "a b a b a\n")
        textView.selectionManager.setSelectedRange(range(4))

        XCTAssertTrue(coordinator.handle(key("l", [.command, .shift])))
        XCTAssertEqual(selectedRanges(textView), [range(0, 1), range(4, 1), range(8, 1)])

        XCTAssertTrue(coordinator.handle(key("u", .command)), "⌘U returns to the cursor")
        XCTAssertEqual(selectedRanges(textView), [range(4)])

        XCTAssertTrue(coordinator.handle(key("d", .command)))
        XCTAssertTrue(coordinator.handle(key("d", .command)))
        XCTAssertTrue(coordinator.handle(key("k", .command)))
        XCTAssertTrue(coordinator.handle(key("d", .command)), "⌘K ⌘D skips to the next one")
        XCTAssertEqual(selectedRanges(textView), [range(0, 1), range(4, 1)])

        XCTAssertTrue(coordinator.handle(key("\u{1B}", [], code: kVK_Escape)))
        XCTAssertEqual(selectedRanges(textView), [range(0, 1)], "Esc keeps the newest selection")
        XCTAssertFalse(coordinator.handle(key("\u{1B}", [], code: kVK_Escape)), "one selection: Esc passes through")
    }

    func testCommandPaletteRunsCursorCommandsAndFocusesTheEditor() throws {
        let (coordinator, textView) = try makeEditor(text: "a b a b a\n")
        textView.selectionManager.setSelectedRange(range(4))
        textView.window?.makeFirstResponder(nil)
        XCTAssertTrue(coordinator.perform(.selectAllOccurrences))
        XCTAssertTrue(textView.window?.firstResponder === textView, "The editor takes the keyboard")
        XCTAssertEqual(selectedRanges(textView), [range(0, 1), range(4, 1), range(8, 1)])
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(4)])
        XCTAssertFalse(coordinator.perform(.undoSelection), "Nothing left to undo")
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertEqual(selectedRanges(textView).count, 2)
        XCTAssertFalse(coordinator.perform(.find), "Finding belongs to the document view")
    }

    func testAddCursorBelowThenTypeOnEachLine() throws {
        let (coordinator, textView) = try makeEditor(text: "one\ntwo\nthree\n")
        textView.selectionManager.setSelectedRange(range(0))

        XCTAssertTrue(coordinator.handle(key("", [.command, .option], code: kVK_DownArrow)))
        XCTAssertTrue(coordinator.handle(key("", [.command, .option], code: kVK_DownArrow)))
        textView.insertText("- ")
        XCTAssertEqual(textView.string, "- one\n- two\n- three\n")
    }

    func testAddCursorBelowUsesTheEditorsTabWidth() throws {
        let (coordinator, textView) = try makeEditor(text: "\tx\n    ab\n")
        textView.selectionManager.setSelectedRange(range(1))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertEqual(selectedRanges(textView), [range(1), range(7)], "a tab of 4 columns, not one")
    }

    func testTheEditorDrawsTabsEveryTabWidthSpacesForEveryFontSize() throws {
        let spy = ControllerSpy()
        let (_, textView) = try makeEditor(text: "\tx\nabcd\n", spy: spy)
        let layout: TextLayoutManager = textView.layoutManager
        let x = { (offset: Int) in try XCTUnwrap(layout.rectForOffset(offset)).minX }
        XCTAssertEqual(try x(1), try x(7), accuracy: 0.01, "a tab ends where four spaces do, not at 28 pt")
        // This fixture has no highlighter; apply the new font as the app highlighter does.
        let controller = try XCTUnwrap(spy.controller)
        let font = WoolooTypography(code: 20).codeFont
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        controller.font = font
        textView.textStorage.addAttribute(.font, value: font,
                                          range: NSRange(location: 0, length: textView.textStorage.length))
        try settle()
        XCTAssertEqual(try x(1) - x(0), 4 * space, accuracy: 0.01, "after the font changes")
        controller.tabWidth = 2
        try settle()
        XCTAssertEqual(try x(1) - x(0), 2 * space, accuracy: 0.01, "and the tab width")
    }

    func testRepeatedAddCursorBelowKeepsTheDisplayGoalAcrossAShortLine() throws {
        let (coordinator, textView) = try makeEditor(text: "\t\tx\nab\n\t\ty\n")
        textView.selectionManager.setSelectedRange(range(2))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertEqual(selectedRanges(textView), [range(2), range(6)], "clamped to the end of \"ab\"")
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertEqual(selectedRanges(textView), [range(2), range(6), range(9)], "column 8 again, after both tabs")
    }

    func testRepeatedAddCursorBelowKeepsTheFirstSelectionsWidth() throws {
        let (coordinator, textView) = try makeEditor(text: "0123456789\nabcde\n0123456789\n")
        textView.selectionManager.setSelectedRange(range(3, 4))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertEqual(selectedRanges(textView), [range(3, 4), range(14, 2), range(20, 4)],
                       "columns 3–7 again after the shorter part on \"abcde\"")

        // Any other change starts a new run from the selection it then adds to.
        textView.selectionManager.setSelectedRange(range(14, 2))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertEqual(selectedRanges(textView), [range(14, 2), range(20, 2)])
    }

    func testAddCursorBelowLinesUpWithWideCharactersAndTabsAsTheEditorDrawsThem() throws {
        // A fallback font draws 日 about 1.6 cells wide, not the two display columns it counts,
        // and the tab after them stops at a multiple of four cells in points.
        let wide = "日本語日本語"
        let ascii = String(repeating: "abcdefghij", count: 3)
        let (coordinator, textView) = try makeEditor(text: wide + "\tx\n" + ascii + "\n" + ascii + "\n")
        let layout: TextLayoutManager = textView.layoutManager
        let cell = try XCTUnwrap(layout.rectForOffset(wide.utf16.count + 3)).width
        let x = { (offset: Int) in try XCTUnwrap(layout.rectForOffset(offset)).minX }
        let second = wide.utf16.count + 3
        for base in [wide.utf16.count, wide.utf16.count + 1] {
            textView.selectionManager.setSelectedRange(range(base))
            XCTAssertTrue(coordinator.perform(.addCursorBelow))
            let added = try XCTUnwrap(selectedRanges(textView).last)
            XCTAssertGreaterThanOrEqual(added.location, second)
            XCTAssertLessThanOrEqual(abs(try x(added.location) - x(base)), cell / 2,
                                     "under the cursor on screen, from offset \(base)")
        }

        // A selection covers the same points, and a run keeps them on every line it adds.
        textView.selectionManager.setSelectedRange(range(1, 2))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        let added = selectedRanges(textView).dropFirst()
        XCTAssertEqual(added.count, 2)
        for range in added {
            XCTAssertLessThanOrEqual(abs(try x(range.location) - x(1)), cell / 2)
            XCTAssertLessThanOrEqual(abs(try x(NSMaxRange(range)) - x(3)), cell / 2)
        }
    }

    func testASelectionOverOneWideCharacterAddsThatCharacterBelow() throws {
        // "c" covers cells 2–3; 日 below covers about 1–2.6, so both ends of the goal are nearest
        // to the boundary after 日. The character under the goal's middle is selected.
        let (coordinator, textView) = try makeEditor(text: "abcd\na日b\n")
        textView.selectionManager.setSelectedRange(range(2, 1))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        let added = try XCTUnwrap(selectedRanges(textView).last)
        XCTAssertNotEqual(added, range(2, 1), "the line is not skipped")
        let layout: TextLayoutManager = textView.layoutManager
        let middle = try (XCTUnwrap(layout.rectForOffset(2)).minX + XCTUnwrap(layout.rectForOffset(3)).minX) / 2
        XCTAssertGreaterThan(added.length, 0)
        XCTAssertLessThanOrEqual(try XCTUnwrap(layout.rectForOffset(added.location)).minX, middle)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(layout.rectForOffset(NSMaxRange(added))).minX, middle)
        let selected = MultiCursorSelection(ranges: [range(2, 1)], newest: range(2, 1))
        XCTAssertNil(MultiCursor.addCursor(selected, in: "abcd\na日b" as NSString, above: false, goalColumn: 2),
                     "display columns skip the line: column 2 to 3 is inside 日")
    }

    func testAddCursorBelowReachesAnEmptyLastLineThatIsNotLaidOut() throws {
        let text = Array(repeating: "abcdef", count: 200).joined(separator: "\n") + "\n"
        let length = (text as NSString).length
        let (coordinator, textView) = try makeEditor(text: text)
        textView.selectionManager.setSelectedRange(range(length - 4))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertEqual(selectedRanges(textView), [range(length - 4), range(length)])
    }

    func testASelectionAddedPastManyShortLinesDoesNotLayThemOut() throws {
        let lines = 100_000
        let text = String(repeating: "x", count: 120) + "\n" + Array(repeating: "ab", count: lines).joined(separator: "\n")
            + "\n" + String(repeating: "y", count: 120)
        let (coordinator, textView) = try makeEditor(text: text)
        textView.selectionManager.setSelectedRange(range(100, 10))
        let start = Date()
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        print("Adding a selection past \(lines) short lines took \(Date().timeIntervalSince(start)) s")
        let last = (text as NSString).length - 120
        XCTAssertEqual(selectedRanges(textView), [range(100, 10), range(last + 100, 10)])
        XCTAssertEqual(textView.layoutManager.textLineForIndex(lines / 2)?.data.lineFragments.isEmpty, true,
                       "plain ASCII lines too short for the goal are measured without laying them out")
    }

    func testTurningLineWrappingOnEndsARunOfAddedCursors() throws {
        let (coordinator, textView) = try makeEditor(text: "abcdef\nabcdef\nabcdef\n")
        textView.selectionManager.setSelectedRange(range(3))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        guard case .x = coordinator.addCursorGoal?.goal else { return XCTFail("x positions without wrapping") }
        textView.layoutManager.wrapLines = true
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertEqual(coordinator.addCursorGoal?.goal, .columns(start: 3, width: 0),
                       "with wrapping on, the next press starts over with display columns")
        XCTAssertEqual(selectedRanges(textView), [range(3), range(10), range(17)])
    }

    func testChangingTheTabWidthEndsARunOfAddedCursors() throws {
        let spy = ControllerSpy()
        let (coordinator, textView) = try makeEditor(text: "\tab\n\tab\n\tab\n", spy: spy)
        textView.selectionManager.setSelectedRange(range(1))
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertEqual(selectedRanges(textView), [range(1), range(5)])
        try XCTUnwrap(spy.controller).tabWidth = 2
        try settle()
        XCTAssertTrue(coordinator.perform(.addCursorBelow))
        XCTAssertEqual(selectedRanges(textView), [range(1), range(5), range(9)],
                       "after the tab, where the narrower tab now ends, not where the old one did")
    }

    func testControlCommandDAddsThePreviousOccurrence() throws {
        let (coordinator, textView) = try makeEditor(text: "a x a x a\n")
        textView.selectionManager.setSelectedRange(range(8))
        XCTAssertTrue(coordinator.handle(key("d", [.command, .control])))
        XCTAssertTrue(coordinator.handle(key("d", [.command, .control])))
        XCTAssertEqual(selectedRanges(textView), [range(4, 1), range(8, 1)])
        XCTAssertTrue(coordinator.handle(key("k", .command)))
        XCTAssertTrue(coordinator.handle(key("d", [.command, .control])), "⌘K ⌃⌘D skips to the one before")
        XCTAssertEqual(selectedRanges(textView), [range(0, 1), range(8, 1)])
        XCTAssertTrue(coordinator.perform(.selectPreviousOccurrence), "from the command palette too")
        XCTAssertEqual(selectedRanges(textView), [range(0, 1), range(4, 1), range(8, 1)])
    }

    func testControlCommandGAddsThePreviousOccurrenceWhereMacOSTakesControlCommandD() throws {
        let (coordinator, textView) = try makeEditor(text: "a x a x a\n")
        textView.selectionManager.setSelectedRange(range(8))
        XCTAssertTrue(coordinator.handle(key("g", [.command, .control])))
        XCTAssertTrue(coordinator.handle(key("g", [.command, .control])))
        XCTAssertEqual(selectedRanges(textView), [range(4, 1), range(8, 1)])
        XCTAssertTrue(coordinator.handle(key("k", .command)))
        XCTAssertTrue(coordinator.handle(key("g", [.command, .control])), "⌘K ⌃⌘G skips to the one before")
        XCTAssertEqual(selectedRanges(textView), [range(0, 1), range(8, 1)])
        XCTAssertEqual(WoolooCommandItem.named(EditorCommand.selectPreviousOccurrence.rawValue)?.shortcutLabel,
                       "⌃⌘G", "the palette shows the key that works with Look Up on")
    }

    func testOptionDragSelectsAColumnBlockThatCommandUUndoesInOneStep() throws {
        let (coordinator, textView) = try makeEditor(text: "abcdef\nab\nabcdef\n")
        textView.selectionManager.setSelectedRange(range(0))
        var event: NSEvent?
        coordinator.currentEvent = { event }

        event = mouse(.leftMouseDown, at: 1, in: textView, timestamp: 1)
        XCTAssertTrue(coordinator.handleMouse(event!))
        XCTAssertEqual(selectedRanges(textView), [range(0), range(1)], "Option-click adds a cursor")

        event = mouse(.leftMouseDragged, at: 1, in: textView, timestamp: 2)
        XCTAssertTrue(coordinator.handleMouse(event!))
        XCTAssertEqual(selectedRanges(textView), [range(0), range(1)], "not yet out of the clicked column")

        event = mouse(.leftMouseDragged, at: 14, in: textView, timestamp: 3)
        XCTAssertTrue(coordinator.handleMouse(event!))
        XCTAssertEqual(selectedRanges(textView), [range(1, 3), range(8, 1), range(11, 3)],
                       "columns 1–4 on each line, to the end of the short one")
        event = mouse(.leftMouseUp, at: 14, in: textView, timestamp: 4)
        XCTAssertTrue(coordinator.handleMouse(event!))

        event = nil
        XCTAssertTrue(coordinator.handle(key("u", .command)))
        XCTAssertEqual(selectedRanges(textView), [range(0)], "the click and its drag are one step")

        let plain = mouse(.leftMouseDown, at: 3, in: textView, flags: [], timestamp: 5)
        XCTAssertFalse(coordinator.handleMouse(plain), "a plain click stays with the editor")
    }

    func testOptionDragGoesOnGrowingWhileTheEditorScrollsUnderAStillMouse() throws {
        let text = Array(repeating: "abcdef", count: 60).joined(separator: "\n") + "\n"
        let (coordinator, textView) = try makeEditor(text: text)
        textView.selectionManager.setSelectedRange(range(0))
        XCTAssertTrue(coordinator.handleMouse(mouse(.leftMouseDown, at: 1, in: textView, timestamp: 1)))
        let drag = mouse(.leftMouseDragged, at: 5 * 7 + 4, in: textView, timestamp: 2)
        XCTAssertTrue(coordinator.handleMouse(drag))
        XCTAssertEqual(selectedRanges(textView).count, 6, "lines 0–5")

        // No more mouse events arrive while the mouse is held still and the view scrolls under it
        // (here, as by a scroll wheel), yet the block follows the line now under the mouse.
        let lineHeight = try XCTUnwrap(textView.layoutManager.rectForOffset(0)).height
        let clip = try XCTUnwrap(textView.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + 10 * lineHeight))
        textView.enclosingScrollView?.reflectScrolledClipView(clip)
        try waitUntil { self.selectedRanges(textView).count == 16 }
        XCTAssertEqual(selectedRanges(textView).last, range(15 * 7 + 1, 3), "columns 1–4 on line 15")

        XCTAssertTrue(coordinator.handleMouse(mouse(.leftMouseUp, at: 15 * 7 + 4, in: textView, timestamp: 3)))
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + 10 * lineHeight))
        textView.enclosingScrollView?.reflectScrolledClipView(clip)
        try settle(0.1)
        XCTAssertEqual(selectedRanges(textView).count, 16, "the mouse-up ends the drag")
    }

    func testCommandUKeepsAClickAndALaterDragApart() throws {
        let (coordinator, textView) = try makeEditor(text: "let foo = foo + 1\n")
        textView.selectionManager.setSelectedRange(range(0))
        var event: NSEvent?
        coordinator.currentEvent = { event }

        event = mouse(.leftMouseDown, at: 5, in: textView, flags: [], timestamp: 1)
        textView.selectionManager.setSelectedRange(range(5))
        // A second click on the same spot changes nothing; its drag is a step of its own. The
        // mouse monitor sees the click, which it leaves to the editor.
        event = mouse(.leftMouseDown, at: 5, in: textView, flags: [], timestamp: 2)
        XCTAssertFalse(coordinator.handleMouse(event!))
        textView.selectionManager.setSelectedRange(range(5))
        event = mouse(.leftMouseDragged, at: 8, in: textView, flags: [], timestamp: 3)
        textView.selectionManager.setSelectedRange(range(5, 3))
        event = nil

        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(5)])
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(0)])
    }

    func testCommandUReturnsFromClicksAndRunsOfArrowKeys() throws {
        let (coordinator, textView) = try makeEditor(text: "let foo = foo + 1\n")
        textView.selectionManager.setSelectedRange(range(0))
        var event: NSEvent?
        coordinator.currentEvent = { event }

        event = key("", [], code: kVK_RightArrow)
        XCTAssertFalse(coordinator.handle(event!), "the key monitor lets it through to the editor")
        for _ in 0..<3 { textView.moveRight(nil) }
        XCTAssertEqual(selectedRanges(textView), [range(3)])
        event = mouse(.leftMouseDown, at: 5, in: textView, flags: [], timestamp: 1)
        textView.selectionManager.setSelectedRange(range(5))
        event = mouse(.leftMouseDown, at: 11, in: textView, flags: [], timestamp: 2)
        textView.selectionManager.setSelectedRange(range(11))
        event = nil

        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(5)])
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(3)])
        XCTAssertTrue(coordinator.perform(.undoSelection), "three arrow presses are one step")
        XCTAssertEqual(selectedRanges(textView), [range(0)])
        XCTAssertFalse(coordinator.perform(.undoSelection))

        // A command between arrow runs keeps them apart, and typing forgets everything.
        textView.selectionManager.setSelectedRange(range(5))
        XCTAssertTrue(coordinator.handle(key("d", .command)))
        event = key("", [.shift], code: kVK_RightArrow)
        XCTAssertFalse(coordinator.handle(event!), "the key monitor lets it through to the editor")
        textView.moveRightAndModifySelection(nil)
        event = nil
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(4, 3)])
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(5)])
        event = mouse(.leftMouseDown, at: 2, in: textView, flags: [], timestamp: 3)
        textView.selectionManager.setSelectedRange(range(2))
        event = key("x", [])
        textView.insertText("x")
        XCTAssertFalse(coordinator.perform(.undoSelection), "an edit clears the history")
    }

    func testCommandUHistoryKeepsTheLatestChanges() throws {
        let (coordinator, textView) = try makeEditor(text: "abc\n")
        textView.selectionManager.setSelectedRange(range(0))
        var event: NSEvent?
        coordinator.currentEvent = { event }
        for step in 1...(EditorMultiCursorCoordinator.historyLimit + 20) {
            event = mouse(.leftMouseDown, at: 1, in: textView, flags: [], timestamp: TimeInterval(step))
            textView.selectionManager.setSelectedRange(range(step % 2 + 1))
        }
        event = nil
        var undone = 0
        while coordinator.perform(.undoSelection) { undone += 1 }
        XCTAssertEqual(undone, EditorMultiCursorCoordinator.historyLimit)
    }

    func testCommandUHistoriesKeepTheLatestStepsWithinTheirRangeLimit() throws {
        let (coordinator, textView) = try makeEditor(text: "a a a a a a a a a a\n")
        let matches = (0..<10).map { range($0 * 2, 1) }
        coordinator.historyRangeLimit = 25
        textView.selectionManager.setSelectedRange(range(0))
        textView.selectionManager.setSelectedRange(range(2))       // 2 ranges, before and after
        textView.selectionManager.setSelectedRanges(matches)       // 11
        textView.selectionManager.setSelectedRange(range(4))       // 11
        textView.selectionManager.setSelectedRange(range(6))       // 2: 26 in all, the first goes
        var undone = 0
        while coordinator.perform(.undoSelection) { undone += 1 }
        XCTAssertEqual(undone, 3)
        XCTAssertEqual(selectedRanges(textView), [range(2)])
        var redone = 0
        while coordinator.perform(.redoSelection) { redone += 1 }
        XCTAssertEqual(redone, 3, "⇧⌘U keeps the same steps, 24 ranges")
        XCTAssertEqual(selectedRanges(textView), [range(6)])

        // A single step over the limit is still kept, alone.
        coordinator.historyRangeLimit = 5
        textView.selectionManager.setSelectedRange(range(8))
        textView.selectionManager.setSelectedRanges(matches)
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(8)])
        XCTAssertFalse(coordinator.perform(.undoSelection))
    }

    func testASelectionMadeInCodeAfterArrowKeysIsAStepOfItsOwn() throws {
        let (coordinator, textView) = try makeEditor(text: "let foo = foo + 1\n")
        textView.selectionManager.setSelectedRange(range(0))
        // As in the app: AppKit's current event stays the last key handled after it is done.
        let arrow = key("", [], code: kVK_RightArrow)
        coordinator.currentEvent = { arrow }

        XCTAssertFalse(coordinator.handle(arrow), "the key monitor lets it through to the editor")
        for _ in 0..<3 { textView.moveRight(nil) }
        // A later turn of the run loop, once the arrow has been handled.
        try settle()
        textView.selectionManager.setSelectedRange(range(10, 3))

        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(3)], "the change in code is not part of the arrows' run")
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(0)])
        XCTAssertFalse(coordinator.perform(.undoSelection))
    }

    func testASelectionMadeInCodeAfterAClickIsAStepOfItsOwnUnlikeTheDragTimer() throws {
        let (coordinator, textView) = try makeEditor(text: "let foo = foo + 1\n")
        textView.selectionManager.setSelectedRange(range(0))
        var event: NSEvent?
        coordinator.currentEvent = { event }

        // A click: the mouse monitor sees each event, then lets the editor handle it.
        event = mouse(.leftMouseDown, at: 4, in: textView, flags: [], timestamp: 1)
        XCTAssertFalse(coordinator.handleMouse(event!))
        textView.selectionManager.setSelectedRange(range(4))
        event = mouse(.leftMouseUp, at: 4, in: textView, flags: [], timestamp: 2)
        XCTAssertFalse(coordinator.handleMouse(event!))
        // A later turn of the run loop, with the mouse-up still AppKit's current event.
        try settle()
        textView.selectionManager.setSelectedRange(range(10, 3))

        // A drag, which the editor's autoscroll timer goes on extending between drag events.
        event = mouse(.leftMouseDown, at: 0, in: textView, flags: [], timestamp: 3)
        XCTAssertFalse(coordinator.handleMouse(event!))
        textView.selectionManager.setSelectedRange(range(0))
        event = mouse(.leftMouseDragged, at: 2, in: textView, flags: [], timestamp: 4)
        XCTAssertFalse(coordinator.handleMouse(event!))
        textView.selectionManager.setSelectedRange(range(0, 2))
        try settle()
        textView.selectionManager.setSelectedRange(range(0, 5))
        event = mouse(.leftMouseUp, at: 5, in: textView, flags: [], timestamp: 5)
        XCTAssertFalse(coordinator.handleMouse(event!))
        event = nil

        XCTAssertTrue(coordinator.perform(.undoSelection), "the click, the drag and the timer are one step")
        XCTAssertEqual(selectedRanges(textView), [range(10, 3)])
        XCTAssertTrue(coordinator.perform(.undoSelection), "the change in code is not part of the click")
        XCTAssertEqual(selectedRanges(textView), [range(4)])
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(0)])
        XCTAssertFalse(coordinator.perform(.undoSelection))
    }

    func testADragLeftOverFromElsewhereDoesNotJoinALaterChangeToAClick() throws {
        let (coordinator, textView) = try makeEditor(text: "let foo = foo + 1\n")
        textView.selectionManager.setSelectedRange(range(0))
        var event: NSEvent?
        coordinator.currentEvent = { event }
        event = mouse(.leftMouseDown, at: 4, in: textView, flags: [], timestamp: 1)
        XCTAssertFalse(coordinator.handleMouse(event!))
        textView.selectionManager.setSelectedRange(range(4))
        event = mouse(.leftMouseUp, at: 4, in: textView, flags: [], timestamp: 2)
        XCTAssertFalse(coordinator.handleMouse(event!))
        // A drag in another window, such as a file dragged from the explorer, whose drop leaves
        // its last drag AppKit's current event.
        let elsewhere = { (type: NSEvent.EventType, timestamp: TimeInterval) in
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: timestamp, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        XCTAssertFalse(coordinator.handleMouse(elsewhere(.leftMouseDown, 3)))
        event = elsewhere(.leftMouseDragged, 4)
        XCTAssertFalse(coordinator.handleMouse(event!))
        try settle()
        textView.selectionManager.setSelectedRange(range(10, 3))
        event = nil

        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(4)], "the change in code is a step of its own")
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(0)])
    }

    func testADragSessionThatTakesTheMouseUpDoesNotJoinALaterChangeToTheClick() throws {
        let (coordinator, textView) = try makeEditor(text: "let foo = foo + 1\n")
        textView.selectionManager.setSelectedRange(range(0))
        var event: NSEvent?
        coordinator.currentEvent = { event }
        event = mouse(.leftMouseDown, at: 4, in: textView, flags: [], timestamp: 1)
        XCTAssertFalse(coordinator.handleMouse(event!))
        textView.selectionManager.setSelectedRange(range(4))
        // Text dragged out of the editor: the drag session takes the mouse-up, so the monitor
        // never sees it, and the last drag stays the current event with the button up.
        event = mouse(.leftMouseDragged, at: 6, in: textView, flags: [], timestamp: 2)
        XCTAssertFalse(coordinator.handleMouse(event!))
        coordinator.isMouseButtonDown = { false }
        try settle()
        textView.selectionManager.setSelectedRange(range(10, 3))
        event = nil

        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(4)], "the change in code is a step of its own")
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(0)])
    }

    func testAFindMatchFarDownIsSelectedAndScrolledToInOneReveal() throws {
        let text = Array(repeating: "filler line", count: 200).joined(separator: "\n") + "\nneedle\n"
        let (coordinator, textView) = try makeEditor(text: text)
        let needle = (text as NSString).range(of: "needle")
        window?.makeFirstResponder(nil)
        XCTAssertTrue(coordinator.reveal(needle))
        XCTAssertEqual(selectedRanges(textView), [needle])
        let visible = try XCTUnwrap(textView.visibleTextRange)
        XCTAssertTrue(NSLocationInRange(needle.location, visible), "scrolled to the match")
    }

    func testEachMatchTheFindBarStepsToIsAStepOfItsOwn() throws {
        let (coordinator, textView) = try makeEditor(text: "foo bar foo bar foo\n")
        textView.selectionManager.setSelectedRange(range(1))
        // Return or ⌘G in the find bar, which keeps the keyboard: the editor reports none of these.
        window?.makeFirstResponder(nil)
        for match in [range(0, 3), range(8, 3), range(16, 3)] { XCTAssertTrue(coordinator.reveal(match)) }
        XCTAssertEqual(selectedRanges(textView), [range(16, 3)])
        XCTAssertFalse(window?.firstResponder === textView, "the keyboard stays where it was")
        XCTAssertFalse(coordinator.reveal(range(18, 5)), "past the end of the text")

        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(8, 3)])
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(0, 3)])
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(1)])
        XCTAssertFalse(coordinator.perform(.undoSelection))
    }

    func testCopyingSelectionsPastesOnePieceAtEachCursor() throws {
        let pasteboard = NSPasteboard.general
        let saved = pasteboard.string(forType: .string)
        defer {
            pasteboard.clearContents()
            if let saved { pasteboard.setString(saved, forType: .string) }
        }
        let (_, textView) = try makeEditor(text: "alpha beta\n1 2\n")
        textView.selectionManager.setSelectedRanges([range(0, 5), range(6, 4)])
        textView.copy(textView)
        XCTAssertEqual(pasteboard.string(forType: .string), "alpha\nbeta")

        textView.selectionManager.setSelectedRanges([range(12), range(14)])
        textView.paste(textView)
        XCTAssertEqual(textView.string, "alpha beta\n1alpha 2beta\n")

        textView._undoManager?.undo()
        XCTAssertEqual(textView.string, "alpha beta\n1 2\n", "one undo step")

        textView.selectionManager.setSelectedRanges([range(12)])
        textView.paste(textView)
        XCTAssertEqual(textView.string, "alpha beta\n1alpha\nbeta 2\n", "one cursor pastes the joined text")
    }

    func testCommandURecordsSelectAllEmacsKeysAndSelectionsMadeElsewhere() throws {
        let (coordinator, textView) = try makeEditor(text: "let foo = 1\nlet bar = 2\nend\n")
        textView.selectionManager.setSelectedRange(range(4))
        var event: NSEvent?
        coordinator.currentEvent = { event }

        event = key("a", .command)
        textView.selectAll(nil)
        XCTAssertEqual(selectedRanges(textView), [range(0, 28)])
        event = key("n", .control)
        XCTAssertFalse(coordinator.handle(event!), "the key monitor lets it through to the editor")
        textView.moveDown(nil)
        event = key("e", .control)
        XCTAssertFalse(coordinator.handle(event!), "the key monitor lets it through to the editor")
        textView.moveToEndOfParagraph(nil)
        event = key("", [], code: kVK_LeftArrow)
        XCTAssertFalse(coordinator.handle(event!), "the key monitor lets it through to the editor")
        textView.moveLeft(nil)
        let afterKeys = selectedRanges(textView)
        XCTAssertNotEqual(afterKeys, [range(0, 28)])
        // A find match or a reveal, set while the editor does not have the keyboard, which it
        // does not report; the next key in the editor records it.
        event = key("g", .command)
        window?.makeFirstResponder(nil)
        textView.selectionManager.setSelectedRange(range(4, 3))
        window?.makeFirstResponder(textView)
        event = nil
        coordinator.syncSelection()
        // And one made in code while the editor has the keyboard.
        textView.selectionManager.setSelectedRange(range(16, 3))

        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(4, 3)])
        XCTAssertTrue(coordinator.perform(.undoSelection), "the find match")
        XCTAssertEqual(selectedRanges(textView), afterKeys)
        XCTAssertTrue(coordinator.perform(.undoSelection), "⌃N, ⌃E and ← are one run of navigation keys")
        XCTAssertEqual(selectedRanges(textView), [range(0, 28)])
        XCTAssertTrue(coordinator.perform(.undoSelection), "⌘A")
        XCTAssertEqual(selectedRanges(textView), [range(4)])
        XCTAssertFalse(coordinator.perform(.undoSelection))
    }

    func testRedoSelectionGoesForwardUntilANewChange() throws {
        let (coordinator, textView) = try makeEditor(text: "a b a b a\n")
        textView.selectionManager.setSelectedRange(range(4))
        var event: NSEvent?
        coordinator.currentEvent = { event }

        XCTAssertTrue(coordinator.handle(key("d", .command)))
        XCTAssertTrue(coordinator.handle(key("d", .command)))
        XCTAssertEqual(selectedRanges(textView), [range(4, 1), range(8, 1)])
        XCTAssertFalse(coordinator.handle(key("u", [.command, .shift])), "nothing to redo yet")

        XCTAssertTrue(coordinator.handle(key("u", .command)))
        XCTAssertTrue(coordinator.handle(key("u", .command)))
        XCTAssertEqual(selectedRanges(textView), [range(4)])
        XCTAssertTrue(coordinator.handle(key("u", [.command, .shift])))
        XCTAssertEqual(selectedRanges(textView), [range(4, 1)])
        XCTAssertTrue(coordinator.perform(.redoSelection), "from the command palette too")
        XCTAssertEqual(selectedRanges(textView), [range(4, 1), range(8, 1)])
        XCTAssertFalse(coordinator.perform(.redoSelection))
        XCTAssertTrue(coordinator.perform(.undoSelection), "redone steps can be undone again")
        XCTAssertEqual(selectedRanges(textView), [range(4, 1)])

        // Arrows after ⌘U start a step of their own rather than extending the one ⌘U returned to.
        event = key("", [], code: kVK_RightArrow)
        XCTAssertFalse(coordinator.handle(event!), "the key monitor lets it through to the editor")
        textView.moveRight(nil)
        event = nil
        XCTAssertFalse(coordinator.perform(.redoSelection), "a new change ends the redo history")
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(4, 1)])
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(4)])
    }

    func testEditsClearUndoAndRedoAndTheirOwnSelectionChangesAreNotSteps() throws {
        let (coordinator, textView) = try makeEditor(text: "let foo = 1\n")
        textView.selectionManager.setSelectedRange(range(0))
        textView.selectionManager.setSelectedRange(range(4))
        textView.selectionManager.setSelectedRange(range(8))
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(textView), [range(4)])

        textView.insertText("x")
        // Selections set in the same turn as an edit belong to it, as when the editor closes a
        // bracket or composes marked text.
        textView.selectionManager.setSelectedRange(range(2))
        XCTAssertFalse(coordinator.perform(.undoSelection), "an edit clears ⌘U")
        XCTAssertFalse(coordinator.perform(.redoSelection), "and ⇧⌘U")

        textView.setMarkedText("e", selectedRange: range(1), replacementRange: range(NSNotFound))
        try settle()
        textView.setMarkedText("é", selectedRange: range(1), replacementRange: range(NSNotFound))
        try settle()
        textView.insertText("é", replacementRange: range(NSNotFound))
        try settle()
        XCTAssertEqual(textView.string, "leét xfoo = 1\n")
        XCTAssertFalse(coordinator.perform(.undoSelection), "composing marked text records nothing")

        // The next key the editor's window gets ends the edit's turn, whether or not it has run out.
        textView.insertText("!")
        XCTAssertFalse(coordinator.handle(key("", [], code: kVK_LeftArrow)), "the arrow is the editor's")
        textView.moveLeft(nil)
        XCTAssertTrue(coordinator.perform(.undoSelection), "changes after the edit are steps again")
        XCTAssertEqual(selectedRanges(textView), [range(4)])
    }

    func testRedoHistoryKeepsTheLatestSteps() throws {
        let (coordinator, textView) = try makeEditor(text: "abc\n")
        textView.selectionManager.setSelectedRange(range(0))
        for step in 1...(EditorMultiCursorCoordinator.historyLimit + 20) {
            textView.selectionManager.setSelectedRange(range(step % 2 + 1))
        }
        var undone = 0
        while coordinator.perform(.undoSelection) { undone += 1 }
        XCTAssertEqual(undone, EditorMultiCursorCoordinator.historyLimit)
        var redone = 0
        while coordinator.perform(.redoSelection) { redone += 1 }
        XCTAssertEqual(redone, EditorMultiCursorCoordinator.historyLimit)
        XCTAssertEqual(selectedRanges(textView), [range((EditorMultiCursorCoordinator.historyLimit + 20) % 2 + 1)])
    }

    func testOptionDragOverWrappedLinesSelectsTheSameColumnsOfEachRowOnScreen() throws {
        let long = Array(repeating: "word", count: 30).joined(separator: " ")
        let (coordinator, textView) = try makeEditor(text: long + "\nab\n" + long + "\n", wrapLines: true, width: 320)
        let rows = displayRows(textView)
        let secondLine = try XCTUnwrap(rows.firstIndex { $0.location == long.utf16.count + 1 })
        XCTAssertGreaterThan(secondLine, 2, "the first line wraps to three rows or more")

        // From column 2 of the first row to column 5 of the first row after "ab".
        textView.selectionManager.setSelectedRange(range(0))
        XCTAssertTrue(coordinator.handleMouse(mouse(.leftMouseDown, at: 2, in: textView, timestamp: 1)))
        let head = rows[secondLine + 1].location + 5
        XCTAssertTrue(coordinator.handleMouse(mouse(.leftMouseDragged, at: head, in: textView, timestamp: 2)))
        XCTAssertTrue(coordinator.handleMouse(mouse(.leftMouseUp, at: head, in: textView, timestamp: 3)))

        let expected = rows[...(secondLine + 1)].map { row in
            let start = min(row.location + 2, NSMaxRange(row))
            return range(start, min(row.location + 5, NSMaxRange(row)) - start)
        }
        XCTAssertEqual(selectedRanges(textView), expected, "columns 2–5 of every row, to the end of \"ab\"")
        let lefts = try selectedRanges(textView).map {
            try XCTUnwrap(textView.layoutManager.rectForOffset($0.location)).minX
        }
        XCTAssertEqual(Set(lefts).count, 1, "the block is rectangular on screen")

        XCTAssertTrue(coordinator.perform(.undoSelection), "the drag is one step")
        XCTAssertEqual(selectedRanges(textView), [range(0)])
    }

    func testOptionDragOverWrappedLinesPastTheEndSkipsEmptyLinesAndKeepsTheLastRow() throws {
        let long = Array(repeating: "word", count: 30).joined(separator: " ")
        let text = long + "\n\n" + "abcdefgh"
        let (coordinator, textView) = try makeEditor(text: text, wrapLines: true, width: 320)
        let rows = displayRows(textView)
        textView.selectionManager.setSelectedRange(range(0))
        XCTAssertTrue(coordinator.handleMouse(mouse(.leftMouseDown, at: 2, in: textView, timestamp: 1)))
        // Below the last line, past its end: the block runs to the last row and its end.
        let last = try XCTUnwrap(textView.layoutManager.rectForOffset(text.utf16.count - 1))
        let below = textView.convert(NSPoint(x: last.maxX + 200, y: last.maxY + 400), to: nil)
        let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: below, modifierFlags: .option,
                                      timestamp: 2, windowNumber: window?.windowNumber ?? 0, context: nil,
                                      eventNumber: 0, clickCount: 1, pressure: 1)!
        XCTAssertTrue(coordinator.handleMouse(drag))
        XCTAssertTrue(coordinator.handleMouse(NSEvent.mouseEvent(
            with: .leftMouseUp, location: below, modifierFlags: .option, timestamp: 3,
            windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!))
        let selected = selectedRanges(textView)
        let lastRow = try XCTUnwrap(rows.last)
        XCTAssertEqual(lastRow, range(long.utf16.count + 2, 8))
        XCTAssertEqual(selected.last, range(lastRow.location + 2, 6), "the last row from column 2 to its end")
        XCTAssertFalse(selected.contains { $0.location == long.utf16.count + 1 }, "the empty line is too short")
        XCTAssertEqual(selected.count, rows.count - 1, "every row but the empty line")
    }

    func testOptionDragWithoutWrappingFollowsWholeLines() throws {
        let long = Array(repeating: "word", count: 30).joined(separator: " ")
        let (coordinator, textView) = try makeEditor(text: long + "\nabcdefgh\n", width: 320)
        XCTAssertEqual(displayRows(textView).prefix(2), [range(0, long.utf16.count), range(long.utf16.count + 1, 8)])
        textView.selectionManager.setSelectedRange(range(0))
        XCTAssertTrue(coordinator.handleMouse(mouse(.leftMouseDown, at: 2, in: textView, timestamp: 1)))
        let head = long.utf16.count + 1 + 5
        XCTAssertTrue(coordinator.handleMouse(mouse(.leftMouseDragged, at: head, in: textView, timestamp: 2)))
        XCTAssertTrue(coordinator.handleMouse(mouse(.leftMouseUp, at: head, in: textView, timestamp: 3)))
        XCTAssertEqual(selectedRanges(textView), [range(2, 3), range(long.utf16.count + 3, 3)])
    }

    func testOptionDragSelectsScreenColumnsInRightToLeftRowsWithAndWithoutWrapping() throws {
        let alphabet = "אבגדהוזחטיכלמנסעפצקרשת"
        for wraps in [false, true] {
            let text = wraps ? String(repeating: alphabet, count: 10)
                : Array(repeating: alphabet, count: 3).joined(separator: "\n")
            let (coordinator, view) = try makeEditor(text: text, wrapLines: wraps, width: 320)
            let rows = Array(displayRows(view).prefix(3))
            XCTAssertEqual(rows.count, 3)
            let firstLine = try XCTUnwrap(view.layoutManager.textLineForOffset(rows[0].location))
            let first = try XCTUnwrap(firstLine.data.lineFragments.first)
            let unit = CTLineGetOffsetForStringIndex(first.data.ctLine, rows[0].max - 1, nil)
            XCTAssertGreaterThan(unit, 0)
            let inset = view.layoutManager.edgeInsets.left
            let firstY = try XCTUnwrap(view.layoutManager.rectForOffset(rows[0].location)).midY
            let lastY = try XCTUnwrap(view.layoutManager.rectForOffset(rows[2].location)).midY
            let start = CGPoint(x: inset + unit, y: firstY)
            let end = CGPoint(x: inset + unit * 3, y: lastY)
            let expected = rows.map { range($0.max - 3, 2) }
            for reverse in [false, true] {
                view.selectionManager.setSelectedRange(range(0))
                optionDrag(coordinator, in: view, from: reverse ? end : start, to: reverse ? start : end)
                XCTAssertEqual(selectedRanges(view), expected)
                for selection in view.selectionManager.textSelections {
                    let fills = view.selectionManager.getFillRects(in: view.bounds, for: selection)
                    XCTAssertEqual(fills.count, 1)
                    let fill = try XCTUnwrap(fills.first)
                    XCTAssertEqual(fill.minX, inset + unit, accuracy: 0.01)
                    XCTAssertEqual(fill.width, unit * 2, accuracy: 0.01)
                }
                XCTAssertTrue(coordinator.handle(key("\u{1B}", [], code: kVK_Escape)))
                XCTAssertEqual(selectedRanges(view), [reverse ? expected[0] : expected[2]],
                               "Esc keeps the piece on the visual head row")
            }
            window?.close()
        }
    }

    func testOptionDragAcrossMixedDirectionsKeepsDisjointRangesAndUndo() throws {
        let text = "abc אבג xyz"
        let (coordinator, view) = try makeEditor(text: text)
        let row = try XCTUnwrap(view.layoutManager.textLineForIndex(0)?.data.lineFragments.first)
        let inset = view.layoutManager.edgeInsets.left
        let left = CTLineGetOffsetForStringIndex(row.data.ctLine, 2, nil) + inset
        let right = CTLineGetOffsetForStringIndex(row.data.ctLine, 5, nil) + inset
        let y = row.height / 2
        let expected = [range(2, 2), range(5, 2)] // c + space, then visual gimel + bet; alef stays unselected.
        for reverse in [false, true] {
            view.selectionManager.setSelectedRange(range(0))
            optionDrag(coordinator, in: view, from: CGPoint(x: reverse ? right : left, y: y),
                       to: CGPoint(x: reverse ? left : right, y: y))
            XCTAssertEqual(selectedRanges(view), expected)
            let fills = view.selectionManager.textSelections.flatMap {
                view.selectionManager.getFillRects(in: view.bounds, for: $0)
            }
            XCTAssertTrue(fills.allSatisfy { $0.width > 0 })
            XCTAssertEqual(fills.map(\.width).reduce(0, +), right - left, accuracy: 0.01)
            XCTAssertEqual(fills.map(\.minX).min()!, left, accuracy: 0.01)
            XCTAssertEqual(fills.map(\.maxX).max()!, right, accuracy: 0.01)
            XCTAssertTrue(coordinator.handle(key("\u{1B}", [], code: kVK_Escape)))
            XCTAssertEqual(selectedRanges(view), [reverse ? expected[0] : expected[1]],
                           "the visual head determines newest even when logical order differs")
        }
        view.selectionManager.setSelectedRange(range(0))
        optionDrag(coordinator, in: view, from: CGPoint(x: left, y: y), to: CGPoint(x: right, y: y))
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(view), [range(0)], "one drag is one selection-undo step")
        XCTAssertTrue(coordinator.perform(.redoSelection))
        XCTAssertEqual(selectedRanges(view), expected)
        view.insertText("Q")
        XCTAssertEqual(view.string, "abQאQ xyz")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, text, "one text undo restores every disjoint replacement")
    }

    func testBidirectionalBlockKeepsWholeEmojiCombiningMarksAndLigatureCarets() throws {
        let text = "אב\t👩🏽‍💻 e\u{301} لا xyz"
        let string = text as NSString
        let (coordinator, view) = try makeEditor(text: text)
        let row = try XCTUnwrap(view.layoutManager.textLineForIndex(0)?.data.lineFragments.first)
        for needle in ["👩🏽‍💻", "e\u{301}", "ل", "ا"] {
            let expected = string.range(of: needle)
            var edges: [CGFloat] = []
            CTLineEnumerateCaretOffsets(row.data.ctLine) { x, index, _, _ in
                if NSLocationInRange(index, expected) { edges.append(x) }
            }
            let left = try XCTUnwrap(edges.min()), right = try XCTUnwrap(edges.max())
            XCTAssertGreaterThan(right, left)
            let inset = view.layoutManager.edgeInsets.left
            // Both ends are inside the glyph, on opposite sides of the nearest-caret midpoint.
            let start = CGPoint(x: inset + left + (right - left) * 0.4, y: row.height / 2)
            let end = CGPoint(x: inset + left + (right - left) * 0.6, y: row.height / 2)
            optionDrag(coordinator, in: view, from: start, to: end)
            XCTAssertEqual(selectedRanges(view), [expected], needle)
            optionDrag(coordinator, in: view, from: end, to: start)
            XCTAssertEqual(selectedRanges(view), [expected], needle)
        }
    }

    func testBidirectionalVerticalBlockIncludesEmptyRowsAtTheLeftEdge() throws {
        for wraps in [false, true] {
            let text = "אבג\n\nאבג"
            let (coordinator, view) = try makeEditor(text: text, wrapLines: wraps)
            let rows = displayRows(view)
            let inset = view.layoutManager.edgeInsets.left
            let firstY = try XCTUnwrap(view.layoutManager.rectForOffset(0)).midY
            let lastY = try XCTUnwrap(view.layoutManager.rectForOffset(5)).midY
            optionDrag(coordinator, in: view, from: CGPoint(x: inset, y: firstY), to: CGPoint(x: inset, y: lastY))
            XCTAssertEqual(selectedRanges(view), [range(3), range(4), range(8)])
            XCTAssertEqual(rows.count, 3)
            window?.close()
        }
    }

    func testBidirectionalBlockKeepsFormattingControlsWithTheirVisibleCaretUnit() throws {
        for (text, expected) in [("אב\u{200F}גד", range(1, 2)), ("אב\u{200B}גד", range(1, 2)),
                                  // LRE has its own zero-width caret at the other side of the embedded run;
                                  // selecting Bet must not stretch across that run merely to include the control.
                                  ("אב\u{202A}xy\u{202C}גד", range(1, 1)),
                                  ("אב\u{202A}xy\u{202C}גד", range(4, 2))] {
            let (coordinator, view) = try makeEditor(text: text)
            let row = try XCTUnwrap(view.layoutManager.textLineForIndex(0)?.data.lineFragments.first)
            var edges: [CGFloat] = []
            CTLineEnumerateCaretOffsets(row.data.ctLine) { x, index, _, _ in
                if NSLocationInRange(index, expected) { edges.append(x) }
            }
            let inset = view.layoutManager.edgeInsets.left
            let left = try XCTUnwrap(edges.min()), right = try XCTUnwrap(edges.max())
            XCTAssertGreaterThan(right, left)
            optionDrag(coordinator, in: view, from: CGPoint(x: inset + left, y: row.height / 2),
                       to: CGPoint(x: inset + right, y: row.height / 2))
            XCTAssertEqual(selectedRanges(view), [expected])
            let fills = view.selectionManager.textSelections.flatMap {
                view.selectionManager.getFillRects(in: view.bounds, for: $0)
            }
            XCTAssertEqual(fills.map(\.width).reduce(0, +), right - left, accuracy: 0.01)
            view.insertText("Q")
            XCTAssertEqual(view.string, (text as NSString).replacingCharacters(in: expected, with: "Q"))
            view.undoManager?.undo()
            XCTAssertEqual(view.string, text, "undo retains the exact original formatting controls")
            window?.close()
        }
    }

    func testVerticalRTLBlockPreservesCaretsOnTheirSoftWrappedRows() throws {
        let text = String(repeating: "אבגדהוזחטיכלמנסעפצקרשת", count: 10)
        let (coordinator, view) = try makeEditor(text: text, wrapLines: true, width: 320)
        _ = displayRows(view)
        let line = try XCTUnwrap(view.layoutManager.textLineForIndex(0))
        XCTAssertGreaterThan(line.data.lineFragments.count, 3)
        let rows = Array(line.data.lineFragments.prefix(3))
        let expected = rows.map { range($0.range.max) }
        let x = view.layoutManager.edgeInsets.left
        func assertCarets(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(selectedRanges(view), expected, file: file, line: line)
            for row in rows {
                guard let selection = view.selectionManager.textSelections.first(where: {
                    $0.range == range(row.range.max)
                }) else {
                    XCTFail("missing caret at the preceding wrapped row's trailing boundary", file: file, line: line)
                    continue
                }
                XCTAssertEqual(selection.boundingRect.minX, x, accuracy: 1, file: file, line: line)
                XCTAssertEqual(selection.boundingRect.minY, row.yPos, accuracy: 1, file: file, line: line)
            }
        }
        for reverse in [false, true] {
            view.selectionManager.setSelectedRange(range(0))
            let first = CGPoint(x: x, y: rows[0].yPos + rows[0].height / 2)
            let last = CGPoint(x: x, y: rows[2].yPos + rows[2].height / 2)
            optionDrag(coordinator, in: view, from: reverse ? last : first, to: reverse ? first : last)
            assertCarets()
            XCTAssertTrue(coordinator.perform(.undoSelection))
            XCTAssertEqual(selectedRanges(view), [range(0)])
            XCTAssertTrue(coordinator.perform(.redoSelection))
            assertCarets()
        }
        let replaced = NSMutableString(string: text)
        for selection in expected.reversed() { replaced.replaceCharacters(in: selection, with: "Q") }
        view.insertText("Q")
        XCTAssertEqual(view.string, replaced as String)
        view.undoManager?.undo()
        XCTAssertEqual(view.string, text)
    }

    func testVerticalMixedDirectionBlockPreservesSecondaryCaretEdgesAndHistory() throws {
        let (coordinator, view) = try makeEditor(text: "abc אבג xyz\nabc אבג xyz")
        view.selectionManager.setSelectedRange(range(0))
        XCTAssertEqual(selectedRanges(view), [range(0)])
        _ = displayRows(view)
        let first = try XCTUnwrap(view.layoutManager.textLineForIndex(0))
        let last = try XCTUnwrap(view.layoutManager.textLineForIndex(1))
        let firstRow = try XCTUnwrap(first.data.lineFragments.first)
        let lastRow = try XCTUnwrap(last.data.lineFragments.first)
        var secondary: CGFloat = 0
        let primary = CTLineGetOffsetForStringIndex(firstRow.data.ctLine, 4, &secondary)
        XCTAssertGreaterThan(abs(primary - secondary), 1)
        let x = secondary + view.layoutManager.edgeInsets.left
        func assertCarets(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(view.selectionManager.textSelections.count, 2, file: file, line: line)
            for selection in view.selectionManager.textSelections {
                XCTAssertTrue(selection.range.isEmpty, file: file, line: line)
                XCTAssertEqual(selection.boundingRect.minX, x, accuracy: 1, file: file, line: line)
                let y = selection.range.location < last.range.location ? first.yPos : last.yPos
                XCTAssertEqual(selection.boundingRect.minY, y, accuracy: 1, file: file, line: line)
            }
        }
        optionDrag(coordinator, in: view,
                   from: CGPoint(x: x, y: first.yPos + firstRow.height / 2),
                   to: CGPoint(x: x, y: last.yPos + lastRow.height / 2))
        assertCarets()
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(view), [range(0)])
        XCTAssertTrue(coordinator.perform(.redoSelection))
        assertCarets()
        XCTAssertTrue(coordinator.handle(key("\u{1B}", [], code: kVK_Escape)))
        let remaining = try XCTUnwrap(view.selectionManager.textSelections.first)
        XCTAssertEqual(view.selectionManager.textSelections.count, 1)
        XCTAssertEqual(remaining.boundingRect.minX, x, accuracy: 1)
        XCTAssertEqual(remaining.boundingRect.minY, last.yPos, accuracy: 1)
    }

    private func optionDrag(_ coordinator: EditorMultiCursorCoordinator, in view: TextView,
                            from start: CGPoint, to end: CGPoint) {
        let timestamp = ProcessInfo.processInfo.systemUptime
        for (index, item) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end),
                              (.leftMouseUp, end)].enumerated() {
            let event = NSEvent.mouseEvent(with: item.0, location: view.convert(item.1, to: nil),
                                           modifierFlags: .option, timestamp: timestamp + Double(index) * 0.01,
                                           windowNumber: window?.windowNumber ?? 0, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 1)!
            XCTAssertTrue(coordinator.handleMouse(event))
        }
    }

    func testAReplacedEditorStartsAFreshHistoryAndKeepsTheCoordinator() throws {
        // As when a document is reloaded or its Markdown mode changes: the view keeps its
        // coordinator while SwiftUI replaces the editor.
        let model = SwappedEditorModel()
        let coordinator = EditorMultiCursorCoordinator()
        coordinator.currentEvent = { nil }
        let spy = ControllerSpy()
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let host = NSHostingView(rootView: SwappedEditor(model: model, theme: theme.editorTheme,
                                                         coordinators: [spy, coordinator])
            .frame(width: 500, height: 300))
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        self.window = window
        host.layoutSubtreeIfNeeded()
        try waitUntil { spy.controller?.textView.visibleTextRange != nil }
        let first = try XCTUnwrap(spy.controller?.textView)
        window.makeFirstResponder(first)
        first.selectionManager.setSelectedRange(range(0))
        first.selectionManager.setSelectedRange(range(4))
        XCTAssertTrue(coordinator.perform(.undoSelection))
        XCTAssertEqual(selectedRanges(first), [range(0)])

        for split in [true, false] {
            let old = spy.controller
            model.split = split
            try waitUntil { spy.controller != nil && spy.controller !== old }
            let textView = try XCTUnwrap(spy.controller?.textView)
            try waitUntil { textView.window != nil }
            window.makeFirstResponder(textView)
            textView.selectionManager.setSelectedRange(range(4))
            XCTAssertFalse(coordinator.perform(.redoSelection), "nothing to redo in the new editor")
            XCTAssertFalse(coordinator.perform(.undoSelection), "nor to undo")
            XCTAssertTrue(coordinator.perform(.selectNextOccurrence), "the coordinator still runs the new editor")
            XCTAssertEqual(selectedRanges(textView), [range(4, 3)])
        }
    }

    /// The rows the editor shows, wrapped or not, without their line breaks, laying every line out.
    private func displayRows(_ textView: TextView) -> [NSRange] {
        let text = textView.string as NSString
        var rows: [NSRange] = []
        for index in 0..<textView.layoutManager.lineCount {
            guard let line = textView.layoutManager.textLineForIndex(index) else { break }
            _ = textView.layoutManager.rectForOffset(line.range.location)
            let contentsEnd = MultiCursor.contentsEnd(of: line.range, in: text)
            for fragment in line.data.lineFragments {
                let start = line.range.location + fragment.range.location
                // Skip a row of nothing but the line break.
                guard start < contentsEnd || fragment.range.location == 0 else { continue }
                rows.append(NSRange(location: start, length: min(start + fragment.range.length, contentsEnd) - start))
            }
        }
        return rows
    }

    // MARK: - Keyboard navigation and selection appearance

    func testHorizontalKeysKeepTheActiveEndOutsideTheFloatingGutter() throws {
        let text = String(repeating: "0123456789", count: 15)
        let spy = ControllerSpy()
        let (_, view) = try makeEditor(text: text, width: 300, spy: spy)
        try settle()
        let scroll = try XCTUnwrap(view.enclosingScrollView)
        let gutter = try XCTUnwrap(spy.controller?.gutterView)
        let gutterEnd = gutter.convert(gutter.bounds, to: nil).maxX

        func verifyVisible(_ offset: Int, line: UInt = #line) throws {
            let rect = try XCTUnwrap(view.layoutManager.rectForOffset(offset), line: line)
            let x = view.convert(rect.origin, to: nil).x
            XCTAssertGreaterThanOrEqual(x, gutterEnd - 0.5, line: line)
            XCTAssertLessThan(x, scroll.contentView.convert(scroll.contentView.bounds, to: nil).maxX, line: line)
        }

        view.selectionManager.setSelectedRange(range(95))
        view.scrollSelectionToVisible()
        let origin = scroll.documentVisibleRect.origin.x
        XCTAssertGreaterThan(origin, 0)
        for offset in (0..<95).reversed() {
            view.keyDown(with: navigationKey(NSLeftArrowFunctionKey, code: kVK_LeftArrow))
            try verifyVisible(offset)
        }
        XCTAssertEqual(selectedRanges(view), [range(0)])
        XCTAssertEqual(scroll.documentVisibleRect.origin.x, 0, accuracy: 0.5)

        for offset in 1...text.utf16.count {
            view.keyDown(with: navigationKey(NSRightArrowFunctionKey, code: kVK_RightArrow, flags: .shift))
            try verifyVisible(offset)
        }
        XCTAssertEqual(selectedRanges(view), [range(0, text.utf16.count)])
        view.keyDown(with: navigationKey(NSLeftArrowFunctionKey, code: kVK_LeftArrow, flags: .command))
        XCTAssertEqual(selectedRanges(view), [range(0)])
        try verifyVisible(0)
    }

    func testHorizontalRevealUsesTheInsertionEdgeOfAnRTLGlyph() throws {
        let text = String(repeating: "0", count: 120) + " אבג"
        let (_, view) = try makeEditor(text: text, width: 300)
        try settle()
        let rect = try XCTUnwrap(view.layoutManager.rectForOffset(121))
        XCTAssertLessThan(rect.size.width, 0)
        view.scrollCaretToVisible(rect)
        let clip = try XCTUnwrap(view.enclosingScrollView?.documentVisibleRect)
        XCTAssertLessThan(rect.origin.x, clip.maxX)
    }

    func testDoubleClickOnTrailingHalfSelectsCompleteIdentifier() throws {
        let text = "cafe\u{301}_name.next"
        let spy = ControllerSpy()
        let (_, view) = try makeEditor(text: text, spy: spy)
        let word = (text as NSString).range(of: "cafe\u{301}_name")
        let rect = try XCTUnwrap(view.layoutManager.rectForOffset(NSMaxRange(word) - 1))
        let point = view.convert(CGPoint(x: rect.maxX - 1, y: rect.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
            modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0,
            context: nil, eventNumber: 0, clickCount: 2, pressure: 1))
        view.mouseDown(with: event)
        XCTAssertEqual(selectedRanges(view), [word])
        view.mouseUp(with: mouse(.leftMouseUp, at: 0, in: view, flags: [], timestamp: 1))
        try XCTUnwrap(spy.controller).setCursorPositions([CursorPosition(range: word)])
        view.keyDown(with: navigationKey(NSLeftArrowFunctionKey, code: kVK_LeftArrow, flags: [.command, .shift]))
        XCTAssertEqual(selectedRanges(view), [range(0)])
        view.keyDown(with: navigationKey(NSRightArrowFunctionKey, code: kVK_RightArrow, flags: [.command, .shift]))
        XCTAssertEqual(selectedRanges(view), [range(0, text.utf16.count)])
    }

    func testShiftDownAdvancesOneVisualRowInsideLastWrappedLine() throws {
        let (_, view) = try makeEditor(text: String(repeating: "abc def ", count: 60),
                                       wrapLines: true, width: 240)
        let rows = displayRows(view)
        XCTAssertGreaterThan(rows.count, 3)
        let anchor = rows[0].location + 1
        view.selectionManager.setSelectedRange(range(anchor))
        view.keyDown(with: navigationKey(NSDownArrowFunctionKey, code: kVK_DownArrow, flags: .shift))
        let selection = try XCTUnwrap(selectedRanges(view).first)
        XCTAssertEqual(selection.location, anchor)
        XCTAssertTrue(NSLocationInRange(NSMaxRange(selection), rows[1]))
        view.keyDown(with: navigationKey(NSUpArrowFunctionKey, code: kVK_UpArrow, flags: [.command, .shift]))
        XCTAssertEqual(selectedRanges(view), [range(0, anchor)])
        view.keyDown(with: navigationKey(NSDownArrowFunctionKey, code: kVK_DownArrow, flags: [.command, .shift]))
        XCTAssertEqual(selectedRanges(view), [range(anchor, view.string.utf16.count - anchor)])
    }

    func testHomeAndEndMoveEveryCursorToPhysicalLineBoundsAndExtendFromItsAnchor() throws {
        let text = "  abc\r\n\tdef\n    🧑🏽‍💻"
        let (_, view) = try makeEditor(text: text, wrapLines: true)
        func press(_ keyCode: Int, _ flags: NSEvent.ModifierFlags = []) {
            view.keyDown(with: navigationKey(keyCode == kVK_Home ? NSHomeFunctionKey : NSEndFunctionKey,
                                             code: keyCode, flags: flags))
        }

        view.selectionManager.setSelectedRanges([range(3), range(9)])
        press(kVK_Home, [.function, .numericPad])
        XCTAssertEqual(selectedRanges(view), [range(0), range(7)])
        press(kVK_End)
        XCTAssertEqual(selectedRanges(view), [range(5), range(11)])
        press(kVK_End)
        XCTAssertEqual(selectedRanges(view), [range(5), range(11)])

        view.selectionManager.setSelectedRange(range(9))
        press(kVK_End, .shift)
        XCTAssertEqual(selectedRanges(view), [range(9, 2)])
        press(kVK_Home, .shift)
        XCTAssertEqual(selectedRanges(view), [range(7, 2)])
        press(kVK_End, .shift)
        XCTAssertEqual(selectedRanges(view), [range(9, 2)])
        view.keyDown(with: navigationKey(NSRightArrowFunctionKey, code: kVK_RightArrow))
        press(kVK_Home, .shift)
        XCTAssertEqual(selectedRanges(view), [range(7, 4)], "the collapsed caret is the new anchor")

        view.selectionManager.setSelectedRange(range(14))
        press(kVK_End)
        press(kVK_End)
        XCTAssertEqual(selectedRanges(view), [range(text.utf16.count)])
        view.keyDown(with: navigationKey(NSUpArrowFunctionKey, code: kVK_UpArrow, flags: .command))
        XCTAssertEqual(selectedRanges(view), [range(0)])
        view.keyDown(with: navigationKey(NSDownArrowFunctionKey, code: kVK_DownArrow, flags: .command))
        XCTAssertEqual(selectedRanges(view), [range(text.utf16.count)])
    }

    func testShiftHomeUsesTheCaretAfterBackspaceAtTheEndOfTheDocument() throws {
        let (_, view) = try makeEditor(text: "first\nhello")
        view.selectionManager.setSelectedRange(range(7))
        view.keyDown(with: navigationKey(NSEndFunctionKey, code: kVK_End))
        view.keyDown(with: key("\u{7F}", [], code: kVK_Delete))
        XCTAssertEqual(view.string, "first\nhell")
        XCTAssertEqual(selectedRanges(view), [range(10)])
        view.keyDown(with: navigationKey(NSHomeFunctionKey, code: kVK_Home, flags: .shift))
        XCTAssertEqual(selectedRanges(view), [range(6, 4)])

        // An earlier edit moves both endpoints, including the anchor.
        view.replaceCharacters(in: range(0), with: "new ")
        view.keyDown(with: navigationKey(NSEndFunctionKey, code: kVK_End, flags: .shift))
        XCTAssertEqual(selectedRanges(view), [range(14)])
    }

    func testHomeAndEndCoalesceCaretsOnTheSamePhysicalLineBeforeTyping() throws {
        let text = String(repeating: "alpha beta gamma ", count: 8)
        let (_, view) = try makeEditor(text: text, wrapLines: true, width: 240)
        for (symbol, code, destination) in [(NSHomeFunctionKey, kVK_Home, 0),
                                             (NSEndFunctionKey, kVK_End, text.utf16.count)] {
            view.setText(text)
            let rows = displayRows(view)
            XCTAssertGreaterThan(rows.count, 2)
            view.selectionManager.setSelectedRanges([range(rows[0].location + 2), range(rows[1].location + 2)])
            view.keyDown(with: navigationKey(symbol, code: code))
            XCTAssertEqual(selectedRanges(view), [range(destination)])
            view.insertText("!")
            XCTAssertEqual(view.string, destination == 0 ? "!" + text : text + "!")
        }
    }

    func testCommandArrowsHandleSmartIndentAndRealLineEndings() throws {
        let text = "  abc\r\nxyz\n🧑🏽‍💻"
        let (_, view) = try makeEditor(text: text)
        let left = navigationKey(NSLeftArrowFunctionKey, code: kVK_LeftArrow, flags: .command)
        let right = navigationKey(NSRightArrowFunctionKey, code: kVK_RightArrow, flags: .command)
        view.selectionManager.setSelectedRange(range(4))
        view.keyDown(with: left)
        XCTAssertEqual(selectedRanges(view), [range(2)])
        view.keyDown(with: left)
        XCTAssertEqual(selectedRanges(view), [range(0)])
        for (position, end) in [(4, 5), (8, 10), (11, text.utf16.count)] {
            view.selectionManager.setSelectedRange(range(position))
            view.keyDown(with: right)
            XCTAssertEqual(selectedRanges(view), [range(end)])
            view.keyDown(with: right)
            XCTAssertEqual(selectedRanges(view), [range(end)])
        }

        view.setText(text + "\n")
        view.selectionManager.setSelectedRange(range(text.utf16.count + 1))
        view.keyDown(with: right)
        XCTAssertEqual(selectedRanges(view), [range(text.utf16.count + 1)])
    }

    func testLineEndStopsBeforeUnicodeSeparators() throws {
        let text = "a\u{85}b\u{2028}c\u{2029}d"
        let (_, view) = try makeEditor(text: text)
        XCTAssertEqual(view.layoutManager.lineCount, 4)
        for position in [0, 2, 4] {
            for key in [navigationKey(NSEndFunctionKey, code: kVK_End),
                        navigationKey(NSRightArrowFunctionKey, code: kVK_RightArrow, flags: .command)] {
                view.selectionManager.setSelectedRange(range(position))
                view.keyDown(with: key)
                XCTAssertEqual(selectedRanges(view), [range(position + 1)])
            }
        }
    }

    func testCommandRightStaysOnTheTrailingEdgeOfAWrappedRowUntilMovingAgain() throws {
        let text = "    " + String(repeating: "alpha beta gamma ", count: 12)
        let (_, view) = try makeEditor(text: text, wrapLines: true, width: 240)
        let right = navigationKey(NSRightArrowFunctionKey, code: kVK_RightArrow, flags: .command)
        let left = navigationKey(NSLeftArrowFunctionKey, code: kVK_LeftArrow, flags: .command)
        let rows = displayRows(view)
        XCTAssertGreaterThan(rows.count, 2)
        let row = rows[1]
        view.selectionManager.setSelectedRange(range(row.location + 2))
        let reference = try XCTUnwrap(view.layoutManager.rectForOffset(row.location))
        for _ in 0..<2 {
            view.keyDown(with: right)
            let selection = try XCTUnwrap(view.selectionManager.textSelections.first)
            XCTAssertEqual(selection.range, range(NSMaxRange(row)))
            let caret = try XCTUnwrap(view.selectionManager.caretRect(for: selection))
            XCTAssertEqual(caret.minY, reference.minY, accuracy: 0.5)
            XCTAssertGreaterThan(caret.minX, reference.minX)
        }
        view.keyDown(with: left)
        XCTAssertEqual(selectedRanges(view), [range(row.location)])

        view.keyDown(with: navigationKey(NSEndFunctionKey, code: kVK_End))
        XCTAssertEqual(selectedRanges(view), [range(text.utf16.count)])
        view.keyDown(with: navigationKey(NSHomeFunctionKey, code: kVK_Home))
        XCTAssertEqual(selectedRanges(view), [range(0)])
    }

    func testDownAfterCommandRightMovesFromTheDrawnWrappedRow() throws {
        let text = "first line\n" + String(repeating: "alpha beta gamma ", count: 12) + "\nlast line"
        let (_, view) = try makeEditor(text: text, wrapLines: true, width: 240)
        let rows = displayRows(view)
        XCTAssertGreaterThan(rows.count, 5)
        view.selectionManager.setSelectedRange(range(rows[2].location + 2))
        view.keyDown(with: navigationKey(NSRightArrowFunctionKey, code: kVK_RightArrow, flags: .command))
        view.keyDown(with: navigationKey(NSDownArrowFunctionKey, code: kVK_DownArrow))
        let selection = try XCTUnwrap(view.selectionManager.textSelections.first)
        let caret = try XCTUnwrap(view.selectionManager.caretRect(for: selection))
        let next = try XCTUnwrap(view.layoutManager.rectForOffset(rows[3].location))
        XCTAssertEqual(caret.minY, next.minY, accuracy: 0.5)
    }

    func testDownFromASoftWrapStopsOnAShortRowBeforeAUnicodeSeparator() throws {
        let prefix = "first line\n"
        let line = String(repeating: "a", count: 30)
        let end = prefix.utf16.count + line.utf16.count
        let (_, view) = try makeEditor(text: "", wrapLines: true, width: 240)
        for separator in ["\u{85}", "\u{2028}", "\u{2029}"] {
            view.setText(prefix + line + separator + "last line")
            let rows = displayRows(view).filter { (prefix.utf16.count...end).contains($0.location) }
            XCTAssertGreaterThan(rows.count, 1)
            let penultimate = rows[rows.count - 2]
            let final = try XCTUnwrap(rows.last)
            view.selectionManager.setSelectedRange(range(penultimate.location + 2))
            view.keyDown(with: navigationKey(NSRightArrowFunctionKey, code: kVK_RightArrow, flags: .command))
            let selection = try XCTUnwrap(view.selectionManager.textSelections.first)
            XCTAssertEqual(selection.range, range(final.location))
            let origin = try XCTUnwrap(view.selectionManager.caretRect(for: selection))
            let target = try XCTUnwrap(view.layoutManager.rectForOffset(end))
            XCTAssertGreaterThan(origin.origin.x, target.origin.x)

            view.keyDown(with: navigationKey(NSDownArrowFunctionKey, code: kVK_DownArrow))
            XCTAssertEqual(selectedRanges(view), [range(end)])
            let moved = try XCTUnwrap(view.selectionManager.textSelections.first)
            XCTAssertEqual(try XCTUnwrap(view.selectionManager.caretRect(for: moved)).minY, target.minY, accuracy: 0.5)
        }
    }

    func testSourceSelectionTextHasContrastInEveryThemeWithAndWithoutFocus() throws {
        func contrast(_ first: NSColor, _ second: NSColor) throws -> Double {
            func luminance(_ color: NSColor) throws -> Double {
                let rgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
                return zip([0.2126, 0.7152, 0.0722], [rgb.redComponent, rgb.greenComponent, rgb.blueComponent])
                    .reduce(0) { result, channel in
                        let (weight, value) = channel
                        return result + weight * (value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4))
                    }
            }
            let light = try luminance(first)
            let dark = try luminance(second)
            return (max(light, dark) + 0.05) / (min(light, dark) + 0.05)
        }

        for palette in WoolooTheme.all {
            let theme = palette.sourceEditorTheme
            let inactive = try XCTUnwrap(theme.inactiveSelection)
            let line = try XCTUnwrap(theme.background.blended(withFraction: theme.lineHighlight.alphaComponent,
                                                               of: theme.lineHighlight.withAlphaComponent(1)))
            for fill in [theme.selection, inactive] {
                XCTAssertEqual(fill.alphaComponent, 1, palette.name)
                XCTAssertGreaterThanOrEqual(try contrast(fill, theme.background), 1.24, palette.name)
                XCTAssertGreaterThanOrEqual(try contrast(fill, line), 1.24, palette.name)
                for text in [theme.text, theme.comments, theme.keywords, theme.commands, theme.types, theme.attributes,
                             theme.variables, theme.values, theme.numbers, theme.strings, theme.characters] {
                    XCTAssertGreaterThanOrEqual(try contrast(text, fill), 4.5, palette.name)
                }
            }
            XCTAssertNotEqual(theme.selection, inactive, palette.name)
        }
    }

    func testSwitchingTheEditorThemeUpdatesFocusedAndUnfocusedSelectionInPlace() throws {
        let spy = ControllerSpy()
        let (_, view) = try makeEditor(text: "let animal = \"cat\"  // comment", spy: spy)
        let controller = try XCTUnwrap(spy.controller)
        let mocha = try XCTUnwrap(WoolooTheme.named("catppuccin")?.sourceEditorTheme)
        let light = try XCTUnwrap(WoolooTheme.named("gruvbox-light")?.sourceEditorTheme)
        XCTAssertEqual(view.selectionManager.selectionBackgroundColor, mocha.selection)
        XCTAssertEqual(view.selectionManager.inactiveSelectionBackgroundColor, mocha.inactiveSelection)
        view.selectionManager.setSelectedRange(range(4, 6))
        controller.theme = light
        XCTAssertTrue(controller.textView === view)
        XCTAssertEqual(selectedRanges(view), [range(4, 6)])
        XCTAssertEqual(view.selectionManager.selectionBackgroundColor, light.selection)
        XCTAssertEqual(view.selectionManager.inactiveSelectionBackgroundColor, light.inactiveSelection)
        XCTAssertEqual(view.selectionManager.selectedLineBackgroundColor, light.lineHighlight)
        XCTAssertEqual(view.enclosingScrollView?.backgroundColor, light.background)
    }

    // MARK: - Scrolling wrapped text

    /// 400 lines that each wrap to several rows at the editor's width: their heights are only
    /// estimated, as one row, until they are laid out.
    private let wrappedDocument = (0..<400).map { "line \($0) " + String(repeating: "word ", count: 200) }
        .joined(separator: "\n")

    private func lineStart(_ line: Int, in text: String) -> Int {
        (text as NSString).range(of: "line \(line) ").location
    }

    private func assertOnScreen(_ offset: Int, in textView: TextView, file: StaticString = #filePath, line: UInt = #line) {
        guard let rect = textView.layoutManager.rectForOffset(offset) else {
            return XCTFail("No layout for \(offset)", file: file, line: line)
        }
        // The visible rect is pixel aligned.
        XCTAssertTrue(textView.visibleRect.insetBy(dx: 0, dy: -1).contains(rect),
                      "\(rect) is outside \(textView.visibleRect)", file: file, line: line)
    }

    /// Go to File and project search reveal through `EditorRevealCoordinator`, which uses the
    /// editor's own `scrollSelectionToVisible`. It overflowed the stack in wrapped text, and
    /// left a far line off screen.
    func testRevealingALineScrollsItOnScreenInWrappedText() throws {
        let text = wrappedDocument
        let spy = ControllerSpy()
        let (_, textView) = try makeEditor(text: text, wrapLines: true, spy: spy)
        XCTAssertGreaterThan(textView.layoutManager.textLineForIndex(0)?.data.lineFragments.count ?? 0, 2)
        let reveal = EditorRevealCoordinator()
        reveal.prepareCoordinator(controller: try XCTUnwrap(spy.controller))
        // Lets AppKit show the vertical scroller, which narrows the text and rewraps it.
        try settle()

        for line in [50, 390, 120, 3, 399] {
            let offset = lineStart(line, in: text)
            textView.selectionManager.setSelectedRange(NSRange(location: offset, length: 0))
            // A full layout is pending, as after turning wrapping on or changing the font.
            textView.layoutManager.setNeedsLayout()
            reveal.scrollSelectionToVisible()
            assertOnScreen(offset, in: textView)
            // Layout and drawing that follow in the app leave it there.
            try settle()
            assertOnScreen(offset, in: textView)
        }
    }

    func testRevealingALineScrollsItOnScreenWithoutWrapping() throws {
        let text = wrappedDocument
        let spy = ControllerSpy()
        let (_, textView) = try makeEditor(text: text, spy: spy)
        let reveal = EditorRevealCoordinator()
        reveal.prepareCoordinator(controller: try XCTUnwrap(spy.controller))

        for line in [50, 390, 120, 3, 399] {
            let offset = lineStart(line, in: text)
            textView.selectionManager.setSelectedRange(NSRange(location: offset, length: 0))
            reveal.scrollSelectionToVisible()
            assertOnScreen(offset, in: textView)
        }
    }

    func testAFindMatchTheFindBarStepsToIsOnScreenInWrappedText() throws {
        let text = wrappedDocument
        let (coordinator, textView) = try makeEditor(text: text, wrapLines: true)
        window?.makeFirstResponder(nil)
        for line in [50, 390, 120, 3, 399] {
            let match = NSRange(location: lineStart(line, in: text), length: 4)
            XCTAssertTrue(coordinator.reveal(match))
            assertOnScreen(match.location, in: textView)
        }
    }

    /// An editor that reads View > Wrap Lines from `defaults`, as document editors read it from the app's.
    private struct WrappingEditor: View {
        let text: NSTextStorage
        let spy: ControllerSpy
        @AppStorage private var wrapsLines: Bool

        init(text: NSTextStorage, spy: ControllerSpy, defaults: UserDefaults) {
            self.text = text
            self.spy = spy
            _wrapsLines = AppStorage(wrappedValue: false, EditorLineWrapping.storageKey, store: defaults)
        }

        var body: some View {
            CodeEditSourceEditor(text, language: .default,
                                 theme: WoolooTheme.named(WoolooTheme.fallbackID)!.editorTheme,
                                 font: .monospacedSystemFont(ofSize: 13, weight: .regular), tabWidth: 4,
                                 lineHeight: 1.15, wrapLines: wrapsLines, cursorPositions: .constant([]),
                                 highlightProviders: [], coordinators: [spy])
        }
    }

    func testTogglingWrapLinesRewrapsAnOpenEditorAtOnce() throws {
        let suite = "EditorMultiCursorTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let spy = ControllerSpy()
        let host = NSHostingView(rootView: WrappingEditor(text: NSTextStorage(string: wrappedDocument), spy: spy,
                                                          defaults: defaults).frame(width: 500, height: 300))
        host.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        self.window = window
        host.layoutSubtreeIfNeeded()
        try waitUntil { spy.controller?.textView.visibleTextRange != nil }
        let textView = try XCTUnwrap(spy.controller?.textView)
        func rows() -> Int { textView.layoutManager.textLineForIndex(0)?.data.lineFragments.count ?? 0 }
        XCTAssertEqual(rows(), 1)

        EditorLineWrapping.toggle(in: defaults)
        XCTAssertTrue(defaults.bool(forKey: EditorLineWrapping.storageKey))
        try waitUntil { rows() > 1 }
        XCTAssertLessThanOrEqual(textView.frame.width, 500, "no wider than the editor")

        EditorLineWrapping.toggle(in: defaults)
        try waitUntil { rows() == 1 }
        XCTAssertGreaterThan(textView.frame.width, 500, "as wide as the longest line again")
    }

    /// A 200 KB line wraps to thousands of rows; views for all of them took minutes to add.
    func testALongWrappedLineHasViewsOnlyForTheRowsAroundTheViewAndDrawsEveryRowOnScreen() throws {
        let (_, textView) = try makeEditor(text: String(repeating: "word ", count: 40_000), wrapLines: true)
        XCTAssertGreaterThan(textView.layoutManager.textLineForIndex(0)?.data.lineFragments.count ?? 0, 1000)
        func rowViews() -> [NSView] { textView.subviews.filter { "\(type(of: $0))" == "LineFragmentView" } }
        let clip = try XCTUnwrap(textView.enclosingScrollView?.contentView)
        for y in stride(from: 0, through: 20_000, by: 230) {
            clip.scroll(to: NSPoint(x: 0, y: y))
            let views = rowViews()
            XCTAssertLessThan(views.count, 100, "at \(y)")
            let visible = textView.visibleRect
            let undrawn = stride(from: visible.minY + 1, to: visible.maxY - 1, by: 8).filter { rowY in
                !views.contains { $0.frame.minY <= rowY && rowY < $0.frame.maxY }
            }
            XCTAssertEqual(undrawn, [], "rows without a view at \(y)")
        }
    }

    func testRevealingAnAlreadyLaidOutWrappedLineReusesItsRows() throws {
        let (_, textView) = try makeEditor(text: String(repeating: "word ", count: 4_000), wrapLines: true)
        let layout = textView.layoutManager!
        let line = try XCTUnwrap(layout.textLineForIndex(0))
        let rows = Array(line.data.lineFragments.map { $0.data.id })
        let height = line.data.lineFragments.height
        layout.ensureLayoutUntil(10_000)
        layout.ensureLayoutUntil(15_000)
        XCTAssertEqual(Array(line.data.lineFragments.map { $0.data.id }), rows)
        XCTAssertEqual(line.data.lineFragments.height, height)

        // A changed font invalidates the cached metrics and must still rebuild the rows.
        textView.textStorage.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 18, weight: .regular),
                                          range: NSRange(location: 0, length: textView.textStorage.length))
        layout.ensureLayoutUntil(15_000)
        XCTAssertNotEqual(Array(line.data.lineFragments.map { $0.data.id }), rows)
        XCTAssertGreaterThan(line.data.lineFragments.height, height)
    }

    // MARK: - Rows kept across a change of width or wrapping

    /// The view's top in the text view, below the top inset.
    private func viewTop(_ textView: TextView) throws -> CGFloat {
        let scrollView = try XCTUnwrap(textView.enclosingScrollView)
        return scrollView.documentVisibleRect.minY + scrollView.contentInsets.top
    }

    /// Where the view starts in the row of the character at `offset`, as `EditorScrollAnchor.dy`.
    private func depth(of offset: Int, in textView: TextView) throws -> CGFloat {
        try viewTop(textView) - XCTUnwrap(textView.layoutManager.rectForOffset(offset)).minY
    }

    /// Scrolls down to `y` in steps, laying out the lines on the way as a reader would.
    private func scrollDown(_ textView: TextView, to y: CGFloat) throws {
        let clip = try XCTUnwrap(textView.enclosingScrollView?.contentView)
        for step in 1...20 { clip.scroll(to: NSPoint(x: 0, y: y * CGFloat(step) / 20)) }
    }

    /// Narrower rows make the lines laid out above the view taller; the vendored layout manager
    /// moved the row at the top by a line or two.
    func testAWrappedEditorKeepsTheRowAtTheTopWhenItsWidthChanges() throws {
        let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: true, width: 700, resizable: true)
        try scrollDown(textView, to: 4_000)
        let offset = try XCTUnwrap(topOffset(textView))
        let dy = try depth(of: offset, in: textView)
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        for width in [300.0, 700, 450, 700] {
            try resize(to: width)
            XCTAssertLessThanOrEqual(textView.frame.width, width, "wraps at \(width)")
            // The same character each time, not the start of the row it was in at the width before.
            XCTAssertEqual(try depth(of: offset, in: textView), dy, accuracy: pixel, "at \(width)")
        }
        // An edit far above moves the text under the top; the row kept next is the one there now.
        let top = try viewTop(textView)
        textView.replaceCharacters(in: NSRange(location: 0, length: 0), with: String(repeating: "more ", count: 400))
        try settle()
        XCTAssertEqual(try viewTop(textView), top, "not scrolled")
        let shifted = try XCTUnwrap(topOffset(textView))
        let shiftedDY = try depth(of: shifted, in: textView)
        try resize(to: 400)
        XCTAssertEqual(try depth(of: shifted, in: textView), shiftedDY, accuracy: pixel, "after an edit")
    }

    /// Lines above that grow as they come into view move the text under a y the view goes back to;
    /// the next width change keeps what is at the top then, not the character kept before.
    func testAWidthChangeAfterTheTextUnderTheTopMovedKeepsTheRowThereNow() throws {
        let spy = ControllerSpy()
        let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: true, width: 700, spy: spy,
                                           resizable: true)
        try scrollDown(textView, to: 4_000)
        try resize(to: 300)
        // Up through lines not laid out at this width, which grow, and back to the same y.
        let clip = try XCTUnwrap(textView.enclosingScrollView?.contentView)
        let kept = clip.bounds.origin
        for step in 1...10 { clip.scroll(to: NSPoint(x: 0, y: kept.y - CGFloat(step) * 300)) }
        clip.scroll(to: kept)
        try settle()
        let offset = try XCTUnwrap(topOffset(textView))
        let dy = try depth(of: offset, in: textView)
        try resize(to: 450)
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        XCTAssertEqual(try depth(of: offset, in: textView), dy, accuracy: pixel)
    }

    /// Turning wrapping off and on again before the editor lays out keeps the row at the top.
    func testTurningWrappingOffAndOnAtOnceKeepsTheRowAtTheTop() throws {
        let spy = ControllerSpy()
        let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: true, spy: spy)
        let controller = try XCTUnwrap(spy.controller)
        try scrollDown(textView, to: 4_000)
        let offset = try XCTUnwrap(topOffset(textView))
        let dy = try depth(of: offset, in: textView)
        controller.wrapLines = false
        controller.wrapLines = true
        try settle()
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        XCTAssertEqual(try depth(of: offset, in: textView), dy, accuracy: pixel)
    }

    /// Lines laid out while wrapped kept their wrapped heights after wrapping was turned off, until
    /// they came into view, so the document was taller than it is.
    func testTurningWrappingOffOrOnKeepsTheRowAtTheTopAndEstimatesTheOtherLinesAgain() throws {
        let spy = ControllerSpy()
        let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: true, spy: spy)
        let controller = try XCTUnwrap(spy.controller)
        let layout = try XCTUnwrap(textView.layoutManager)
        // Every line laid out wrapped, then back up to the middle.
        try scrollDown(textView, to: textView.frame.height)
        try scrollDown(textView, to: textView.frame.height / 2)
        let offset = try XCTUnwrap(topOffset(textView))
        let dy = try depth(of: offset, in: textView)
        let pixel = 1 / (window?.backingScaleFactor ?? 1)

        controller.wrapLines = false
        try settle()
        XCTAssertEqual(layout.estimatedHeight(), CGFloat(layout.lineCount) * layout.estimateLineHeight(),
                       accuracy: 1, "one row a line")
        XCTAssertEqual(try depth(of: offset, in: textView), dy, accuracy: pixel, "unwrapped")

        controller.wrapLines = true
        try settle()
        XCTAssertEqual(try depth(of: offset, in: textView), dy, accuracy: pixel, "wrapped again")
        let last = try XCTUnwrap(layout.textLineForIndex(layout.lineCount - 2))
        XCTAssertEqual(last.height, layout.estimateLineHeight(), "a line not laid out since is estimated")
    }

    /// The vendored typesetter took about 15 s on the main thread to wrap a 2 MB line: it broke the
    /// line after every character while the editor had no width yet (see the test below), and made
    /// a character set for each break candidate it checked. With `WOOLOO_BENCH=1`, as the benchmark
    /// scripts set, the time is checked too: about 0.1 s.
    func testATwoMegabyteLineWrapsAtTheEditorsWidth() throws {
        let unit = "function(a,b){return a.concat(b)};var x=\"abc\",y=[1,2,3];if(x&&y){z(x)}else{w(y)}"
        let text = String(repeating: unit, count: 2_000_000 / unit.utf16.count)
        let start = Date()
        let (_, textView) = try makeEditor(text: text, wrapLines: true)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertGreaterThan(textView.layoutManager.textLineForIndex(0)?.data.lineFragments.count ?? 0, 20_000)
        if ProcessInfo.processInfo.environment["WOOLOO_BENCH"] == "1" {
            XCTAssertLessThan(elapsed, 2, "took \(elapsed) s")
        }
    }

    func testAnEditorWithNoRoomToWrapInKeepsALineInOneRow() throws {
        // Narrower than the gutter, then room for less than a character beside it, also for a line that
        // starts with a character drawn without width.
        for (width, text) in [(20.0, "word "), (55, "word "), (58, "\u{FEFF}word ")] {
            let (_, textView) = try makeEditor(text: String(repeating: text, count: 40_000), wrapLines: true,
                                               width: width)
            XCTAssertEqual(textView.layoutManager.textLineForIndex(0)?.data.lineFragments.count, 1, "at \(width)")
            window?.close()
        }
    }

    func testAnEditorWithoutTextWidthDefersShapingAndLaysOutAllTextWhenWidened() throws {
        let text = String(repeating: "alpha\t世界 👩🏽‍💻 مرحبا beta; ", count: 1_000)
        let (_, view) = try makeEditor(text: text, wrapLines: true, width: 20, resizable: true)
        let placeholder = try XCTUnwrap(view.layoutManager.textLineForIndex(0)?.data.lineFragments.first)
        XCTAssertEqual(placeholder.range, NSRange(location: 0, length: text.utf16.count))
        XCTAssertEqual(CTLineGetGlyphCount(placeholder.data.ctLine), 0,
                       "There is no text width yet; do not shape an invisible unwrapped row.")

        try resize(to: 500)
        let rows = try XCTUnwrap(view.layoutManager.textLineForIndex(0)?.data.lineFragments)
        let ranges = Array(rows.map(\.range))
        let widths = Array(rows.map { $0.data.width })
        let heights = Array(rows.map { $0.data.scaledHeight })
        XCTAssertGreaterThan(rows.count, 100)
        XCTAssertEqual(ranges.first?.location, 0)
        XCTAssertEqual(ranges.last?.max, text.utf16.count)
        XCTAssertTrue(rows.allSatisfy { CTLineGetGlyphCount($0.data.ctLine) > 0 })
        window?.close()

        // A deferred layout must give exactly the same rows as opening at the final width, including
        // tabs, surrogate pairs, combining characters, fallback fonts and bidirectional text.
        let (_, fresh) = try makeEditor(text: text, wrapLines: true, width: 500)
        let expected = try XCTUnwrap(fresh.layoutManager.textLineForIndex(0)?.data.lineFragments)
        XCTAssertEqual(ranges, Array(expected.map(\.range)))
        XCTAssertEqual(widths, Array(expected.map { $0.data.width }))
        XCTAssertEqual(heights, Array(expected.map { $0.data.scaledHeight }))
    }

    /// Reusing a shaped paragraph must preserve exact fallback-font, tab and bidirectional geometry.
    func testResizingPreservesUnicodeRowsAndAttributesAgainstFreshLayout() throws {
        let text = String(repeating: "alpha\t世界 👩🏽‍💻 مرحبا e\u{301}; $foo+bar, (baz)! ", count: 80)
        let (_, view) = try makeEditor(text: text, wrapLines: true, resizable: true)
        view.textStorage.addAttributes([.font: NSFont.systemFont(ofSize: 19), .kern: 0.7],
                                       range: range(5, 30))
        view.textStorage.addAttribute(.foregroundColor, value: NSColor.systemRed, range: range(40, 20))
        for width in [380.0, 650, 20, 500] {
            try resize(to: width)
            try assertReflowMatchesFreshLayout(view)
        }
        // These are manager-level invalidations, without replacing the line's typesetter.
        view.layoutManager.lineBreakStrategy = .character
        view.lineHeight = 1.4
        view.needsLayout = true
        window?.contentView?.layoutSubtreeIfNeeded()
        try settle()
        try assertReflowMatchesFreshLayout(view)
    }

    func testReflowMatchesFreshLayoutAfterEditsUndoAndMarkedTextChanges() throws {
        let text = String(repeating: "alpha beta, 世界 👩🏽‍💻 مرحبا; ", count: 80)
        let (_, view) = try makeEditor(text: text, wrapLines: true, resizable: true)
        view.insertText("x", replacementRange: range(0))
        try settle()
        XCTAssertEqual(view.string, "x" + text)
        try assertReflowMatchesFreshLayout(view)

        // Equal-length edits must update the rendered paragraph even when its range is unchanged.
        view.insertText("XYZ", replacementRange: range(1, 3))
        try settle()
        try assertReflowMatchesFreshLayout(view)
        view.undoManager?.undo()
        try settle()
        try assertReflowMatchesFreshLayout(view)

        view.selectionManager.setSelectedRange(range(0))
        view.setMarkedText("漢字", selectedRange: range(2), replacementRange: range(0))
        view.layoutManager.setNeedsLayout()
        view.needsLayout = true
        window?.contentView?.layoutSubtreeIfNeeded()
        try settle()
        XCTAssertTrue(view.hasMarkedText())
        try assertReflowMatchesFreshLayout(view)
        // Moving away clears the marked attributes without changing the underlying text.
        view.moveToEndOfDocument(nil)
        try settle()
        XCTAssertFalse(view.hasMarkedText())
        try assertReflowMatchesFreshLayout(view)
    }

    private struct ReflowRow: Equatable {
        var range: NSRange
        var width: CGFloat
        var height: CGFloat
        var descent: CGFloat
        var scaledHeight: CGFloat
        var glyphs: [[CGGlyph]]
        var positions: [[CGPoint]]
        var indices: [[CFIndex]]
        var attributes: [NSDictionary]
    }

    /// Compare a reflow with an explicitly invalidated paragraph. Glyphs, indices and run attributes catch
    /// stale shaping even when an edit or an IME underline does not change the row's dimensions.
    private func assertReflowMatchesFreshLayout(_ view: TextView,
                                               file: StaticString = #filePath, line: UInt = #line) throws {
        func rows() throws -> [ReflowRow] {
            let position = try XCTUnwrap(view.layoutManager.textLineForIndex(0), file: file, line: line)
            return position.data.lineFragments.map { fragment in
                let runs = CTLineGetGlyphRuns(fragment.data.ctLine) as! [CTRun]
                var glyphs: [[CGGlyph]] = [], positions: [[CGPoint]] = [], indices: [[CFIndex]] = []
                for run in runs {
                    let count = CTRunGetGlyphCount(run)
                    var runGlyphs = [CGGlyph](repeating: 0, count: count)
                    var runPositions = [CGPoint](repeating: .zero, count: count)
                    var runIndices = [CFIndex](repeating: 0, count: count)
                    if count > 0 {
                        CTRunGetGlyphs(run, CFRange(location: 0, length: count), &runGlyphs)
                        CTRunGetPositions(run, CFRange(location: 0, length: count), &runPositions)
                        CTRunGetStringIndices(run, CFRange(location: 0, length: count), &runIndices)
                    }
                    glyphs.append(runGlyphs)
                    positions.append(runPositions)
                    indices.append(runIndices)
                }
                return ReflowRow(range: fragment.range, width: fragment.data.width,
                                 height: fragment.data.height, descent: fragment.data.descent,
                                 scaledHeight: fragment.data.scaledHeight, glyphs: glyphs,
                                 positions: positions, indices: indices,
                                 attributes: runs.map { CTRunGetAttributes($0) as NSDictionary })
            }
        }
        let before = try rows()
        XCTAssertFalse(before.isEmpty, file: file, line: line)
        view.layoutManager.invalidateLayoutForRange(range(0, view.string.utf16.count))
        XCTAssertEqual(before, try rows(), file: file, line: line)
    }

    /// Words break after whitespace or punctuation, and never inside a CRLF line ending.
    func testWrappedRowsBreakAfterWhitespaceOrPunctuationAndKeepCRLFTogether() throws {
        let line = (0..<60).map { $0 % 3 == 0 ? "alpha,beta" : "gamma delta" }.joined(separator: " ")
        let text = line + "\r\n" + line
        let (_, textView) = try makeEditor(text: text, wrapLines: true, width: 320)
        let breakable = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let string = text as NSString
        for index in 0..<2 {
            let position = try XCTUnwrap(textView.layoutManager.textLineForIndex(index))
            let rows: [NSRange] = position.data.lineFragments.map(\.range)
            XCTAssertGreaterThan(rows.count as Int, 3)
            for (number, row) in rows.enumerated() {
                let end = position.range.location + row.max
                let last = try XCTUnwrap(Unicode.Scalar(string.character(at: end - 1)))
                XCTAssertNotEqual(last, "\r", "a row ends inside the line ending")
                if number < rows.count - 1 {
                    XCTAssertTrue(breakable.contains(last), "row ends with \(last) in line \(index)")
                }
            }
        }
    }

    // MARK: - Scroll position kept with the document

    /// What the session keeps of an editor and what was at its top.
    private struct SavedTop {
        var position: CGPoint
        var anchor: EditorScrollAnchor?
        var line: Int
        var text: String
    }

    /// The first character of the row at the top of the view.
    private func topOffset(_ textView: TextView) -> Int? {
        textView.layoutManager.textOffsetAtPoint(CGPoint(x: 0, y: textView.visibleRect.minY + 1))
    }

    private func topLine(_ textView: TextView) throws -> Int {
        try XCTUnwrap(textView.layoutManager.textLineForPosition(textView.visibleRect.minY + 1)).index
    }

    /// Scrolls a new editor on `text` down to `y` in steps, then makes `edit`, and returns what
    /// the session kept once the edit is reported.
    private func scrollAndSave(_ text: String, wrapLines: Bool, to y: CGFloat = 4_000,
                               contentInsets: NSEdgeInsets? = nil,
                               edit: (TextView) -> Void = { _ in }) throws -> SavedTop {
        let session = EditorSessionCoordinator()
        let (_, textView) = try makeEditor(text: text, wrapLines: wrapLines, contentInsets: contentInsets,
                                           coordinators: [session])
        var saved: (CGPoint, EditorScrollAnchor?) = (.zero, nil)
        session.restore(nil, anchor: nil) { saved = ($0, $1) }
        try settle()
        let clip = try XCTUnwrap(textView.enclosingScrollView?.contentView)
        for step in 1...20 { clip.scroll(to: NSPoint(x: 0, y: y * CGFloat(step) / 20)) }
        edit(textView)
        try settle()
        XCTAssertEqual(saved.0, clip.bounds.origin)
        XCTAssertEqual(saved.1?.offset, topOffset(textView))
        let result = SavedTop(position: saved.0, anchor: saved.1, line: try topLine(textView), text: textView.string)
        window?.close()
        return result
    }

    /// Opens a new editor on the saved text and restores the saved position, as a tab switch or
    /// relaunch does, and returns the editor.
    private func restore(_ saved: SavedTop, wrapLines: Bool, anchor: Bool = true, width: CGFloat = 500,
                         contentInsets: NSEdgeInsets? = nil) throws -> TextView {
        let session = EditorSessionCoordinator()
        let (_, textView) = try makeEditor(text: saved.text, wrapLines: wrapLines, width: width,
                                           contentInsets: contentInsets, coordinators: [session])
        session.restore(saved.position, anchor: anchor ? saved.anchor : nil) { _, _ in }
        try settle(0.1)
        return textView
    }

    func testANewEditorGoesBackToTheRowThatWasAtTheTopInWrappedText() throws {
        let saved = try scrollAndSave(wrappedDocument, wrapLines: true)
        XCTAssertEqual(saved.position.y, 4_000)
        let restored = try restore(saved, wrapLines: true)
        XCTAssertEqual(topOffset(restored), saved.anchor?.offset)
        XCTAssertEqual(try topLine(restored), saved.line)
    }

    func testANewEditorGoesBackToTheSameRowAtOtherWidths() throws {
        for width in [300.0, 700.0] {
            for line in [5, 30, 120, 300] {
                let offset = lineStart(line, in: wrappedDocument)
                let saved = SavedTop(position: .zero, anchor: EditorScrollAnchor(offset: offset, dy: 0), line: line,
                                     text: wrappedDocument)
                let restored = try restore(saved, wrapLines: true, width: width)
                XCTAssertEqual(topOffset(restored), offset, "line \(line) at \(width)")
                window?.close()
            }
        }
    }

    func testANewEditorGoesBackToTheExactScrollPositionWithoutWrapping() throws {
        let saved = try scrollAndSave(wrappedDocument, wrapLines: false, to: 4_003.5)
        for (restored, path) in [(try restore(saved, wrapLines: false), "anchor"),
                                 (try restore(saved, wrapLines: false, anchor: false), "sessions saved before it")] {
            let origin = try XCTUnwrap(restored.enclosingScrollView?.contentView.bounds.origin)
            // Within a device pixel: on a 1x display (as on CI) the clip view lands a point away
            // from the half point the test scrolled to.
            let pixel = 1 / (restored.window?.backingScaleFactor ?? 1)
            XCTAssertEqual(origin.y, saved.position.y, accuracy: pixel, path)
            XCTAssertEqual(origin.x, saved.position.x, path)
        }
    }

    /// Turning wrapping on or off between saving and restoring changes every line's height.
    func testANewEditorGoesBackToTheSameRowAfterWrappingChanged() throws {
        for wrapsWhenSaved in [true, false] {
            let saved = try scrollAndSave(wrappedDocument, wrapLines: wrapsWhenSaved)
            let restored = try restore(saved, wrapLines: !wrapsWhenSaved)
            XCTAssertEqual(try topLine(restored), saved.line, "saved \(wrapsWhenSaved ? "wrapped" : "unwrapped")")
            window?.close()
        }
    }

    func testANewEditorGoesBackToTheRowAtTheTopBelowATopInset() throws {
        let insets = NSEdgeInsets(top: 30, left: 0, bottom: 0, right: 0)
        for line in [5, 120] {
            let offset = lineStart(line, in: wrappedDocument)
            let saved = SavedTop(position: .zero, anchor: EditorScrollAnchor(offset: offset, dy: 0), line: line,
                                 text: wrappedDocument)
            let restored = try restore(saved, wrapLines: true, contentInsets: insets)
            XCTAssertEqual(topOffset(restored), offset, "line \(line)")
            window?.close()
        }
    }

    /// Replace All, a multi-cursor edit or a paste above the top moves the text under it without scrolling.
    func testAnEditAboveTheTopKeepsTheSavedTopOnTheTextNowThere() throws {
        let saved = try scrollAndSave(wrappedDocument, wrapLines: true) { textView in
            textView.replaceCharacters(in: NSRange(location: 0, length: 0),
                                       with: String(repeating: "inserted\n", count: 30))
        }
        let restored = try restore(saved, wrapLines: true)
        XCTAssertEqual(topOffset(restored), saved.anchor?.offset)
        XCTAssertEqual(try topLine(restored), saved.line)
    }

    func testAnEditAtManyCursorsIsReportedOnce() throws {
        let session = EditorSessionCoordinator()
        var reports = 0
        session.restore(nil, anchor: nil) { _, _ in reports += 1 }
        let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: true, coordinators: [session])
        try settle()
        reports = 0
        let ranges = (0..<50).map { NSRange(location: lineStart($0, in: wrappedDocument), length: 0) }
        textView.replaceCharacters(in: ranges, with: "x")
        XCTAssertEqual(reports, 0, "after the edit, not during it")
        try settle()
        XCTAssertEqual(reports, 1)
    }

    /// Markdown's source and split modes each make an editor for the same session coordinator;
    /// the old one goes away after the new one took over.
    func testTheSessionFollowsTheNewestEditorWhenAnOlderOneGoesAway() throws {
        let session = EditorSessionCoordinator()
        var reported: [CGPoint] = []
        session.restore(nil, anchor: nil) { position, _ in reported.append(position) }
        _ = try makeEditor(text: wrappedDocument, coordinators: [session])
        try settle()
        let (_, second) = try makeEditor(text: wrappedDocument, coordinators: [session])
        try settle()
        // What the first editor's controller does as it goes away.
        session.destroy()
        reported = []
        second.enclosingScrollView?.contentView.scroll(to: NSPoint(x: 0, y: 300))
        XCTAssertEqual(reported.last, NSPoint(x: 0, y: 300))
    }

    /// Scrolling up lays out lines above the view whose heights were estimated; the editor moves
    /// the scroll position by how much they grew, which lays out again from inside the same line.
    func testScrollingUpThroughWrappedTextKeepsTheTopLineInPlace() throws {
        let text = wrappedDocument
        let (_, textView) = try makeEditor(text: text, wrapLines: true)
        let clipView = try XCTUnwrap(textView.enclosingScrollView?.contentView)
        clipView.scroll(to: NSPoint(x: 0, y: textView.frame.height))
        var y = clipView.bounds.minY
        while y > 0 {
            y = max(y - 250, 0)
            clipView.scroll(to: NSPoint(x: 0, y: y))
            let top = try XCTUnwrap(textView.layoutManager.textLineForPosition(textView.visibleRect.minY))
            XCTAssertEqual(top.height, top.data.lineFragments.height, accuracy: 0.01,
                           "the line at the top has its whole height")
        }
    }

    // MARK: - Rows kept across a change of height

    /// Lines laid out at a new font or line height have other heights. The vendored layout manager
    /// made up only for the line starting above its layout rect, 350 points above the view, so the
    /// lines between there and the top moved the row at the top, and the line at the top rewrapped
    /// around it: by ten rows at 16 pt. The highlighter drops the layout of the line at the top as
    /// it applies the font; without its old rows, the view kept the same share of the whole line
    /// above the top, a row off or partway into a row.
    func testChangingTheFontKeepsTheRowAtTheTop() throws {
        for wrapLines in [false, true] {
            for size in [CGFloat(16), 10] {
                let spy = ControllerSpy()
                let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: wrapLines, spy: spy,
                                                   highlights: true)
                let controller = try XCTUnwrap(spy.controller)
                try scrollDown(textView, to: 4_000)
                let offset = try XCTUnwrap(topOffset(textView))
                let line = try topLine(textView)
                let share = try depth(of: offset, in: textView)
                    / XCTUnwrap(textView.layoutManager.rectForOffset(offset)).height
                controller.font = .monospacedSystemFont(ofSize: size, weight: .regular)
                // The highlighter sets the font on the text in view, after the change.
                try waitUntil {
                    let font = textView.textStorage.attribute(.font, at: offset, effectiveRange: nil) as? NSFont
                    return font?.pointSize == size
                }
                try settle()
                let label = "\(size) pt, \(wrapLines ? "wrapped" : "unwrapped")"
                XCTAssertEqual(try topLine(textView), line, label)
                // The character that was at the top is in the row at the top.
                let row = try XCTUnwrap(textView.layoutManager.rectForOffset(offset))
                let pixel = 1 / (window?.backingScaleFactor ?? 1)
                XCTAssertGreaterThan(try depth(of: offset, in: textView), -pixel, label)
                XCTAssertLessThan(try depth(of: offset, in: textView), row.height, label)
                // As far into the row that character is in now.
                XCTAssertEqual(try depth(of: offset, in: textView), share * row.height, accuracy: pixel, label)
                window?.close()
            }
        }
    }

    func testChangingTheLineHeightKeepsTheRowAtTheTop() throws {
        for wrapLines in [false, true] {
            let spy = ControllerSpy()
            let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: wrapLines, spy: spy)
            let controller = try XCTUnwrap(spy.controller)
            try scrollDown(textView, to: 4_000)
            let offset = try XCTUnwrap(topOffset(textView))
            let rowHeight = try XCTUnwrap(textView.layoutManager.rectForOffset(offset)).height
            let share = try depth(of: offset, in: textView) / rowHeight
            controller.lineHeightMultiple = 1.6
            textView.needsLayout = true
            textView.layoutSubtreeIfNeeded()
            try settle()
            let label = wrapLines ? "wrapped" : "unwrapped"
            XCTAssertEqual(try XCTUnwrap(textView.layoutManager.rectForOffset(offset)).height, rowHeight * 1.6 / 1.15,
                           accuracy: 0.01, label)
            let pixel = 1 / (window?.backingScaleFactor ?? 1)
            XCTAssertEqual(try depth(of: offset, in: textView), share * rowHeight * 1.6 / 1.15, accuracy: pixel,
                           label)
            window?.close()
        }
    }

    /// Shift-Page Down lays out a page at the cursor's position; with the cursor below the view,
    /// lines there that change height are not above the view's top and do not move it.
    func testExtendingTheSelectionByAPageBelowTheViewDoesNotScrollIt() throws {
        let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: true)
        try scrollDown(textView, to: 1_000)
        let offset = try XCTUnwrap(topOffset(textView))
        let dy = try depth(of: offset, in: textView)
        let cursor = lineStart(300, in: wrappedDocument)
        textView.selectionManager.setSelectedRange(NSRange(location: cursor, length: 0))
        textView.selectionManager.moveSelections(direction: .down, destination: .page, modifySelection: true)
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        XCTAssertEqual(try depth(of: offset, in: textView), dy, accuracy: pixel)
    }

    /// Rows that get shorter keep the top as far into the row, in proportion: a depth kept in
    /// points went past the end of a shorter row, into the next.
    func testMakingRowsShorterKeepsTheRowAtTheTop() throws {
        for wrapLines in [false, true] {
            let spy = ControllerSpy()
            let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: wrapLines, spy: spy)
            let controller = try XCTUnwrap(spy.controller)
            controller.lineHeightMultiple = 1.6
            textView.needsLayout = true
            textView.layoutSubtreeIfNeeded()
            try scrollDown(textView, to: 4_000)
            // The top near the end of its row.
            let clip = try XCTUnwrap(textView.enclosingScrollView?.contentView)
            var offset = try XCTUnwrap(topOffset(textView))
            var row = try XCTUnwrap(textView.layoutManager.rectForOffset(offset))
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + row.maxY - 3 - (try viewTop(textView))))
            offset = try XCTUnwrap(topOffset(textView))
            row = try XCTUnwrap(textView.layoutManager.rectForOffset(offset))
            let share = try depth(of: offset, in: textView) / row.height
            XCTAssertGreaterThan(share, 0.8)
            controller.lineHeightMultiple = 1.15
            textView.needsLayout = true
            textView.layoutSubtreeIfNeeded()
            try settle()
            let label = wrapLines ? "wrapped" : "unwrapped"
            let shorter = try XCTUnwrap(textView.layoutManager.rectForOffset(offset)).height
            XCTAssertLessThan(shorter, row.height, label)
            let pixel = 1 / (window?.backingScaleFactor ?? 1)
            XCTAssertEqual(try depth(of: offset, in: textView), share * shorter, accuracy: pixel, label)
            window?.close()
        }
    }

    /// Upstream made up for the whole difference of a line starting above the layout rect; a 2 MB
    /// line covering the view keeps the row at the top, without laying out again and again.
    func testATwoMegabyteLineKeepsTheRowAtTheTopWhenItsHeightChanges() throws {
        let unit = "function(a,b){return a.concat(b)};var x=\"abc\",y=[1,2,3];if(x&&y){z(x)}else{w(y)}"
        let spy = ControllerSpy()
        let (_, textView) = try makeEditor(text: String(repeating: unit, count: 2_000_000 / unit.utf16.count),
                                           wrapLines: true, spy: spy)
        try scrollDown(textView, to: 200_000)
        let offset = try XCTUnwrap(topOffset(textView))
        let share = try depth(of: offset, in: textView)
            / XCTUnwrap(textView.layoutManager.rectForOffset(offset)).height
        let controller = try XCTUnwrap(spy.controller)
        controller.lineHeightMultiple = 1.6
        textView.needsLayout = true
        textView.layoutSubtreeIfNeeded()
        try settle()
        let row = try XCTUnwrap(textView.layoutManager.rectForOffset(offset))
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        XCTAssertEqual(try depth(of: offset, in: textView), share * row.height, accuracy: pixel)
    }

    /// A row added to the line the view's top is in, by typing in view, goes below the rows above
    /// the cursor, as before: they stay in place.
    func testTypingInTheLineAtTheTopKeepsItsRowsInPlace() throws {
        let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: true)
        try scrollDown(textView, to: 4_000)
        let offset = try XCTUnwrap(topOffset(textView))
        let dy = try depth(of: offset, in: textView)
        let line = try XCTUnwrap(textView.layoutManager.textLineForOffset(offset))
        XCTAssertLessThan(line.yPos, try viewTop(textView), "the line starts above the top")
        let rows = line.data.lineFragments.count
        // In view, in the same line, before its line break.
        textView.replaceCharacters(in: NSRange(location: min(offset + 10, line.range.max - 1), length: 0),
                                   with: String(repeating: "typed ", count: 20))
        textView.layoutSubtreeIfNeeded()
        try settle()
        XCTAssertGreaterThan(try XCTUnwrap(textView.layoutManager.textLineForOffset(offset)).data.lineFragments.count,
                             rows)
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        XCTAssertEqual(try depth(of: offset, in: textView), dy, accuracy: pixel)
    }

    /// An edit above the visible rows of the same logical line changes the document offset of
    /// the character at the top. Reusing its old line-relative offset follows different text.
    func testAnInsertionInHiddenWrappedRowsKeepsTheTopThroughUndoAndRedo() throws {
        let unit = "a mediumword longerIdentifier βeta 👩🏽‍💻 short words with varied lengths; "
        let text = String(repeating: unit, count: 300)
        let (_, textView) = try makeEditor(text: text, wrapLines: true, width: 430)
        try scrollDown(textView, to: 1_200)
        let offset = try XCTUnwrap(topOffset(textView))
        let dy = try depth(of: offset, in: textView)
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        let insertion = "inserted 👩🏽‍💻 words of different widths that change wrapping before the visible text; "
        let insertedLength = insertion.utf16.count
        let location = unit.utf16.count * 2
        XCTAssertLessThan(location + insertedLength, offset)
        // Keep the active caret in view, so selection reveal does not obscure the layout defect.
        textView.selectionManager.setSelectedRange(range(offset + 120))
        textView._undoManager?.clearStack()
        textView.replaceCharacters(in: range(location), with: insertion)
        try settle()
        XCTAssertEqual(try depth(of: offset + insertedLength, in: textView), dy, accuracy: pixel, "insert")
        for cycle in 0..<4 {
            textView.undoManager?.undo()
            try settle()
            XCTAssertEqual(textView.string, text)
            XCTAssertEqual(try depth(of: offset, in: textView), dy, accuracy: pixel, "undo \(cycle)")
            textView.undoManager?.redo()
            try settle()
            XCTAssertEqual(try depth(of: offset + insertedLength, in: textView), dy, accuracy: pixel,
                           "redo \(cycle)")
        }
    }

    /// Each inverse mutation used to lay out separately. Pasting line breaks also moves the
    /// preserved character into a new logical line whose preceding newline undo must remove.
    func testMultipleHiddenWrappedEditsKeepTheTopAcrossGroupedUndoAndRedo() throws {
        let unit = "one somewhatLongerWord three βeta 👩🏽‍💻 five six varying word lengths; "
        let text = String(repeating: unit, count: 300)
        let (_, textView) = try makeEditor(text: text, wrapLines: true, width: 430)
        try scrollDown(textView, to: 1_200)
        let offset = try XCTUnwrap(topOffset(textView))
        let dy = try depth(of: offset, in: textView)
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        let insertion = "new words\nnext line 👩🏽‍💻\nremaining prefix "
        let ranges = [range(unit.utf16.count), range(unit.utf16.count * 3)]
        let insertedLength = insertion.utf16.count * ranges.count
        XCTAssertLessThan(try XCTUnwrap(ranges.last).location, offset)
        textView.selectionManager.setSelectedRange(range(offset + 120))
        textView._undoManager?.clearStack()
        textView.replaceCharacters(in: ranges, with: insertion)
        try settle()
        XCTAssertEqual(try depth(of: offset + insertedLength, in: textView), dy, accuracy: pixel, "insert")
        for cycle in 0..<4 {
            textView.undoManager?.undo()
            try settle()
            XCTAssertEqual(textView.string, text, "the whole replacement is one undo step")
            XCTAssertEqual(try depth(of: offset, in: textView), dy, accuracy: pixel, "undo \(cycle)")
            textView.undoManager?.redo()
            try settle()
            XCTAssertEqual(try depth(of: offset + insertedLength, in: textView), dy, accuracy: pixel,
                           "redo \(cycle)")
        }
    }

    func testHiddenReplacementKeepsTheTopWhenADescendingBatchEditsVisibleTextFirst() throws {
        let unit = "one mediumword longerIdentifier βeta 👩🏽‍💻 short varied words; "
        let original = String(repeating: unit, count: 300)
        let (_, view) = try makeEditor(text: original, wrapLines: true, width: 430)
        try scrollDown(view, to: 1_200)
        let offset = try XCTUnwrap(topOffset(view))
        let dy = try depth(of: offset, in: view)
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        let replacement = "replacement 👩🏽‍💻 with other word lengths "
        let hidden = range(unit.utf16.count, unit.utf16.count)
        let visible = (original as NSString).rangeOfComposedCharacterSequences(for: range(offset + 180, 5))
        view.selectionManager.setSelectedRange(range(offset + 100))
        view._undoManager?.clearStack()
        view.replaceCharacters(in: [hidden, visible], with: replacement)
        try settle()
        XCTAssertEqual(try depth(of: offset + replacement.utf16.count - hidden.length, in: view), dy,
                       accuracy: pixel)
        view.undoManager?.undo()
        try settle()
        XCTAssertEqual(view.string, original)
        XCTAssertEqual(try depth(of: offset, in: view), dy, accuracy: pixel)
    }

    func testTypingAtTheTopAfterReflowKeepsInsertedTextInView() throws {
        let unit = "one mediumword longerIdentifier βeta 👩🏽‍💻 short varied words; "
        let (_, view) = try makeEditor(text: String(repeating: unit, count: 300), wrapLines: true,
                                       width: 430, resizable: true)
        try scrollDown(view, to: 1_200)
        let keptOffset = try XCTUnwrap(topOffset(view))
        var rowStart = keptOffset
        for width in [600.0, 540, 700] {
            try resize(to: width)
            rowStart = try XCTUnwrap(topOffset(view))
            if rowStart < keptOffset { break }
        }
        XCTAssertLessThan(rowStart, keptOffset, "the character kept across reflow is inside the top row")
        let top = try viewTop(view)
        view.selectionManager.setSelectedRange(range(rowStart + 80))
        view.replaceCharacters(in: range(rowStart), with: String(repeating: "visible typing ", count: 8))
        try settle()
        XCTAssertEqual(try viewTop(view), top, accuracy: 1 / (window?.backingScaleFactor ?? 1))
        XCTAssertEqual(topOffset(view), rowStart, "the newly inserted text stays at the top")
    }

    func testReplacingAnAnchoredDocumentDoesNotScrollToTheReplacementStart() throws {
        let unit = "one mediumword longerIdentifier βeta 👩🏽‍💻 short varied words; "
        let original = String(repeating: unit, count: 300)
        let (_, view) = try makeEditor(text: original, wrapLines: true, width: 430)
        try scrollDown(view, to: 1_200)
        let offset = try XCTUnwrap(topOffset(view))
        view.selectionManager.setSelectedRange(range(offset + 100))
        view.layoutManager.beginTransaction()
        view.replaceCharacters(in: range(unit.utf16.count), with: "hidden inserted prefix ")
        // A whole-buffer reload does not reveal the selection. It destroys the pending character.
        view.string = original + "replacement suffix"
        view.layoutManager.endTransaction()
        try settle()
        XCTAssertGreaterThan(try viewTop(view), 1_000, "a consumed anchor is discarded instead of mapped to zero")
    }

    func testCallerManagedTransactionsPublishFinalSelectionsAndTextOnceIncludingUndo() throws {
        let original = "one two three"
        let (_, view) = try makeEditor(text: original)
        view.selectionManager.setSelectedRange(range(original.utf16.count))
        view._undoManager?.clearStack()
        var textChanges = 0
        var selectionChanges = 0
        let center = NotificationCenter.default
        let textObserver = center.addObserver(forName: TextView.textDidChangeNotification, object: view,
                                               queue: nil) { _ in textChanges += 1 }
        let selectionObserver = center.addObserver(forName: TextSelectionManager.selectionChangedNotification,
                                                    object: view.selectionManager, queue: nil) { _ in
            selectionChanges += 1
        }
        defer {
            center.removeObserver(textObserver)
            center.removeObserver(selectionObserver)
        }
        view.layoutManager.beginTransaction()
        view.layoutManager.beginTransaction()
        view._undoManager?.beginGrouping()
        view.replaceCharacters(in: [range(0), range(4)], with: "x")
        view.replaceCharacters(in: range(view.textStorage.length), with: "!")
        view._undoManager?.endGrouping()
        XCTAssertEqual(textChanges, 0)
        XCTAssertEqual(selectionChanges, 0)
        view.layoutManager.endTransaction()
        XCTAssertEqual(textChanges, 0, "the caller's outer transaction is still open")
        XCTAssertEqual(selectionChanges, 0)
        view.layoutManager.endTransaction()
        XCTAssertEqual(view.string, "xone xtwo three!")
        XCTAssertEqual(textChanges, 1)
        XCTAssertEqual(selectionChanges, 1)

        textChanges = 0
        selectionChanges = 0
        view.undoManager?.undo()
        XCTAssertEqual(view.string, original)
        XCTAssertEqual(textChanges, 1, "the whole undo group publishes once")
        XCTAssertEqual(selectionChanges, 1)
        textChanges = 0
        selectionChanges = 0
        view.undoManager?.redo()
        XCTAssertEqual(view.string, "xone xtwo three!")
        XCTAssertEqual(textChanges, 1)
        XCTAssertEqual(selectionChanges, 1)
    }

    /// #575: the popover of a note's icon points at the icon, at the top and scrolled, past wrapped lines.
    func testTheNotePopoverPointsAtItsIcon() throws {
        for (wraps, line) in [(false, 8), (false, 100), (true, 30)] {
            let marks = EditorNoteMarksCoordinator()
            let text = (1...200).map { "line \($0) " + String(repeating: "word ", count: $0 % 3 == 0 ? 40 : 1) }.joined(separator: "\n")
            let (_, view) = try makeEditor(text: text, wrapLines: wraps, coordinators: [marks])
            let window = try XCTUnwrap(view.window)
            window.setFrameOrigin(NSPoint(x: 200, y: 300))
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            marks.marks = [EditorNoteMark(line: line, noteIDs: [UUID()])]
            try settle(0.2)
            // Scrolled twice: the first time lays out the lines above, which moves the line.
            for _ in 0..<2 {
                let top = try XCTUnwrap(view.layoutManager.textLineForIndex(line - 1)).yPos
                view.scrollToVisible(NSRect(x: 0, y: max(top - 100, 0), width: 10, height: 250))
                try settle(0.2)
            }
            let gutter = try XCTUnwrap(view.enclosingScrollView?.subviews.flatMap(\.subviews).compactMap { $0 as? GutterView }.first)
            let icon = try XCTUnwrap(gutter.subviews.compactMap { $0 as? EditorNoteMarkView }.first)
            XCTAssertFalse(icon.visibleRect.isEmpty, "line \(line) is in view")
            let popover = EditorNoteMarkPopover.show(texts: ["a note"], more: 0, at: icon, openInTray: nil)
            popover.animates = false
            defer { popover.close() }
            try settle(0.3)
            let onScreen = window.convertToScreen(icon.convert(icon.bounds, to: nil))
            let frame = try XCTUnwrap(popover.contentViewController?.view.window?.frame)
            XCTAssertEqual(frame.midY, onScreen.midY, accuracy: 8, "line \(line), wraps \(wraps)")
        }
    }

    /// #576: Toggle Line Comment, Indent and Outdent over several lines are one undo step each, which joins neither the
    /// edit before nor the one typed after. They grouped on `NSUndoManager`, which the editor's stack does not read.
    func testCommentAndIndentOverSeveralLinesAreOneUndoStep() throws {
        let original = "    one\n    two\n    three\n"
        let (coordinator, view) = try makeEditor(text: original)
        coordinator.lineCommentMarks = .line("//")
        for command in [EditorCommand.toggleLineComment, .indentLines, .outdentLines] {
            view.replaceCharacters(in: NSRange(location: 0, length: view.textStorage.length), with: original)
            view._undoManager?.clearStack()
            // Where the command's first line starts, which automatic grouping would join.
            view.replaceCharacters(in: range(0), with: "x")
            let before = view.string
            view.selectionManager.setSelectedRanges([range(0, view.textStorage.length - 1)])
            try settle()

            XCTAssertTrue(coordinator.perform(command), command.title)
            let changed = view.string
            XCTAssertNotEqual(changed, before, command.title)
            view.replaceCharacters(in: range(view.textStorage.length), with: "y")

            view.undoManager?.undo()
            XCTAssertEqual(view.string, changed, "\(command.title): what is typed after is its own step")
            view.undoManager?.undo()
            XCTAssertEqual(view.string, before, "\(command.title): one undo takes back the whole command, and only it")
            view.undoManager?.undo()
            XCTAssertEqual(view.string, original, command.title)

            view.undoManager?.redo()
            XCTAssertEqual(view.string, before, command.title)
            view.undoManager?.redo()
            XCTAssertEqual(view.string, changed, "\(command.title): one redo brings it back")
        }
    }

    /// A caller's group (Revert Change, a reload from disk, Replace All) is an undo step of its own: it joins
    /// neither the edit before it nor the one typed after it, however close they are, and redo mirrors it.
    func testACallersUndoGroupIsAStepOfItsOwn() throws {
        let (_, view) = try makeEditor(text: "one two\n")
        view._undoManager?.clearStack()
        view.replaceCharacters(in: range(0), with: "a")
        view._undoManager?.beginGrouping()
        // Right where the edit before ends, which the automatic grouping would join.
        view.replaceCharacters(in: range(1), with: "b")
        view.replaceCharacters(in: range(6, 3), with: "2")
        view._undoManager?.endGrouping()
        let grouped = view.string
        view.replaceCharacters(in: range(2), with: "c")
        XCTAssertEqual(view.string, "abcone 2\n")

        view.undoManager?.undo()
        XCTAssertEqual(view.string, grouped, "the edit after the group is its own step")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "aone two\n", "one undo takes back the group alone, all of it")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "one two\n")

        view.undoManager?.redo()
        XCTAssertEqual(view.string, "aone two\n")
        view.undoManager?.redo()
        XCTAssertEqual(view.string, grouped)
        view.replaceCharacters(in: range(2), with: "d")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, grouped, "a redone group still takes no more edits")

        // An empty group leaves the typing around it as one step.
        view._undoManager?.clearStack()
        view.replaceCharacters(in: range(view.textStorage.length), with: "x")
        view._undoManager?.beginGrouping()
        view._undoManager?.endGrouping()
        view.replaceCharacters(in: range(view.textStorage.length), with: "y")
        view.undoManager?.undo()
        XCTAssertEqual(view.string, grouped)
    }

    func testASkippedLayoutKeepsTheHiddenEditAnchorUntilTheOuterTransactionEnds() throws {
        let unit = "one mediumword longerIdentifier βeta 👩🏽‍💻 short varied words; "
        let (_, view) = try makeEditor(text: String(repeating: unit, count: 300), wrapLines: true, width: 430)
        try scrollDown(view, to: 1_200)
        let offset = try XCTUnwrap(topOffset(view))
        let dy = try depth(of: offset, in: view)
        let inserted = "hidden 👩🏽‍💻 words with varied widths "
        view.selectionManager.setSelectedRange(range(offset + 100))
        view.layoutManager.beginTransaction()
        view.replaceCharacters(in: range(unit.utf16.count), with: inserted)
        view.layoutManager.invalidateLayoutForRange(range(0, 1))
        view.updatedViewport(view.visibleRect)
        view.layoutManager.endTransaction()
        try settle()
        XCTAssertEqual(try depth(of: offset + inserted.utf16.count, in: view), dy,
                       accuracy: 1 / (window?.backingScaleFactor ?? 1))
    }

    func testScrollingAwayAndBackCancelsAHiddenEditAnchorWaitingForLayout() throws {
        let unit = "one mediumword longerIdentifier βeta 👩🏽‍💻 short varied words; "
        let (_, view) = try makeEditor(text: String(repeating: unit, count: 300), wrapLines: true, width: 430)
        try scrollDown(view, to: 1_200)
        let offset = try XCTUnwrap(topOffset(view))
        let dy = try depth(of: offset, in: view)
        let clip = try XCTUnwrap(view.enclosingScrollView?.contentView)
        let originalOrigin = clip.bounds.origin
        let inserted = String(repeating: "hidden inserted words ", count: 5)
        view.selectionManager.setSelectedRange(range(offset + 100))
        view.layoutManager.beginTransaction()
        view.replaceCharacters(in: range(unit.utf16.count), with: inserted)
        clip.scroll(to: NSPoint(x: originalOrigin.x, y: originalOrigin.y + 400))
        clip.scroll(to: originalOrigin)
        view.layoutManager.endTransaction()
        try settle()
        XCTAssertGreaterThan(abs(try depth(of: offset + inserted.utf16.count, in: view) - dy), 10,
                             "the user's scroll supersedes the old character anchor")
    }

    /// Scrolling up more than the layout rect's padding at a time lays out several wrapped lines
    /// above the view whose heights were only estimated; the text that was on screen stays where
    /// the scroll put it.
    /// An unwrapped row tens of thousands of points wide is drawn through a window around the visible part:
    /// one view as wide as the row came out blank, so a minified line of a few thousand characters showed nothing.
    func testAnUnwrappedRowWiderThanAViewCanDrawShowsItsTextWhereverItIsScrolled() throws {
        let text = "START-" + String(repeating: "{\"k\":1},", count: 6_000) + "-END\n"
        let (_, view) = try makeEditor(text: text)
        let scroll = try XCTUnwrap(view.enclosingScrollView)
        try settle()

        func fragmentViews() -> [NSView] {
            view.subviews.filter { String(describing: type(of: $0)).contains("LineFragmentView") }
        }
        func inkedPixels() throws -> Int {
            let rect = scroll.documentVisibleRect.intersection(
                NSRect(x: 0, y: 0, width: view.bounds.width, height: 30))
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
            view.cacheDisplay(in: rect, to: bitmap)
            let background = bitmap.colorAt(x: bitmap.pixelsWide - 1, y: bitmap.pixelsHigh - 1)
            var inked = 0
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) where bitmap.colorAt(x: x, y: y) != background {
                    inked += 1
                }
            }
            return inked
        }
        func verifyShown(line: UInt = #line) throws {
            let visible = scroll.documentVisibleRect
            let rows = fragmentViews().filter { $0.frame.minY < 20 }
            XCTAssertEqual(rows.count, 1, line: line)
            let row = try XCTUnwrap(rows.first, line: line)
            XCTAssertLessThanOrEqual(row.frame.width, visible.width * 3 + 1, line: line)
            XCTAssertLessThanOrEqual(row.frame.minX, max(visible.minX, view.layoutManager.edgeInsets.left), line: line)
            // To the visible part's end, or the row's, before the view's right inset.
            let rowEnd = try XCTUnwrap(view.layoutManager.rectForOffset(text.utf16.count - 2), line: line).maxX
            XCTAssertGreaterThanOrEqual(row.frame.maxX, min(visible.maxX, rowEnd) - 1, line: line)
            XCTAssertGreaterThan(try inkedPixels(), 50, "The row's text is drawn", line: line)
        }

        XCTAssertGreaterThan(view.frame.width, 100_000)
        try verifyShown()
        for fraction in [0.5, 0.501, 0.25, 1.0] {
            let x = (view.frame.width - scroll.documentVisibleRect.width) * fraction
            scroll.contentView.scroll(to: NSPoint(x: x, y: scroll.contentView.bounds.minY))
            scroll.reflectScrolledClipView(scroll.contentView)
            try settle()
            try verifyShown()
        }
    }

    func testScrollingUpSeveralRowsAtATimeThroughWrappedLinesNotLaidOutKeepsTheTextInPlace() throws {
        let (_, textView) = try makeEditor(text: wrappedDocument, wrapLines: true)
        let clip = try XCTUnwrap(textView.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: 5_000))
        let pixel = 1 / (window?.backingScaleFactor ?? 1)
        for step in 1...8 {
            let offset = try XCTUnwrap(topOffset(textView))
            let dy = try depth(of: offset, in: textView)
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 250))
            XCTAssertEqual(try depth(of: offset, in: textView), dy - 250, accuracy: pixel, "step \(step)")
        }
    }

    // MARK: - Helpers

    private final class SwappedEditorModel: ObservableObject {
        @Published var split = false
    }

    /// An editor shown alone or beside another view, which SwiftUI builds anew on each change.
    private struct SwappedEditor: View {
        @ObservedObject var model: SwappedEditorModel
        let theme: EditorTheme
        let coordinators: [TextViewCoordinator]

        var body: some View {
            if model.split {
                HSplitView { editor; Text("Preview") }
            } else {
                editor
            }
        }

        private var editor: some View {
            CodeEditSourceEditor(.constant("let foo = 1\nfoo\n"), language: .default, theme: theme,
                                 font: .monospacedSystemFont(ofSize: 13, weight: .regular), tabWidth: 4,
                                 lineHeight: 1.15, wrapLines: false, cursorPositions: .constant([]),
                                 highlightProviders: [], coordinators: coordinators)
        }
    }

    private func selectedRanges(_ textView: TextView) -> [NSRange] {
        textView.selectionManager.textSelections.map(\.range).sorted { $0.location < $1.location }
    }

    private func key(_ characters: String, _ flags: NSEvent.ModifierFlags, code: Int? = nil) -> NSEvent {
        let codes: [String: Int] = ["d": kVK_ANSI_D, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "u": kVK_ANSI_U,
                                    "n": kVK_ANSI_N, "p": kVK_ANSI_P,
                                    "a": kVK_ANSI_A, "e": kVK_ANSI_E, "g": kVK_ANSI_G]
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
                                charactersIgnoringModifiers: characters, isARepeat: false,
                                keyCode: UInt16(code ?? codes[characters] ?? 0))!
    }

    private func navigationKey(_ symbol: Int, code: Int, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        key(String(UnicodeScalar(symbol)!), flags, code: code)
    }

    /// A mouse event just right of the left edge of the character at `offset`.
    private func mouse(_ type: NSEvent.EventType, at offset: Int, in textView: TextView,
                       flags: NSEvent.ModifierFlags = .option, timestamp: TimeInterval) -> NSEvent {
        let rect = textView.layoutManager.rectForOffset(offset) ?? .zero
        let point = textView.convert(NSPoint(x: rect.minX + 1, y: rect.midY), to: nil)
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: timestamp,
                                  windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                                  clickCount: 1, pressure: 1)!
    }

    /// With `resizable`, the editor fills the window, which `resize(to:)` makes narrower or wider.
    private func makeEditor(text: String, wrapLines: Bool = false, width: CGFloat = 500,
                            contentInsets: NSEdgeInsets? = nil, coordinators: [TextViewCoordinator] = [],
                            spy: ControllerSpy = ControllerSpy(), highlights: Bool = false,
                            resizable: Bool = false) throws -> (EditorMultiCursorCoordinator, TextView) {
        let coordinator = EditorMultiCursorCoordinator()
        coordinator.currentEvent = { nil }
        coordinator.isMouseButtonDown = { true }
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let editor = CodeEditSourceEditor(
            NSTextStorage(string: text),
            language: .default,
            theme: theme.sourceEditorTheme,
            font: .monospacedSystemFont(ofSize: 13, weight: .regular),
            tabWidth: 4,
            lineHeight: 1.15,
            wrapLines: wrapLines,
            cursorPositions: .constant([]),
            // The app's highlighter, which applies a new font to the text as it comes into view.
            highlightProviders: highlights ? [TreeSitterClient()] : [],
            contentInsets: contentInsets,
            coordinators: [spy, coordinator] + coordinators
        )
        let size = NSSize(width: width, height: 300)
        let host = resizable
            ? NSHostingView(rootView: AnyView(editor.frame(maxWidth: .infinity, maxHeight: .infinity)))
            : NSHostingView(rootView: AnyView(editor.frame(width: size.width, height: size.height)))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        self.window = window
        host.layoutSubtreeIfNeeded()

        try waitUntil {
            guard let textView = spy.controller?.textView else { return false }
            return textView.enclosingScrollView != nil && textView.visibleTextRange != nil
        }
        let textView = try XCTUnwrap(spy.controller?.textView)
        window.makeFirstResponder(textView)
        XCTAssertTrue(window.firstResponder === textView)
        return (coordinator, textView)
    }

    /// Makes the window of an editor made `resizable` `width` points wide, and lets it lay out.
    private func resize(to width: CGFloat) throws {
        let window = try XCTUnwrap(window)
        window.setContentSize(NSSize(width: width, height: window.frame.height))
        window.contentView?.layoutSubtreeIfNeeded()
        try settle()
    }

    /// Runs the run loop for `time`, then until the work queued on the main queue by then has run. The editor
    /// finishes some changes there (the end of an event's or an edit's turn, the session's reports), and a run for a
    /// fixed time can end before it gets to them: about one in a hundred 5 ms runs did while the editor laid out.
    private func settle(_ time: TimeInterval = 0.05) throws {
        RunLoop.main.run(until: Date().addingTimeInterval(time))
        var done = false
        DispatchQueue.main.async { done = true }
        try waitUntil { done }
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for the editor")
                throw CocoaError(.userCancelled)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
}
