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

extension ReviewCommandTests {
    /// The table of design 1 of #394, key by key: a change of a key is a change of that document.
    func testTheShortcutTableIsTheOneInTheDesign() {
        let table: [ReviewCommand: ReviewKey] = [
            .openReviewChanges: ReviewKey(.character("r"), [.command, .shift]),
            .nextChange: ReviewKey(.down, [.control, .command]),
            .previousChange: ReviewKey(.up, [.control, .command]),
            .nextFile: ReviewKey(.down, [.control, .command, .shift]),
            .previousFile: ReviewKey(.up, [.control, .command, .shift]),
            .stageAndNext: ReviewKey(.character("y"), [.command]),
            .unstageAndNext: ReviewKey(.character("y"), [.command, .shift]),
            .discard: ReviewKey(.delete, [.command]),
            .markViewedAndNextFile: ReviewKey(.character("v"), [.option, .command]),
            .addNote: ReviewKey(.character("n"), [.option, .command]),
            .expandContext: ReviewKey(.right, [.control, .command]),
            .collapseContext: ReviewKey(.left, [.control, .command]),
            .find: ReviewKey(.character("f"), [.command])
        ]
        for command in ReviewCommand.allCases { XCTAssertEqual(command.shortcut, table[command], "\(command)") }
    }

    func testNoReviewKeyIsShared() {
        let keys = ReviewCommand.allCases.compactMap(\.shortcut)
        XCTAssertEqual(Set(keys).count, keys.count)
    }

    func testNoKeyUsesControlAndOptionTogether() {
        // ⌃⌥ is VoiceOver's modifier.
        for command in ReviewCommand.allCases {
            guard let key = command.shortcut else { continue }
            XCTAssertFalse(key.modifiers.isSuperset(of: [.control, .option]), "\(command)")
        }
    }

    func testOnlyFindDoesNotNeedTheTablesKeyboard() {
        // Among the commands of a review view; Open Review Changes has a key too and needs no view at all (#415).
        XCTAssertEqual(ReviewCommand.allCases.filter { $0.requirement == .reviewView && $0.shortcut != nil && !$0.needsTableKeyboard }, [.find])
        XCTAssertNotNil(ReviewCommand.openReviewChanges.shortcut)
        XCTAssertFalse(ReviewCommand.openReviewChanges.needsTableKeyboard)
        XCTAssertFalse(ReviewCommand.reviewWorktree.needsTableKeyboard)
        XCTAssertFalse(ReviewCommand.scopeStaged.needsTableKeyboard)
    }

    /// 3.7 of #394: Add Note is declared and keyed now, and stays off until the notes of #393 are in the review
    /// (`ReviewNoteCommandTests` turns it on with that merge).
    func testAddNoteIsDeclaredWithItsKeyInTheNotesGroup() {
        XCTAssertEqual(ReviewCommand.addNote.shortcut, ReviewKey(.character("n"), [.option, .command]))
        XCTAssertEqual(ReviewCommand.addNote.group, .notes)
        XCTAssertTrue(ReviewCommand.addNote.needsTableKeyboard)
        XCTAssertEqual(ReviewCommand.addNote.title, "Add Note…")
    }
}
