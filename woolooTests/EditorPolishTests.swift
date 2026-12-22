import XCTest
@testable import wooloo

/// The pure rules of the polish list (#454): indentation detection, comments over several selections, the bracket limit.
final class EditorIndentDetectionTests: XCTestCase {
    func testTwoSpaces() {
        let text = "root:\n  a:\n    b: 1\n    c: 2\n  d: 3\n"
        XCTAssertEqual(EditorIndentDetection.detect(text), EditorIndentStyle(usesTabs: false, width: 2))
    }

    func testFourSpacesWithDedentsToZero() {
        let text = "def f():\n    if x:\n        return 1\n    return 2\n\ndef g():\n    pass\n"
        XCTAssertEqual(EditorIndentDetection.detect(text), EditorIndentStyle(usesTabs: false, width: 4))
    }

    func testTabs() {
        let text = "func f() {\n\tlet a = 1\n\tif a {\n\t\tprint(a)\n\t}\n}\n"
        XCTAssertEqual(EditorIndentDetection.detect(text), EditorIndentStyle(usesTabs: true, width: nil))
    }

    func testNothingIndented() {
        XCTAssertNil(EditorIndentDetection.detect("a\nb\nc\n"))
        XCTAssertNil(EditorIndentDetection.detect(""))
        XCTAssertNil(EditorIndentDetection.detect("a\n  b\n"), "one indented line says nothing")
        XCTAssertNil(EditorIndentDetection.detect("a\n b\nc\n d\n"), "a step of one is not a width")
    }

    func testCRLFAndLoneCR() {
        XCTAssertEqual(EditorIndentDetection.detect("a:\r\n  b:\r\n    c\r\n  d\r\n"), EditorIndentStyle(usesTabs: false, width: 2))
        XCTAssertEqual(EditorIndentDetection.detect("a:\r  b:\r    c\r  d\r"), EditorIndentStyle(usesTabs: false, width: 2))
    }

    func testAnyLineStartingWithAStarIsIgnored() {
        let text = "/*\n  * One.\n  * Two.\n */\nfunc f() {\n    a()\n    b()\n}\n"
        XCTAssertEqual(EditorIndentDetection.detect(text), EditorIndentStyle(usesTabs: false, width: 4))
    }

    func testTheMajorityOfIndentedLinesDecidesTabsOrSpaces() {
        XCTAssertEqual(EditorIndentDetection.detect("a\n\tb\n\tc\n\td\n  e\n  f\n"), EditorIndentStyle(usesTabs: true, width: nil))
        XCTAssertEqual(EditorIndentDetection.detect("a\n\tb\n  c\n    d\n  e\n"), EditorIndentStyle(usesTabs: false, width: 2))
    }

    func testAWidthIsMeasuredAgainstThePreviousNonBlankLine() {
        // 4 → 0 → 4: the step back to 0 is 4, the blank line between is ignored.
        XCTAssertEqual(EditorIndentDetection.detect("a\n    b\n\nc\n    d\n"), EditorIndentStyle(usesTabs: false, width: 4))
    }

    func testADocCommentsAlignmentIsNotIndentation() {
        let text = "/**\n * One.\n * Two.\n */\nfunc f() {\n    a()\n    b()\n}\n"
        XCTAssertEqual(EditorIndentDetection.detect(text), EditorIndentStyle(usesTabs: false, width: 4))
    }

    func testOnlyTheFirstLinesAreRead() {
        let text = String(repeating: "x\n", count: 300) + "  a\n  b\n    c\n"
        XCTAssertNil(EditorIndentDetection.detect(text))
    }

    func testALineOfTwoMegabytesIsNotScannedPastTheCap() {
        XCTAssertNil(EditorIndentDetection.detect(String(repeating: "x", count: 2_000_000)))
        // What comes after the cap is not read, so these indented lines say nothing.
        let late = String(repeating: "x", count: EditorIndentDetection.unitLimit + 10) + "\n  a\n    b\n  c\n"
        XCTAssertNil(EditorIndentDetection.detect(late))
        let early = "  a\n    b\n  c\n" + String(repeating: "x", count: 2_000_000)
        XCTAssertEqual(EditorIndentDetection.detect(early), EditorIndentStyle(usesTabs: false, width: 2))
    }

    func testBlankLinesAndTrailingSpacesAreNotIndentation() {
        XCTAssertNil(EditorIndentDetection.detect("a\n   \n\t\nb\n"))
    }
}

final class EditorLineCommentTests: XCTestCase {
    private func toggle(_ text: String, _ selections: [NSRange], _ marks: EditorLineComment.Marks = .line("//")) -> String {
        EditorLineComment.apply(EditorLineComment.toggle(selections, in: text as NSString, marks: marks), to: text)
    }

    func testSeveralCursorsAreOneUndoableSet() {
        let text = "a\nb\nc\nd\ne\n"
        let ranges = [NSRange(location: 2, length: 0), NSRange(location: 6, length: 0)] // lines b and d
        let commented = toggle(text, ranges)
        XCTAssertEqual(commented, "a\n// b\nc\n// d\ne\n")
        let again = [NSRange(location: 5, length: 0), NSRange(location: 11, length: 0)]
        XCTAssertEqual(toggle(commented, again), text, "running it again removes them")
    }

    func testAMixedSelectionCommentsEveryLine() {
        let text = "// a\nb\n"
        XCTAssertEqual(toggle(text, [NSRange(location: 0, length: 7)]), "// // a\n// b\n")
    }

    func testIndentationIsKeptAndBlankLinesAreLeft() {
        let text = "    a\n\n    b\n"
        XCTAssertEqual(toggle(text, [NSRange(location: 0, length: 12)]), "    // a\n\n    // b\n")
    }

