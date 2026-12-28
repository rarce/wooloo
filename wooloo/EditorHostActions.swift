import AppKit
import SwiftUI

/// What the window lets the editor do. One value instead of a closure per action, so a feature that needs
/// another action adds one field here and the editor's call sites do not change; every field has a default,
/// so tests and previews set only what they check.
struct EditorHostActions {
    /// A binding to this view's tab made at the moment of asking. SwiftUI answers a binding's value from the copy it was
    /// made with while a view's body runs, and the window reads the editor's commands in its own body: the closures the
    /// editor registers would see the file as it was when they were registered, still loading (0.6.0 Mac checks).
    var liveDocument: (() -> Binding<WorkspaceDocument>)? = nil
    var onSave: () -> Void = {}
    /// Saves, and runs the closure only if the save wrote the file (a save that asks first, or fails, never does):
    /// Save and Add Note (#481 N13). The closure gets the document as the save left it, looked up by its id, so a caller
    /// that read it after the save through an index would not read another tab's. Returns whether a save started; false
    /// says nothing is going to run the closure.
    var onSaveThen: (@escaping (WorkspaceDocument) -> Void) -> Bool = { _ in false }
    var onReload: () -> Void = {}
    /// The file changed on disk under unsaved edits: keep them, so the next save overwrites it.
    var onKeepEdits: () -> Void = {}
    var onCompareDisk: () -> Void = {}
    var onOpenFile: (String) -> Void = { _ in }
    var onOpenInDefaultApp: (String) -> Void = { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) }
    var defaultAppName: (String) -> String? = WorkspaceDocumentView.defaultApplicationName(for:)
    /// Records where the editor is scrolled. The document store looks the document up by id:
    /// the editor's `document`, a binding to its index, can outlive that index when a tab before it closes.
    var onScroll: (CGPoint, EditorScrollAnchor?) -> Void = { _, _ in }
    /// Replaces a range of the document's text while its `textRevision` is still the one given,
    /// by id like `onScroll`, and returns the new revision; nil when the text changed since. Undo
    /// of a cell edit made in a notebook preview goes through it, so it never overwrites other
    /// changes.
    var onReplaceText: (Int, NSRange, String) -> Int? = { _, _, _ in nil }
    /// Opens the review of a file's worktree at a 1-based line of the file, in the scope that lists the change (Staged for
    /// a change that is only staged, else Unstaged). The worktree is the one `EditorWorktree` found for the file: its
    /// root as the Space spells it and the file's path from the repository's top level, for a file on this Mac and on an
    /// SSH machine alike. nil where no review can open from the window.
    var onReviewChange: ((EditorWorktree.Resolved, Int, ReviewScope) -> Void)?
    /// A change tab's link to Review Changes, at the selected change's new line (#417 N2); nil where no review opens.
    var onOpenInReview: ((Int?) -> Void)?
    /// The worktree of a file of the Space, by its path in it: the root as the Space spells it and the file's path
    /// in that worktree (`EditorWorktree.worktree(ofFile:at:)`); nil outside a Git repository.
    var worktreeOfFile: (String) async -> EditorWorktree.Resolved? = { _ in nil }
    /// The file as it is on disk now, by its path in the Space; nil when that cannot be told.
    var diskVersion: (String) async -> WorkspaceDiskVersion? = { _ in nil }
    /// Review's session of the worktree at this root, with the send context of the review's worktree location (#481 N12);
    /// nil where no review opens. The same helper builds the review tab's session.
    var reviewSession: ((String) -> ReviewSession?)?
    /// What ⌥⌘V's walk says, for the window's editors (#481 N11): one per window, so a message of one window does not show over
    /// another's editor. nil in tests and previews, where the walk only announces.
    var walkStatus: EditorWalkStatus?
    /// Whether a Review tab of the worktree at this root is on screen, which keeps its session's list current (#481 N11).
    var reviewIsShown: ((String) -> Bool)?
    /// Opens a file of the worktree at this root, by the path Review lists it under (from the repository's top level), in
    /// an editor tab at its first change: ⌥⌘V's next file (#481 N11). The path goes through `ReviewRepositoryPaths`.
    var onOpenNextFile: ((_ root: String, _ path: String) -> Void)?
    /// Opens Review on the worktree at this root with its notes tray visible (#448); nil where no review opens.
    var onOpenNotes: ((String) -> Void)?
    /// "View Changes" of a file that changed on disk, and dismissing its notice (#444).
    var onViewChanges: () -> Void = {}
    var onDismissChange: () -> Void = {}
    /// Opens the in-app help at a topic (#482).
    var onOpenHelp: (EditorHelp.Topic) -> Void = { _ in }
    /// Notes the place the person is at, just before the editor jumps within a tab (Go to Line, Go to Symbol, Next Change):
    /// the jump history (#453). The store records the jumps that open a file.
    var onJump: () -> Void = {}
    /// A step of Next/Previous Change that lands on this 1-based line: consecutive steps are one jump, from where the walk began.
    var onWalk: (_ landingLine: Int) -> Void = { _ in }
    /// Go Back and Go Forward in the editor, and whether each has somewhere to go.
    var onGoBack: () -> Void = {}
    var onGoForward: () -> Void = {}
    var canGoBack: () -> Bool = { false }
    var canGoForward: () -> Bool = { false }
}
