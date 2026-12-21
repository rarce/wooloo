import CodeEditSourceEditor
import SwiftUI

/// What the editor's status bar and document menu read and call, handed over by `WorkspaceDocumentView`
/// so those views can live in files of their own without making its state internal. A feature that adds an
/// item and needs another value adds a field here.
struct EditorChromeContext {
    var document: Binding<WorkspaceDocument>
    var cursorPositions: [CursorPosition]
    /// The source editor is on screen (not a preview).
    var showsSource: Bool
    /// The document is editable and has text to work on.
    var showsTextControls: Bool
    var documentStatus: String
    var detectedSyntax: EditorSyntax
    var highlightsSyntax: Bool
    /// The models the items read, not copies of their values, so an item that needs more of one adds nothing here.
    var structure: EditorStructureModel
    var lineChanges: EditorLineChangeCoordinator
    var wrapsLines: Binding<Bool>
    var indentUsesTabs: Binding<Bool>
    var storedIndentWidth: Binding<Int>
    /// `storedIndentWidth` kept to the widths the editor supports.
    var indentWidth: Int
    var showsInlineGitBlame: Binding<Bool>
    var syntaxAssociationsJSON: Binding<String>
    var openGoToLine: () -> Void
    var navigateToSymbol: (SourceSymbol) -> Void
    /// Goes to the next (`true`) or previous uncommitted change of the file (#445).
    var walkChanges: (_ forward: Bool) -> Void
    var openInDefaultApp: () -> Void
    var defaultAppName: (String) -> String?
    /// The inbox of the file's worktree, whose waiting notes the status bar counts; nil while the worktree is not
    /// known, and outside Git.
    var notes: ReviewNoteInbox?
    /// Opens Review on that worktree with its notes tray; nil where no review can open.
    var openNotes: (() -> Void)?
    /// Said by the notes item while the margin hides notes for unsaved edits (#449); nil otherwise.
    var notesHint: String?
    /// Review's session of the file's worktree, which the notes popover sends and copies through (#481 N12): the one the
    /// review tab uses, with its send context for the review's worktree location. nil where no review can open.
    var noteSession: (() -> ReviewSession?)?
    /// Whether the notes popover is open. It lives in the editor, so that Send Notes to Agent… can open it.
    var showsNotesPopover: Binding<Bool> = .constant(false)
    /// The viewed state of the file, shared with Review (#450); nil where no worktree is known.
    var viewed: EditorViewedModel?
    /// "View Changes" and the notice's close button (#444).
    var viewChanges: () -> Void = {}
    var dismissChange: () -> Void = {}
    /// The comparison of the buffer with the disk, which the kept-edits message offers (#451).
    var compareWithDisk: () -> Void = {}
    /// Reads the file again, discarding the unsaved edits; the kept-edits message asks first (#451).
    var reloadFromDisk: () -> Void = {}
    /// Whether that question is open. It lives in the editor, not in the item: the status bar rebuilds its items when
    /// the width crosses a threshold, and an open question must survive that.
    var asksToDiscardKeptEdits: Binding<Bool> = .constant(false)
    /// The entries to Review (#452); nil where no review can open from the window.
    var review: EditorReviewEntries?
    var reviewFile: () -> Void = {}
    var reviewChange: () -> Void = {}
    /// How many changes the file has while it is shown as its Markdown preview, where the changes item does not appear.
    var markdownPreviewChanges = 0
    /// Switches the document to Split.
    var showMarkdownSplit: () -> Void = {}
    /// Makes this document's indentation the default for the files that are not detected or chosen.
    var makeIndentDefault: () -> Void = {}
}

/// What the two entries to Review do now.
struct EditorReviewEntries: Equatable {
    var file: EditorReviewEntry.State
    var change: EditorReviewEntry.State
}
