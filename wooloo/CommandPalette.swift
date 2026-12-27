import AppKit
import SwiftUI

/// What the window offers commands for; decides which menu items and palette commands apply.
struct WoolooCommandAvailability: Equatable {
    var isConnected = false
    var hasSpace = false
    var tabCount = 0
    var hasPane = false
    /// The explorer shows a location, which Go to File and project search use.
    var hasFiles = false
    /// The main panel shows a loaded file in the editor or, for Markdown, its preview.
    var hasFileDocument = false
    /// A Git or commit diff is the focused document: Find stays available there and says where to search (#454).
    var hasDiffDocument = false
    /// The loaded file is a preview-only binary document.
    var hasReadOnlyDocument = false
    /// That file's source is shown, so its editor can take cursors.
    var showsSource = false
    /// The palette actions of the editor commands that the shown editor says apply now (see `EditorCommand.editorDecides`).
    var editorActions: Set<String> = []
    /// The palette actions of the explorer commands that apply to its selection; empty unless
    /// the Files or Changes tree has focus.
    var explorerActions: Set<String> = []
    /// The palette actions of the review commands that apply now; empty unless a review view is shown
    /// and registered (none is yet).
    var reviewActions: Set<String> = []
    /// The titles a shown view gives its commands now, by action, where they differ from the usual ones (#481).
    var titles: [String: String] = [:]
    /// A review can be opened from here; false until the review surface exists.
    var canOpenReview = false
    /// Sparkle runs (Release builds) and no check or update is under way.
    var canCheckForUpdates = false
    /// The keyboard is in a terminal whose screen and scrollback wooloo can search (herdr-core).
    var findsInTerminal = false
    /// An agent in this connection waits on a person.
    var hasWaitingAgent = false
    /// An agent in this connection finished and has not been seen.
    var hasFinishedAgent = false
    /// The selected Space has a neighbour on that side, and a move can start now.
    var canMoveSpaceUp = false
    var canMoveSpaceDown = false
    /// herdr-core's layout can't be read, so wooloo changes no Space or tab.
    var layoutLocked = false
    /// A document or Search tab has the main panel, which Close Tab closes rather than a terminal tab.
    var hasFocusedDocument = false
    /// The selected Space is a local herdr-core Space with a folder, which Crew works on.
    var hasCrew = false
    /// The file in the main panel has something to save now, and is not being loaded or saved.
    var canSaveDocument = false
    /// That file is untitled: saving it asks where.
    var hasUntitledDocument = false
    /// A sheet or an alert covers the window. Its commands act on what is behind it, so only `worksOverSheet` applies;
    /// the sheet's own keys, buttons and text editing never come through here.
    var hasSheet = false
}

/// Actions of the open file's editor that the command palette offers. The document view runs
/// them; Find, Go to Line and Undo/Redo Selection are also in the menu bar, the rest stay out of
/// it, whose shortcuts they share (⌘D also splits a pane).
enum EditorCommand: String, CaseIterable {
    case save = "editor_save"
    /// Save, for a file that has no path yet; the File menu lists both. No shortcut: ⌘S asks where too.
    case saveAs = "editor_save_as"
    case find = "editor_find"
    case findAndReplace = "editor_find_replace"
    case findNext = "editor_find_next"
    case findPrevious = "editor_find_previous"
    case goToLine = "editor_go_to_line"
    case selectNextOccurrence = "editor_select_next"
    case selectPreviousOccurrence = "editor_select_previous"
    case selectAllOccurrences = "editor_select_all_occurrences"
    case addCursorAbove = "editor_add_cursor_above"
    case addCursorBelow = "editor_add_cursor_below"
    case undoSelection = "editor_undo_selection"
    case redoSelection = "editor_redo_selection"
    /// The peek at the change the cursor is in, else the next one (#446). ⌥⌘P (#481): ⌥⌘↓ is taken twice already, and
    /// ⌃⌘P is the text view's Emacs alias of Add Cursor Above (`EditorKeyTable`).
    case showChange = "editor_show_change"
    /// What the peek's Revert does, on the change the cursor is in: a buffer edit that ⌘Z undoes (#481).
    case revertChange = "editor_revert_change"
    /// Review on the file's worktree, at the file (#452). No default shortcut.
    case reviewFile = "editor_review_file"
    /// Review at the change the cursor is in, else the next one (#452). No default shortcut.
    case reviewChange = "editor_review_change"
    /// Back and forward through the places the editor jumped from (#453). Named apart from Herdr's "Back to Previous Context".
    case goBack = "editor_go_back"
    case goForward = "editor_go_forward"
    /// The Outline and Inline Git Blame toggles, and the text commands ⌘/, ⌘] and ⌘[ that the editor already took by key (#454).
    case toggleOutline = "editor_toggle_outline"
    case toggleBlame = "editor_toggle_blame"
    case toggleLineComment = "editor_toggle_comment"
    case indentLines = "editor_indent"
    case outdentLines = "editor_outdent"

