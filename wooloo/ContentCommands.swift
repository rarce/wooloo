import AppKit
import Combine
import SwiftUI

/// What the Rename alert renames.
enum HerdrRenameTarget: Equatable {
    case workspace(String)
    case tab(String)
    case agent(String)

    var title: String {
        switch self {
        case .workspace: return "Rename Space"
        case .tab: return "Rename Tab"
        case .agent: return "Rename Agent"
        }
    }
}

/// What the Close confirmation closes, with the label it shows.
enum HerdrCloseTarget: Equatable {
    case workspace(String, String)
    case tab(String, String)
    case pane(String)
    case lastTab(String, String)

    var isLastTab: Bool {
        if case .lastTab = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .workspace(_, let label), .lastTab(_, let label): return "Close Space “\(label)”?"
        case .tab(_, let label): return "Close Tab “\(label)”?"
        case .pane(let id): return "Close Pane \(id)?"
        }
    }
}

/// The buttons of the alert a save over a newer file shows, in order.
enum DocumentOverwriteChoice: CaseIterable {
    case overwrite
    case reload
    case cancel

    var title: String {
        switch self {
        case .overwrite: return "Overwrite"
        case .reload: return "Reload"
        case .cancel: return "Cancel"
        }
    }

    /// Reload discards the edits; Cancel also answers Escape.
    var role: ButtonRole? {
        switch self {
        case .overwrite: return nil
        case .reload: return .destructive
        case .cancel: return .cancel
        }
    }

    static func title(_ document: WorkspaceDocument) -> String { "“\(document.title)” changed on disk" }
    static let message = "The file is newer than the version you edited. Overwrite it with your version, or reload it and discard your edits?"
}

extension HerdrStore {
    var selectedWorkspace: WoolooSpace? {
        session?.spaces.first { $0.id == selectedWorkspaceID }
    }

    /// The tabs of the selected Space, in the backend's order.
    var selectedTabs: [WoolooTab] {
        session?.tabs.filter { $0.spaceID == selectedWorkspaceID } ?? []
    }

    /// The panes of the selected tab.
    var selectedPanes: [WoolooPane] {
        session?.panes.filter { $0.tabID == selectedTabID } ?? []
    }
}

/// The main window's own state: sidebars, sheets, the Search tab and the rename or close
/// waiting for confirmation. `ContentView` renders it and `ContentCommands` changes it.
@MainActor
final class ContentWindowModel: ObservableObject {
    @Published var showsSidebar = true
    @Published var showsFilesSidebar = true
    @Published var showsSessionPicker = false
    @Published var showsSettings = false
    /// The in-app help for the editor and Review, and the topic it opens at (#482).
    @Published var showsEditorHelp = false
    var editorHelpTopic = EditorHelp.Topic.changedOnDisk
    @Published var settingsShowShortcuts = false
    @Published var settingsShowRemoteAccess = false
    /// The Settings page last open in this window, to reopen on it: not saved anywhere, and not
    /// published, since nothing draws it.
    var settingsCategory: HerdrSettingsView.Category?
    @Published var requestedSessionName = ""
    /// A document with unsaved edits the user asked to close.
    @Published var pendingCloseDocumentID: String?
    /// The untitled document the Save As sheet asks a path for.
    @Published var saveAsDocumentID: String?
    /// AppKit has a sheet attached to the window: any of its views' sheets, alerts and confirmations, or a file panel.
    @Published private(set) var hasAttachedSheet = false
    /// A sheet covers the window, or one of the window's own is about to: SwiftUI shows one at a time. One answer for the
    /// availability and for the commands themselves, so the two cannot diverge (#482, #585).
    var hasSheet: Bool {
        hasAttachedSheet || showsSettings || showsSessionPicker || showsEditorHelp || saveAsDocumentID != nil
    }

    /// Sheets coming and going, in any window; whichever view presents them: what `sheetChanged` follows.
    static let sheetChanges = NotificationCenter.default.publisher(for: NSWindow.willBeginSheetNotification)
        .merge(with: NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification))

    /// Follows `NSWindow.willBeginSheetNotification` and `didEndSheetNotification` of `window`. A sheet that begins is not
    /// attached yet; when one ends, another may have taken its place.
    func sheetChanged(_ notification: Notification, in window: NSWindow?) {
        guard let window, notification.object as? NSWindow === window else { return }
        let attached = notification.name == NSWindow.willBeginSheetNotification || window.attachedSheet != nil
        if hasAttachedSheet != attached { hasAttachedSheet = attached }
    }
    /// Bumped to reload the explorer and repository views.
    @Published var fileRefreshVersion = 0
    @Published var showsSearchTab = false
    /// Whether the find bar over a herdr-core terminal is visible.
    @Published var showsTerminalFind = false
    /// The terminal that had the keyboard when the find bar opened, which gets it back on close.
    let terminalFindReturnFocus = TerminalFindBar.WeakView()
    /// What each pane's find bar last searched, per connection, pruned when a connection's panes change.
    let terminalFindQueries = TerminalFindQueries()
    weak var commandStore: HerdrStore?
    var renameConnection: HerdrActionConnection?
    var closeConnection: HerdrActionConnection?
    @Published var renameTarget: HerdrRenameTarget? {
        didSet {
            renameConnection = renameTarget == nil ? nil : commandStore.map(HerdrActionConnection.init)
            if renameTarget == nil { (renameAutomaticName, renameCoreText) = (nil, nil) }
        }
    }
    @Published var renameText = ""
    /// The automatic name the Rename alert shows as a placeholder; nil for a stored name.
    var renameAutomaticName: String?
    /// What a herdr-core Rename alert started with, where an unchanged name is not written;
    /// nil elsewhere.
    var renameCoreText: String?

    /// Starts the Rename alert of a Space, tab or agent labelled `label`.
    func prefillRename(_ label: String, automatic: Bool, on store: HerdrStore) {
        let isCore = store.backendKind == .core
        renameAutomaticName = isCore && automatic ? label : nil
        renameText = renameAutomaticName == nil ? label : ""
        renameCoreText = isCore ? renameText : nil
    }
    @Published var closeTarget: HerdrCloseTarget? {
        didSet { closeConnection = closeTarget == nil ? nil : commandStore.map(HerdrActionConnection.init) }
    }
    /// Go to File; `QuickOpenOverlay` observes it.
    /// The command palette; `CommandPaletteOverlay` observes it.
    let commandPalette: CommandPaletteModel

    /// Tests keep the palette's recent commands out of the app's defaults.
    let quickOpen: QuickOpenModel
    /// The shown document's editor, for editor commands from the palette.
    let editor = EditorCommandTarget()
    /// The focused editor's symbols, for `@` in Go to File (⇧⌘O).
    let symbols = EditorSymbolTarget()
    /// The explorer's Files and Changes trees, for their file commands from the palette.
    let explorer = ExplorerCommandTarget()
    /// The review view shown, for the Review menu and the palette.
    let review = ReviewCommandTarget()
    /// The review tabs' sessions.
    let reviews = ReviewSessions()
    /// What ⌥⌘V's walk in the editor says, for this window only (#481 N11).
    let walkStatus = EditorWalkStatus()
    /// Worktrees to choose from for Review Worktree…, while the choice is asked.
    @Published var reviewChoices: [ReviewWorktreeEntry]?
    /// Bumped when the review view's answers to "which commands apply" may have changed (its table gained or lost
    /// the keyboard, its selection moved): `availability` is read from the window each time `ContentView` builds
    /// its commands, so a change that only the review sees must make the window build them again.
    @Published private(set) var reviewRevision = 0
    /// A tab dragged in the tab bar; only the tabs observe it, so hovering redraws only them.
    let tabDrag = TabDragModel()
    let spaceDrag = SpaceDragModel()
    /// Each Space's split panels beside the main panel, by `WorkspaceSessionPersistence.key`;
    /// a Space without splits has none. They last as long as the window.
    @Published var panelLayouts: [String: PanelLayout] = [:]
    /// The panel clicked last; its document takes the editor commands. See `ContentCommands.focusedPanel`.
    private(set) var navigationRevision: UInt64 = 0
    @Published var focusedPanel: PanelContent = .main {
        didSet { if oldValue != focusedPanel { navigationRevision &+= 1 } }
    }

    /// Tests keep the pickers' recent commands and options out of the app's defaults.
    init(defaults: UserDefaults = .standard) {
        quickOpen = QuickOpenModel(defaults: defaults)
        commandPalette = CommandPaletteModel(defaults: defaults)
        review.onChange = { [weak self] in self?.reviewRevision &+= 1 }
    }
}