    func testALineTwoSelectionsShareChangesOnce() {
        let text = "abcdef\n"
        XCTAssertEqual(toggle(text, [NSRange(location: 1, length: 1), NSRange(location: 4, length: 1)]), "// abcdef\n")
    }

    func testASelectionEndingAtALineStartDoesNotTakeThatLine() {
        let text = "a\nb\nc\n"
        XCTAssertEqual(toggle(text, [NSRange(location: 0, length: 4)]), "// a\n// b\nc\n")
    }

    func testLineEndingsAreNeverTouched() {
        let text = "a\r\nb\r\nc\r\n"
        let commented = toggle(text, [NSRange(location: 0, length: 6)])
        XCTAssertEqual(commented, "// a\r\n// b\r\nc\r\n")
        XCTAssertEqual(toggle(commented, [NSRange(location: 0, length: 10)]), text)
        XCTAssertFalse(commented.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "no bare LF")
    }

    func testRangeCommentsWrapEachLine() {
        let text = "<p>a</p>\n  <p>b</p>\n"
        let commented = toggle(text, [NSRange(location: 0, length: 19)], .range("<!--", "-->"))
        XCTAssertEqual(commented, "<!-- <p>a</p> -->\n  <!-- <p>b</p> -->\n")
        XCTAssertEqual(toggle(commented, [NSRange(location: 0, length: commented.utf16.count - 1)], .range("<!--", "-->")), text)
    }

    func testAnEmptyLineWithTheCursorIsCommented() {
        XCTAssertEqual(toggle("a\n\nb\n", [NSRange(location: 2, length: 0)]), "a\n// \nb\n")
    }

    func testABlankLineWithRangeMarksIsOneInsertion() {
        XCTAssertEqual(toggle("\n", [NSRange(location: 0, length: 0)], .range("<!--", "-->")), "<!--  -->\n")
        XCTAssertEqual(toggle("  \n", [NSRange(location: 1, length: 0)], .range("/*", "*/")), "  /*  */\n")
        let edits = EditorLineComment.toggle([NSRange(location: 0, length: 0)], in: "\n" as NSString, marks: .range("<!--", "-->"))
        XCTAssertEqual(edits.count, 1, "a single replacement, not two that end up reversed")
    }

    func testABlankLineIsSkippedWhenOthersHaveText() {
        let text = "a\n\nb\n"
        XCTAssertEqual(toggle(text, [NSRange(location: 0, length: 6)], .range("<!--", "-->")), "<!-- a -->\n\n<!-- b -->\n")
        XCTAssertEqual(toggle(text, [NSRange(location: 0, length: 6)]), "// a\n\n// b\n")
    }

    func testANoBreakSpaceIsWhitespaceOnBothSides() {
        // Leading: the mark goes after it. Trailing: the closing mark goes before it.
        XCTAssertEqual(toggle("\u{A0}a\n", [NSRange(location: 0, length: 0)]), "\u{A0}// a\n")
        XCTAssertEqual(toggle("a\u{A0}\n", [NSRange(location: 0, length: 0)], .range("/*", "*/")), "/* a */\u{A0}\n")
    }

    func testNoMarkNoEdits() {
        XCTAssertEqual(EditorLineComment.toggle([NSRange(location: 0, length: 0)], in: "a" as NSString, marks: .line("")), [])
    }
}

final class EditorBracketHighlightTests: XCTestCase {
    func testEightSelectionsAreOutlinedAndNineAreNot() {
        XCTAssertTrue(EditorBracketHighlight.isEnabled(selectionCount: 1))
        XCTAssertTrue(EditorBracketHighlight.isEnabled(selectionCount: 8))
        XCTAssertFalse(EditorBracketHighlight.isEnabled(selectionCount: 9))
    }
}

final class EditorPolishTextTests: XCTestCase {
    func testTheFindNoticeLastsFiveSeconds() {
        let shown = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(EditorFindNotice.isVisible(shownAt: nil, now: shown))
        XCTAssertTrue(EditorFindNotice.isVisible(shownAt: shown, now: shown))
        XCTAssertTrue(EditorFindNotice.isVisible(shownAt: shown, now: shown.addingTimeInterval(4.9)))
        XCTAssertFalse(EditorFindNotice.isVisible(shownAt: shown, now: shown.addingTimeInterval(5)))
    }

    func testTheEndOfAFindNoticeClearsOnlyTheNoticeShownNow() {
        let first = Date(timeIntervalSince1970: 1_000), newer = Date(timeIntervalSince1970: 1_003)
        XCTAssertTrue(EditorFindNotice.ends(first, current: first))
        XCTAssertFalse(EditorFindNotice.ends(first, current: newer), "a newer notice outlives the end of an older one")
        XCTAssertFalse(EditorFindNotice.ends(first, current: nil), "nothing is shown")
        XCTAssertFalse(EditorFindNotice.ends(nil, current: first))
        XCTAssertFalse(EditorFindNotice.ends(nil, current: nil))
    }

    func testTheMatchCountIsAnnounced() {
        XCTAssertEqual(EditorFindAnnouncement.text(forStatus: "1 of 12"), "1 of 12 matches")
        XCTAssertEqual(EditorFindAnnouncement.text(forStatus: "12"), "12 matches")
        XCTAssertEqual(EditorFindAnnouncement.text(forStatus: "No results"), "No matches")
        XCTAssertNil(EditorFindAnnouncement.text(forStatus: ""))
        XCTAssertNil(EditorFindAnnouncement.text(forStatus: "Invalid"))
    }
}
