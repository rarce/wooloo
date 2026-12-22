import XCTest
@testable import wooloo

final class ReviewAnnouncementTests: XCTestCase {
    private let diff = ParsedDiff("""
    diff --git a/a.txt b/a.txt
    --- a/a.txt
    +++ b/a.txt
    @@ -1,2 +1,2 @@
    -one
    +ONE
     two
    @@ -9,3 +9,3 @@
     nine
    -ten
    +TEN
     eleven

    """)

    func testAHunkIsNamedByItsPlaceInTheFile() {
        let hunk = diff.files[0].hunks[1].id
        XCTAssertEqual(ReviewAnnouncement.success(.discard, target: .hunk(hunk), in: diff),
                       "Discarded hunk 2 of 2 in a.txt; ⌘Z to undo")
    }

    func testAllTheChangedLinesOfAHunkAreThatHunk() {
        let hunk = diff.files[0].hunks[0]
        let range = DiffNavigation.changedRange(of: hunk)!
        XCTAssertEqual(ReviewAnnouncement.success(.stage, target: .lines([range.first, range.last]), in: diff),
                       "Staged hunk 1 of 2 in a.txt; ⌘Z to undo")
    }

    func testSomeLinesAreCounted() {
        let hunk = diff.files[1 - 1].hunks[1]
        let one = DiffLineID.hunkLine(hunk.id, ordinal: 1)
        XCTAssertEqual(ReviewAnnouncement.success(.unstage, target: .lines([one]), in: diff),
                       "Unstaged 1 line in a.txt; ⌘Z to undo")
    }

    func testAFileIsNamedByItsPath() {
        XCTAssertEqual(ReviewAnnouncement.success(.stage, target: .file(diff.files[0].key), in: diff), "Staged a.txt; ⌘Z to undo")
    }
}
