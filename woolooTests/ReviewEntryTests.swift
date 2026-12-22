import XCTest
@testable import wooloo

final class ReviewEntryTests: XCTestCase {
    func testTheFirstReasonThatAppliesWins() {
        XCTAssertEqual(ReviewEntry.availability(hasGit: true, changeCount: 3, canOpen: true), .available)
        XCTAssertEqual(ReviewEntry.availability(hasGit: true, changeCount: 0, canOpen: true).reason, "No changes to review")
        XCTAssertEqual(ReviewEntry.availability(hasGit: false, changeCount: 0, canOpen: true).reason, "Not a Git repository")
        XCTAssertEqual(ReviewEntry.availability(hasGit: false, changeCount: 3, canOpen: true).reason, "Not a Git repository")
        XCTAssertEqual(ReviewEntry.availability(hasGit: false, changeCount: 0, canOpen: false).reason,
                       "Review is not available in this window right now")
        XCTAssertNil(ReviewEntry.availability(hasGit: true, changeCount: 1, canOpen: true).reason)
        XCTAssertTrue(ReviewEntry.availability(hasGit: true, changeCount: 1, canOpen: true).isAvailable)
        XCTAssertFalse(ReviewEntry.availability(hasGit: true, changeCount: 0, canOpen: true).isAvailable)
    }

    func testAStagedOnlyFileSwitchesAnUnstagedReviewToStaged() {
        let staged = ReviewEntry.Target(path: "a.txt", stagedOnly: true)
        let unstaged = ReviewEntry.Target(path: "a.txt", stagedOnly: false)
        XCTAssertEqual(ReviewEntry.scope(for: staged, current: .unstaged), .staged)
        XCTAssertNil(ReviewEntry.scope(for: staged, current: .staged))
        XCTAssertEqual(ReviewEntry.scope(for: unstaged, current: .staged), .unstaged)
        XCTAssertNil(ReviewEntry.scope(for: unstaged, current: .unstaged))
        for scope in [ReviewScope.all, .branch] {
            XCTAssertNil(ReviewEntry.scope(for: staged, current: scope), "\(scope) holds both")
            XCTAssertNil(ReviewEntry.scope(for: unstaged, current: scope), "\(scope) holds both")
        }
    }

    func testAClickAndSpaceKeepThePreviewAndADoubleClickAndOpenGoToTheReview() {
        XCTAssertEqual(ReviewEntry.opening(preview: true), .previewDiff)
        XCTAssertEqual(ReviewEntry.opening(preview: false), .review)
    }

    func testARevealWaitsUntilACompleteListingLacksItsPath() {
        XCTAssertEqual(ReviewEntry.settleReveal(path: "a.txt", listed: nil), .keep, "no complete listing yet")
        XCTAssertEqual(ReviewEntry.settleReveal(path: "a.txt", listed: ["a.txt", "b.txt"]), .keep)
        XCTAssertEqual(ReviewEntry.settleReveal(path: "a.txt", listed: ["b.txt"]), .drop)
        XCTAssertEqual(ReviewEntry.settleReveal(path: "a.txt", listed: []), .drop)
    }

    func testTheMessageNamesTheFileAndTheScope() {
        XCTAssertEqual(ReviewEntry.missingMessage(path: "src/a.txt", scope: .staged), "src/a.txt has no changes in Staged")
        XCTAssertEqual(ReviewEntry.missingMessage(path: "a.txt", scope: .unstaged), "a.txt has no changes in Unstaged")
    }
}
