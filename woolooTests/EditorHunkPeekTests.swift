import XCTest
import AppKit
@testable import wooloo

/// What the peek shows and the edit that reverts a hunk (#446). Foundation only: the hunks here are made by trimming the
/// common start and end of the two texts, so the one hunk that is left is also what applying the revert must remove.
final class EditorHunkPeekTests: XCTestCase {
    /// The one hunk between `base` and `text`: everything between their common first and last lines.
    private func hunk(base: String, text: String, tag: EditorHunk.Base = .index) -> EditorHunk? {
        let old = EditorLineChanges.lines(of: base), new = EditorLineChanges.lines(of: text)
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let (removed, added) = (old.count - prefix - suffix, new.count - prefix - suffix)
        guard removed > 0 || added > 0 else { return nil }
        return EditorHunk(newLine: prefix, newCount: added, oldLine: prefix, oldCount: removed, base: tag)
    }

    private func apply(_ edit: EditorHunkPeek.Edit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    /// Reverting the only hunk gives back the base, exactly, whatever the line endings.
    private func assertReverts(_ base: String, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let hunk = hunk(base: base, text: text) else { return XCTFail("no hunk", file: file, line: line) }
        guard let edit = EditorHunkPeek.revertEdit(text: text, base: base, hunk: hunk) else { return XCTFail("no edit", file: file, line: line) }
        XCTAssertEqual(apply(edit, to: text), base, "\(hunk)", file: file, line: line)
    }

    // MARK: Revert

    func testRevertsAModifiedLine() {
        assertReverts("a\nb\nc\n", "a\nB\nc\n")
        assertReverts("a\nb\nc\n", "a\nB1\nB2\nc\n")
        assertReverts("a\nb\nb2\nc\n", "a\nB\nc\n")
    }

    func testRevertsTheFirstAndTheLastHunk() {
        assertReverts("a\nb\nc\n", "A\nb\nc\n")
        assertReverts("a\nb\nc\n", "a\nb\nC\n")
        assertReverts("a\nb\nc", "a\nb\nC")
    }

    func testRevertsAnAddition() {
        assertReverts("a\nc\n", "a\nb\nc\n")
        assertReverts("a\n", "a\nb\nc\n", )
        assertReverts("a\nb", "a\nb\nc\nd")
        assertReverts("b\n", "a\nb\n")
        assertReverts("", "a\n")
    }

    func testRevertsADeletion() {
        assertReverts("a\nb\nc\n", "a\nc\n")
        assertReverts("a\nb\nc\n", "a\n")
        assertReverts("a\nb\nc\n", "c\n")
        assertReverts("a\nb\nc", "a\nb")
        assertReverts("a\n", "")
    }

    func testCRLFLinesKeepTheirCarriageReturn() {
        assertReverts("a\r\nb\r\nc\r\n", "a\r\nB\r\nc\r\n")
        assertReverts("a\r\nb\r\nc\r\n", "a\r\nc\r\n")
        assertReverts("a\r\nc\r\n", "a\r\nb\r\nc\r\n")
        assertReverts("a\r\nb\r\n", "a\r\nb")
    }

    func testALoneCarriageReturnAndU2028StayInsideTheirLine() {
        assertReverts("a\rb\nc\n", "a\rB\nc\n")
        assertReverts("a\u{2028}b\nc\n", "a\u{2028}B\nc\n")
        assertReverts("x\na\u{2028}b\nc\n", "x\nc\n")
        let (base, text) = ("a\rb\nc\n", "a\rb\nc2\n")
        XCTAssertEqual(hunk(base: base, text: text), EditorHunk(newLine: 1, newCount: 1, oldLine: 1, oldCount: 1, base: .index),
                       "the lone CR did not start a line")
    }

    func testTextWithoutAFinalNewlineGainingOne() {
        assertReverts("a\nb", "a\nb\n")
        assertReverts("a\nb\n", "a\nb")
    }

    func testUnicodeOffsetsAreUTF16() {
        assertReverts("😀\nb\nc\n", "😀\nB\nc\n")
        assertReverts("a\nb\n😀😀\n", "a\nb\n")
    }

    func testRevertingOneOfSeveralHunksLeavesTheOthers() {
        let new = ["1", "TWO", "3", "4", "five", "6", "7"].joined(separator: "\n") + "\n"
        let base = ["1", "2", "3", "4", "5", "6", "7"].joined(separator: "\n") + "\n"
        let second = EditorHunk(newLine: 4, newCount: 1, oldLine: 4, oldCount: 1, base: .index)
        let edit = EditorHunkPeek.revertEdit(text: new, base: base, hunk: second)
        XCTAssertEqual(apply(edit!, to: new), ["1", "TWO", "3", "4", "5", "6", "7"].joined(separator: "\n") + "\n")
    }

    func testAHunkThatDoesNotFitGivesNoEdit() {
        let outside = EditorHunk(newLine: 5, newCount: 2, oldLine: 0, oldCount: 1, base: .index)
        XCTAssertNil(EditorHunkPeek.revertEdit(text: "a\nb\n", base: "a\n", hunk: outside))
        XCTAssertNil(EditorHunkPeek.revertEdit(text: "a\n", base: "a\n", hunk: EditorHunk(newLine: 0, newCount: 0, oldLine: 0, oldCount: 0, base: .index)))
    }

    func testRandomHunksRevertToTheBase() {
        var generator = SystemRandomNumberGenerator()
        let words = ["a", "b", "c", "d", "e", "", " x", "\ty", "z\r"]
        for _ in 0..<2_000 {
            func text() -> String {
                let count = Int.random(in: 0...6, using: &generator)
                let lines = (0..<count).map { _ in words.randomElement(using: &generator)! }
                return lines.joined(separator: "\n") + (Bool.random(using: &generator) ? "\n" : "")
            }
            let (base, edited) = (text(), text())
            if hunk(base: base, text: edited) != nil { assertReverts(base, edited) }
        }
    }

    // MARK: What is shown

    func testOldLinesAreTheBasesLinesOfTheHunk() {
        let h = EditorHunk(newLine: 1, newCount: 1, oldLine: 1, oldCount: 2, base: .index)
        XCTAssertEqual(EditorHunkPeek.oldLines(of: h, base: "a\nb\nc\nd\n"), ["b", "c"])
        let addition = EditorHunk(newLine: 1, newCount: 2, oldLine: 1, oldCount: 0, base: .index)
        XCTAssertEqual(EditorHunkPeek.oldLines(of: addition, base: "a\nb\n"), [])
        let crlf = EditorHunk(newLine: 0, newCount: 1, oldLine: 0, oldCount: 1, base: .head)
        XCTAssertEqual(EditorHunkPeek.oldLines(of: crlf, base: "a\r\nb\r\n"), ["a\r"])
    }

    func testWhitespaceIsVisible() {
        XCTAssertEqual(EditorHunkPeek.visible("\tlet a = 1  "), "→let·a·=·1··")
        XCTAssertEqual(EditorHunkPeek.visible("a\r"), "a␍")
        XCTAssertEqual(EditorHunkPeek.visible(""), "")
    }

    func testWhitespaceOnlyDifferences() {
        XCTAssertTrue(EditorHunkPeek.isWhitespaceOnly(old: ["let a = 1"], new: ["    let a = 1"]))
        XCTAssertTrue(EditorHunkPeek.isWhitespaceOnly(old: ["a", "b"], new: ["a b"]), "joined lines")
        XCTAssertTrue(EditorHunkPeek.isWhitespaceOnly(old: ["a\r"], new: ["a"]), "line endings")
        XCTAssertFalse(EditorHunkPeek.isWhitespaceOnly(old: ["a"], new: ["a"]), "nothing differs")
        XCTAssertFalse(EditorHunkPeek.isWhitespaceOnly(old: ["a"], new: ["b"]))
        XCTAssertFalse(EditorHunkPeek.isWhitespaceOnly(old: [], new: ["a"]), "an addition")
        XCTAssertFalse(EditorHunkPeek.isWhitespaceOnly(old: [], new: ["  "]), "an addition of blank lines is not a whitespace change")
        XCTAssertFalse(EditorHunkPeek.isWhitespaceOnly(old: ["  "], new: []), "nor is a removal")
    }

    func testTheTitlesAndLabels() {
        func hunk(_ newLine: Int, _ newCount: Int, _ oldCount: Int, _ base: EditorHunk.Base = .index) -> EditorHunk {
            EditorHunk(newLine: newLine, newCount: newCount, oldLine: newLine, oldCount: oldCount, base: base)
        }
        XCTAssertEqual(EditorHunkPeek.title(of: hunk(11, 7, 7)), "Lines 12–18")
        XCTAssertEqual(EditorHunkPeek.title(of: hunk(29, 1, 1)), "Line 30")
        XCTAssertEqual(EditorHunkPeek.title(of: hunk(39, 0, 2)), "Removed above line 40")
        XCTAssertEqual(EditorHunkPeek.kind(of: hunk(0, 2, 2)), "Modified")
        XCTAssertEqual(EditorHunkPeek.kind(of: hunk(0, 2, 0)), "Added")
        XCTAssertEqual(EditorHunkPeek.kind(of: hunk(0, 0, 2, .head)), "Removed, staged")
        XCTAssertEqual(EditorHunkPeek.baseName(of: hunk(0, 1, 1)), "Index")
        XCTAssertEqual(EditorHunkPeek.baseName(of: hunk(0, 1, 1, .head)), "HEAD")
    }

    func testTheStatusAfterARevert() {
        XCTAssertEqual(EditorHunkPeek.status("Unsaved", afterRevert: true, isPrioritised: false), "Unsaved: ⌘S writes the file")
        XCTAssertEqual(EditorHunkPeek.status("Unsaved", afterRevert: false, isPrioritised: false), "Unsaved")
        XCTAssertEqual(EditorHunkPeek.status("Saved", afterRevert: true, isPrioritised: false), "Saved", "undo back to the saved text")
        XCTAssertEqual(EditorHunkPeek.status("Saving…", afterRevert: true, isPrioritised: false), "Saving…")
        XCTAssertEqual(EditorHunkPeek.status("Unsaved", afterRevert: true, isPrioritised: true), "Unsaved", "a conflict or a failed save wins")
    }

    func testRevertChangeIsInThePaletteAndNeedsAChange() throws {
        let items = WoolooCommandItem.all.filter { $0.action == EditorCommand.revertChange.rawValue }
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.label, "Editor: Revert Change")
        XCTAssertEqual(item.shortcutLabel, "⌃⌘⌫")
        var state = WoolooCommandAvailability(isConnected: true, hasSpace: true, tabCount: 1, hasPane: true, hasFiles: true)
        state.hasFileDocument = true
        state.showsSource = true
        XCTAssertFalse(item.isAvailable(state), "the editor says whether the caret is in a change to revert")
        state.editorActions = [EditorCommand.revertChange.rawValue]
        XCTAssertTrue(item.isAvailable(state))
        state.showsSource = false
        XCTAssertFalse(item.isAvailable(state), "a preview has no caret")
    }

