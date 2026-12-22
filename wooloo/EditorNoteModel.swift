#if os(macOS)
import AppKit
import Combine
import SwiftUI

/// Adding a note from the editor (#448): finds the file's worktree, makes the note on the saved file's lines and
/// shows Review's composer; confirming puts it in the inbox Review shows for that worktree, or, for a file
/// outside Git, on the clipboard. Sending is Review's, from its tray.
@MainActor
final class EditorNoteModel: ObservableObject {
    /// What the model reaches outside itself, replaced in tests.
    @MainActor
    struct Dependencies {
        /// The inbox Review shows for a worktree.
        var inbox: (_ context: String?, _ root: String) -> ReviewNoteInbox = { ReviewNoteInboxes.shared.inbox(context: $0, root: $1) }
        var copy: (String) -> Void = {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString($0, forType: .string)
        }
        var announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    }

    /// What a command needs from the editor when it runs.
    struct Request {
        var path: String
        /// The text on disk, which the note quotes: a dirty buffer is refused before it comes here.
        var savedText: String
        var selection: NSRange
        /// The Git blob hash the document was read or saved at, to tell whether the file changed since.
        var version: String?
        var source: EditorNoteSource
        /// The inbox's context: the document's machine and session.
        var context: String?
        /// Where a copied note says it is from: the Space's name.
        var label: String
    }

    @Published private(set) var placement: EditorNoteSource.Placement = .unknown
    /// The worktree of the file the editor shows, for the status bar's count.
    @Published private(set) var resolved: EditorWorktree.Resolved?
    @Published var draft: ReviewNoteDraft?
    @Published private(set) var composerError: String?
    /// Why the last command made no note, for the person.
    @Published private(set) var problem: String?
    private(set) var mode = EditorNoteAvailability.addToInbox

    // MARK: Marks in the margin (#449)

    /// The lines of the buffer that carry a note, for the margin.
    @Published private(set) var marks: [EditorNoteMark] = []
    /// Some note is found in the saved file but not on a line of the buffer: unsaved edits hide it.
    @Published private(set) var hiddenForEdits = false

    /// What the notes item says while `hiddenForEdits`.
    var notesHint: String? { hiddenForEdits ? EditorNotesItem.unsavedHint : nil }

    /// What the marks are computed from, copied so the work can run off the main thread.
    private struct MarkInput: Sendable {
        var notes: [ReviewNote] = []
        var path: String?
        var saved = ""
        /// The buffer's text while it has unsaved edits and the change bars' diff has handed it over.
        var buffer: String?
        var dirty = false
    }

    private var markInput = MarkInput()
    private var markEpoch = 0
    private var observedInbox: ReviewNoteInbox?
    private var inboxSubscription: AnyCancellable?

    /// Follows the inbox of the file's worktree: its notes are what is marked.
    func setInbox(_ inbox: ReviewNoteInbox?) {
        guard inbox !== observedInbox else { return }
        observedInbox = inbox
        inboxSubscription = inbox?.$list.sink { [weak self] list in
            // Fires before the list is set: it comes with the new notes.
            self?.markInput.notes = list.notes
            self?.refreshMarks()
        }
        if inbox == nil {
            markInput.notes = []
            refreshMarks()
        }
    }

    /// The document changed: its path in the worktree, its saved text, whether it has unsaved edits.
    func setDocument(path: String?, saved: String, dirty: Bool) {
        guard path != markInput.path || saved != markInput.saved || dirty != markInput.dirty else { return }
        markInput.path = path
        markInput.saved = saved
        markInput.dirty = dirty
        if !dirty { markInput.buffer = nil }
        refreshMarks()
    }

    /// The text of the buffer with unsaved edits, from the diff of the change bars, which runs once typing paused.
    func setBuffer(_ text: String) {
        guard markInput.dirty, markInput.buffer != text else { return }
        markInput.buffer = text
        refreshMarks()
    }

    /// Computes the marks off the main thread; a result is applied only if nothing newer was asked since.
    private func refreshMarks() {
        markEpoch += 1
        let epoch = markEpoch
        let input = markInput
        // Nothing to place: no note of this file, so the buffer is never diffed.
        guard let path = input.path, input.notes.contains(where: { $0.path == path }) else {
            apply(EditorNoteMarks.Result())
            return
        }
        // Unsaved edits whose text has not arrived: the marks stay where they are until it does.
        if input.dirty, input.buffer == nil { return }
        Task.detached(priority: .utility) { [weak self] in
            let result = Self.computeMarks(input, path: path)
            await MainActor.run {
                guard let self, self.markEpoch == epoch else { return }
                self.apply(result)
            }
        }
    }

