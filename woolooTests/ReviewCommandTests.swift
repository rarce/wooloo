import XCTest
@testable import wooloo

final class ReviewCommandTests: XCTestCase {
    func testEveryCommandHasATitleAGroupAndAUniqueAction() {
        let all = ReviewCommand.allCases
        XCTAssertEqual(Set(all.map(\.rawValue)).count, all.count)
        XCTAssertTrue(all.allSatisfy { !$0.title.isEmpty })
        XCTAssertEqual(all.count, ReviewCommand.Group.allCases.flatMap { ReviewCommand.commands(in: $0) }.count)
        for command in all { XCTAssertEqual(ReviewCommand(action: command.rawValue), command) }
        XCTAssertNil(ReviewCommand(action: "nope"))
    }

    func testOnlyTheTwoOpeningCommandsDoNotNeedAReviewView() {
        XCTAssertEqual(ReviewCommand.allCases.filter { $0.requirement == .openReview }, [.openReviewChanges, .reviewWorktree])
        XCTAssertTrue(ReviewCommand.allCases.filter { $0.group != .opening }.allSatisfy { $0.requirement == .reviewView })
    }
}
