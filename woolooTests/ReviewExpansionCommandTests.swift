import XCTest
@testable import wooloo

/// Expand Context and Collapse Context from the keyboard (3.6 of #394): one step below the selected hunk, and
/// folding every reveal of the selected file.
final class ReviewExpansionCommandTests: XCTestCase {
    /// A file of 100 lines with one changed line at each of `changes`, each hunk two lines of context either side.
    private func diff(changes: [Int], file: String = "a.txt") -> ParsedDiff {
        var patch = "diff --git a/\(file) b/\(file)\n--- a/\(file)\n+++ b/\(file)\n"
        for line in changes {
            patch += "@@ -\(line - 2),5 +\(line - 2),5 @@\n"
            patch += " line \(line - 2)\n line \(line - 1)\n-line \(line)\n+LINE \(line)\n line \(line + 1)\n line \(line + 2)\n"
        }
        var parsed = ParsedDiff(patch)
        parsed.files[0].newLines = (1...100).map { n in changes.contains(n) ? "LINE \(n)" : "line \(n)" }
        return parsed
    }

    func testExpandRevealsOneStepBelowTheSelectedHunkAndFindsTheNextGapAfterwards() throws {
        let d = diff(changes: [5, 60])
        var expansion = DiffExpansion()
        let first = d.files[0].hunks[0].id
        let gap = try XCTUnwrap(expansion.gapAfter(first, in: d)).gap
        XCTAssertEqual(gap.size, 50)
        XCTAssertTrue(expansion.expandAfter(first, in: d))
        XCTAssertEqual(expansion.hidden(in: gap), 30, "one step of twenty lines")
        XCTAssertTrue(expansion.expandAfter(first, in: d))
        XCTAssertTrue(expansion.expandAfter(first, in: d))
        XCTAssertEqual(expansion.hidden(in: gap), 0)
        XCTAssertNil(expansion.gapAfter(first, in: d), "nothing hidden there any more")
        XCTAssertFalse(expansion.expandAfter(first, in: d), "so Expand Context is unavailable")
    }

    func testTheLastHunkExpandsTheTrailingGap() throws {
        let d = diff(changes: [5, 60])
        var expansion = DiffExpansion()
        let last = d.files[0].hunks[1].id
        let trailing = try XCTUnwrap(expansion.gapAfter(last, in: d))
        XCTAssertNil(trailing.gap.key.before, "the gap after the last hunk has no hunk after it")
        XCTAssertTrue(expansion.expandAfter(last, in: d))
        XCTAssertLessThan(expansion.hidden(in: trailing.gap), trailing.gap.size)
    }

    func testAFileWhoseLinesAreNotLoadedHasNothingToExpand() {
        var d = diff(changes: [5, 60])
        d.files[0].newLines = nil
        var expansion = DiffExpansion()
        XCTAssertNil(expansion.gapAfter(d.files[0].hunks[0].id, in: d))
        XCTAssertFalse(expansion.expandAfter(d.files[0].hunks[0].id, in: d))
    }

    func testCollapseFoldsEveryRevealOfTheSelectedFileAndOnlyThatFile() {
        let a = diff(changes: [5, 60], file: "a.txt")
        let b = diff(changes: [5, 60], file: "b.txt")
        var expansion = DiffExpansion()
        XCTAssertFalse(expansion.hasReveals(in: a.files[0].key))
        XCTAssertFalse(expansion.collapseReveals(in: a.files[0].key), "nothing to fold: Collapse Context is unavailable")
        XCTAssertTrue(expansion.expandAfter(a.files[0].hunks[0].id, in: a))
        XCTAssertTrue(expansion.expandAfter(a.files[0].hunks[1].id, in: a))
        XCTAssertTrue(expansion.expandAfter(b.files[0].hunks[0].id, in: b))
        XCTAssertTrue(expansion.hasReveals(in: a.files[0].key))
        XCTAssertTrue(expansion.collapseReveals(in: a.files[0].key))
        XCTAssertFalse(expansion.hasReveals(in: a.files[0].key))
        XCTAssertTrue(expansion.hasReveals(in: b.files[0].key), "the other file keeps its reveals")
        XCTAssertNotNil(expansion.gapAfter(a.files[0].hunks[0].id, in: a), "folded: the gap is hidden again")
    }

    func testAnUnknownHunkHasNoGap() {
        let d = diff(changes: [5])
        let other = diff(changes: [5], file: "z.txt")
        XCTAssertNil(DiffExpansion().gapAfter(other.files[0].hunks[0].id, in: d))
    }
}
