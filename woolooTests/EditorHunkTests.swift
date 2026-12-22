import XCTest
import CodeEditSourceEditor
import CoreGraphics
@testable import wooloo

final class EditorHunkTests: XCTestCase {
    private func hunks(_ text: String, head: String? = nil, index: String?) -> [EditorHunk] {
        EditorHunk.hunks(text: text, head: head ?? index, index: index)
    }

    private func hunk(_ newLine: Int, _ newCount: Int, _ oldLine: Int, _ oldCount: Int,
                      _ base: EditorHunk.Base = .index) -> EditorHunk {
        EditorHunk(newLine: newLine, newCount: newCount, oldLine: oldLine, oldCount: oldCount, base: base)
    }

    func testAnAdditionHasNoOldLines() {
        XCTAssertEqual(hunks("a\nx\nb\n", index: "a\nb\n"), [hunk(1, 1, 1, 0)])
        XCTAssertTrue(hunks("a\nx\nb\n", index: "a\nb\n")[0].isAddition)
    }

    func testADeletionHasNoNewLines() {
        let found = hunks("a\nb\n", index: "a\nx\nb\n")
        XCTAssertEqual(found, [hunk(1, 0, 1, 1)])
        XCTAssertTrue(found[0].isDeletion)
    }

    func testAModificationHasBothSides() {
        XCTAssertEqual(hunks("a\nB\nB2\nc\n", index: "a\nb\nc\n"), [hunk(1, 2, 1, 1)])
    }

    func testSeveralHunksAreSortedByLineAndKeepTheirOldPositions() {
        XCTAssertEqual(hunks("a\nb\nc\nd\ne\nf\n", index: "a\nB\nc\nd\ne\nF\nG\n"),
                       [hunk(1, 1, 1, 1), hunk(5, 1, 5, 2)])
    }

    func testAStagedChangeHasHeadAsItsBase() {
        let found = EditorHunk.hunks(text: "a\nB\n", head: "a\nb\n", index: "a\nB\n")
        XCTAssertEqual(found, [hunk(1, 1, 1, 1, .head)])
        XCTAssertTrue(found[0].isStaged)
    }

    func testAStagedHunkAndAnUnstagedOneApartAreBothListed() {
        let found = EditorHunk.hunks(text: "a\nB\nc\nD\n", head: "a\nb\nc\nd\n", index: "a\nB\nc\nd\n")
        XCTAssertEqual(found, [hunk(1, 1, 1, 1, .head), hunk(3, 1, 3, 1, .index)])
    }

    func testAStagedHunkThatAnUnstagedOneTouchesIsReplacedByIt() {
        let found = EditorHunk.hunks(text: "a\nBB\n", head: "a\nb\n", index: "a\nB\n")
        XCTAssertEqual(found, [hunk(1, 1, 1, 1, .index)])
        // The gutter still draws one bar for it.
        XCTAssertEqual(EditorLineChanges.changes(text: "a\nBB\n", head: "a\nb\n", index: "a\nB\n").map(\.line), [1])
    }

    func testAStagedHunkThatAnUnstagedOneTouchesOnlyInPartIsReplacedByIt() {
        // HEAD changed lines 2-5 (staged); the editor then changed line 5 again.
        let head = "a\nb\nc\nd\ne\nf\n"
        let index = "a\nB\nC\nD\nE\nf\n"
        let text = "a\nB\nC\nD\nEE\nf\n"
        let found = EditorHunk.hunks(text: text, head: head, index: index)
        XCTAssertEqual(found, [hunk(4, 1, 4, 1, .index)], "Lines 2-4 are no longer in the list")
        // The gutter draws the whole HEAD hunk, once, as unstaged.
        let bars = EditorLineChanges.changes(text: text, head: head, index: index)
        XCTAssertEqual(bars.map(\.line), [1])
        XCTAssertEqual(bars.map(\.count), [4])
        XCTAssertEqual(bars.map(\.isStaged), [false])
    }

    func testTheBarsAndTheHunksComeFromTheSameAnalysis() {
        let head = "a\nb\nc\nd\n", index = "a\nB\nc\nd\n", text = "a\nB\nc\nD\nnew\n"
        let both = EditorLineChanges.analyse(text: text, head: head, index: index)
        XCTAssertEqual(both.changes, EditorLineChanges.changes(text: text, head: head, index: index))
        XCTAssertEqual(both.hunks, EditorHunk.hunks(text: text, head: head, index: index))
        XCTAssertEqual(both.changes.map(\.isStaged), [true, false])
    }

