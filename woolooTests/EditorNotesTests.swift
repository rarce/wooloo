import XCTest
@testable import wooloo
#if os(macOS)
import AppKit
#endif

/// Adding a note from the editor (editor epic #441, issue #448). The pure rules come first; the model that
/// finds the worktree, makes the note and files it is in the macOS section.
final class EditorNoteSelectionTests: XCTestCase {
    private let text = "alpha\nbeta\ngamma\n"

    private func lines(_ location: Int, _ length: Int, in text: String? = nil) -> [Int]? {
        EditorNoteSelection.lines(in: text ?? self.text, range: NSRange(location: location, length: length)).map { [$0.first, $0.last] }
    }

    func testACaretNotesItsOwnLine() {
        XCTAssertEqual(lines(0, 0), [1, 1])
        XCTAssertEqual(lines(8, 0), [2, 2])
        XCTAssertEqual(lines(5, 0), [1, 1], "at the end of a line, before its newline")
    }

    func testARangeInsideALine() {
        XCTAssertEqual(lines(7, 2), [2, 2])
    }

    func testARangeAcrossLines() {
        XCTAssertEqual(lines(2, 10), [1, 3])
    }

    func testACRLFFileCountsItsLinesAtTheLineFeed() {
        let crlf = "alpha\r\nbeta\r\ngamma\r\n"
        XCTAssertEqual(lines(0, 0, in: crlf), [1, 1])
        XCTAssertEqual(lines(8, 0, in: crlf), [2, 2])
        XCTAssertEqual(lines(2, 14, in: crlf), [1, 3])
        XCTAssertEqual(lines(7, 6, in: crlf), [2, 2], "the whole second line with its CRLF")
    }

    func testASelectionThatEndsAtTheStartOfALineDoesNotIncludeIt() {
        // "beta\n": the whole second line, as a triple click or Shift-Down selects it.
        XCTAssertEqual(lines(6, 5), [2, 2])
        // From the middle of line 1 to the start of line 3.
        XCTAssertEqual(lines(2, 9), [1, 2])
    }

    func testTheLastLineWithAndWithoutAFinalNewline() {
        XCTAssertEqual(lines(12, 0), [3, 3])
        XCTAssertEqual(lines(17, 0), [3, 3], "the empty piece after the final newline is not a line")
        XCTAssertEqual(lines(8, 7, in: "alpha\nbeta\ngamma"), [2, 3])
    }

    func testAnEmptyTextHasNoLines() {
        XCTAssertNil(lines(0, 0, in: ""))
    }

    func testARangeBeyondTheTextIsCut() {
        XCTAssertEqual(lines(8, 500), [2, 3])
        XCTAssertEqual(lines(400, 5), [3, 3])
    }

    func testOffsetsAreUTF16() {
        // The emoji is two UTF-16 units, so "b" is at 5.
        let text = "😀 a\nb\n"
        XCTAssertEqual(lines(5, 1, in: text), [2, 2])
        XCTAssertEqual(lines(0, 2, in: text), [1, 1])
    }

    func testBlankLinesCount() {
        XCTAssertEqual(lines(0, 3, in: "a\n\nb\n"), [1, 2])
    }
}

final class EditorNoteAvailabilityTests: XCTestCase {
    private func answer(_ change: (inout EditorNoteSource) -> Void) -> EditorNoteAvailability {
        var source = EditorNoteSource()
        change(&source)
        return EditorNoteAvailability.of(source)
    }

    func testASavedFileInAWorktreeOrNotYetKnownGoesToTheInbox() {
        XCTAssertEqual(answer { $0.placement = .worktree }, .addToInbox)
        XCTAssertEqual(answer { $0.placement = .unknown }, .addToInbox, "the menu cannot wait for Git")
    }

    func testOutsideGitItIsACopy() {
        XCTAssertEqual(answer { $0.placement = .outsideGit }, .copy)
    }