/// Effects of window commands beyond Herdr and the window, replaceable in tests.
struct ContentCommandEffects {
    /// Reads wooloo's shortcut map and themes again from Herdr's config.
    var reloadAppConfig: () -> Void = {}
    var previousContext: () -> Void = {}
    /// Opens an agent's pane as its sidebar row does; false when the pane is gone.
    var focusAgent: @MainActor (WoolooAgent) -> Bool = { _ in false }
    var createWorkspace: (() -> Void)?
    var isCurrentDestination: () -> Bool = { true }
    var forgetRecentFileResults: () -> Void = { WorkspaceFiles.forgetRecentResults() }
    var toggleLineWrapping: () -> Void = { EditorLineWrapping.toggle() }
    var copy: (String) -> Void = { AppActions.copy($0) }
    var reveal: (String) -> Void = { AppActions.reveal($0) }
    var beep: () -> Void = { NSSound.beep() }
    /// Opens the Spaces of the connection in front, if folded, as choosing a Space there would.
    var expandActiveConnection: @MainActor () -> Void = {}
    /// Opens the selected Space's crew sheet, board or terminal, which `ContentView` owns.
    var openCrew: @MainActor (CrewCommand) -> Void = { _ in }
    /// Says something to VoiceOver.
    var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    /// Takes the keyboard from the window's terminal, returning that terminal. `ContentView`
    /// passes its own window: the command may run while another window is key.
    var releaseTerminalKeyboard: @MainActor () -> NSView? = { TerminalFindBar.releaseKeyboard(in: NSApp.keyWindow) }
    var canCheckForUpdates: @MainActor () -> Bool = { AppUpdater.shared.canCheckForUpdates }
    var checkForUpdates: @MainActor () -> Void = { AppUpdater.shared.checkForUpdates() }
    var reopenSetup: @MainActor () -> Void = { HerdrRuntimeModel.shared.reopenSetup() }
}

/// What shortcuts, menu items and the window's dialogs do to Herdr, the open documents, project
/// search and the window's state. Built by `ContentView` for each use.
@MainActor
struct ContentCommands {
    let window: ContentWindowModel
    let herdr: HerdrStore
    let documents: WorkspaceDocumentStore
    let search: WorkspaceSearchModel
    /// Where project search looks: the explorer's location.
    var explorerLocation: WorkspaceFileLocation?
    /// Production commands validate their captured context against live navigation as well as
    /// the document store. Tests of individual commands may supply their own file location.
    var workspaceContext: WorkspaceContext?
    var effects = ContentCommandEffects()
    /// An action's Herdr key binding in Mac notation, shown in the command palette.
    var bindingLabel: (String) -> String? = { _ in nil }
    /// The selected Space has a crew the Crew commands work on.
    var hasCrew = false

    private func showTerminal() {
        documents.transition(targetContextID: herdr.contextID, targetSpace: herdr.selectedWorkspaceID,
                             intent: .showTerminal, legacyContextID: herdr.machine != nil ? herdr.legacyContextID : nil,
                             machine: herdr.machine)
        focusPanel(.main)
    }