    var title: String {
        switch self {
        case .save: return "Save"
        case .saveAs: return "Save As…"
        case .find: return "Find…"
        case .findAndReplace: return "Find and Replace…"
        case .findNext: return "Find Next"
        case .findPrevious: return "Find Previous"
        case .goToLine: return "Go to Line…"
        case .selectNextOccurrence: return "Add Next Occurrence to Selection"
        case .selectPreviousOccurrence: return "Add Previous Occurrence to Selection"
        case .selectAllOccurrences: return "Select All Occurrences"
        case .addCursorAbove: return "Add Cursor Above"
        case .addCursorBelow: return "Add Cursor Below"
        case .undoSelection: return "Undo Selection"
        case .redoSelection: return "Redo Selection"
        case .showChange: return "Show Change"
        case .revertChange: return "Revert Change"
        case .reviewFile: return "Review File"
        case .reviewChange: return "Review Change at Cursor"
        case .goBack: return "Go Back in Editor"
        case .goForward: return "Go Forward in Editor"
        case .toggleOutline: return "Toggle Outline"
        case .toggleBlame: return "Toggle Inline Git Blame"
        case .toggleLineComment: return "Toggle Line Comment"
        case .indentLines: return "Indent"
        case .outdentLines: return "Outdent"
        }
    }

    var shortcut: KeyboardShortcut? {
        switch self {
        case .save: return KeyboardShortcut("s", modifiers: .command)
        case .find: return KeyboardShortcut("f", modifiers: .command)
        case .findAndReplace: return KeyboardShortcut("f", modifiers: [.command, .option])
        case .findNext: return KeyboardShortcut("g", modifiers: .command)
        case .findPrevious: return KeyboardShortcut("g", modifiers: [.command, .shift])
        case .goToLine: return KeyboardShortcut("l", modifiers: .command)
        case .selectNextOccurrence: return KeyboardShortcut("d", modifiers: .command)
        // ⌃⌘D works too, but reaches the editor only while macOS's Look Up shortcut, also ⌃⌘D, is off.
        case .selectPreviousOccurrence: return KeyboardShortcut("g", modifiers: [.command, .control])
        case .selectAllOccurrences: return KeyboardShortcut("l", modifiers: [.command, .shift])
        case .addCursorAbove: return KeyboardShortcut(.upArrow, modifiers: [.command, .option])
        case .addCursorBelow: return KeyboardShortcut(.downArrow, modifiers: [.command, .option])
        case .undoSelection: return KeyboardShortcut("u", modifiers: .command)
        case .redoSelection: return KeyboardShortcut("u", modifiers: [.command, .shift])
        case .showChange: return KeyboardShortcut("p", modifiers: [.command, .option])
        case .revertChange: return KeyboardShortcut(.delete, modifiers: [.control, .command])
        case .saveAs, .reviewFile, .reviewChange: return nil
        case .goBack: return KeyboardShortcut("-", modifiers: .control)
        case .goForward: return KeyboardShortcut("-", modifiers: [.control, .shift])
        case .toggleOutline, .toggleBlame: return nil
        case .toggleLineComment: return KeyboardShortcut("/", modifiers: .command)
        case .indentLines: return KeyboardShortcut("]", modifiers: .command)
        case .outdentLines: return KeyboardShortcut("[", modifiers: .command)
        }
    }