    func testUnsavedEditsOfAFileOnDiskOfferToSaveAndAdd() {
        let state = answer { $0.isDirty = true }
        XCTAssertEqual(state, .saveAndAdd)
        XCTAssertTrue(state.isAvailable)
        XCTAssertTrue(state.savesFirst)
        XCTAssertEqual(answer { $0.isDirty = true; $0.placement = .worktree }, .saveAndAdd)
        XCTAssertEqual(answer { $0.isDirty = true; $0.placement = .outsideGit }, .saveAndCopy, "outside Git it saves, then copies")
        XCTAssertFalse(EditorNoteAvailability.addToInbox.savesFirst)
        XCTAssertFalse(EditorNoteAvailability.copy.savesFirst)
    }

    func testAnUntitledDocumentSaysToSaveFirst() {
        let state = answer { $0.isUntitled = true }
        XCTAssertEqual(state, .unavailable(reason: "Save first: the agent reads the file on disk"))
        XCTAssertEqual(state.reason, EditorNoteAvailability.saveFirst)
        XCTAssertFalse(state.isAvailable)
        XCTAssertEqual(answer { $0.isUntitled = true; $0.isDirty = true }, state, "untitled and edited is still untitled")
        XCTAssertEqual(answer { $0.isUntitled = true; $0.placement = .outsideGit }, state)
    }

    func testWhatHasNothingToNoteSaysNothing() {
        XCTAssertEqual(answer { $0.isTextFile = false }, .unavailable(reason: nil))
        XCTAssertEqual(answer { $0.showsSource = false }, .unavailable(reason: nil))
        XCTAssertEqual(answer { $0.isEmpty = true }, .unavailable(reason: nil))
        // A preview shown over unsaved edits is still not a place to select lines.
        XCTAssertEqual(answer { $0.showsSource = false; $0.isDirty = true }, .unavailable(reason: nil))
        // Unsaved edits to an empty buffer have nothing to quote either, saved or not.
        XCTAssertEqual(answer { $0.isDirty = true; $0.isEmpty = true }, .unavailable(reason: nil))
    }

    func testAKeyAddsANoteOnlyWhileTheEditorHasTheKeyboard() {
        // The explorer's tree has the keyboard though the editor's panel was clicked last: ⌥⌘N is New Folder there.
        XCTAssertFalse(EditorNoteAvailability.addToInbox.appliesToKeys(hasKeyboard: false))
        XCTAssertFalse(EditorNoteAvailability.copy.appliesToKeys(hasKeyboard: false))
        XCTAssertTrue(EditorNoteAvailability.addToInbox.appliesToKeys(hasKeyboard: true))
        XCTAssertTrue(EditorNoteAvailability.copy.appliesToKeys(hasKeyboard: true))
        // And with the keyboard, only if the command applies.
        XCTAssertFalse(EditorNoteAvailability.unavailable(reason: EditorNoteAvailability.saveFirst).appliesToKeys(hasKeyboard: true))
    }

    func testTheTitlesFollowTheForm() {
        XCTAssertEqual(EditorNoteAvailability.addToInbox.commandTitle, "Add Note…")
        XCTAssertEqual(EditorNoteAvailability.copy.commandTitle, "Copy as Note…")
        XCTAssertEqual(EditorNoteAvailability.addToInbox.confirmTitle, "Add Note")
        XCTAssertEqual(EditorNoteAvailability.copy.confirmTitle, "Copy")
        XCTAssertEqual(EditorNoteAvailability.saveAndAdd.commandTitle, "Save and Add Note…")
        XCTAssertEqual(EditorNoteAvailability.saveAndCopy.commandTitle, "Save and Copy as Note…")
        XCTAssertEqual(EditorNoteAvailability.saveAndAdd.confirmTitle, "Add Note")
        XCTAssertEqual(EditorNoteAvailability.saveAndCopy.confirmTitle, "Copy")
    }