    /// Which commands apply now, for the menu bar and the command palette.
    var availability: WoolooCommandAvailability {
        let document = focusedDocumentID.flatMap(documents.document)
        let hasFileDocument = document.map { $0.kind == .file && !$0.isImage && !$0.isLoading && ($0.version != nil || $0.isUntitled) } ?? false
        let hasDiffDocument = document.map { $0.kind == .change || $0.kind == .commit } ?? false
        let showsSource = document.map {
            $0.isEditable && (!$0.supportsPreview || $0.markdownMode != .preview)
        } ?? false
        var availability = WoolooCommandAvailability(isConnected: herdr.isConnected, hasSpace: herdr.selectedWorkspace != nil,
                                         tabCount: herdr.selectedTabs.count, hasPane: herdr.selectedPaneID != nil && herdr.surfaceLayout?.popupTerminalID == nil,
                                         hasFiles: explorerLocation != nil && acceptsFileAction(at: explorerLocation), hasFileDocument: hasFileDocument, hasDiffDocument: hasDiffDocument,
                                         hasReadOnlyDocument: document?.isReadOnly ?? false,
                                         showsSource: showsSource,
                                         editorActions: Set(EditorCommand.allCases.filter(\.editorDecides)
                                             .filter(window.editor.isAvailable).map(\.rawValue)),
                                         explorerActions: Set(ExplorerFileCommand.paletteCommands
                                             .filter(window.explorer.isAvailable).map(\.paletteAction)),
                                         reviewActions: Set(ReviewCommand.allCases.filter(window.review.isAvailable).map(\.rawValue)),
                                         titles: reviewTitles,
                                         canCheckForUpdates: effects.canCheckForUpdates(),
                                         findsInTerminal: herdr.findsInTerminal && focusedDocumentID == nil,
                                         hasWaitingAgent: !waitingAgents.needsYou.isEmpty,
                                         hasFinishedAgent: !waitingAgents.readyToReview.isEmpty,
                                         canMoveSpaceUp: herdr.selectedWorkspaceID.map { herdr.canMoveWorkspace($0, by: -1) } ?? false,
                                         canMoveSpaceDown: herdr.selectedWorkspaceID.map { herdr.canMoveWorkspace($0, by: 1) } ?? false,
                                         layoutLocked: herdr.layoutLocked,
                                         hasFocusedDocument: focusedDocumentID != nil,
                                         hasCrew: hasCrew)
        // Somewhere to open a review: the selected Space's files, which are a Git worktree or say why not.
        availability.canOpenReview = canOpenReview
        availability.canSaveDocument = document.map { $0.canSave && !$0.isLoading && !$0.isSaving } ?? false
        availability.hasUntitledDocument = document?.isUntitled ?? false
        if availability.hasUntitledDocument { availability.titles[EditorCommand.save.rawValue] = "Save…" }
        availability.hasSheet = window.hasSheet
        return availability
    }

    /// Every agent of this connection, whatever the sidebar's filters show: a request elsewhere
    /// still waits.
    private var waitingAgents: AgentListGroups {
        AgentListGroups(herdr.visibleAgents(inSelectedSpaceOnly: false, followHerdrView: false))
    }

    /// Somewhere to open a review: the selected Space's files, as this window's commands see them now. The menu, the
    /// palette and the Review buttons of the Changes header and the Git bar all read this one answer (#415).
    var canOpenReview: Bool { explorerLocation != nil && acceptsFileAction(at: explorerLocation) }

    private func acceptsFileAction(at location: WorkspaceFileLocation?) -> Bool {
        guard let workspaceContext else { return true }
        let current = WorkspaceContext(store: herdr)
        return effects.isCurrentDestination() && current.space == workspaceContext.space
            && documents.space == current.space && current.fileIdentity == workspaceContext.fileIdentity
            && location?.identity == current.fileIdentity
    }

    /// A link or File/Changes action from an existing document follows that document's own
    /// location, even after the Space's root moves. Its Space must still be current.
    func openRelatedDocument(_ kind: WorkspaceDocumentKind, path: String, sourceID: UUID) {
        guard effects.isCurrentDestination(),
              let source = documents.documents.first(where: { $0.backupID == sourceID }),
              source.space == documents.space else { return }
        if workspaceContext != nil, WorkspaceContext(store: herdr).space != source.space { return }
        documents.open(kind, path: path, at: source.location)
    }

    /// Runs what a menu item, a key or the palette asked for. The menu shows a snapshot, so a sheet that has just come up
    /// is checked here again.
    func perform(_ action: String) {
        guard let command = HerdrCommand(action: action),
              !window.hasSheet || WoolooCommandItem.worksOverSheet.contains(action) else { return }
        perform(command)
    }

    /// Opens the in-app help for the editor and Review, at a topic (the first one from the Help menu).
    func showEditorHelp(_ topic: EditorHelp.Topic = .changedOnDisk) {
        // One sheet at a time: with Settings or Connections shown the flag would stay set and the help appear when they close.
        guard !window.hasSheet else { return }
        window.editorHelpTopic = topic
        window.showsEditorHelp = true
    }

