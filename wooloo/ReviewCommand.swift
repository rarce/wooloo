import Foundation

/// The commands of the review surface (epic #385). Every one is declared here, in the Review menu and
/// in the command palette, and unavailable until a review view registers and says which apply; the
/// issues that implement them add no menu entries. The keys are `shortcut`, the table of #394, checked
/// against the menu, Herdr's keys, the terminals and the Spanish layout.
enum ReviewCommand: String, CaseIterable, Sendable {
    // Opening
    case openReviewChanges = "review_open"
    case reviewWorktree = "review_worktree"
    // Scope
    case scopeUnstaged = "review_scope_unstaged"
    case scopeStaged = "review_scope_staged"
    case scopeAll = "review_scope_all"
    case scopeBranch = "review_scope_branch"
    // Moving
    case nextChange = "review_next_change"
    case previousChange = "review_previous_change"
    case nextFile = "review_next_file"
    case previousFile = "review_previous_file"
    // Hunks and lines
    case stageAndNext = "review_stage_next"
    case unstageAndNext = "review_unstage_next"
    case discard = "review_discard"
    // Files
    case stageFile = "review_stage_file"
    case unstageFile = "review_unstage_file"
    case discardFile = "review_discard_file"
    case stageAllViewed = "review_stage_all_viewed"
    case markViewedAndNextFile = "review_mark_viewed_next"
    // Notes
    case addNote = "review_add_note"
    case sendNotes = "review_send_notes"
    case showNotes = "review_show_notes"
    // Reading
    case expandContext = "review_expand_context"
    case collapseContext = "review_collapse_context"
    case expandAllFiles = "review_expand_all_files"
    case collapseAllFiles = "review_collapse_all_files"
    case toggleSplit = "review_toggle_split"
    case toggleWrap = "review_toggle_wrap"
    case ignoreWhitespace = "review_ignore_whitespace"
    case openAtLine = "review_open_at_line"
    // Copying
    case copyLines = "review_copy_lines"
    case copyOldSide = "review_copy_old_side"
    case copyNewSide = "review_copy_new_side"
    case copyPatch = "review_copy_patch"
    // Everything else
    case find = "review_find"
    case refresh = "review_refresh"

    /// The menu group the command is in; a divider separates groups.
    enum Group: Int, CaseIterable, Sendable {
        case opening, scope, moving, hunks, files, notes, reading, copying, other
    }

    var group: Group {
        switch self {
        case .openReviewChanges, .reviewWorktree: .opening
        case .scopeUnstaged, .scopeStaged, .scopeAll, .scopeBranch: .scope
        case .nextChange, .previousChange, .nextFile, .previousFile: .moving
        case .stageAndNext, .unstageAndNext, .discard: .hunks
        case .stageFile, .unstageFile, .discardFile, .stageAllViewed, .markViewedAndNextFile: .files
        case .addNote, .sendNotes, .showNotes: .notes
        case .expandContext, .collapseContext, .expandAllFiles, .collapseAllFiles, .toggleSplit, .toggleWrap,
             .ignoreWhitespace, .openAtLine: .reading
        case .copyLines, .copyOldSide, .copyNewSide, .copyPatch: .copying
        case .find, .refresh: .other
        }
    }

    var title: String {
        switch self {
        case .openReviewChanges: "Open Review Changes"
        case .reviewWorktree: "Review Worktree…"
        case .scopeUnstaged: "Unstaged Changes"
        case .scopeStaged: "Staged Changes"
        case .scopeAll: "All Changes"
        case .scopeBranch: "Changes Since Branch Point"
        case .nextChange: "Next Change"
        case .previousChange: "Previous Change"
        case .nextFile: "Next File"
        case .previousFile: "Previous File"
        case .stageAndNext: "Stage and Go to Next"
        case .unstageAndNext: "Unstage and Go to Next"
        case .discard: "Discard Change"
        case .stageFile: "Stage File"
        case .unstageFile: "Unstage File"
        case .discardFile: "Discard File Changes"
        case .stageAllViewed: "Stage All Viewed Files"
        case .markViewedAndNextFile: "Mark Viewed and Go to Next File"
        case .addNote: "Add Note…"
        case .sendNotes: "Send Notes to Agent…"
        case .showNotes: "Show Notes"
        case .expandContext: "Expand Context"
        case .collapseContext: "Collapse Context"
        case .expandAllFiles: "Expand All Files"
        case .collapseAllFiles: "Collapse All Files"
        case .toggleSplit: "Toggle Unified and Split"
        case .toggleWrap: "Wrap Lines"
        case .ignoreWhitespace: "Ignore Whitespace"
        case .openAtLine: "Open File at Line"
        case .copyLines: "Copy Lines"
        case .copyOldSide: "Copy Old Side"
        case .copyNewSide: "Copy New Side"
        case .copyPatch: "Copy Patch"
        case .find: "Find in Review…"
        case .refresh: "Refresh Review"
        }
    }