    func testAKeyAlsoSavesAndAddsWithTheKeyboard() {
        XCTAssertTrue(EditorNoteAvailability.saveAndAdd.appliesToKeys(hasKeyboard: true))
        XCTAssertFalse(EditorNoteAvailability.saveAndAdd.appliesToKeys(hasKeyboard: false))
    }

    func testANoteIsMadeOnlyWhenTheSaveWroteThisBuffer() {
        XCTAssertTrue(EditorNoteSave.proceeds(before: "a\nb\n", savedText: "a\nb\n", isDirty: false))
        XCTAssertFalse(EditorNoteSave.proceeds(before: "a\nb\n", savedText: "a\nb\n", isDirty: true), "typed again while saving")
        XCTAssertFalse(EditorNoteSave.proceeds(before: "a\nb\n", savedText: "a\n", isDirty: false), "the save wrote another text")
        XCTAssertEqual(EditorNoteSave.textChanged, "The text changed while it was saved; no note was made")
        XCTAssertEqual(EditorNoteSave.notSaved, "Not saved, so no note was made", "a save that did not start says so")
    }
}

/// The words of the notes popover and of the target line it shares with the review's tray (#481 N12).
final class EditorNotesPopoverTextTests: XCTestCase {
    func testTheSendButtonNamesItsTarget() {
        XCTAssertEqual(EditorNotesPopoverText.sendTitle(targetName: "Claude"), "Send to Claude")
        XCTAssertEqual(EditorNotesPopoverText.sendTitle(targetName: nil), "Send")
    }

    func testTheHeadingCountsTheNotes() {
        XCTAssertEqual(EditorNotesPopoverText.heading(count: 1), "1 note waiting for the agent")
        XCTAssertEqual(EditorNotesPopoverText.heading(count: 3), "3 notes waiting for the agent")
        XCTAssertEqual(EditorNotesPopoverText.heading(count: 0), "No notes waiting")
    }

    func testTheItemStaysWhileItsPopoverIsOpenEvenAtZeroNotes() {
        XCTAssertTrue(EditorNotesPopoverText.showsItem(count: 2, isPresented: false))
        XCTAssertTrue(EditorNotesPopoverText.showsItem(count: 0, isPresented: true), "the last note was just sent")
        XCTAssertFalse(EditorNotesPopoverText.showsItem(count: 0, isPresented: false))
    }

    func testTheTargetLineIsTheTraysAndSaysWhyAndWhenBlocked() {
        func choice(_ why: ReviewNoteTargets.Why, status: String? = nil) -> ReviewNoteTargets.Choice {
            ReviewNoteTargets.Choice(paneID: "p1", name: "Claude", status: status, why: why)
        }
        XCTAssertEqual(ReviewNoteTargets.line(for: nil), "No agent here: use Copy")
        XCTAssertEqual(ReviewNoteTargets.line(for: choice(.worktree)), "To Claude (in this worktree)")
        XCTAssertEqual(ReviewNoteTargets.line(for: choice(.crewRole("dev"))), "To Claude (crew role dev)")
        XCTAssertEqual(ReviewNoteTargets.line(for: choice(.lastFocused)), "To Claude (last focused)")
        XCTAssertEqual(ReviewNoteTargets.line(for: choice(.chosen, status: "blocked")), "To Claude (chosen), waiting for an answer")
    }
}