    /// The peek keeps the keyboard, so its Revert button answers ⌃⌘⌫ too, with the same key as the command (one definition).
    func testThePeeksRevertButtonAnswersTheCommandsKey() {
        let shortcut = EditorCommand.revertChange.shortcut
        XCTAssertNotNil(shortcut)
        XCTAssertEqual(shortcut?.modifiers, [.control, .command])
    }

    func testRevertChangeTakesOnlyTheUnstagedChangeTheCaretIsIn() {
        let hunks = [EditorHunk(newLine: 2, newCount: 3, oldLine: 2, oldCount: 3, base: .index),
                     EditorHunk(newLine: 10, newCount: 0, oldLine: 10, oldCount: 2, base: .index),
                     EditorHunk(newLine: 20, newCount: 1, oldLine: 20, oldCount: 1, base: .head)]
        XCTAssertEqual(EditorHunkPeek.revertible(atCursor: 3, in: hunks), hunks[0], "inside")
        XCTAssertEqual(EditorHunkPeek.revertible(atCursor: 10, in: hunks), hunks[1], "a deletion is on the line it precedes")
        XCTAssertNil(EditorHunkPeek.revertible(atCursor: 7, in: hunks), "between two changes there is nothing: no fallback to the next")
        XCTAssertNil(EditorHunkPeek.revertible(atCursor: 20, in: hunks), "a staged change is not reverted in the buffer")
        XCTAssertNil(EditorHunkPeek.revertible(atCursor: 0, in: []))
    }

