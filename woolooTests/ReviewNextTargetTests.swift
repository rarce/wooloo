import XCTest
@testable import wooloo

final class ReviewNextTargetTests: XCTestCase {
    private func hunk(_ name: String, _ occurrence: Int) -> DiffHunkID {
        DiffHunkID(file: DiffFileKey(old: Data(name.utf8), new: Data(name.utf8)), hash: 1, occurrence: occurrence)
    }

    private func loaded(_ name: String, _ count: Int) -> ReviewNextFile {
        ReviewNextFile(path: name, patch: .loaded((0..<count).map { hunk(name, $0) }))
    }

    func testAFileWithThreeHunksSelectsTheNewFirstOneAfterStagingTheFirst() {
        // The first of three hunks was staged: the file's patch, read again, has two.
        let pending = ReviewPendingNext(path: "a", fileIndex: 0, hunkIndex: 0)
        XCTAssertEqual(ReviewNextTarget.resolve(pending, in: [loaded("a", 2), loaded("b", 1)]), .hunk(hunk("a", 0)))
    }

    func testItWaitsWhileTheTouchedFilesPatchIsBeingReadAgain() {
        let pending = ReviewPendingNext(path: "a", fileIndex: 0, hunkIndex: 0)
        let files = [ReviewNextFile(path: "a", patch: .pending), loaded("b", 1)]
        XCTAssertEqual(ReviewNextTarget.resolve(pending, in: files), .wait,
                       "at the release of the busy state the file has no hunks: do not jump to b")
    }

    func testAFileWithFewerHunksGivesItsLast() {
        let pending = ReviewPendingNext(path: "a", fileIndex: 0, hunkIndex: 2)
        XCTAssertEqual(ReviewNextTarget.resolve(pending, in: [loaded("a", 2)]), .hunk(hunk("a", 1)))
    }

    func testAFileThatLeftTheListGivesTheFileNowAtItsPlace() {
        // `a` was fully staged and left; `b` is now first.
        let pending = ReviewPendingNext(path: "a", fileIndex: 0, hunkIndex: 0)
        XCTAssertEqual(ReviewNextTarget.resolve(pending, in: [loaded("b", 2), loaded("c", 1)]), .hunk(hunk("b", 0)))
    }

    func testAFileWithNothingLeftGivesTheNextAfterIt() {
        let pending = ReviewPendingNext(path: "a", fileIndex: 0, hunkIndex: 0)
        let files = [ReviewNextFile(path: "a", patch: .loaded([])), loaded("b", 1)]
        XCTAssertEqual(ReviewNextTarget.resolve(pending, in: files), .hunk(hunk("b", 0)))
    }

    func testTheNextFileWithoutItsPatchIsSelectedByItsHeader() {
        let pending = ReviewPendingNext(path: "a", fileIndex: 0, hunkIndex: 0)
        let files = [loaded("b", 0), ReviewNextFile(path: "c", patch: .pending)]
        XCTAssertEqual(ReviewNextTarget.resolve(pending, in: files), .file("c"))
    }

    func testFilesWithoutHunksAreSkippedAndTheEndGivesNothing() {
        let pending = ReviewPendingNext(path: "z", fileIndex: 1, hunkIndex: 0)
        let files = [loaded("a", 1), ReviewNextFile(path: "bin", patch: .none)]
        XCTAssertEqual(ReviewNextTarget.resolve(pending, in: files), .none, "z is gone and nothing follows its place")
        XCTAssertEqual(ReviewNextTarget.resolve(ReviewPendingNext(path: "z", fileIndex: 9, hunkIndex: 0), in: files), .none)
    }
}