    /// Cursor commands and Go to Line need the source editor; saving and finding also work on a
    /// preview.
    /// The commands whose availability the shown editor decides (it knows whether the file has changes, a worktree, unsaved
    /// edits): the palette lists them as available only when the editor says so (`WoolooCommandAvailability.editorActions`).
    var editorDecides: Bool {
        switch self {
        case .showChange, .revertChange, .reviewFile, .reviewChange, .goBack, .goForward, .toggleLineComment, .indentLines,
             .outdentLines:
            return true
        default: return false
        }
    }

    /// The four Find commands, which a diff tab answers with a notice.
    var isFind: Bool {
        switch self {
        case .find, .findAndReplace, .findNext, .findPrevious: return true
        default: return false
        }
    }

    var needsSource: Bool {
        switch self {
        case .save, .saveAs, .find, .findAndReplace, .findNext, .findPrevious, .reviewFile: return false
        default: return true
        }
    }

    /// What the command needs of the open file.
    var requirement: WoolooCommandItem.Requirement {
        switch self {
        case .save: return .savable
        case .saveAs: return .untitled
        default: return needsSource ? .source : isFind ? .findable : .fileDocument
        }
    }
}

/// Where the command palette sends a view's own commands: the view shown registers itself,
/// with which of its commands apply now.
@MainActor
final class PaletteCommandTarget<Command> {
    private var owner: UUID?
    private var handler: ((Command) -> Void)?
    private var available: ((Command) -> Bool)?
    private var titles: ((Command) -> String?)?
    /// Called when what the target answers may have changed, so the window rebuilds its menu and palette lists:
    /// the menu's availability is a snapshot taken when the window re-evaluates, not a live question.
    var onChange: (() -> Void)?
    /// Gives the keyboard back to the view after a palette command ran, where the view has one to give.
    var restoreFocus: (() -> Void)?

    /// `owner` identifies the view, so a view going away does not unregister its replacement.
    /// `titles` is what the view calls a command now where that differs from its usual title ("Save and Add Note…"): a menu
    /// item that writes to disk has to say so.
    func register(_ owner: UUID, available: @escaping (Command) -> Bool = { _ in true },
                  titles: ((Command) -> String?)? = nil, _ handler: @escaping (Command) -> Void) {
        self.owner = owner
        self.available = available
        self.titles = titles
        self.handler = handler
        onChange?()
    }

    func unregister(_ owner: UUID) {
        guard self.owner == owner else { return }
        self.owner = nil
        handler = nil
        available = nil
        titles = nil
        onChange?()
    }

    func invalidate() { onChange?() }

    func isAvailable(_ command: Command) -> Bool { available?(command) ?? false }

    /// The title the view gives the command now, nil for its usual one.
    func title(for command: Command) -> String? { titles?(command) }

    func perform(_ command: Command) { handler?(command) }
}

typealias EditorCommandTarget = PaletteCommandTarget<EditorCommand>
typealias ExplorerCommandTarget = PaletteCommandTarget<ExplorerFileCommand>
extension KeyboardShortcut {
    init(_ key: ReviewKey) {
        let equivalent: KeyEquivalent
        switch key.key {
        case .character(let character): equivalent = KeyEquivalent(character)
        case .up: equivalent = .upArrow
        case .down: equivalent = .downArrow
        case .left: equivalent = .leftArrow
        case .right: equivalent = .rightArrow
        case .delete: equivalent = .delete
        }
        var modifiers: EventModifiers = []
        if key.modifiers.contains(.command) { modifiers.insert(.command) }
        if key.modifiers.contains(.option) { modifiers.insert(.option) }
        if key.modifiers.contains(.control) { modifiers.insert(.control) }
        if key.modifiers.contains(.shift) { modifiers.insert(.shift) }
        self.init(equivalent, modifiers: modifiers)
    }
}