    func testTheHunkForACursor() {
        let hunks = [EditorHunk(newLine: 2, newCount: 3, oldLine: 2, oldCount: 3, base: .index),
                     EditorHunk(newLine: 10, newCount: 0, oldLine: 10, oldCount: 2, base: .index),
                     EditorHunk(newLine: 20, newCount: 1, oldLine: 20, oldCount: 1, base: .head)]
        XCTAssertEqual(EditorHunkPeek.hunk(atCursor: 3, in: hunks), hunks[0], "inside")
        XCTAssertEqual(EditorHunkPeek.hunk(atCursor: 10, in: hunks), hunks[1], "a deletion is on the line it precedes")
        XCTAssertEqual(EditorHunkPeek.hunk(atCursor: 7, in: hunks), hunks[1], "between two: the next")
        XCTAssertEqual(EditorHunkPeek.hunk(atCursor: 30, in: hunks), hunks[0], "after the last: the first")
        XCTAssertNil(EditorHunkPeek.hunk(atCursor: 0, in: []))
    }

    /// Show Change is in the palette once, has ⌥⌘P, and applies only to a shown source whose file has changes (#446, #481).
    func testShowChangeIsInThePaletteAndNeedsAChange() throws {
        let items = WoolooCommandItem.all.filter { $0.action == EditorCommand.showChange.rawValue }
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.label, "Editor: Show Change")
        XCTAssertEqual(item.shortcutLabel, "⌥⌘P", "⌥⌘↓ is taken twice already and ⌃⌘P is the text view's alias of Add Cursor Above")
        var state = WoolooCommandAvailability(isConnected: true, hasSpace: true, tabCount: 1, hasPane: true, hasFiles: true)
        state.hasFileDocument = true
        state.showsSource = true
        XCTAssertFalse(item.isAvailable(state), "a file without changes has nothing to show")
        state.editorActions = [EditorCommand.showChange.rawValue]
        XCTAssertTrue(item.isAvailable(state))
        state.showsSource = false
        XCTAssertFalse(item.isAvailable(state), "a preview has no gutter")
    }
}

