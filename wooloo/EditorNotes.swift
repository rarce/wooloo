import Foundation

// The pure rules of adding a note from the editor (#448): which lines a selection notes, when the command
// applies and what "Copy as Note" copies. Foundation only, so they are tested without a Mac.

/// The lines of a file a selection notes.
enum EditorNoteSelection {
    /// The first and last line, 1-based and counted as `ReviewNoteWorkTree.lines(of:)` counts them (split at
    /// "\n" only), that the UTF-16 `range` covers. A caret notes its own line; a selection that ends at the very
    /// start of a line does not include that line, so one whole line, selected with its newline, is that line
    /// alone. A range beyond the text is cut to it. Nil for an empty text, which has no lines.
    static func lines(in text: String, range: NSRange) -> (first: Int, last: Int)? {
        let total = ReviewNoteWorkTree.lines(of: text).count
        guard total > 0 else { return nil }
        let units = Array(text.utf16)
        let start = min(max(range.location, 0), units.count)
        let end = min(max(range.location + max(range.length, 0), start), units.count)
        func line(containing offset: Int) -> Int {
            var number = 1
            for unit in units[0..<min(offset, units.count)] where unit == 10 { number += 1 }
            return min(number, total)
        }
        let first = line(containing: start)
        // The last character the selection covers; none for a caret.
        let last = end > start ? max(line(containing: end - 1), first) : first
        return (first, last)
    }
}

/// What the command needs to know of the editor to say whether it applies.
struct EditorNoteSource: Equatable {
    /// Where the file is, as far as it is known.
    enum Placement: Equatable {
        /// Not looked up yet: the command is offered, and decides when it runs.
        case unknown
        case worktree
        case outsideGit
    }

    /// A text file in the editor (not an image, a PDF, a binary, a diff or a review, and not loading).
    var isTextFile = true
    /// The source is shown, not a preview.
    var showsSource = true
    var isUntitled = false
    var isDirty = false
    var isEmpty = false
    var placement: Placement = .unknown
}

/// Whether Add Note applies to the editor, and in what form.
enum EditorNoteAvailability: Equatable {
    /// The note goes to the inbox of the file's worktree.
    case addToInbox
    /// The file is not in a Git repository: the note is copied as the text a send would paste.
    case copy
    /// The buffer has unsaved edits: the command saves first, then adds the note to the inbox (#481 N13).
    case saveAndAdd
    /// The same outside a repository: it saves, then copies.
    case saveAndCopy
    /// It does not apply; the reason, when there is one worth saying, is what the context menu's item shows.
    case unavailable(reason: String?)

    static let saveFirst = "Save first: the agent reads the file on disk"
    /// The file changed on disk since the editor read it, so its lines are not the ones the agent would read.
    static let reloadFirst = "Reload first: the file changed on disk"

    static func of(_ source: EditorNoteSource) -> Self {
        guard source.isTextFile, source.showsSource else { return .unavailable(reason: nil) }
        if source.isUntitled { return .unavailable(reason: saveFirst) }
        if source.isEmpty { return .unavailable(reason: nil) }
        let outside = source.placement == .outsideGit
        if source.isDirty { return outside ? .saveAndCopy : .saveAndAdd }
        return outside ? .copy : .addToInbox
    }

    /// The command saves the tab before it makes the note.
    var savesFirst: Bool { self == .saveAndAdd || self == .saveAndCopy }

    var isAvailable: Bool {
        if case .unavailable = self { return false }
        return true
    }

    var reason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }

    /// Whether a key (⌥⌘N) adds the note: the command applies and the editor's text view has the keyboard. The
    /// explorer's tree has its own ⌥⌘N (New Folder), so a panel that was only clicked last does not count.
    func appliesToKeys(hasKeyboard: Bool) -> Bool { hasKeyboard && isAvailable }

    /// Whether the note ends on the clipboard rather than in the inbox.
    var copies: Bool { self == .copy || self == .saveAndCopy }

    /// The composer's confirming button.
    var confirmTitle: String { copies ? "Copy" : "Add Note" }
    /// The command's title, where it says what it will do.
    var commandTitle: String {
        switch self {
        case .copy: "Copy as Note…"
        case .saveAndAdd: "Save and Add Note…"
        case .saveAndCopy: "Save and Copy as Note…"
        default: "Add Note…"
        }
    }
}

/// The text "Copy as Note" puts on the clipboard.
enum EditorNoteCopy {
    /// The message a send of this one note would paste, sanitised as a send sanitises it, with `label` (the
    /// Space's name) where a send names the worktree. The note says "line N" or "lines N-M" of its file.
    static func text(for note: ReviewNote, label: String) -> String {
        let resolution = ReviewNoteResolution.inFile(start: note.start.line, end: note.end.line)
        return ReviewNoteSanitizer.sanitize(ReviewNoteFormat.message(for: [note], worktree: label, resolutions: [note.id: resolution]))
    }
}

/// What a save made for a note leaves the command to do (#481 N13): the note quotes the saved text, so it is made only
/// when the save wrote exactly the buffer the person selected in.
enum EditorNoteSave {
    /// Said when the save did not start: one is in flight, the machine cannot be reached, or the file changed on disk and
    /// the tab asks first. Without it the command would seem to do nothing.
    static let notSaved = "Not saved, so no note was made"
    static let textChanged = "The text changed while it was saved; no note was made"

    /// `before` is the buffer when the command was given; `savedText` and `isDirty` are the document's after the save.
    static func proceeds(before: String, savedText: String, isDirty: Bool) -> Bool {
        !isDirty && savedText == before
    }
}

/// What the notes popover of the status bar says (#481 N12): the notes waiting in the worktree and who a send names. The
/// send itself is Review's (`ReviewSession.sendNotes`), so these are only words.
enum EditorNotesPopoverText {
    /// The send button names who it sends to, as the tray's does.
    static func sendTitle(targetName: String?) -> String { targetName.map { "Send to \($0)" } ?? "Send" }

    static func heading(count: Int) -> String {
        count == 0 ? "No notes waiting" : "\(count) note\(count == 1 ? "" : "s") waiting for the agent"
    }

    /// The status bar's item: there while notes wait, and while its popover is open even at none, so the last send's
    /// status is read where the send was made.
    static func showsItem(count: Int, isPresented: Bool) -> Bool { count > 0 || isPresented }

    /// Said while the buffer has unsaved edits: the agent reads the file on disk, and so does the send.
    static let unsavedRemark = "This file has unsaved edits; the agent reads the file on disk."
}