/// The review view shown registers itself here, as the editor and the explorer do.
typealias ReviewCommandTarget = PaletteCommandTarget<ReviewCommand>

extension ExplorerFileCommand {
    /// The explorer commands the palette lists; moving through rows stays on the keys.
    static let paletteCommands: [Self] = [
        .newFile, .newFolder, .rename, .duplicate, .cut, .copy, .paste, .download, .upload, .copyPath, .copyRelativePath,
        .reveal, .openInDefaultApp, .trash, .delete, .findInFolder, .collapseAll, .undo, .redo
    ]

    init?(paletteAction: String) {
        guard let command = Self.paletteCommands.first(where: { $0.paletteAction == paletteAction }) else { return nil }
        self = command
    }

    var paletteAction: String {
        switch self {
        case .newFile: return "explorer_new_file"
        case .newFolder: return "explorer_new_folder"
        case .rename: return "explorer_rename"
        case .duplicate: return "explorer_duplicate"
        case .cut: return "explorer_cut"
        case .copy: return "explorer_copy"
        case .paste: return "explorer_paste"
        case .download: return "explorer_download"
        case .upload: return "explorer_upload"
        case .copyPath: return "explorer_copy_path"
        case .copyRelativePath: return "explorer_copy_relative_path"
        case .reveal: return "explorer_reveal"
        case .openInDefaultApp: return "explorer_open_in_default_app"
        case .trash: return "explorer_trash"
        case .delete: return "explorer_delete"
        case .findInFolder: return "explorer_find_in_folder"
        case .collapseAll: return "explorer_collapse_all"
        case .undo: return "explorer_undo"
        case .redo: return "explorer_redo"
        default: return "explorer_\(self)"
        }
    }

    var paletteTitle: String {
        switch self {
        case .newFile: return "New File…"
        case .newFolder: return "New Folder…"
        case .rename: return "Rename…"
        case .duplicate: return "Duplicate"
        case .cut: return "Cut"
        case .copy: return "Copy"
        case .paste: return "Paste"
        case .download: return "Download…"
        case .upload: return "Upload…"
        case .copyPath: return "Copy Path"
        case .copyRelativePath: return "Copy Relative Path"
        case .reveal: return "Reveal in Finder"
        case .openInDefaultApp: return "Open in Default App"
        case .trash: return "Move to Trash"
        case .delete: return "Delete…"
        case .findInFolder: return "Find in Folder…"
        case .collapseAll: return "Collapse All Folders"
        case .undo: return "Undo File Operation"
        case .redo: return "Redo File Operation"
        default: return "\(self)"
        }
    }
}

/// An app command the menu bar and the command palette both offer, by its shortcut action.
struct WoolooCommandItem: Identifiable, Equatable {
    enum Requirement: Equatable {
        case window, connected, space, pane, files
        /// A file open in the main panel.
        case fileDocument
        /// A file open in the main panel, or a diff (Find).
        case findable
        /// An open file with something to save.
        case savable
        /// An open file that was never saved, so it has no path.
        case untitled
        /// A file's source shown in the editor.
        case source
        /// The focused explorer tree, with a selection the command applies to.
        case explorer
        /// A Space with at least this many tabs.
        case tabs(Int)
        /// The updater can start a check, as the menu item shows.
        case updates
        /// A searchable terminal has the keyboard; otherwise ⌘F stays with the editor.
        case terminalFind
        /// An agent in this connection waits on a person.
        case waitingAgent
        /// An agent in this connection finished and has not been seen.
        case finishedAgent
        /// The selected Space can shift one place up or down.
        case canMoveSpaceUp, canMoveSpaceDown
        /// The selected Space has a crew to manage, show or bring up.
        case crew
        /// A review view is shown and says the command applies.
        case review
        /// A review can be opened from here.
        case openReview
    }

