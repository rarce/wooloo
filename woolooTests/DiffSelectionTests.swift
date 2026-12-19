import XCTest
@testable import wooloo

final class DiffSelectionTests: XCTestCase {
    private let patch = """
    diff --git a/a b/a
    --- a/a
    +++ b/a
    @@ -1,2 +1,2 @@
    -one
    +ONE
     two
    @@ -9,2 +9,2 @@
     nine
    -ten
    +TEN
    diff --git a/b b/b
    --- a/b
    +++ b/b
    @@ -1 +1 @@
    -x
    +y

    """

    private func line(_ diff: ParsedDiff, file: Int, hunk: Int, _ ordinal: Int) -> DiffLineID {
        .hunkLine(diff.files[file].hunks[hunk].id, ordinal: ordinal)
    }

    func testClickAndShiftClickSelectARangeInPatchOrder() {
        let diff = ParsedDiff(patch)
        let index = DiffLineIndex(diff)
        var selection = DiffSelection()
        selection.click(line(diff, file: 0, hunk: 0, 1))
        XCTAssertTrue(selection.extend(to: line(diff, file: 0, hunk: 1, 1)))
        XCTAssertEqual(selection.selectedLines(in: index).count, 4)
        XCTAssertEqual(selection.touchedHunks(in: index).count, 2)
        // Backwards gives the same lines.
        var backwards = DiffSelection()
        backwards.click(line(diff, file: 0, hunk: 1, 1))
        backwards.extend(to: line(diff, file: 0, hunk: 0, 1))
        XCTAssertEqual(backwards.selectedLines(in: index), selection.selectedLines(in: index))
    }

    func testSelectionDoesNotCrossFiles() {
        let diff = ParsedDiff(patch)
        var selection = DiffSelection()
        selection.click(line(diff, file: 0, hunk: 0, 0))
        XCTAssertFalse(selection.extend(to: line(diff, file: 1, hunk: 0, 0)))
        XCTAssertEqual(selection.selectedLines(in: DiffLineIndex(diff)).count, 1)
    }

    func testRevealedContextCannotBeSelected() {
        var selection = DiffSelection()
        selection.click(.revealed(ParsedDiff(patch).files[0].key, old: 3, new: 3))
        XCTAssertTrue(selection.isEmpty)
    }

    func testArrowKeysMoveAndExtend() {
        let diff = ParsedDiff(patch)
        let index = DiffLineIndex(diff)
        var selection = DiffSelection()
        XCTAssertTrue(selection.move(by: 1, extending: false, in: index))
        XCTAssertEqual(selection.selectedLines(in: index), [line(diff, file: 0, hunk: 0, 0)])
        selection.move(by: 2, extending: true, in: index)
        XCTAssertEqual(selection.selectedLines(in: index).count, 3)
        selection.move(by: 1, extending: false, in: index)
        XCTAssertEqual(selection.selectedLines(in: index).count, 1)
    }

    func testSplitSidesPickTheRightLine() {
        let diff = ParsedDiff(patch)
        let rows = DiffRows.build(diff, mode: .split)
        let change = rows.first { if case .pair(let old, let new) = $0.id.kind { old != new } else { false } }!
        XCTAssertEqual(DiffSelection.line(in: change, side: .old), line(diff, file: 0, hunk: 0, 0))
        XCTAssertEqual(DiffSelection.line(in: change, side: .new), line(diff, file: 0, hunk: 0, 1))
    }

    func testSelectionFollowsLinesAcrossARefresh() {
        let old = ParsedDiff(patch)
        var selection = DiffSelection()
        selection.click(line(old, file: 0, hunk: 1, 1))
        selection.extend(to: line(old, file: 0, hunk: 1, 2))
        // The first hunk gained a line, so the second hunk's numbers moved.
        let new = ParsedDiff(patch.replacingOccurrences(of: "@@ -9,2 +9,2 @@", with: "@@ -10,2 +10,2 @@"))
        let remapped = selection.remapped(from: old, to: new)
        XCTAssertEqual(remapped.selectedLines(in: DiffLineIndex(new)), [line(new, file: 0, hunk: 1, 1), line(new, file: 0, hunk: 1, 2)])
        // A selection whose lines are gone becomes empty.
        let gone = ParsedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-q\n+r\n")
        XCTAssertTrue(selection.remapped(from: old, to: gone).isEmpty)
    }
}
