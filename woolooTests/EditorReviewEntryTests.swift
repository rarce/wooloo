import XCTest
@testable import wooloo

/// Where the editor opens Review, whether its entries apply, and the Markdown preview's hint (#452). Foundation only.
final class EditorReviewEntryTests: XCTestCase {
    private func hunk(_ line: Int, _ count: Int = 1, _ base: EditorHunk.Base = .index) -> EditorHunk {
        EditorHunk(newLine: line, newCount: count, oldLine: line, oldCount: count, base: base)
    }

    func testReviewFileOpensAtTheFirstChangeInTheScopeThatListsIt() {
        XCTAssertEqual(EditorReviewEntry.file(hunks: []), .init(line: 1, scope: .unstaged), "unknown: the first line")
        XCTAssertEqual(EditorReviewEntry.file(hunks: [hunk(4), hunk(9, 1, .head)]), .init(line: 5, scope: .unstaged))
        XCTAssertEqual(EditorReviewEntry.file(hunks: [hunk(4, 1, .head), hunk(9, 1, .head)]), .init(line: 5, scope: .staged),
                       "every change staged: the default scope would not list the file")
    }

    func testReviewChangeAtCursorIsTheCursorsChangeThenTheNextThenTheFirst() {
        let hunks = [hunk(2, 3), hunk(10, 1, .head), hunk(20)]
        XCTAssertEqual(EditorReviewEntry.change(atCursor: 3, hunks: hunks), .init(line: 3, scope: .unstaged), "inside")
        XCTAssertEqual(EditorReviewEntry.change(atCursor: 7, hunks: hunks), .init(line: 11, scope: .staged), "the next one, and its scope")
        XCTAssertEqual(EditorReviewEntry.change(atCursor: 40, hunks: hunks), .init(line: 3, scope: .unstaged), "wraps to the first")
        XCTAssertNil(EditorReviewEntry.change(atCursor: 0, hunks: []))
    }

    func testAvailability() {
        func state(file: Bool = true, git: Bool? = true, changes: Int = 2, dirty: Bool = false, source: Bool = true)
            -> (file: EditorReviewEntry.State, change: EditorReviewEntry.State) {
            EditorReviewEntry.availability(isFile: file, inWorktree: git, changes: changes, isDirty: dirty, showsSource: source)
        }
        XCTAssertEqual(state().file, .available)
        XCTAssertEqual(state().change, .available)
        XCTAssertEqual(state(changes: 0).file, .available)
        XCTAssertEqual(state(changes: 0).change.reason, "No changes")
        XCTAssertEqual(state(dirty: true).change.reason, "Save first: Review reads the file on disk")
        XCTAssertEqual(state(dirty: true).file, .available, "Review File names no line of the buffer")
        XCTAssertEqual(state(git: false).file.reason, "Not in a Git repository")
        XCTAssertEqual(state(git: false).change.reason, "Not in a Git repository")
        XCTAssertEqual(state(git: nil).file, .unavailable(reason: nil), "still looking the worktree up")
        XCTAssertEqual(state(file: false).file, .unavailable(reason: nil))
        XCTAssertEqual(state(source: false).file, .available, "from the Markdown preview")
        XCTAssertEqual(state(source: false).change, .unavailable(reason: nil), "the preview has no cursor line")
    }

    func testThePreviewHint() {
        XCTAssertEqual(EditorReviewEntry.previewHint(isMarkdown: true, isPreview: true, changes: 4), "4 changes · not visible in the preview")
        XCTAssertEqual(EditorReviewEntry.previewHint(isMarkdown: true, isPreview: true, changes: 1), "1 change · not visible in the preview")
        XCTAssertNil(EditorReviewEntry.previewHint(isMarkdown: true, isPreview: true, changes: 0))
        XCTAssertNil(EditorReviewEntry.previewHint(isMarkdown: true, isPreview: false, changes: 4), "Source or Split")
        XCTAssertNil(EditorReviewEntry.previewHint(isMarkdown: false, isPreview: true, changes: 4), "not Markdown")
        XCTAssertEqual(EditorReviewEntry.previewHintShort(isMarkdown: true, isPreview: true, changes: 4), "4 ± hidden")
        XCTAssertNil(EditorReviewEntry.previewHintShort(isMarkdown: true, isPreview: false, changes: 4))
    }
}