    func testAFileNewInTheIndexIsStagedAgainstNothing() {
        XCTAssertEqual(EditorHunk.hunks(text: "x\n", head: nil, index: "x\n"), [hunk(0, 1, 0, 0, .head)])
    }

    func testNoIndexVersionMeansNoHunks() {
        XCTAssertEqual(EditorHunk.hunks(text: "x\n", head: "x\n", index: nil), [])
    }

    func testNothingChangedHasNoHunks() {
        XCTAssertEqual(hunks("a\nb\n", index: "a\nb\n"), [])
    }

    func testCarriageReturnsStayOnTheirLines() {
        XCTAssertEqual(hunks("a\r\nB\r\n", index: "a\r\nb\r\n"), [hunk(1, 1, 1, 1)])
        // The same words with other line endings differ on every line.
        XCTAssertEqual(hunks("a\nb\n", index: "a\r\nb\r\n"), [hunk(0, 2, 0, 2)])
    }

    func testLinesAreSplitAtLFOnly() {
        // "\r\n" is one Character in Swift and not "\n": splitting the String would make a CRLF file one line.
        XCTAssertEqual(EditorLineChanges.lines(of: "a\r\nb\r\n").map(String.init), ["a\r", "b\r", ""])
        XCTAssertEqual(EditorLineChanges.lines(of: "a\u{2028}b\rc\n").map(String.init), ["a\u{2028}b\rc", ""])
        XCTAssertEqual(EditorLineChanges.lines(of: "").map(String.init), [""])
    }

    func testAMissingFinalNewlineIsTheLastLine() {
        // "a\nb" has two lines; "a\nb\n" has a third, empty one.
        XCTAssertEqual(hunks("a\nb\n", index: "a\nb"), [hunk(2, 1, 2, 0)])
        XCTAssertEqual(hunks("a\nb", index: "a\nb\n"), [hunk(2, 0, 2, 1)])
    }

    func testTheGutterAndTheHunksAgreeOnWhereTheChangesAre() {
        let pairs = [("a\nx\nb\n", "a\nb\n"), ("a\nb\n", "a\nx\nb\n"), ("a\nB\nc\n", "a\nb\nc\n"),
                     ("a\r\nb\n", "a\nb\n"), ("", "a\n"), ("a\n", "")]
        for (text, index) in pairs {
            let bars = EditorLineChanges.hunks(from: index, to: text)
            let spans = EditorLineChanges.spans(from: index, to: text, base: .index)
            XCTAssertEqual(bars.map(\.line), spans.map(\.newLine), "\(text.debugDescription) / \(index.debugDescription)")
            XCTAssertEqual(bars.map(\.count), spans.map(\.newCount))
        }
    }

    func testAnEditorHunkIsFoundFromADrawnChange() {
        let list = [hunk(1, 2, 1, 1), hunk(6, 0, 5, 1, .head)]
        XCTAssertEqual(EditorHunk.hunk(touching: 2, count: 1, in: list), list[0])
        XCTAssertEqual(EditorHunk.hunk(touching: 6, count: 0, in: list), list[1], "A deletion's edge is its line")
        XCTAssertNil(EditorHunk.hunk(touching: 4, count: 1, in: list))
    }

    func testPublishingOnlyHappensWhenTheResultDiffers() {
        let a = EditorLineChanges.changes(text: "a\nx\n", head: "a\n", index: "a\n")
        let hunksA = EditorHunk.hunks(text: "a\nx\n", head: "a\n", index: "a\n")
        XCTAssertFalse(EditorLineChangeCoordinator.differs(a, a, hunksA, hunksA))
        XCTAssertTrue(EditorLineChangeCoordinator.differs(a, [], hunksA, hunksA))
        XCTAssertTrue(EditorLineChangeCoordinator.differs(a, a, hunksA, []))
    }
}

final class EditorGeometryTests: XCTestCase {
    /// Five lines, 20 pt each.
    private let frame: (Int) -> (y: CGFloat, height: CGFloat)? = { $0 >= 0 && $0 < 5 ? (CGFloat($0) * 20, 20) : nil }

