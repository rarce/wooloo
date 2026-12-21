import XCTest
@testable import wooloo

/// The margin's marks (editor epic #441, issue #449): which lines carry a note and how many, from the notes of the
/// file's worktree and the saved text, then where unsaved edits move them. The pure rules first; the projection
/// onto a buffer and the notes item are in the macOS section.
final class EditorNoteMarksTests: XCTestCase {
    private let original = (1...10).map { "line \($0)" }

    private func text(_ lines: [String]) -> String { lines.joined(separator: "\n") + "\n" }

    private func note(_ first: Int, _ last: Int? = nil, path: String = "a.swift", text body: String = "x") throws -> ReviewNote {
        try XCTUnwrap(ReviewNoteWorkTree.make(path: path, firstLine: first, lastLine: last ?? first, in: text(original), text: body))
    }

    /// A note written in a diff: the same anchors, in `scope`, on `side`.
    private func diffNote(_ line: Int, scope: ReviewScope, side: ReviewNoteAnchor.Side = .new) throws -> ReviewNote {
        var made = try note(line)
        made.anchoring = .diff
        made.scope = scope
        made.start.side = side
        made.end.side = side
        return made
    }

    func testANoteOnTheFileIsMarkedAtItsLastLine() throws {
        let result = EditorNoteMarks.compute(notes: [try note(3, 5)], path: "a.swift", savedLines: original)
        XCTAssertEqual(result.marks.map(\.line), [5])
        XCTAssertEqual(result.hiddenForEdits, 0)
    }

    func testNotesOnOneLineMakeOneMarkWithTheCount() throws {
        let first = try note(4), second = try note(2, 4), third = try note(7)
        let result = EditorNoteMarks.compute(notes: [first, second, third], path: "a.swift", savedLines: original)
        XCTAssertEqual(result.marks, [EditorNoteMark(line: 4, noteIDs: [first.id, second.id]), EditorNoteMark(line: 7, noteIDs: [third.id])])
        XCTAssertEqual(EditorNoteMarks.label(for: result.marks[0]), "2 notes on line 4")
        XCTAssertEqual(EditorNoteMarks.label(for: result.marks[1]), "Note on line 7")
    }

    func testAnotherPathAndAnOutdatedNoteAreNotMarked() throws {
        var changed = original
        changed[2] = "different"
        let notes = [try note(3), try note(6, path: "b.swift")]
        let result = EditorNoteMarks.compute(notes: notes, path: "a.swift", savedLines: changed)
        XCTAssertTrue(result.marks.isEmpty, "the first is not in the file any more, the second is another file's")
        XCTAssertEqual(result.hiddenForEdits, 0, "a note that is not found is not hidden by edits")
    }

    func testANoteFollowsItsTextWhenTheFileMoves() throws {
        let moved = ["new top"] + original
        let result = EditorNoteMarks.compute(notes: [try note(3)], path: "a.swift", savedLines: moved)
        XCTAssertEqual(result.marks.map(\.line), [4])
    }

    func testANoteOfADiffIsMarkedOnlyOnTheNewSideOfTheWorkTree() throws {
        let unstaged = try diffNote(5, scope: .unstaged), all = try diffNote(6, scope: .all)
        let staged = try diffNote(7, scope: .staged), removed = try diffNote(8, scope: .unstaged, side: .old)
        let result = EditorNoteMarks.compute(notes: [unstaged, all, staged, removed], path: "a.swift", savedLines: original)
        XCTAssertEqual(result.marks.map(\.line), [5, 6])
    }

    func testEditsMoveAMarkAndHideWhatTheyTookAway() throws {
        let notes = [try note(3), try note(8)]
        // Line 3 is at 2 in the buffer, line 8 has no place.
        let result = EditorNoteMarks.compute(notes: notes, path: "a.swift", savedLines: original) { saved in
            switch saved {
            case 3: 2
            default: nil
            }
        }
        XCTAssertEqual(result.marks.map(\.line), [2])
        XCTAssertEqual(result.hiddenForEdits, 1)
    }