    /// What changes the Space and tab layout, so a locked herdr-core layout turns it off. Closing
    /// a pane and renaming an agent are not here: they keep working.
    static let changesLayout: Set<String> = [
        "new_workspace", "new_tab", "rename_workspace", "close_workspace", "rename_tab", "close_tab",
        "split_vertical", "split_horizontal", "move_workspace_up", "move_workspace_down",
        // Bring Crew Up starts a crew, which files its tabs; Manage Crew and Crew Board only open sheets.
        "bring_crew_up"
    ]

    /// What still applies while a sheet covers the window (#585). Everything else acts on the window's content or opens
    /// something over it: the update check has its own window, and line wrapping is a setting of the app that the diff
    /// in Compare with Disk, a sheet, follows too.
    static let worksOverSheet: Set<String> = ["check_for_updates", "toggle_wrap_lines"]

    let action: String
    let category: String
    let title: String
    let shortcut: KeyboardShortcut?
    let requirement: Requirement

    var id: String { action }
    /// How the palette lists it, for example "Pane: Split Right".
    var label: String { "\(category): \(title)" }

    init(_ action: String, _ category: String, _ title: String, _ shortcut: KeyboardShortcut? = nil,
         requires requirement: Requirement = .window) {
        self.action = action
        self.category = category
        self.title = title
        self.shortcut = shortcut
        self.requirement = requirement
    }

    /// The same command under the title a view gives it now; itself when there is none.
    func titled(_ title: String?) -> Self {
        guard let title else { return self }
        return Self(action, category, title, shortcut, requires: requirement)
    }

    func isAvailable(_ availability: WoolooCommandAvailability) -> Bool {
        if availability.hasSheet, !Self.worksOverSheet.contains(action) { return false }
        if availability.hasReadOnlyDocument,
           action == EditorCommand.save.rawValue || action == EditorCommand.findAndReplace.rawValue { return false }
        if availability.layoutLocked, Self.changesLayout.contains(action) { return false }
        // With a locked layout, ⌘W has no terminal tab to close: only a document.
        if availability.layoutLocked, action == "close_current_tab", !availability.hasFocusedDocument { return false }
        // What the shown editor decides it does not do, wherever it is shown (#446, #452).
        if let command = EditorCommand(rawValue: action), command.editorDecides, !availability.editorActions.contains(action) { return false }
        switch requirement {
        case .window: return true
        case .connected: return availability.isConnected
        case .space: return availability.isConnected && availability.hasSpace
        case .pane: return availability.isConnected && availability.hasPane
        case .files: return availability.hasFiles
        case .fileDocument: return availability.hasFileDocument
        case .findable: return availability.hasFileDocument || availability.hasDiffDocument
        case .savable: return availability.hasFileDocument && availability.canSaveDocument
        case .untitled: return availability.hasFileDocument && availability.canSaveDocument && availability.hasUntitledDocument
        case .source: return availability.hasFileDocument && availability.showsSource
        case .explorer: return availability.explorerActions.contains(action)
        case .tabs(let count): return availability.isConnected && availability.hasSpace && availability.tabCount >= count
        case .updates: return availability.canCheckForUpdates
        case .terminalFind: return availability.isConnected && availability.findsInTerminal
        case .waitingAgent: return availability.isConnected && availability.hasWaitingAgent
        case .finishedAgent: return availability.isConnected && availability.hasFinishedAgent
        case .canMoveSpaceUp: return availability.isConnected && availability.canMoveSpaceUp
        case .canMoveSpaceDown: return availability.isConnected && availability.canMoveSpaceDown
        case .crew: return availability.isConnected && availability.hasCrew
        case .review: return availability.reviewActions.contains(action)
        case .openReview: return availability.canOpenReview
        }
    }

    /// The finds of the three views, which share ⌘F: the review's, the terminal's and the editor's.
    private static let findKeyActions = [ReviewCommand.find.rawValue, "find_in_terminal", EditorCommand.find.rawValue]

