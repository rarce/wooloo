import XCTest
@testable import wooloo

/// Where the editor opens Review, whether its entries apply, and the Markdown preview's hint (#452). Foundation only.
final class EditorReviewEntryTests: XCTestCase {
    private func hunk(_ line: Int, _ count: Int = 1, _ base: EditorHunk.Base = .index) -> EditorHunk {
        EditorHunk(newLine: line, newCount: count, oldLine: line, oldCount: count, base: base)
    }

    func testReviewFileOpensAtTheFirstUnstagedChangeElseTheFirstStagedOne() {
        XCTAssertEqual(EditorReviewEntry.file(hunks: []), .init(line: 1, scope: .unstaged), "nothing to name: the first line")
        XCTAssertEqual(EditorReviewEntry.file(hunks: [hunk(4), hunk(9, 1, .head)]), .init(line: 5, scope: .unstaged))
        XCTAssertEqual(EditorReviewEntry.file(hunks: [hunk(4, 1, .head), hunk(9)]), .init(line: 10, scope: .unstaged),
                       "mixed: the line of the first unstaged change, in Unstaged")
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
        typealias R = EditorReviewEntry
        func state(file: Bool = true, _ resolution: R.Resolution = .resolved, tracking: EditorGitTracking = .tracked, changes: Int = 2,
                   dirty: Bool = false, source: Bool = true) -> (file: R.State, change: R.State) {
            R.availability(isFile: file, resolution: resolution, tracking: tracking, changes: changes, isDirty: dirty, showsSource: source)
        }
        XCTAssertEqual(state().file, .available)
        XCTAssertEqual(state().change, .available)
        XCTAssertEqual(state(changes: 0).file.reason, "No changes", "a tracked file with no changes is in no scope")
        XCTAssertEqual(state(changes: 0).change.reason, "No changes")
        XCTAssertEqual(state(tracking: .untracked, changes: 0).file, .available, "Review lists an untracked file as added")
        XCTAssertEqual(state(tracking: .untracked, changes: 5).file, .available)
        XCTAssertEqual(state(tracking: .untracked, changes: 0).change.reason, "Not tracked")
        XCTAssertEqual(state(dirty: true).change.reason, "Save first: Review reads the file on disk")
        XCTAssertEqual(state(dirty: true).file, .available, "Review File names no line of the buffer")
        XCTAssertEqual(state(.none).file.reason, "Not in a Git repository")
        XCTAssertEqual(state(.none).change.reason, "Not in a Git repository")
        XCTAssertEqual(state(.pending).file, .unavailable(reason: nil), "still looking the worktree up: no reason yet")
        XCTAssertEqual(state(.pending).change, .unavailable(reason: nil))
        XCTAssertEqual(state(tracking: .unknown).file, .unavailable(reason: nil), "the Git state is not known yet")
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