final class EditorNoteCopyTests: XCTestCase {
    func testTheTextIsWhatASendWouldPaste() throws {
        var note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "src/a.swift", firstLine: 2, lastLine: 3,
                                                         in: "one\ntwo\nthree\nfour\n", text: "Why this?"))
        note.text = "Why this?"
        let text = EditorNoteCopy.text(for: note, label: "wooloo")
        XCTAssertEqual(text, """
        Review notes on wooloo, 1 note:

        1. src/a.swift, lines 2-3
        >  two
        >  three
        Why this?

        """)
    }

    func testOneLineIsLineN() throws {
        var note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a.txt", firstLine: 1, lastLine: 1, in: "x\n"))
        note.text = "t"
        XCTAssertTrue(EditorNoteCopy.text(for: note, label: "l").contains("1. a.txt, line 1\n"))
    }

    func testItIsSanitisedAsASendIs() throws {
        var note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a.txt", firstLine: 1, lastLine: 1, in: "a\u{1B}[31mb\n"))
        note.text = "ok\u{1B}"
        let text = EditorNoteCopy.text(for: note, label: "l")
        XCTAssertFalse(text.contains("\u{1B}"))
        XCTAssertTrue(text.contains("a[31mb"))
    }
}

#if os(macOS)
@MainActor
final class EditorNoteModelTests: XCTestCase {
    private var directory: URL!
    private var file: ReviewNotesFile!
    private var inboxes: ReviewNoteInboxes!
    private var copied: [String] = []
    private var announced: [String] = []
    private let text = "one\ntwo\nthree\nfour\n"

    override func setUp() {
        directory = NoteFixture.temporaryDirectory()
        file = ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json"))
        inboxes = ReviewNoteInboxes()
        copied = []
        announced = []
    }