    func perform(_ command: HerdrCommand) {
        // A herdr-core layout wooloo can't read stays as it is, whatever asked: a menu, the
        // palette, a Herdr key binding, or ⌘W's fall-through to the terminal tab.
        if herdr.layoutLocked, command.changesLayout {
            effects.beep()
            return
        }
        if herdr.surfaceLayout?.popupTerminalID != nil {
            switch command {
            case .focusPane, .splitPane, .zoom, .closePane: return
            default: break
            }
        }
        let tabs = herdr.selectedTabs
        switch command {
        case .help:
            window.settingsShowShortcuts = true
            window.settingsShowRemoteAccess = false
            window.showsSettings = true
        case .editorHelp: showEditorHelp()
        case .settings:
            window.settingsShowShortcuts = false
            window.settingsShowRemoteAccess = false
            window.showsSettings = true
        case .remoteAccess:
            window.settingsShowShortcuts = false
            window.settingsShowRemoteAccess = true
            window.showsSettings = true
        case .setUpHerdr: effects.reopenSetup()
        case .checkForUpdates:
            guard effects.canCheckForUpdates() else { return }
            effects.checkForUpdates()
        case .newWorkspace:
            if let create = effects.createWorkspace { create() }
            else { herdr.createWorkspace { _ in showTerminal() } }
        case .newTab:
            herdr.createTab { showTerminal() }
        case .newUntitledFile: newUntitledFile()
        case .cycleTab(let delta):
            guard let tabID = HerdrCommand.tab(delta, from: herdr.selectedTabID, in: tabs.map(\.id)) else { return }
            herdr.select(tabID: tabID)
            showTerminal()
        case .switchTab(let number):
            guard tabs.indices.contains(number - 1) else { return }
            herdr.select(tabID: tabs[number - 1].id)
            showTerminal()
        case .toggleSidebar: window.showsSidebar.toggle()
        case .focusPane(let direction): herdr.focusPane(direction)
        case .splitPane(let direction): herdr.splitPane(direction)
        case .zoom: herdr.zoomPane()
        case .reloadConfig:
            effects.reloadAppConfig()
            // herdr-core reads no configuration to reload: only wooloo's own part of the file is read again.
            if herdr.backendKind != .core { herdr.reloadConfig() }
        case .toggleFilesSidebar: window.showsFilesSidebar.toggle()
        case .toggleWrapLines: effects.toggleLineWrapping()
        case .refreshFiles:
            effects.forgetRecentFileResults()
            window.fileRefreshVersion += 1
        case .previousContext: effects.previousContext()
        case .nextWaitingAgent:
            guard herdr.isConnected, let agent = waitingAgents.nextWaiting(after: herdr.selectedPaneID),
                  effects.focusAgent(agent) else {
                effects.beep()
                return
            }
        case .nextFinishedAgent:
            guard herdr.isConnected, let agent = waitingAgents.nextFinished(after: herdr.selectedPaneID),
                  effects.focusAgent(agent) else {
                effects.beep()
                return
            }
        case .switchSession:
            window.showsSidebar = true
            window.requestedSessionName = herdr.machine == nil ? herdr.sessionName : herdr.lastLocalSessionName
            window.showsSessionPicker = true
        case .renameWorkspace:
            guard let workspace = herdr.selectedWorkspace else { return }
            window.renameTarget = .workspace(workspace.id)
            window.prefillRename(workspace.label, automatic: workspace.automaticName, on: herdr)
        case .closeWorkspace:
            guard let workspace = herdr.selectedWorkspace else { return }
            window.closeTarget = .workspace(workspace.id, workspace.label)
        case .moveWorkspace(let offset):
            guard let workspace = herdr.selectedWorkspace, herdr.moveWorkspace(workspace.id, by: offset) else {
                effects.beep()
                return
            }
            effects.announce(SidebarSpaceCopy.moved(workspace.label, by: offset))
        case .renameTab:
            guard let tab = tabs.first(where: { $0.id == herdr.selectedTabID }) else { return }
            requestRenameTab(tab)
        case .closeTab:
            guard let tab = tabs.first(where: { $0.id == herdr.selectedTabID }) else { return }
            requestCloseTab(tab)
        case .closeCurrentTab:
            if focusedDocumentID == WorkspaceSearchModel.tabID {
                closeSearch()
            } else if let focusedDocumentID {
                closeDocument(focusedDocumentID)
            } else {
                perform(.closeTab)
            }
        case .closePane:
            guard let paneID = herdr.selectedPaneID else { return }
            requestClosePane(paneID)
        case .projectSearch(let replace): openSearch(replace: replace)
        case .quickOpen:
            if window.quickOpen.isPresented {
                window.quickOpen.move(1)
            } else if let explorerLocation, acceptsFileAction(at: explorerLocation) {
                window.commandPalette.dismiss()
                let current = focusedDocumentID.flatMap(documents.document)
                window.quickOpen.present(at: explorerLocation, recents: documents.recentPaths(at: explorerLocation),
                                         current: current?.location == explorerLocation ? current?.path : nil,
                                         symbols: current == nil ? [] : window.symbols.currentSymbols(),
                                         symbolSource: current.map { QuickOpenModel.SymbolSource(document: $0) })
            }
        case .goToSymbol:
            if window.quickOpen.isPresented, window.quickOpen.isSymbolSearch {
                window.quickOpen.move(1)
            } else if let document = focusedDocumentID.flatMap(documents.document), document.kind == .file {
                window.commandPalette.dismiss()
                window.quickOpen.present(at: document.location, recents: documents.recentPaths(at: document.location),
                                         current: document.path, symbols: window.symbols.currentSymbols(),
                                         symbolSource: QuickOpenModel.SymbolSource(document: document), query: "@")
            }
        case .goToWorkspaceSymbol:
            if window.quickOpen.isPresented, window.quickOpen.isWorkspaceSymbolSearch {
                window.quickOpen.move(1)
            } else if let explorerLocation, acceptsFileAction(at: explorerLocation) {
                window.commandPalette.dismiss()
                let current = focusedDocumentID.flatMap(documents.document)
                window.quickOpen.present(at: explorerLocation, recents: documents.recentPaths(at: explorerLocation),
                                         current: current?.location == explorerLocation ? current?.path : nil,
                                         symbols: current == nil ? [] : window.symbols.currentSymbols(),
                                         symbolSource: current.map { QuickOpenModel.SymbolSource(document: $0) }, query: "#")
            }
        case .editor(let command):
            // From the palette, what applied when it opened: its own field has the keyboard now, and Go Back applies only while
            // the editor has it (#453).
            var applicable: WoolooCommandAvailability = availability
            if window.commandPalette.isRunningSelection, let opened = window.commandPalette.openedWith { applicable = opened }
            guard WoolooCommandItem.named(command.rawValue)?.isAvailable(applicable) == true else { return }
            // One path for the key, the menu and the palette: a diff tab is not searched, and says where to search.
            if command.isFind, let id = focusedDocumentID, let document = documents.document(id),
               document.kind == .change || document.kind == .commit {
                documents.showFindNotice(id)
                return
            }
            window.editor.perform(command)
        // Listed only while the tree had focus; the explorer checks its selection again.
        case .explorer(let command):
            window.explorer.perform(command)
        // Offered only while a review view is shown and says the command applies.
        case .review(let command):
            // From the palette, what applied when it opened: the palette's own field has the keyboard now.
            let applicable = window.commandPalette.isRunningSelection ? window.commandPalette.openedWith ?? availability : availability
            guard WoolooCommandItem.named(command.rawValue)?.isAvailable(applicable) == true else { return }
            // These two open a review, so they work with none shown.
            switch command {
            case .openReviewChanges: openReviewChanges()
            case .reviewWorktree: chooseReviewWorktree()
            default: window.review.perform(command)
            }
        case .commandPalette:
            if window.commandPalette.isPresented {
                window.commandPalette.move(1)
            } else {
                window.quickOpen.dismiss()
                let availability = availability
                let items = WoolooCommandItem.all.filter { $0.isAvailable(availability) }.map { $0.titled(availability.titles[$0.action]) }
                let bindings = Dictionary(items.compactMap { item in bindingLabel(item.action).map { (item.action, $0) } },
                                          uniquingKeysWith: { first, _ in first })
                window.commandPalette.present(items, bindings: bindings, availability: availability)
            }
        case .findInTerminal:
            guard herdr.findsInTerminal else { return }
            // Move the keyboard before returning from the shortcut, even on the first search.
            let terminal = effects.releaseTerminalKeyboard()
            if terminal != nil || !window.showsTerminalFind { window.terminalFindReturnFocus.view = terminal }
            window.showsTerminalFind = true
            // A new find (⌘F again with the bar open counts too): the pane may be attached with a deeper history (#483).
            herdr.widenTerminalFindHistory()
            if let field = window.terminalFindReturnFocus.field { field.window?.makeFirstResponder(field) }
        case .crew(let command):
            guard herdr.isConnected, hasCrew else {
                effects.beep()
                return
            }
            effects.openCrew(command)
        case .copyPaneDirectory, .revealPaneDirectory:
            guard let cwd = herdr.selectedPanes.first(where: { $0.id == herdr.selectedPaneID })?.cwd else { return }
            if command == .copyPaneDirectory { effects.copy(cwd) } else { effects.reveal(cwd) }
        }
    }

