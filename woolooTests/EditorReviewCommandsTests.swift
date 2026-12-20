import XCTest
@testable import wooloo

/// The editor's one registration on the review target serves all three of its commands at once (#448, #445).
@MainActor
final class EditorReviewCommandsTests: XCTestCase {
    private func table(keyboard: Bool = true, changes: Int = 3, log: @escaping (String) -> Void = { _ in }) -> EditorReviewCommands {
        let walks = { EditorChangeWalk.appliesToKeys(hasKeyboard: keyboard, changes: changes) }
        return EditorReviewCommands(rows: [
            .addNote: .init(isAvailable: { keyboard }, perform: { log("note") }),
            .nextChange: .init(isAvailable: walks, perform: { log("next") }),
            .previousChange: .init(isAvailable: walks, perform: { log("previous") })])
    }

    func testOneRegistrationServesNotesAndBothWalksAtOnce() {
        var log: [String] = []
        let target = ReviewCommandTarget()
        let owner = UUID()
        table { log.append($0) }.register(on: target, owner: owner)
        for command in [ReviewCommand.addNote, .nextChange, .previousChange] {
            XCTAssertTrue(target.isAvailable(command), "\(command)")
        }
        target.perform(.addNote)
        target.perform(.nextChange)
        target.perform(.previousChange)
        XCTAssertEqual(log, ["note", "next", "previous"])
    }

    func testItServesNothingElse() {
        let target = ReviewCommandTarget()
        table().register(on: target, owner: UUID())
        for command in ReviewCommand.allCases where ![.addNote, .nextChange, .previousChange].contains(command) {
            XCTAssertFalse(target.isAvailable(command), "\(command)")
        }
    }

    func testTheWalksNeedTheKeyboardAndChanges() {
        let withoutKeyboard = ReviewCommandTarget()
        table(keyboard: false).register(on: withoutKeyboard, owner: UUID())
        XCTAssertFalse(withoutKeyboard.isAvailable(.nextChange))
        XCTAssertFalse(withoutKeyboard.isAvailable(.addNote))
        let withoutChanges = ReviewCommandTarget()
        table(changes: 0).register(on: withoutChanges, owner: UUID())
        XCTAssertFalse(withoutChanges.isAvailable(.previousChange))
        XCTAssertTrue(withoutChanges.isAvailable(.addNote), "the notes do not need changes")
    }

    /// A second registration by the same owner replaces the first: why a feature adds a row and does not register again.
    func testASecondRegistrationWouldReplaceTheFirst() {
        let target = ReviewCommandTarget()
        let owner = UUID()
        table().register(on: target, owner: owner)
        target.register(owner, available: { $0 == .addNote }) { _ in }
        XCTAssertFalse(target.isAvailable(.nextChange), "the walks are lost")
    }
}