/// The click on the gutter's strip: a note mark of #449 takes it before anything asks what change is under it.
@MainActor
final class EditorHunkPeekClickTests: XCTestCase {
    func testANoteMarkTakesTheClickBeforeTheChangeIsLookedUp() {
        let coordinator = EditorHunkPeekCoordinator()
        var asked: [CGPoint] = []
        var looked = 0
        coordinator.changes = { looked += 1; return [] }
        coordinator.isNoteMark = { point, _ in asked.append(point); return true }
        let gutter = NSView()
        XCTAssertNil(coordinator.change(at: CGPoint(x: 4, y: 30), in: gutter))
        XCTAssertEqual(asked, [CGPoint(x: 4, y: 30)])
        XCTAssertEqual(looked, 0, "the changes are not even read")
    }

    func testByDefaultTheMarkViewsOwnHitTestDecides() {
        let coordinator = EditorHunkPeekCoordinator()
        let gutter = NSView(frame: NSRect(x: 0, y: 0, width: 60, height: 200))
        let mark = EditorNoteMarkView(mark: EditorNoteMark(line: 3, noteIDs: [UUID()]))
        mark.frame = NSRect(x: EditorNoteMarksGeometry.leading, y: 40, width: EditorNoteMarksGeometry.size, height: EditorNoteMarksGeometry.size)
        gutter.addSubview(mark)
        XCTAssertTrue(coordinator.isNoteMark(CGPoint(x: 10, y: 45), gutter), "on the mark: the click is the mark's")
        XCTAssertFalse(coordinator.isNoteMark(CGPoint(x: 10, y: 100), gutter), "beside it: the peek may take the click")
        XCTAssertFalse(coordinator.isNoteMark(CGPoint(x: 2, y: 45), gutter), "on the change bars, left of the mark")
        mark.isHidden = true
        XCTAssertFalse(coordinator.isNoteMark(CGPoint(x: 10, y: 45), gutter), "a hidden mark takes nothing")
        XCTAssertNil(coordinator.change(at: CGPoint(x: 10, y: 100), in: gutter), "no editor: nothing is hit")
    }

    func testWithoutAnEditorNothingIsHit() {
        let coordinator = EditorHunkPeekCoordinator()
        XCTAssertNil(coordinator.change(at: CGPoint(x: 4, y: 30), in: NSView()))
        XCTAssertFalse(coordinator.isShown)
    }
}