    /// Opens a path Command-clicked in a terminal pane, found from the pane's directory now: a
    /// file in the editor at its line, as part of the Space inside its root, else on its own
    /// with its folder as root, editable too; a folder on this Mac in Finder.
    @discardableResult
    func openTerminalFile(_ file: TerminalFileReference, paneID: String, resolved: WorkspaceTerminalPath? = nil) -> Task<Void, Never> {
        guard acceptsFileAction(at: explorerLocation) else { return Task {} }
        let machine = herdr.machine
        let session = herdr.sessionName
        let backend: BackendKind? = herdr.backendKind == .core ? .core : nil
        let space = explorerLocation
        let workspaceID = space?.workspaceID ?? herdr.selectedWorkspaceID ?? ""
        let documentSpace = documents.space
        return Task { [herdr, documents, effects] in
            let cwd = resolved == nil ? await herdr.paneDirectory(paneID) : nil
            let found = resolved == nil ? try? await WorkspaceFiles.blocking(on: machine, priority: .userInitiated) {
                try WorkspaceFiles.terminalPath(file.path, cwd: cwd, root: space?.root, machine: machine)
            } : resolved
            guard effects.isCurrentDestination(), documents.space == documentSpace else { return }
            guard let found = found ?? nil else { return effects.beep() }
            if found.isDirectory {
                return machine == nil ? effects.reveal(found.path) : effects.beep()
            }
            let reveal = file.line.map { line in
                WorkspaceDocumentReveal(line: line, range: file.column.map { NSRange(location: max($0 - 1, 0), length: 0) })
            }
            let prefix = space.map { $0.root == "/" ? "/" : $0.root + "/" }
            let relative = prefix.flatMap { found.path.hasPrefix($0) ? String(found.path.dropFirst($0.count)) : nil }
            if let space, let path = found.pathInRoot ?? relative {
                documents.open(.file, path: path, at: space, reveal: reveal, focus: true)
                return
            }
            let folder = (found.path as NSString).deletingLastPathComponent
            let location = WorkspaceFileLocation(machine: machine, session: session, workspaceID: workspaceID,
                                                 workspaceLabel: machine == nil ? (folder as NSString).abbreviatingWithTildeInPath : folder,
                                                 root: folder, backend: backend)
            documents.open(.file, path: (found.path as NSString).lastPathComponent, at: location, reveal: reveal, focus: true)
        }
    }

    /// Runs the command palette's selected command where the keyboard was before it opened.
    func runCommandPaletteSelection() {
        let palette = window.commandPalette
        guard let item = palette.selectedMatch?.item else { return }
        palette.dismiss()
        palette.record(item.action)
        palette.isRunningSelection = true
        perform(item.action)
        palette.isRunningSelection = false
        // A review command leaves the keyboard in the review's table, whatever the command did.
        if ReviewCommand(action: item.action)?.needsTableKeyboard == true { window.review.restoreFocus?() }
    }