    override func tearDown() {
        ReviewNotesFile.flush()
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeModel() -> EditorNoteModel {
        EditorNoteModel(.init(inbox: { [inboxes, file] in inboxes!.inbox(context: $0, root: $1, file: file!) },
                              copy: { [weak self] text in guard let self else { return }; copied.append(text) },
                              announce: { [weak self] text in guard let self else { return }; announced.append(text) }))
    }

    private func makeHost(_ resolved: EditorWorktree.Resolved?, disk: WorkspaceDiskVersion? = nil) -> EditorHostActions {
        var host = EditorHostActions()
        host.worktreeOfFile = { _ in resolved }
        host.diskVersion = { _ in disk }
        return host
    }

    private func makeRequest(selection: NSRange = NSRange(location: 4, length: 3), text: String? = nil,
                         source: EditorNoteSource = EditorNoteSource()) -> EditorNoteModel.Request {
        .init(path: "a.txt", savedText: text ?? self.text, selection: selection, version: "v1", source: source,
              context: nil, label: "Space")
    }

    func testANoteIsInTheInboxReviewShowsForTheWorktree() async throws {
        let model = makeModel()
        await model.begin(makeRequest(), using: makeHost(.init(root: "/tmp/repo", path: "src/a.txt")))
        let draft = try XCTUnwrap(model.draft)
        XCTAssertEqual(draft.note.path, "src/a.txt", "the path in the worktree, not in the Space")
        XCTAssertEqual(draft.note.anchoring, .workTree)
        XCTAssertEqual(model.place(of: draft), "line 2")
        model.confirm(text: "Why?")
        XCTAssertNil(model.draft)
        // The inbox a review of that worktree opens, spelled as Review spells it (a trailing slash is not a place).
        let review = inboxes.inbox(context: nil, root: ReviewWorktrees.normalized("/tmp/repo/"), file: file)
        XCTAssertEqual(review.notes.map(\.text), ["Why?"])
        XCTAssertTrue(review === model.inbox(context: nil))
        XCTAssertTrue(copied.isEmpty, "nothing is copied or sent")
        XCTAssertEqual(announced, ["Note added, line 2 of src/a.txt"])
    }

    func testTheInboxIsOfTheDocumentsMachineAndSession() async {
        let model = makeModel()
        var request = makeRequest()
        request.context = "ssh|box|work"
        await model.begin(request, using: makeHost(.init(root: "/srv/repo", path: "a.txt")))
        model.confirm(text: "Remote")
        XCTAssertEqual(inboxes.inbox(context: "ssh|box|work", root: "/srv/repo", file: file).notes.count, 1)
        XCTAssertEqual(inboxes.inbox(context: nil, root: "/srv/repo", file: file).notes.count, 0)
    }

    func testOutsideGitTheNoteIsCopiedAndNothingIsStored() async throws {
        let model = makeModel()
        await model.begin(makeRequest(), using: makeHost(nil))
        XCTAssertEqual(model.mode, .copy)
        XCTAssertEqual(model.placement, .outsideGit)
        model.confirm(text: "Look")
        XCTAssertNil(model.draft)
        XCTAssertEqual(copied.count, 1)
        XCTAssertTrue(copied[0].hasPrefix("Review notes on Space, 1 note:\n\n1. a.txt, line 2\n"))
        XCTAssertTrue(copied[0].hasSuffix("Look\n"))
        XCTAssertNil(model.inbox(context: nil), "there is no worktree to have an inbox")
        XCTAssertEqual(announced, ["Copied the note to the clipboard"])
    }

    func testUnsavedEditsMakeNoNote() async {
        let model = makeModel()
        var source = EditorNoteSource()
        source.isDirty = true
        await model.begin(makeRequest(source: source), using: makeHost(.init(root: "/tmp/repo", path: "a.txt")))
        XCTAssertNil(model.draft)
        XCTAssertNil(model.problem, "the command was unavailable, not an error")
    }

    func testAFileChangedOnDiskMakesNoNoteAndSaysToReload() async {
        let model = makeModel()
        let resolved = EditorWorktree.Resolved(root: "/tmp/repo", path: "a.txt")
        await model.begin(makeRequest(), using: makeHost(resolved, disk: .present("v2")))
        XCTAssertNil(model.draft)
        XCTAssertEqual(model.problem, "Reload first: the file changed on disk")
        XCTAssertEqual(announced, ["Reload first: the file changed on disk"])
        await model.begin(makeRequest(), using: makeHost(resolved, disk: .missing))
        XCTAssertNil(model.draft, "a file that is gone is not the file the editor read")
        XCTAssertEqual(model.problem, "Reload first: the file changed on disk")
    }

    func testAFileThatIsTheSameOnDiskOrCannotBeToldIsNoted() async {
        let model = makeModel()
        let resolved = EditorWorktree.Resolved(root: "/tmp/repo", path: "a.txt")
        await model.begin(makeRequest(), using: makeHost(resolved, disk: .present("v1")))
        XCTAssertNotNil(model.draft)
        model.cancel()
        await model.begin(makeRequest(), using: makeHost(resolved, disk: nil))
        XCTAssertNotNil(model.draft)
        XCTAssertNil(model.problem)
    }

    func testALineTooLongToNoteSaysSo() async {
        let model = makeModel()
        let long = String(repeating: "x", count: ReviewNoteWorkTree.maximumAnchorBytes + 1)
        await model.begin(makeRequest(selection: NSRange(location: 0, length: 0), text: long + "\nshort\n"),
                          using: makeHost(.init(root: "/tmp/repo", path: "a.txt")))
        XCTAssertNil(model.draft)
        XCTAssertEqual(model.problem, "A line of the selection is too long to note")
        model.dismissProblem()
        XCTAssertNil(model.problem)
    }

    func testAFullInboxKeepsTheComposerOpenWithItsMessage() async throws {
        let model = makeModel()
        let resolved = EditorWorktree.Resolved(root: "/tmp/repo", path: "a.txt")
        let inbox = inboxes.inbox(context: nil, root: "/tmp/repo", file: file)
        for index in 0..<ReviewNoteList.maximumNotes {
            var note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "f\(index).txt", firstLine: 1, lastLine: 1, in: "x\n"))
            note.text = "n"
            try inbox.add(note)
        }
        await model.begin(makeRequest(), using: makeHost(resolved))
        model.confirm(text: "One more")
        XCTAssertNotNil(model.draft, "the text is kept")
        XCTAssertEqual(model.composerError, ReviewNoteList.Refusal.full.message)
        XCTAssertEqual(inbox.notes.count, ReviewNoteList.maximumNotes)
    }

    func testCancellingAddsNothing() async {
        let model = makeModel()
        await model.begin(makeRequest(), using: makeHost(.init(root: "/tmp/repo", path: "a.txt")))
        model.cancel()
        XCTAssertNil(model.draft)
        XCTAssertEqual(inboxes.inbox(context: nil, root: "/tmp/repo", file: file).notes.count, 0)
    }

    func testTheWorktreeIsAskedAgainAtEveryCommand() async {
        let model = makeModel()
        await model.begin(makeRequest(), using: makeHost(nil))
        XCTAssertEqual(model.placement, .outsideGit)
        model.cancel()
        await model.begin(makeRequest(), using: makeHost(.init(root: "/tmp/repo", path: "a.txt")))
        XCTAssertEqual(model.placement, .worktree)
        XCTAssertEqual(model.mode, .addToInbox)
    }

    func testResolvingFeedsTheCountAndResetForgetsIt() async {
        let model = makeModel()
        await model.resolve(path: "a.txt", using: makeHost(.init(root: "/tmp/repo", path: "a.txt")))
        XCTAssertEqual(model.resolved?.root, "/tmp/repo")
        XCTAssertNotNil(model.inbox(context: nil))
        model.reset()
        XCTAssertNil(model.resolved)
        XCTAssertEqual(model.placement, .unknown)
    }

    func testTheKeyboardSignalReportsOnlyChanges() {
        let focus = EditorKeyboardFocus()
        var changes: [Bool] = []
        focus.onChange = { changes.append($0) }
        XCTAssertFalse(focus.hasKeyboard)
        focus.report(false)
        XCTAssertTrue(changes.isEmpty, "nothing changed")
        focus.report(true)
        focus.report(true)
        XCTAssertTrue(focus.hasKeyboard)
        focus.report(false)
        focus.destroy()
        XCTAssertEqual(changes, [true, false])
        XCTAssertFalse(focus.hasKeyboard)
    }

    func testTheStatusItemCountsNotes() {
        XCTAssertEqual(EditorNotesItem.title(count: 1), "1 note")
        XCTAssertEqual(EditorNotesItem.title(count: 3), "3 notes")
    }

    func testTheContextMenuItemFollowsTheCommand() {
        let coordinator = EditorNotesMenuCoordinator()
        var performed: [NSRange?] = []
        coordinator.perform = { performed.append($0) }
        coordinator.availability = { .unavailable(reason: EditorNoteAvailability.saveFirst) }
        var item = coordinator.items()[0]
        XCTAssertEqual(item.title, "Add Note…")
        XCTAssertEqual(item.toolTip, "Save first: the agent reads the file on disk")
        coordinator.availability = { .copy }
        item = coordinator.items()[0]
        XCTAssertEqual(item.title, "Copy as Note…")
        XCTAssertNil(item.toolTip)
        _ = (item.target as? NSObject)?.perform(item.action, with: item)
        XCTAssertEqual(performed.count, 1)
    }

    /// A menu enables whatever answers its action, so the item is disabled by validation and not by `isEnabled`.
    func testTheMenuValidatesTheItemAgainstTheCommand() {
        let coordinator = EditorNotesMenuCoordinator()
        coordinator.availability = { .unavailable(reason: EditorNoteAvailability.saveFirst) }
        let menu = NSMenu()
        menu.addItem(coordinator.items()[0])
        menu.update()
        XCTAssertFalse(menu.items[0].isEnabled, "the buffer has unsaved edits")
        coordinator.availability = { .addToInbox }
        menu.update()
        XCTAssertTrue(menu.items[0].isEnabled)
        coordinator.availability = { .unavailable(reason: nil) }
        menu.update()
        XCTAssertFalse(menu.items[0].isEnabled)
    }
}
#endif