    func testTheSummaryCutsTheTextsAndCountsTheRest() throws {
        let long = String(repeating: "x", count: 400)
        let notes = try (1...5).map { try note($0, text: $0 == 1 ? long : "n\($0)") }
        let summary = EditorNoteMarks.summary(of: notes)
        XCTAssertEqual(summary.texts.count, 3)
        XCTAssertEqual(summary.texts[0].count, 301, "300 characters and an ellipsis")
        XCTAssertEqual(summary.more, 2)
    }

    func testTheMarkFitsTheGutterInset() {
        XCTAssertGreaterThan(EditorNoteMarksGeometry.leading, 6, "the deletion wedge reaches 6")
        XCTAssertLessThan(EditorNoteMarksGeometry.leading + EditorNoteMarksGeometry.size, 20, "the numbers start at 20")
    }
}

#if os(macOS)
final class EditorNoteProjectionTests: XCTestCase {
    private func text(_ lines: [String]) -> String { lines.joined(separator: "\n") + "\n" }
    private let saved = (1...10).map { "line \($0)" }

    func testAnUnchangedBufferMapsEveryLineToItself() {
        XCTAssertEqual(EditorNoteProjection.map(saved: text(saved), buffer: text(saved)), (0..<11).map { $0 })
    }

    func testALineInsertedAboveMovesTheOnesBelow() {
        let buffer = ["new"] + saved
        XCTAssertEqual(EditorNoteProjection.line(3, saved: text(saved), buffer: text(buffer)), 4)
        XCTAssertEqual(EditorNoteProjection.line(10, saved: text(saved), buffer: text(buffer)), 11)
    }

    func testARemovedLineHasNoPlaceAndTheOnesBelowMoveUp() {
        var buffer = saved
        buffer.remove(at: 4)
        XCTAssertNil(EditorNoteProjection.line(5, saved: text(saved), buffer: text(buffer)))
        XCTAssertEqual(EditorNoteProjection.line(4, saved: text(saved), buffer: text(buffer)), 4)
        XCTAssertEqual(EditorNoteProjection.line(6, saved: text(saved), buffer: text(buffer)), 5)
    }

    func testAnEditedLineHasNoPlaceButItsNeighboursKeepTheirs() {
        var buffer = saved
        buffer[4] = "edited"
        XCTAssertNil(EditorNoteProjection.line(5, saved: text(saved), buffer: text(buffer)))
        XCTAssertEqual(EditorNoteProjection.line(6, saved: text(saved), buffer: text(buffer)), 6)
    }

    func testACRLFFileKeepsItsLinesWhenTheFirstOneIsEdited() {
        func crlf(_ lines: [String]) -> String { lines.joined(separator: "\r\n") + "\r\n" }
        var buffer = saved
        buffer[0] = "edited"
        XCTAssertEqual(EditorNoteProjection.line(5, saved: crlf(saved), buffer: crlf(buffer)), 5, "the mark stays on line 5")
        XCTAssertNil(EditorNoteProjection.line(1, saved: crlf(saved), buffer: crlf(buffer)))
        XCTAssertEqual(EditorNoteProjection.line(5, saved: crlf(saved), buffer: crlf(["new"] + saved)), 6)
    }

    func testALineOutsideTheFileHasNoPlace() {
        XCTAssertNil(EditorNoteProjection.line(0, saved: text(saved), buffer: text(saved)))
        XCTAssertNil(EditorNoteProjection.line(99, saved: text(saved), buffer: text(["a"])))
    }
}

@MainActor
final class EditorNoteMarkViewTests: XCTestCase {
    func testTheGutterRecogniserDoesNotBeginOnAMark() {
        let gutter = NSView(frame: NSRect(x: 0, y: 0, width: 60, height: 200))
        let mark = EditorNoteMarkView(mark: EditorNoteMark(line: 3, noteIDs: [UUID()]))
        mark.frame = NSRect(x: EditorNoteMarksGeometry.leading, y: 40, width: EditorNoteMarksGeometry.size, height: EditorNoteMarksGeometry.size)
        gutter.addSubview(mark)
        XCTAssertTrue(EditorNoteMarkView.isMark(at: NSPoint(x: 10, y: 45), in: gutter))
        XCTAssertFalse(EditorNoteMarkView.isMark(at: NSPoint(x: 2, y: 45), in: gutter), "the change bar beside it is not the mark")
        XCTAssertFalse(EditorNoteMarkView.isMark(at: NSPoint(x: 10, y: 100), in: gutter))
        mark.isHidden = true
        XCTAssertFalse(EditorNoteMarkView.isMark(at: NSPoint(x: 10, y: 45), in: gutter), "a hidden mark takes no click")
    }

