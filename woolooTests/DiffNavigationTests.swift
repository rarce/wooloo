import XCTest
@testable import wooloo

final class DiffNavigationTests: XCTestCase {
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

    private var diff: ParsedDiff { ParsedDiff(patch) }

    private func hunk(_ file: Int, _ index: Int) -> DiffHunkID { diff.files[file].hunks[index].id }

    func testChangesAreTheHunksWithChangedLinesInPatchOrder() {
        XCTAssertEqual(DiffNavigation.changes(in: diff), [hunk(0, 0), hunk(0, 1), hunk(1, 0)])
    }

    func testNextAndPreviousChangeCrossFilesAndStopAtTheEnds() {
        let d = diff
        XCTAssertEqual(DiffNavigation.change(from: hunk(0, 1), forward: true, in: d), hunk(1, 0), "into the next file")
        XCTAssertEqual(DiffNavigation.change(from: hunk(1, 0), forward: false, in: d), hunk(0, 1))
        XCTAssertNil(DiffNavigation.change(from: hunk(1, 0), forward: true, in: d), "at the end")
        XCTAssertNil(DiffNavigation.change(from: hunk(0, 0), forward: false, in: d))
        XCTAssertEqual(DiffNavigation.change(from: nil, forward: true, in: d), hunk(0, 0), "no origin: the first")
        XCTAssertEqual(DiffNavigation.change(from: nil, forward: false, in: d), hunk(1, 0), "no origin backwards: the last")
    }

    func testNextAndPreviousFileSelectTheFirstChangeOfTheNeighbour() {
        let d = diff
        XCTAssertEqual(DiffNavigation.file(from: d.files[0].key, forward: true, in: d), hunk(1, 0))
        XCTAssertEqual(DiffNavigation.file(from: d.files[1].key, forward: false, in: d), hunk(0, 0))
        XCTAssertNil(DiffNavigation.file(from: d.files[1].key, forward: true, in: d))
        XCTAssertNil(DiffNavigation.file(from: d.files[0].key, forward: false, in: d))
    }

    func testPreviousFileFromInsideAFileGoesToItsFirstChangeBeforeThePreviousFile() {
        let d = diff
        XCTAssertEqual(DiffNavigation.file(from: d.files[0].key, forward: false, in: d, selected: hunk(0, 1)), hunk(0, 0),
                       "the start of this file")
        XCTAssertNil(DiffNavigation.file(from: d.files[0].key, forward: false, in: d, selected: hunk(0, 0)),
                     "at the first change of the first file there is no previous one")
        XCTAssertEqual(DiffNavigation.file(from: d.files[1].key, forward: false, in: d, selected: hunk(1, 0)), hunk(0, 0),
                       "at a file's first change it goes to the previous file")
        XCTAssertEqual(DiffNavigation.file(from: d.files[0].key, forward: true, in: d, selected: hunk(0, 1)), hunk(1, 0),
                       "forwards is unchanged")
    }

    func testAHunkSelectionRunsFromItsFirstToItsLastChangedLine() throws {
        let d = diff
        let selection = try XCTUnwrap(DiffNavigation.selection(of: hunk(0, 1), in: d))
        XCTAssertEqual(selection.anchor, .hunkLine(hunk(0, 1), ordinal: 1), "the context line before is not part of it")
        XCTAssertEqual(selection.head, .hunkLine(hunk(0, 1), ordinal: 2))
        // As a selection it covers exactly the hunk's changed lines for the action's purposes.
        var model = DiffSelection()
        model.click(selection.anchor)
        model.extend(to: selection.head)
        XCTAssertEqual(model.selectedLines(in: DiffLineIndex(d)).count, 2)
    }

    func testAHunkOfContextOnlyIsNotAChange() {
        let context = ParsedDiff("""
        diff --git a/c b/c
        --- a/c
        +++ b/c
        @@ -1,2 +1,2 @@
         same
         same

        """)
        XCTAssertEqual(DiffNavigation.changes(in: context), [])
    }
}
