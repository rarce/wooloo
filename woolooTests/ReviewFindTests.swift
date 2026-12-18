import XCTest
@testable import wooloo

final class ReviewFindTests: XCTestCase {
    private let diff = ParsedDiff("""
    diff --git a/a b/a
    --- a/a
    +++ b/a
    @@ -1,2 +1,2 @@
    -Needle one
    +needle ONE
     two
    diff --git a/b b/b
    --- a/b
    +++ b/b
    @@ -1 +1 @@
    -x
    +a NEEDLE here

    """)

    func testASearchIsCaseInsensitiveByDefaultAndFollowsPatchOrder() {
        let result = ReviewFind.search("needle", in: diff, collapsed: [], caseSensitive: false)
        XCTAssertEqual(result.matches.count, 3)
        XCTAssertEqual(result.matches.first, .hunkLine(diff.files[0].hunks[0].id, ordinal: 0))
        XCTAssertEqual(result.matches.last, .hunkLine(diff.files[1].hunks[0].id, ordinal: 1))
        XCTAssertEqual(ReviewFind.search("needle", in: diff, collapsed: [], caseSensitive: true).matches.count, 1)
    }

    func testCollapsedFilesAreSkippedAndTheBarSaysSo() {
        let result = ReviewFind.search("needle", in: diff, collapsed: [diff.files[1].key], caseSensitive: false)
        XCTAssertEqual(result.matches.count, 2)
        XCTAssertTrue(result.skipsCollapsed, "not counted: that would mean reading them")
        XCTAssertFalse(ReviewFind.search("needle", in: diff, collapsed: [], caseSensitive: false).skipsCollapsed,
                       "unfolding it includes it")
    }

    func testAnEmptyQueryFindsNothing() {
        XCTAssertEqual(ReviewFind.search("", in: diff, collapsed: [], caseSensitive: false), ReviewFindResult())
    }

    func testStepWrapsAroundAndStartsAtTheEnds() {
        XCTAssertNil(ReviewFind.step(from: nil, delta: 1, count: 0))
        XCTAssertEqual(ReviewFind.step(from: nil, delta: 1, count: 3), 0)
        XCTAssertEqual(ReviewFind.step(from: nil, delta: -1, count: 3), 2)
        XCTAssertEqual(ReviewFind.step(from: 2, delta: 1, count: 3), 0)
        XCTAssertEqual(ReviewFind.step(from: 0, delta: -1, count: 3), 2)
    }

    func testTheBarSaysWhereItIsAndWhatItSkipped() {
        let lines = (0..<3).map { DiffLineID.hunkLine(diff.files[0].hunks[0].id, ordinal: $0) }
        var state = ReviewFindState()
        XCTAssertEqual(state.status, "")
        state.query = "x"
        XCTAssertEqual(state.status, "No results")
        state.isLoading = true
        XCTAssertEqual(state.status, "Searching…")
        state.result = ReviewFindResult(matches: lines, skipsCollapsed: true)
        XCTAssertEqual(state.status, "3 results+, Collapsed files are not searched", "more may come while files are read")
        state.isLoading = false
        state.current = 1
        XCTAssertEqual(state.status, "2 of 3, Collapsed files are not searched")
        state.result = ReviewFindResult(matches: [lines[0]])
        state.current = nil
        XCTAssertEqual(state.status, "1 result")
    }

    func testTheCurrentMatchIsKeptWhileItsLineIsStillAMatch() {
        let hunk = diff.files[0].hunks[0].id
        let a = DiffLineID.hunkLine(hunk, ordinal: 0), b = DiffLineID.hunkLine(hunk, ordinal: 1), c = DiffLineID.hunkLine(hunk, ordinal: 2)
        XCTAssertEqual(ReviewFindState.keeping(1, from: [a, b], in: [a, b, c]), 1)
        XCTAssertEqual(ReviewFindState.keeping(1, from: [a, b], in: [b, c]), 0, "an earlier match went away")
        XCTAssertNil(ReviewFindState.keeping(0, from: [a, b], in: [b, c]), "its line no longer matches")
        XCTAssertNil(ReviewFindState.keeping(nil, from: [a], in: [a]))
        XCTAssertNil(ReviewFindState.keeping(5, from: [a], in: [a]))
    }
}
