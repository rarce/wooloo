import XCTest
@testable import wooloo

/// The palette's two entries to Review from the editor (#452).
final class EditorReviewEntryPaletteTests: XCTestCase {
    private func state(editor: Set<String>, document: Bool = true, source: Bool = true) -> WoolooCommandAvailability {
        var state = WoolooCommandAvailability(isConnected: true, hasSpace: true, tabCount: 1, hasPane: true, hasFiles: true)
        state.hasFileDocument = document
        state.showsSource = source
        state.editorActions = editor
        return state
    }

    func testBothEntriesAreInThePaletteOnceWithNoKey() throws {
        for command in [EditorCommand.reviewFile, .reviewChange] {
            let items = WoolooCommandItem.all.filter { $0.action == command.rawValue }
            XCTAssertEqual(items.count, 1, "\(command)")
            XCTAssertNil(items.first?.shortcut)
        }
        XCTAssertEqual(WoolooCommandItem.named("editor_review_file")?.label, "Editor: Review File")
        XCTAssertEqual(WoolooCommandItem.named("editor_review_change")?.label, "Editor: Review Change at Cursor")
    }

    func testTheEditorDecidesWhetherEachApplies() throws {
        let file = try XCTUnwrap(WoolooCommandItem.named("editor_review_file"))
        let change = try XCTUnwrap(WoolooCommandItem.named("editor_review_change"))
        XCTAssertFalse(file.isAvailable(state(editor: [])), "the editor says no")
        XCTAssertTrue(file.isAvailable(state(editor: [file.action])))
        XCTAssertFalse(change.isAvailable(state(editor: [file.action])), "Review File does not make the other apply")
        XCTAssertTrue(change.isAvailable(state(editor: [change.action])))
        XCTAssertTrue(file.isAvailable(state(editor: [file.action], source: false)), "from the Markdown preview")
        XCTAssertFalse(change.isAvailable(state(editor: [change.action], source: false)), "the preview has no cursor")
        XCTAssertFalse(file.isAvailable(state(editor: [file.action], document: false)), "no file is open")
    }
}