    func testPressingTheMarkReportsIt() {
        let mark = EditorNoteMarkView(mark: EditorNoteMark(line: 3, noteIDs: [UUID(), UUID()]))
        var pressed: EditorNoteMark?
        mark.onPress = { pressed = $0.mark }
        XCTAssertTrue(mark.accessibilityPerformPress())
        XCTAssertEqual(pressed?.line, 3)
        XCTAssertEqual(mark.accessibilityLabel(), "2 notes on line 3")
    }
}

@MainActor
final class EditorNoteMarksModelTests: XCTestCase {
    private let saved = (1...10).map { "line \($0)" }.joined(separator: "\n") + "\n"
    private var directory: URL!

    override func setUp() { directory = NoteFixture.temporaryDirectory() }

    override func tearDown() {
        ReviewNotesFile.flush()
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeInbox() -> ReviewNoteInbox {
        ReviewNoteInbox(key: "marks", file: ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json")))
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testACRLFFileKeepsItsMarksWhileTheBufferIsEdited() async throws {
        let crlf = (1...10).map { "line \($0)" }.joined(separator: "\r\n") + "\r\n"
        let model = EditorNoteModel()
        let inbox = makeInbox()
        try inbox.add(try XCTUnwrap(ReviewNoteWorkTree.make(path: "a.swift", firstLine: 5, lastLine: 5, in: crlf, text: "check")))
        model.setInbox(inbox)
        model.setDocument(path: "a.swift", saved: crlf, dirty: false)
        await waitUntil { !model.marks.isEmpty }
        XCTAssertEqual(model.marks.map(\.line), [5])

        model.setDocument(path: "a.swift", saved: crlf, dirty: true)
        model.setBuffer(crlf.replacingOccurrences(of: "line 1\r\n", with: "edited\r\n"))
        await waitUntil { !model.marks.isEmpty }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(model.marks.map(\.line), [5], "the first line's edit does not move or hide the mark")
        XCTAssertFalse(model.hiddenForEdits)
    }

    func testTheModelMarksSavedNotesAndHidesThemForUnsavedEdits() async throws {
        let model = EditorNoteModel()
        let inbox = makeInbox()
        let made = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a.swift", firstLine: 4, lastLine: 4, in: saved, text: "check"))
        try inbox.add(made)
        model.setInbox(inbox)
        model.setDocument(path: "a.swift", saved: saved, dirty: false)
        await waitUntil { !model.marks.isEmpty }
        XCTAssertEqual(model.marks.map(\.line), [4])
        XCTAssertFalse(model.hiddenForEdits)
        XCTAssertNil(model.notesHint)

        // The line is edited: no place, so it is hidden and the notes item says so.
        let edited = saved.replacingOccurrences(of: "line 4", with: "edited")
        model.setDocument(path: "a.swift", saved: saved, dirty: true)
        model.setBuffer(edited)
        await waitUntil { model.hiddenForEdits }
        XCTAssertTrue(model.marks.isEmpty)
        XCTAssertEqual(model.notesHint, "Save to see the notes on their lines")

        // A line inserted above moves the mark.
        model.setBuffer("top\n" + saved)
        await waitUntil { !model.marks.isEmpty }
        XCTAssertEqual(model.marks.map(\.line), [5])
        XCTAssertFalse(model.hiddenForEdits)
    }

    func testNoNotesForTheFileMeansNoMarksAndNoWork() async throws {
        let model = EditorNoteModel()
        let inbox = makeInbox()
        model.setInbox(inbox)
        model.setDocument(path: "a.swift", saved: saved, dirty: true)
        model.setBuffer("changed\n")
        XCTAssertTrue(model.marks.isEmpty)
        XCTAssertFalse(model.hiddenForEdits)
    }
}
#endif