    private nonisolated static func computeMarks(_ input: MarkInput, path: String) -> EditorNoteMarks.Result {
        let savedLines = ReviewNoteWorkTree.lines(of: input.saved)
        var map: ((Int) -> Int?)?
        if input.dirty, let buffer = input.buffer, buffer != input.saved {
            let placed = EditorNoteProjection.map(saved: input.saved, buffer: buffer)
            map = { line in line >= 1 && line <= placed.count ? placed[line - 1].map { $0 + 1 } : nil }
        }
        return EditorNoteMarks.compute(notes: input.notes, path: path, savedLines: savedLines, through: map)
    }

    /// Publishes only what differs from what is shown: a write per keystroke would redraw the editor.
    private func apply(_ result: EditorNoteMarks.Result) {
        if result.marks != marks { marks = result.marks }
        let hidden = result.hiddenForEdits > 0
        if hidden != hiddenForEdits { hiddenForEdits = hidden }
    }

    private var dependencies: Dependencies
    private var target: (inbox: ReviewNoteInbox?, label: String)?

    init(_ dependencies: Dependencies? = nil) { self.dependencies = dependencies ?? Dependencies() }

    /// Looks the file's worktree up, for the availability and the count. The host's `worktreeOfFile` is
    /// `EditorWorktree.worktree(ofFile:at:)` in the app.
    func resolve(path: String, using host: EditorHostActions) async {
        let found = await host.worktreeOfFile(path)
        guard !Task.isCancelled else { return }
        resolved = found
        placement = found == nil ? .outsideGit : .worktree
    }

    /// Forgets the answer, as when the document or its Space changes.
    func reset() {
        resolved = nil
        placement = .unknown
    }

    func inbox(context: String?) -> ReviewNoteInbox? {
        resolved.map { dependencies.inbox(context, $0.root) }
    }

    /// The command: makes the note of the selected lines and opens the composer, or says why it did not.
    func begin(_ request: Request, using host: EditorHostActions) async {
        problem = nil
        composerError = nil
        var source = request.source
        // The worktree is asked again each time (the answer is cached below it), so a repository created or
        // removed since the editor opened is taken into account.
        let found = await host.worktreeOfFile(request.path)
        resolved = found
        placement = found == nil ? .outsideGit : .worktree
        source.placement = placement
        let availability = EditorNoteAvailability.of(source)
        // A buffer with unsaved edits is saved first by the editor (`EditorNoteAvailability.savesFirst`); it never comes here.
        guard availability.isAvailable, !availability.savesFirst else { return }
        // The note quotes the saved text, and the agent reads the file on disk: they must be the same file.
        if let disk = await host.diskVersion(request.path), request.version.map({ disk != .present($0) }) ?? true {
            fail(EditorNoteAvailability.reloadFirst)
            return
        }
        guard let lines = EditorNoteSelection.lines(in: request.savedText, range: request.selection),
              let note = ReviewNoteWorkTree.make(path: found?.path ?? request.path, firstLine: lines.first,
                                                 lastLine: lines.last, in: request.savedText) else {
            fail("A line of the selection is too long to note")
            return
        }
        mode = availability
        target = (found.map { dependencies.inbox(request.context, $0.root) }, request.label)
        draft = ReviewNoteDraft(note: note)
    }

    /// The composer's Add Note or Copy: the inbox refusing the note (it is full) keeps the composer open.
    func confirm(text: String) {
        guard let draft else { return }
        var note = draft.note
        note.text = text
        switch mode {
        case .copy, .saveAndCopy:
            dependencies.copy(EditorNoteCopy.text(for: note, label: target?.label ?? ""))
            dependencies.announce("Copied the note to the clipboard")
        default:
            guard let inbox = target?.inbox else { return }
            do {
                try inbox.add(note)
            } catch {
                composerError = (error as? ReviewNoteList.Refusal)?.message ?? error.localizedDescription
                return
            }
            dependencies.announce("Note added, \(ReviewNoteFormat.place(of: note, resolution: .inFile(start: note.start.line, end: note.end.line))) of \(note.path)")
        }
        self.draft = nil
        composerError = nil
    }

    /// Says why no note was made, as the commands' own refusals do.
    func report(_ message: String) { fail(message) }

    private func fail(_ message: String) {
        problem = message
        dependencies.announce(message)
    }

    func dismissProblem() { problem = nil }

    func cancel() {
        draft = nil
        composerError = nil
    }

    /// The composer's place line: "lines 40-44".
    func place(of draft: ReviewNoteDraft) -> String {
        ReviewNoteFormat.place(of: draft.note, resolution: .inFile(start: draft.note.start.line, end: draft.note.end.line))
    }
}
#endif