    /// The key the menu bar item declares. Only one of the finds may declare ⌘F at a time (#573): of two items that declare
    /// a key, SwiftUI takes it from one as it refreshes them, enabled or not. While none applies, no item declares it: from a
    /// disabled item AppKit does not let the key go to another menu's, and ⌘F did nothing in a terminal after launch until
    /// the Edit menu was opened.
    func menuShortcut(_ availability: WoolooCommandAvailability?) -> KeyboardShortcut? {
        guard Self.findKeyActions.contains(action) else { return shortcut }
        guard let availability else { return nil }
        return action == Self.findKeyActions.first { Self.named($0)?.isAvailable(availability) == true } ? shortcut : nil
    }

    /// The menu shortcut in Mac notation, for example "⇧⌘F".
    var shortcutLabel: String? {
        guard let shortcut else { return nil }
        var label = ""
        if shortcut.modifiers.contains(.control) { label += "⌃" }
        if shortcut.modifiers.contains(.option) { label += "⌥" }
        if shortcut.modifiers.contains(.shift) { label += "⇧" }
        if shortcut.modifiers.contains(.command) { label += "⌘" }
        let names: [Character: String] = [
            KeyEquivalent.return.character: "↩", KeyEquivalent.leftArrow.character: "←",
            KeyEquivalent.rightArrow.character: "→", KeyEquivalent.upArrow.character: "↑",
            KeyEquivalent.downArrow.character: "↓", KeyEquivalent.escape.character: "⎋",
            KeyEquivalent.delete.character: "⌫"
        ]
        let key = shortcut.key.character
        return label + (names[key] ?? String(key).uppercased())
    }

    static func named(_ action: String) -> Self? { all.first { $0.action == action } }

    /// Every command: the menu bar's in menu order, then the editor's and the explorer's.
    static let all: [Self] = appCommands + EditorCommand.allCases.map {
        Self($0.rawValue, "Editor", $0.title, $0.shortcut, requires: $0.requirement)
    } + ExplorerFileCommand.paletteCommands.map {
        Self($0.paletteAction, "Explorer", $0.paletteTitle, $0.shortcut, requires: .explorer)
    } + ReviewCommand.allCases.map {
        Self($0.rawValue, "Review", $0.title, $0.shortcut.map { KeyboardShortcut($0) }, requires: $0.requirement == .openReview ? .openReview : .review)
    }