    private func span(_ line: Int, _ count: Int, lines: Int = 5) -> (top: CGFloat, bottom: CGFloat)? {
        EditorHunkGeometry.span(line: line, count: count, lineCount: lines, frame: frame)
    }

    func testALineAndSeveralLines() {
        XCTAssertEqual(span(1, 1)?.top, 20)
        XCTAssertEqual(span(1, 1)?.bottom, 40)
        XCTAssertEqual(span(1, 3)?.top, 20)
        XCTAssertEqual(span(1, 3)?.bottom, 80)
    }

    func testTheLastLineIsClampedToTheText() {
        XCTAssertEqual(span(4, 3)?.bottom, 100)
        XCTAssertEqual(span(9, 1)?.top, 80, "A line past the text is the last one")
    }

    func testADeletionIsAnEdge() {
        XCTAssertEqual(span(2, 0)?.top, 40)
        XCTAssertEqual(span(2, 0)?.bottom, 40)
    }

    func testADeletionAtTheEndIsTheLastLinesBottomEdge() {
        XCTAssertEqual(span(5, 0)?.top, 100)
        XCTAssertEqual(span(7, 0)?.bottom, 100)
    }

    func testNoLinesOrAMissingFrameHasNoSpan() {
        XCTAssertNil(span(0, 1, lines: 0))
        XCTAssertNil(span(0, 0, lines: 0))
        XCTAssertNil(EditorHunkGeometry.span(line: 1, count: 1, lineCount: 5, frame: { _ in nil }))
    }
}

final class EditorGutterHitTests: XCTestCase {
    private let frame: (Int) -> (y: CGFloat, height: CGFloat)? = { $0 >= 0 && $0 < 5 ? (CGFloat($0) * 20, 20) : nil }
    private func hit(_ x: CGFloat, _ y: CGFloat, _ bars: [(line: Int, count: Int)]) -> Int? {
        EditorGutterHit.index(atX: x, y: y, bars: bars, lineSpan: { line, count in
            EditorHunkGeometry.span(line: line, count: count, lineCount: 5, frame: frame)
        })
    }

    func testABarIsHitAlongItsLines() {
        let bars = [(line: 1, count: 2)]
        XCTAssertEqual(hit(5, 20, bars), 0, "Its top is in")
        XCTAssertEqual(hit(5, 59.9, bars), 0)
        XCTAssertNil(hit(5, 60, bars), "Its bottom is out")
        XCTAssertNil(hit(5, 19.9, bars))
    }

    func testOnlyTheLeadingStripCounts() {
        let bars = [(line: 1, count: 2)]
        XCTAssertEqual(hit(0, 30, bars), 0)
        XCTAssertEqual(hit(11.9, 30, bars), 0)
        XCTAssertNil(hit(12, 30, bars), "The line numbers are not a target")
        XCTAssertNil(hit(-1, 30, bars))
    }

    func testAdjacentBarsDoNotBothMatch() {
        let bars = [(line: 0, count: 1), (line: 1, count: 1)]
        XCTAssertEqual(hit(2, 20, bars), 1)
        XCTAssertEqual(hit(2, 19.9, bars), 0)
    }

    func testADeletionIsHitWithinTheWedgesReach() {
        let bars = [(line: 3, count: 0)]  // its edge is at y = 60
        XCTAssertEqual(hit(2, 60, bars), 0)
        XCTAssertEqual(hit(2, 54, bars), 0)
        XCTAssertEqual(hit(2, 66, bars), 0)
        XCTAssertNil(hit(2, 53.9, bars))
        XCTAssertNil(hit(2, 66.1, bars))
    }

    func testABarWinsOverADeletionsReach() {
        let bars = [(line: 1, count: 2), (line: 3, count: 0)]  // the bar ends at 60, where the wedge is
        XCTAssertEqual(hit(2, 58, bars), 0)
        XCTAssertEqual(hit(2, 62, bars), 1)
    }

    func testTheNearestDeletionWins() {
        let spans: [Int: CGFloat] = [0: 60, 1: 66]
        let found = EditorGutterHit.index(atX: 2, y: 64, bars: [(line: 0, count: 0), (line: 1, count: 0)],
                                          lineSpan: { line, _ in spans[line].map { ($0, $0) } })
        XCTAssertEqual(found, 1)
    }

    func testNoBarsNoHit() {
        XCTAssertNil(hit(2, 30, []))
    }
}