    /// Opens Go to File's selected file, at the line and column typed after its name, or creates
    /// the typed file and opens it; the returned task does the creating.
    @discardableResult
    func openQuickOpenSelection() -> Task<Void, Never>? {
        let quickOpen = window.quickOpen
        if let match = quickOpen.selectedSymbol {
            guard effects.isCurrentDestination(), let source = quickOpen.symbolSource,
                  let document = focusedDocumentID.flatMap(documents.document),
                  document.backupID == source.documentID, document.space == source.space,
                  documents.space == source.space else {
                quickOpen.dismiss()
                return nil
            }
            if let workspaceContext {
                let current = WorkspaceContext(store: herdr)
                guard current.destinationID == workspaceContext.destinationID,
                      current.space == workspaceContext.space, current.space == source.space else {
                    quickOpen.dismiss()
                    return nil
                }
            }
            quickOpen.dismiss(restoringFocus: false)
            window.symbols.navigate(to: match.symbol.symbol)
            return nil
        }
        guard let location = quickOpen.location else { return nil }
        // Symbol search deliberately operates on an open document, including one outside the root.
        guard acceptsFileAction(at: location) else { quickOpen.dismiss(); return nil }
        if let match = quickOpen.selectedWorkspaceSymbol {
            quickOpen.dismiss(restoringFocus: false)
            let reveal = WorkspaceDocumentReveal(line: match.item.symbol.line, range: nil)
            documents.open(.file, path: match.item.path, at: location, reveal: reveal, focus: true)
            return nil
        }
        let query = QuickOpenQuery(quickOpen.query)
        let reveal = query.line.map { line in
            WorkspaceDocumentReveal(line: line, range: query.column.map { NSRange(location: max($0 - 1, 0), length: 0) })
        }
        if let path = quickOpen.selectedCreatePath {
            // A listing cut at its limits may not have reached a file that exists; that file is opened.
            let keepingExisting = quickOpen.isPartial || quickOpen.isTruncated
            let documentSpace = documents.space
            return Task { [documents, window, effects] in
                let created = await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                    Result { try WorkspaceFiles.createFile(path, at: location, keepingExisting: keepingExisting) }
                }
                guard effects.isCurrentDestination(), documents.space == documentSpace,
                      acceptsFileAction(at: location) else { return }
                switch created {
                case .success(let isNew):
                    quickOpen.dismiss(restoringFocus: false)
                    documents.open(.file, path: path, at: location, reveal: isNew ? nil : reveal, focus: true)
                    if isNew { window.fileRefreshVersion += 1 }
                case .failure(let failure):
                    quickOpen.fail(failure.localizedDescription)
                }
            }
        }
        guard let match = quickOpen.selectedMatch else { return nil }
        quickOpen.dismiss(restoringFocus: false)
        documents.open(.file, path: match.path, at: location, reveal: reveal, focus: true)
        return nil
    }

    /// Shows the Search tab on the explorer's location and focuses its field. The first time
    /// it is shown, search learns which files have unsaved edits and reloads the documents a
    /// replace writes.
    func openSearch(replace: Bool) {
        guard acceptsFileAction(at: explorerLocation) else { return }
        if !window.showsSearchTab {
            search.hasUnsavedEdits = { [documents] location, path in
                documents.hasUnsavedEdits(at: location, path: path)
            }
            search.didModifyFiles = { [documents, window] location, _ in
                documents.checkDisk(at: location.identity)
                window.fileRefreshVersion += 1
            }
        }
        window.showsSearchTab = true
        if replace { search.showsReplace = true }
        search.setLocation(explorerLocation)
        selectTab(WorkspaceSearchModel.tabID)
    }

    func closeSearch() {
        window.showsSearchTab = false
        documents.forgetSearchTab()
        closePanel(.search)
        if documents.activeID == WorkspaceSearchModel.tabID { documents.activeID = nil }
    }

    /// Opens an empty "Untitled-N" tab at the explorer's location, where saving it starts.
    func newUntitledFile() {
        guard let explorerLocation, acceptsFileAction(at: explorerLocation) else { return }
        documents.newUntitled(at: explorerLocation)
    }

    /// Saves a document; an untitled one first asks where, with the Save As sheet.
    func saveDocument(_ id: String) {
        guard let document = documents.document(id) else { return }
        if document.isUntitled {
            window.saveAsDocumentID = id
        } else {
            documents.save(id) { [window] in window.fileRefreshVersion += 1 }
        }
    }

    /// The titles the shown review or editor gives its review commands now ("Save and Add Note…").
    private var reviewTitles: [String: String] {
        var titles: [String: String] = [:]
        for command in ReviewCommand.allCases {
            if let title = window.review.title(for: command) { titles[command.rawValue] = title }
        }
        return titles
    }

    /// Saves a document and runs `then` only once the file was written: a save that asks first or fails never does.
    /// Save and Add Note (#481 N13).
    /// Returns whether the save started, so a caller that waits for `then` can say why nothing happens.
    /// `then` gets the document as the save left it, found again by its id: a tab closed in the meantime moves the indices.
    func saveDocument(_ id: String, then: @escaping (WorkspaceDocument) -> Void) -> Bool {
        guard let document = documents.document(id), !document.isUntitled else { return false }
        return documents.save(id) { [window, documents] in
            window.fileRefreshVersion += 1
            if let saved = documents.document(id) { then(saved) }
        }
    }

    /// Saves a document over the newer file on disk, as its save asked.
    func overwriteDocument(_ id: String) {
        documents.overwrite(id) { [window] in window.fileRefreshVersion += 1 }
    }

    /// A document whose save would overwrite a newer file on disk, to ask about.
    var overwriteTarget: WorkspaceDocument? {
        documents.documents.first(where: \.asksToOverwrite)
    }

    /// Settles a document's save over a newer file as its alert's button does.
    func resolveOverwrite(_ id: String, _ choice: DocumentOverwriteChoice) {
        switch choice {
        case .overwrite: overwriteDocument(id)
        case .reload: documents.revert(id)
        case .cancel: documents.cancelOverwrite(id)
        }
    }

    /// Saves the Save As sheet's untitled document at the path typed, relative to the Space
    /// root, then refreshes the explorer. Returns the error to show in the sheet, or nil once saved.
    func saveUntitled(as path: String) async -> String? {
        guard let id = window.saveAsDocumentID else { return nil }
        if let error = await documents.saveUntitled(id, as: path) { return error }
        window.saveAsDocumentID = nil
        window.fileRefreshVersion += 1
        return nil
    }

    /// Closes a document, or asks first when it has unsaved edits.
    func closeDocument(_ id: String, force: Bool = false) {
        let review = documents.document(id).flatMap { $0.kind == .review ? $0.location : nil }
        if !documents.close(id, force: force) { window.pendingCloseDocumentID = id } else if let review { window.reviews.close(review) }
    }

    // MARK: Review

    /// The panes of the selected Space, with their agents, for the worktree picker's labels and states.
    var reviewPanes: [ReviewWorktrees.Pane] {
        (herdr.session?.panes ?? []).filter { $0.spaceID == herdr.selectedWorkspaceID }.map { pane in
            let agent = herdr.session?.agents.first { $0.paneID == pane.id }
            return ReviewWorktrees.Pane(cwd: pane.cwd, agent: agent?.name, agentStatus: agent?.statusLabel ?? pane.state.map { "\($0)" })
        }
    }

    /// The focused pane's directory, whose worktree a plain Open Review Changes opens.
    private var focusedPaneDirectory: String? {
        herdr.selectedPaneID.flatMap { id in herdr.session?.panes.first { $0.id == id }?.cwd }
    }

    /// Opens, or shows, the review of the worktree of the focused pane when it is one of the Space's, else of the
    /// Space's own checkout.
    func openReviewChanges() {
        guard let space = explorerLocation, acceptsFileAction(at: space) else { return }
        let (panes, focused) = (reviewPanes, focusedPaneDirectory)
        Task { @MainActor in
            let found = await Self.reviewWorktreeEntries(at: space, panes: panes, focusedDirectory: focused)
            openReview(root: found.focused ?? space.root)
        }
    }

    /// Opens, or shows, the review of the worktree at `root`, a tab per worktree.
    /// `showingNotes` also shows its notes tray, whether the review was open or opens now (#448).
    func openReview(root: String, revealing target: (path: String, line: Int)? = nil, showingNotes: Bool = false) {
        guard let space = explorerLocation, acceptsFileAction(at: space) else { return }
        let location = reviewLocation(root: root, in: space)
        documents.open(.review, path: ".", at: location, focus: true)
        if let target { reviewSession(for: location, in: space).requestReveal(path: target.path, line: target.line) }
        if showingNotes { reviewSession(for: location, in: space).showsNotesOnAppear = true }
    }

    /// Opens, or shows, the review of the worktree of a file the editor has open, at a 1-based line of that file (#452). The
    /// root and the path are the worktree helper's, so the tab is the one `openReview(root:)` gives the worktree; a change
    /// that is only staged enters the Staged scope, which lists it, instead of Review's default.
    func openReview(from worktree: EditorWorktree.Resolved, line: Int, scope: ReviewScope) {
        if scope == .staged {
            openReview(root: worktree.root, entering: ReviewEntry.Target(path: worktree.path, stagedOnly: true), line: line)
        } else {
            openReview(root: worktree.root, revealing: (worktree.path, line))
        }
    }

    /// Opens, or shows, the review of `root` from where changes are listed (the Changes tab's button, its rows, the Git
    /// bar), at the file a person opened when there is one: in the scope that holds it, with the file at the top (#415).
    func openReview(root: String, entering target: ReviewEntry.Target?, line: Int = 0) {
        guard let target else { return openReview(root: root) }
        guard let space = explorerLocation, acceptsFileAction(at: space) else { return }
        let location = reviewLocation(root: root, in: space)
        documents.open(.review, path: ".", at: location, focus: true)
        let session = reviewSession(for: location, in: space)
        session.enter(revealing: target.path, line: line, in: ReviewEntry.scope(for: target, current: session.scope))
    }

    /// The review session of a worktree, as the review tab asks for it: the Space's root only when the Space is local, which
    /// the crew's base branch is read from. One place, so the tab and the editor never build two (#481).
    func reviewSession(for location: WorkspaceFileLocation, in space: WorkspaceFileLocation?) -> ReviewSession {
        window.reviews.session(for: location, spaceRoot: space?.isLocal == true ? space?.root : nil)
    }

    /// The session of the worktree at `root`, ready to send notes: it has the send context of the review's worktree location
    /// (`reviewNoteContext(for:)`), not the Space's, which in a listed worktree would name the Space's agent (#481 N12). A
    /// review tab on screen sets the same context; setting it again is harmless and a session with none is no use to a send.
    func reviewNoteSession(root: String) -> ReviewSession? {
        guard let space = explorerLocation, acceptsFileAction(at: space) else { return nil }
        let location = reviewLocation(root: root, in: space)
        let session = reviewSession(for: location, in: space)
        let context = reviewNoteContext(for: location)
        if session.noteContext?.identity != context.identity { session.noteContext = context }
        return session
    }

    func reviewLocation(root: String, in space: WorkspaceFileLocation) -> WorkspaceFileLocation {
        WorkspaceFileLocation(machine: space.machine, session: space.session, workspaceID: space.workspaceID,
                              workspaceLabel: space.workspaceLabel, root: ReviewWorktrees.normalized(root),
                              backend: space.backend)
    }

    /// ⌥⌘V's next file: the listed `path` of the worktree at `root`, in an editor tab at its first change (#481 N11).
    func openNextReviewFile(_ path: String, root: String) {
        guard let space = explorerLocation, acceptsFileAction(at: space) else { return }
        openReviewFile(path, atFirstChange: true, in: reviewLocation(root: root, in: space))
    }

    /// Opens a file of a reviewed worktree in an editor tab. `path` is the review's: relative to the repository's top
    /// level, which a Space in a folder of its repository is not (`ReviewRepositoryPaths.opening`).
    func openReviewFile(_ path: String, line: Int? = nil, atFirstChange: Bool = false, in worktree: WorkspaceFileLocation) {
        guard let space = explorerLocation, acceptsFileAction(at: space) else { return }
        let repository = window.reviews.repository(for: worktree)
        let opened = repository?.opening(path, in: worktree) ?? (location: worktree, path: path)
        // A file outside the Review's folder is a tab at the top level that still belongs to this Review (#489).
        let reviewRoot = repository?.reviewRoot(for: path, in: worktree)
        // The line is the saved file's. A tab with unsaved edits shows the line where a note's mark is: the saved
        // line moved onto the buffer (a line the edits removed stays as it was, as nothing better is known).
        var target = line
        let id = WorkspaceDocument(space: documents.space, location: opened.location, path: opened.path, kind: .file,
                                   reviewRoot: reviewRoot).id
        if let line, let open = documents.documents.first(where: { $0.id == id }), open.isDirty {
            target = EditorNoteProjection.line(line, saved: open.savedText, buffer: open.text) ?? line
        }
        documents.open(.file, path: opened.path, at: opened.location, reveal: target.map { WorkspaceDocumentReveal(line: $0, range: nil) },
                       focus: true, reviewRoot: reviewRoot)
        if atFirstChange, let index = documents.documents.firstIndex(where: { $0.id == id }) {
            documents.documents[index].revealsFirstChangeUntil = Date().addingTimeInterval(EditorFirstChange.window)
        }
    }

    /// What a review's notes need from this window: who the send would go to, and the paste that shows the terminal
    /// first, because a note is pasted only into a pane that is shown (`ReviewNoteDelivery`).
    func reviewNoteContext(for location: WorkspaceFileLocation) -> ReviewNoteSendContext {
        let (space, panes, herdr) = (explorerLocation, reviewPanes, herdr)
        return ReviewNoteSendContext(
            identity: "\(ObjectIdentifier(herdr).hashValue)|\(herdr.contextID)|\(location.workspaceID)",
            read: { await Self.reviewNoteReading(of: location, space: space, panes: panes, herdr: herdr) },
            deliver: { message, agent in
                showTerminal()
                return await ReviewNoteDelivery.deliver(message, to: agent?.paneID, expecting: agent, in: herdr, copy: { effects.copy($0) })
            },
            copy: { effects.copy($0) },
            refreshLive: { inputs in
                var next = inputs
                next.snapshot = herdr.snapshot
                next.focusHistory = herdr.paneFocusHistory[location.workspaceID] ?? []
                return next
            },
            changes: herdr.objectWillChange.debounce(for: .milliseconds(500), scheduler: RunLoop.main)
                .map { _ in () }.eraseToAnyPublisher())
    }

    /// The worktree's label and the inputs of the target rules, read now: the snapshot, the Space's other
    /// worktrees, and on a local herdr-core session the crew's roles and its own list of live role terminals.
    private static func reviewNoteReading(of location: WorkspaceFileLocation, space: WorkspaceFileLocation?,
                                          panes: [ReviewWorktrees.Pane], herdr: HerdrStore) async -> ReviewNoteSendContext.Reading {
        let worktree = ReviewWorktrees.normalized(location.root)
        var entries: [ReviewWorktreeEntry] = []
        if let space { entries = await reviewWorktreeEntries(at: space, panes: panes, focusedDirectory: nil).entries }
        let entry = entries.first { ReviewWorktrees.normalized($0.path) == worktree }
        let label = [entry?.label ?? (worktree as NSString).lastPathComponent, entry?.branch]
            .compactMap { $0 }.joined(separator: " · ")
        guard let snapshot = herdr.snapshot else { return .init(inputs: nil, label: label) }
        var inputs = ReviewNoteTargets.Inputs(snapshot: snapshot, workspaceID: location.workspaceID, worktree: worktree)
        inputs.otherRoots = entries.map { ReviewWorktrees.normalized($0.path) }.filter { $0 != worktree }
        inputs.focusHistory = herdr.paneFocusHistory[location.workspaceID] ?? []
        if let space, space.isLocal, herdr.machine == nil, herdr.backendKind == .core, let backend = herdr.backend as? CoreSessionBackend {
            inputs.roles = (try? await WorkspaceFiles.blocking(at: space, priority: .userInitiated) { () -> [(name: String, path: String)] in
                guard case .success(let manifest)? = try? CrewManifest.readBlocking(root: space.root) else { return [] }
                return manifest.roles.compactMap { role in manifest.worktreePath(role.name).map { (name: role.name, path: $0) } }
            }) ?? []
            // The crew's own record of where each role runs: a role's terminal carries `crew.tab`, and its address
            // is the pane. A name Herdr shows for an agent is not that record.
            if !inputs.roles.isEmpty {
                inputs.terminals = ((try? await BlockingWork.run {
                    try backend.connectedCrewSession().call("terminal.list", [:], as: CoreListResult.self).terminals
                }) ?? []).compactMap { terminal in
                    guard terminal.state == "live", !terminal.address.contains("/"), let role = terminal.labels["crew.tab"] else { return nil }
                    return ReviewNoteTargets.Terminal(address: terminal.address, role: role)
                }
            }
        }
        return .init(inputs: inputs, label: label)
    }

    /// Lists the Space's worktrees (its checkout, a crew role's, one a pane is in) and opens the one chosen; the
    /// only one opens at once.
    func chooseReviewWorktree() {
        guard let space = explorerLocation, acceptsFileAction(at: space) else { return }
        let panes = reviewPanes
        Task { @MainActor in
            let entries = await Self.reviewWorktreeEntries(at: space, panes: panes, focusedDirectory: nil).entries
            if entries.count <= 1 { openReview(root: entries.first?.path ?? space.root) } else { window.reviewChoices = entries }
        }
    }

    /// The worktrees the review offers, and which of them holds `focusedDirectory`. Local paths are compared after
    /// `realpath`, so `/tmp` and `/private/tmp` are one place; each entry keeps the spelling the Space gave it.
    static func reviewWorktreeEntries(at space: WorkspaceFileLocation, panes: [ReviewWorktrees.Pane], focusedDirectory: String?)
        async -> (entries: [ReviewWorktreeEntry], focused: String?) {
        (try? await WorkspaceFiles.blocking(at: space, priority: .userInitiated) {
            let canonical: (String) -> String = { path in
                ReviewWorktrees.normalized(space.isLocal ? WorkspaceFileWatcher.canonicalPath(path) : path)
            }
            var spelling: [String: String] = [:]
            func register(_ path: String) -> String {
                let key = canonical(path)
                if spelling[key] == nil { spelling[key] = ReviewWorktrees.normalized(path) }
                return key
            }
            var inputs = ReviewWorktrees.Inputs(checkout: register(space.root))
            inputs.panes = panes.map { ReviewWorktrees.Pane(cwd: $0.cwd.map(canonical), agent: $0.agent, agentStatus: $0.agentStatus) }
            inputs.listed = ((try? WorkspaceFiles.repository(at: space))?.worktrees ?? []).map {
                .init(path: register($0.path), branch: $0.branch, isBare: $0.isBare, isPrunable: $0.isPrunable)
            }
            if space.isLocal, case .success(let manifest)? = try? CrewManifest.readBlocking(root: space.root) {
                for role in manifest.roles {
                    if let path = manifest.worktreePath(role.name) { inputs.roles.append((role.name, register(path))) }
                }
            }
            let entries = ReviewWorktrees.entries(inputs)
            let focus = focusedDirectory.map(canonical)
            let focused = focus.flatMap { directory in
                entries.filter { ReviewWorktrees.contains($0.path, directory) }.max { $0.path.count < $1.path.count }
            }
            let named = entries.map {
                ReviewWorktreeEntry(path: spelling[$0.path] ?? $0.path, label: $0.label, branch: $0.branch,
                                    agentStatus: $0.agentStatus, isCheckout: $0.isCheckout)
            }
            return (named, focused.map { spelling[$0.path] ?? $0.path })
        }) ?? ([], nil)
    }

    /// Applies the Rename alert's text. An empty name resets an agent to its detected name, and a
    /// herdr-core Space or tab to its automatic one; on the Herdr TUI it changes neither.
    func commitRename() {
        let label = window.renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { window.renameTarget = nil }
        guard let target = window.renameTarget else { return }
        guard let herdr = window.renameConnection.map({ $0.validStore }) ?? Optional(self.herdr) else { return }
        if case .agent(let id) = target {
            // On herdr-core an unchanged name is not stored: it may be the agent's own.
            if label != window.renameCoreText { herdr.renameAgent(id, to: label.isEmpty ? nil : label) }
            return
        }
        if let initial = window.renameCoreText {
            guard label != initial else { return }
        } else {
            guard !label.isEmpty else { return }
        }
        switch target {
        case .workspace(let id): herdr.renameWorkspace(id, to: label)
        case .tab(let id): herdr.renameTab(id, to: label)
        case .agent: break
        }
    }

    /// The last terminal is a decision about the Space. Keep its live agent/session intact
    /// until the user confirms, so cancelling cannot restart or resume a different session.
    func requestRenameTab(_ tab: WoolooTab) {
        guard !herdr.layoutLocked else { return effects.beep() }
        window.renameTarget = .tab(tab.id)
        window.prefillRename(tab.label, automatic: tab.automaticName, on: herdr)
    }

    func requestCloseTab(_ tab: WoolooTab) {
        guard !herdr.layoutLocked else { return effects.beep() }
        guard let session = herdr.session,
              session.tabs.contains(where: { $0.id == tab.id }) else { return }
        if session.tabs(in: tab.spaceID).count == 1,
           let workspace = session.spaces.first(where: { $0.id == tab.spaceID }) {
            window.closeTarget = .lastTab(workspace.id, workspace.label)
        } else {
            window.closeTarget = .tab(tab.id, tab.label)
        }
    }

    func requestClosePane(_ paneID: String) {
        guard let session = herdr.session,
              let pane = session.panes.first(where: { $0.id == paneID }) else { return }
        if session.panes.filter({ $0.spaceID == pane.spaceID }).count == 1,
           let workspace = session.spaces.first(where: { $0.id == pane.spaceID }) {
            window.closeTarget = .lastTab(workspace.id, workspace.label)
        } else {
            window.closeTarget = .pane(paneID)
        }
    }

    func cancelClose() {
        defer { window.closeTarget = nil }
        // Cancelling an old destination's confirmation must not alter this window's new context.
        if let captured = window.closeConnection, captured.validStore !== herdr { return }
        if case .lastTab(let id, _) = window.closeTarget,
           herdr.session?.spaces.contains(where: { $0.id == id }) == true {
            effects.expandActiveConnection()
            herdr.select(workspaceID: id)
            showTerminal()
        }
    }

    func commitClose() {
        defer { window.closeTarget = nil }
        guard let herdr = window.closeConnection.map({ $0.validStore }) ?? Optional(self.herdr) else { return }
        switch window.closeTarget {
        case .workspace(let id, _), .lastTab(let id, _):
            herdr.closeWorkspace(id)
        case .tab(let id, _): herdr.closeTab(id)
        case .pane(let id): herdr.closePane(id)
        case nil: break
        }
    }
}