    private static let appCommands: [Self] = [
        .init("check_for_updates", "wooloo", "Check for Updates…", requires: .updates),
        .init("settings", "Herdr", "Settings…", KeyboardShortcut(",", modifiers: .command)),
        .init("reload_config", "Herdr", "Reload Config", requires: .connected),
        .init("previous_context", "Herdr", "Back to Previous Context"),
        .init("switch_session", "Herdr", "Connections…"),
        .init("setup_herdr", "Herdr", "Set Up Local Herdr…"),
        .init("remote_access", "Herdr", "Remote Access…"),
        .init("help", "Help", "Keyboard Shortcuts"),
        .init("editor_help", "Help", EditorHelp.title),
        .init("command_palette", "View", "Command Palette…", KeyboardShortcut("p", modifiers: [.command, .shift])),
        .init("quick_open", "File", "Go to File…", KeyboardShortcut("p", modifiers: .command), requires: .files),
        .init("go_to_symbol", "File", "Go to Symbol in File…", KeyboardShortcut("o", modifiers: [.command, .shift]),
              requires: .fileDocument),
        .init("go_to_workspace_symbol", "File", "Go to Symbol in Space…", KeyboardShortcut("t", modifiers: [.command, .shift]),
              requires: .files),
        .init("new_workspace", "Space", "New Space", KeyboardShortcut("n", modifiers: [.command, .shift]),
              requires: .connected),
        .init("new_tab", "Space", "New Tab", KeyboardShortcut("t", modifiers: .command), requires: .space),
        // ⌘N stays New Window, and the Files tree takes it for New File… while it has focus.
        .init("new_untitled_file", "File", "New Untitled File", KeyboardShortcut("n", modifiers: [.command, .control]),
              requires: .files),
        .init("close_current_tab", "File", "Close Tab", KeyboardShortcut("w", modifiers: .command)),
        .init("project_search", "Edit", "Find in Space…", KeyboardShortcut("f", modifiers: [.command, .shift])),
        .init("project_replace", "Edit", "Replace in Space…", KeyboardShortcut("h", modifiers: [.command, .shift])),
        .init("toggle_sidebar", "View", "Toggle Sidebar", KeyboardShortcut("b", modifiers: .command)),
        .init("toggle_files_sidebar", "View", "Toggle Files and Changes",
              KeyboardShortcut("b", modifiers: [.command, .shift])),
        .init("refresh_files", "View", "Refresh Files and Repository", KeyboardShortcut("r", modifiers: .command)),
        // No key: VS Code's ⌥Z types Ω in the editor and the terminal.
        .init("toggle_wrap_lines", "View", "Toggle Line Wrapping"),
        .init("rename_workspace", "Space", "Rename Space…", requires: .space),
        .init("close_workspace", "Space", "Close Space…", requires: .space),
        .init("move_workspace_up", "Space", "Move Space Up", KeyboardShortcut(.upArrow, modifiers: [.control, .option, .command]),
              requires: .canMoveSpaceUp),
        .init("move_workspace_down", "Space", "Move Space Down",
              KeyboardShortcut(.downArrow, modifiers: [.control, .option, .command]), requires: .canMoveSpaceDown),
        // No keys: Crew adds no global shortcuts.
        .init("manage_crew", "Crew", "Manage Crew…", requires: .crew),
        .init("crew_board", "Crew", "Crew Board…", requires: .crew),
        .init("bring_crew_up", "Crew", "Bring Crew Up…", requires: .crew),
        .init("previous_tab", "Space", "Previous Tab", KeyboardShortcut("[", modifiers: [.command, .shift]),
              requires: .tabs(2)),
        .init("next_tab", "Space", "Next Tab", KeyboardShortcut("]", modifiers: [.command, .shift]), requires: .tabs(2)),
        .init("rename_tab", "Space", "Rename Tab…", requires: .tabs(1)),
        .init("close_tab", "Space", "Close Tab…", requires: .tabs(1)),
        .init("split_vertical", "Pane", "Split Right", KeyboardShortcut("d", modifiers: .command), requires: .pane),
        .init("split_horizontal", "Pane", "Split Down", KeyboardShortcut("d", modifiers: [.command, .shift]),
              requires: .pane),
        .init("zoom", "Pane", "Zoom Pane", KeyboardShortcut(.return, modifiers: [.command, .shift]), requires: .pane),
        .init("focus_pane_left", "Pane", "Focus Pane Left", KeyboardShortcut(.leftArrow, modifiers: [.command, .option]),
              requires: .pane),
        .init("focus_pane_right", "Pane", "Focus Pane Right",
              KeyboardShortcut(.rightArrow, modifiers: [.command, .option]), requires: .pane),
        .init("focus_pane_up", "Pane", "Focus Pane Up", KeyboardShortcut(.upArrow, modifiers: [.command, .option]),
              requires: .pane),
        .init("focus_pane_down", "Pane", "Focus Pane Down", KeyboardShortcut(.downArrow, modifiers: [.command, .option]),
              requires: .pane),
        .init("close_pane", "Pane", "Close Pane…", requires: .pane),
        .init("next_waiting_agent", "Pane", "Next Agent Needing You", KeyboardShortcut("j", modifiers: [.command, .option]),
              requires: .waitingAgent),
        .init("next_finished_agent", "Pane", "Next Finished Agent", KeyboardShortcut("j", modifiers: [.command, .option, .shift]),
              requires: .finishedAgent),
        .init("find_in_terminal", "Pane", "Find in Terminal…", KeyboardShortcut("f", modifiers: .command),
              requires: .terminalFind),
        .init("copy_pane_cwd", "Pane", "Copy Working Directory", requires: .pane),
        .init("reveal_pane_cwd", "Pane", "Reveal Working Directory in Finder", requires: .pane)
    ]
}