    /// The commands of a group, in menu order.
    static func commands(in group: Group) -> [Self] { allCases.filter { $0.group == group } }

    /// What has to be true for the command to apply, so the issue that implements one changes this file
    /// and not the palette: a registered review view (`reviewActions`), or, for the two that open a
    /// review, somewhere to open one (`canOpenReview`).
    enum Requirement: Sendable {
        case reviewView, openReview
    }

    var requirement: Requirement {
        switch self {
        case .openReviewChanges, .reviewWorktree: .openReview
        default: .reviewView
        }
    }

    init?(action: String) { self.init(rawValue: action) }

    /// The key of the command, or nil when it has none. The table is the one in the design of #394: arrows and
    /// letters only, so it reads the same on every keyboard layout, and none of it is a key of the app's other
    /// menus, of Herdr's defaults or of VoiceOver (⌃⌥), or of the editor's own commands, except that Next and Previous
    /// Change, Add Note… and Mark Viewed and Go to Next File are the editor's as well: it serves them on `window.review`
    /// while it has the keyboard (#445, #448, #450); ⌥⌘N is also the explorer's New Folder, which is why it needs that.
    var shortcut: ReviewKey? {
        switch self {
        case .openReviewChanges: ReviewKey(.character("r"), [.command, .shift])
        case .nextChange: ReviewKey(.down, [.control, .command])
        case .previousChange: ReviewKey(.up, [.control, .command])
        case .nextFile: ReviewKey(.down, [.control, .command, .shift])
        case .previousFile: ReviewKey(.up, [.control, .command, .shift])
        case .stageAndNext: ReviewKey(.character("y"), [.command])
        case .unstageAndNext: ReviewKey(.character("y"), [.command, .shift])
        case .discard: ReviewKey(.delete, [.command])
        case .markViewedAndNextFile: ReviewKey(.character("v"), [.option, .command])
        case .addNote: ReviewKey(.character("n"), [.option, .command])
        case .expandContext: ReviewKey(.right, [.control, .command])
        case .collapseContext: ReviewKey(.left, [.control, .command])
        case .find: ReviewKey(.character("f"), [.command])
        default: nil
        }
    }

    /// Whether the key fires only while the diff table has the keyboard (Next and Previous Change, Add Note… and Mark Viewed
    /// also fire in an editor where they apply: it registers on the review target and answers for them itself). Find needs only the review to be the
    /// focused document: it moves the keyboard into its bar.
    /// Open Review Changes has a key too, and works from anywhere: it needs no review view, so no table.
    var needsTableKeyboard: Bool { shortcut != nil && self != .find && requirement == .reviewView }
}

/// A key as the review's table lists it, with no UI framework in it: `ReviewCommand` stays Foundation-only
/// and the palette turns it into a `KeyboardShortcut`.
struct ReviewKey: Equatable, Hashable, Sendable {
    enum Key: Equatable, Hashable, Sendable {
        case character(Character)
        case up, down, left, right, delete
    }

    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let command = Modifiers(rawValue: 1)
        static let option = Modifiers(rawValue: 2)
        static let control = Modifiers(rawValue: 4)
        static let shift = Modifiers(rawValue: 8)
    }

    let key: Key
    let modifiers: Modifiers

    init(_ key: Key, _ modifiers: Modifiers) {
        self.key = key
        self.modifiers = modifiers
    }
}