struct CommandPaletteMatch: Equatable {
    let item: WoolooCommandItem
    /// UTF-8 offsets in `item.label` of the matched characters.
    let positions: [Int]
    let isRecent: Bool
    /// The Herdr key binding, when there is one.
    let binding: String?
}

/// The command palette (⇧⌘P): the commands that apply now, recently used first, filtered by the
/// same fuzzy matching as Go to File.
@MainActor
final class CommandPaletteModel: ObservableObject {
    static let recentKey = "CommandPaletteRecent"
    static let maximumRecent = 20

    @Published private(set) var isPresented = false
    @Published var query = "" {
        didSet { if query != oldValue { refresh() } }
    }
    @Published private(set) var results: [CommandPaletteMatch] = []
    @Published var selection = 0

    private let defaults: UserDefaults
    private var items: [WoolooCommandItem] = []
    private var bindings: [String: String] = [:]
    private weak var previousResponder: NSResponder?
    /// What applied when the palette opened, before it took the keyboard: the commands it lists, and the ones it
    /// runs, are judged by this and not by where the keyboard is while it is open (design 2 of #394).
    private(set) var openedWith: WoolooCommandAvailability?
    /// The palette is running the command it selected: `openedWith` decides what applies.
    var isRunningSelection = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var selectedMatch: CommandPaletteMatch? { results.indices.contains(selection) ? results[selection] : nil }

    /// Recently run actions, newest first.
    var recentActions: [String] { defaults.stringArray(forKey: Self.recentKey) ?? [] }

    /// Opens on `items`, the commands that apply now; `bindings` are their Herdr key bindings.
    func present(_ items: [WoolooCommandItem], bindings: [String: String], availability: WoolooCommandAvailability? = nil) {
        previousResponder = NSApp?.keyWindow?.firstResponder
        openedWith = availability
        self.items = items.filter { $0.action != "command_palette" }
        self.bindings = bindings
        isPresented = true
        if query.isEmpty { refresh() } else { query = "" }
    }

    /// Closes, giving the keyboard back to what had it, where a command then runs.
    func dismiss() {
        guard isPresented else { return }
        isPresented = false
        if let view = previousResponder as? NSView, let window = view.window {
            window.makeFirstResponder(view)
        }
        previousResponder = nil
    }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        selection = ((selection + delta) % results.count + results.count) % results.count
    }

    func record(_ action: String) {
        let recent = [action] + recentActions.filter { $0 != action }
        defaults.set(Array(recent.prefix(Self.maximumRecent)), forKey: Self.recentKey)
    }

    /// Lists recent commands first, then the rest alphabetically; a query matches labels such as
    /// "Pane: Split Right".
    private func refresh() {
        let recent = recentActions.compactMap { action in items.first { $0.action == action } }
        let others = items.filter { !recent.contains($0) }.sorted { $0.label < $1.label }
        let ordered = recent + others
        let byLabel = Dictionary(ordered.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
        let query = QuickOpenQuery(self.query)
        let matches: [(WoolooCommandItem, [Int], Bool)]
        if query.terms.isEmpty {
            matches = ordered.map { ($0, [], recent.contains($0)) }
        } else {
            let found = QuickOpenMatcher.match(query, in: QuickOpenIndex(ordered.map(\.label)),
                                               recents: recent.map(\.label), limit: ordered.count) ?? []
            matches = found.compactMap { match in byLabel[match.path].map { ($0, match.positions, match.isRecent) } }
        }
        results = matches.map {
            CommandPaletteMatch(item: $0.0, positions: $0.1, isRecent: $0.2, binding: bindings[$0.0.action])
        }
        selection = 0
    }
}
