import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var destinations: HerdrDestinations
    @SceneStorage("HerdrConnectionWindowID") private var connectionWindowID = ""
    private let documents: WorkspaceDocumentStore?
    private let window: ContentWindowModel?
    private let search: WorkspaceSearchModel?
    private let managesRuntime: Bool
    private let notifier: HerdrNotifier

    init() {
        let notifier = HerdrNotifier.shared
        _destinations = StateObject(wrappedValue: HerdrDestinations(notifier: notifier, pool: .shared))
        self.notifier = notifier
        documents = nil
        window = nil
        search = nil
        managesRuntime = true
    }

    init(herdr: HerdrStore, documents: WorkspaceDocumentStore? = nil, window: ContentWindowModel? = nil,
         search: WorkspaceSearchModel? = nil) {
        let notifier = HerdrNotifier()
        _destinations = StateObject(wrappedValue: HerdrDestinations(store: herdr, notifier: notifier, pool: nil))
        self.notifier = notifier
        self.documents = documents
        self.window = window
        self.search = search
        managesRuntime = false
    }

    var body: some View {
        DestinationContentView(herdr: destinations.active, destinations: destinations,
                               notifier: notifier, documents: documents, window: window, search: search,
                               managesRuntime: managesRuntime, restorationID: managesRuntime ? $connectionWindowID : nil)
    }
}

private struct DestinationContentView: View {
    /// This view sets the text size for its content, so it cannot read it from the environment.
    private var typography: WoolooTypography { textScale }
    @ObservedObject private var runtime = HerdrRuntimeModel.shared
    private var managesRuntime = true
    @ObservedObject private var herdr: HerdrStore
    @ObservedObject private var destinations: HerdrDestinations
    @StateObject private var window = ContentWindowModel()
    @StateObject private var chrome = IntegratedWindowChrome()
    @State private var tabContentWidth: CGFloat = 0
    @State private var boardSpace: CrewSpace?
    @State private var revokeSpace: CrewSpace?
    /// The crew Space that was selected last, for a Revoke once the connection is lost.
    @State private var lastCrew: CrewSpace?
    /// The waiting and finished rows the list reports as not fully in view (#500); `AgentQueues` decides what that shows.
    @State private var agentRowsNotInView: Set<String> = []
    private struct AgentNavigationNotice {
        let id = UUID()
        let message: String
        /// The connection dropped: the notice offers Connections.
        var disconnected = false
    }
    @State private var agentNavigationNotice: AgentNavigationNotice?
    /// The row the "Needs you" jump went to, outlined for a moment.
    @State private var flashedAgent: String?
    /// What `SidebarMeterFit` measures: HOST and QUOTAS as the user keeps them, the notice above
    /// them, and what the list shows before the first agent row.
    @State private var metersHeight: CGFloat?
    @State private var noticeHeight: CGFloat = 0
    @State private var spacesHeight: CGFloat = 0
    @State private var agentsHeaderHeight: CGFloat = 0
    /// Each connection's listening ports by Space, from its sidebar section, for the status bar's menu.
    @State private var spacePorts: [String: [String: [ListeningPort]]] = [:]
    @FocusState private var keyboardFocusedAgent: String?
    @AccessibilityFocusState(for: .voiceOver) private var voiceOverFocusedAgent: String?
    @State private var focusAfterFilterReset = false
    /// The agent row to move to once the Agents tab replaces the Crew or Board tab.
    @State private var focusAfterShowingAgents: String?
    @State private var agentsTab: AgentsSectionTab = .agents
    @State private var previewCrew = false
    @State private var bringUpCrew = false
    @State private var initialRole: String?
    @StateObject private var crewBoard = CrewBoardModel()
    @StateObject private var crewStart = CrewStartModel()
    @StateObject private var crewRestart = CrewRestartModel()
    @State private var crewSpace: CrewSpace?
    @State private var hoveredTabID: String?
    @StateObject private var shortcutStore = HerdrShortcutStore()
    private var shortcutMap: HerdrShortcutMap { shortcutStore.map }
    @State private var shortcutPrefixActive = false
    @AppStorage(HerdrShortcutMap.previousContextKey) private var previousContextShortcut = "prefix+backspace"
    @ObservedObject private var catalog = HerdrConnectionCatalog.shared
    private let restorationID: Binding<String>?
    /// All panels use the store’s active host; nil is this Mac.
    private var explorerMachine: HerdrMachineProfile? { herdr.machine }
    private var quotaProvidersInSelectedSpace: Set<AgentProvider> {
        guard herdr.selectedWorkspaceID != nil else { return [] }
        return AgentProvider.providers(of: herdr.visibleAgents(inSelectedSpaceOnly: true, followHerdrView: false))
    }
    @StateObject private var documentStore = WorkspaceDocumentStore()
    private var documents: [WorkspaceDocument] { documentStore.visibleDocuments }
    private var activeDocumentID: String? {
        get { documentStore.activeID }
        nonmutating set { documentStore.activeID = newValue }
    }
    /// The focused editor tab's file or changes, for the explorer to select.
    private var activeFile: WorkspaceActiveFile? {
        guard let id = commands.focusedDocumentID, let document = documentStore.document(id),
              document.kind != .commit, !document.isUntitled else { return nil }
        return WorkspaceActiveFile(location: document.location, path: document.path)
    }
    @StateObject private var search = WorkspaceSearchModel()
    private var workspaceContext: WorkspaceContext { WorkspaceContext(store: herdr) }
    private var explorerLocation: WorkspaceFileLocation? { workspaceContext.location }
    @AppStorage("SidebarWidth") private var sidebarWidth = 206.0
    @AppStorage("FilesSidebarWidth") private var filesSidebarWidth = 244.0
    @AppStorage("AgentsInSelectedSpaceOnly") private var agentsInSelectedSpaceOnly = false
    @State private var followsHerdrAgentView = true
    @State private var popupDocument: (session: String, space: String?, tab: String?, document: String)?

    @StateObject private var themes = ThemeStore()
    @ObservedObject private var notifier: HerdrNotifier
    @State private var destinationPanels: [String: PanelContent] = [:]
    @AppStorage(WoolooTypography.baseKey) private var interfaceTextSize = WoolooTypography.defaultBase
    @AppStorage(WoolooTypography.codeKey) private var codeTextSize = WoolooTypography.defaultCode
    private var textScale: WoolooTypography {
        WoolooTypography(base: interfaceTextSize.clamped(to: WoolooTypography.baseRange),
                         code: codeTextSize.clamped(to: WoolooTypography.codeRange))
    }
    private var theme: WoolooTheme { themes.theme }
    private var sidebarBackground: Color { theme.sidebarBackground }
    private var barBackground: Color { theme.barBackground }

    private var selectedWorkspace: WoolooSpace? { herdr.selectedWorkspace }
    private var selectedTabs: [WoolooTab] { herdr.selectedTabs }
    private var selectedPanes: [WoolooPane] { herdr.selectedPanes }


    private func presentPopup(_ terminalID: String?) {
        if terminalID != nil {
            if let activeDocumentID {
                popupDocument = (herdr.contextID, herdr.selectedWorkspaceID, herdr.selectedTabID, activeDocumentID)
                self.activeDocumentID = nil
            }
            window.quickOpen.dismiss()
            window.commandPalette.dismiss()
        } else if let previous = popupDocument {
            popupDocument = nil
            guard activeDocumentID == nil, herdr.contextID == previous.session,
                  herdr.selectedWorkspaceID == previous.space, herdr.selectedTabID == previous.tab,
                  documentStore.document(previous.document) != nil || previous.document == WorkspaceSearchModel.tabID else { return }
            activeDocumentID = previous.document
        }
    }

    init(herdr: HerdrStore, destinations: HerdrDestinations, notifier: HerdrNotifier,
         documents: WorkspaceDocumentStore?, window: ContentWindowModel?, search: WorkspaceSearchModel?, managesRuntime: Bool,
         restorationID: Binding<String>? = nil) {
        self.herdr = herdr
        self.destinations = destinations
        self.notifier = notifier
        self.managesRuntime = managesRuntime
        self.restorationID = restorationID
        if let documents { _documentStore = StateObject(wrappedValue: documents) }
        if let window { _window = StateObject(wrappedValue: window) }
        if let search { _search = StateObject(wrappedValue: search) }
    }

    private var windowContent: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                windowHeader
                if managesRuntime && runtime.showsSetup {
                    HerdrSetupView(runtime: runtime)
                } else {
                    content(totalWidth: geometry.size.width)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 850, minHeight: managesRuntime && runtime.showsSetup ? 580 : 380)
        .preferredColorScheme(theme.colorScheme)
        .environment(\.woolooTheme, theme)
        .environment(\.woolooTypography, textScale)
        .tint(theme.accent)
        .task {
            #if WOOLOO_PROBES
            if let coreSession = ProcessInfo.processInfo.environment["WOOLOO_CORE_SESSION"], !coreSession.isEmpty {
                destinations.configureInitialSession(coreSession, backend: .core)
                destinations.start()
                window.commandStore = destinations.active
                return
            }
            #endif
            if let restorationID, !ProcessInfo.processInfo.arguments.contains("-HerdrLastSession") {
                restorationID.wrappedValue = destinations.restoreWindow(restorationID.wrappedValue)
            }
            if managesRuntime { catalog.acquire() }
            guard !managesRuntime || !runtime.showsSetup else { return }
            guard !Task.isCancelled else { return }
            destinations.start()
            window.commandStore = destinations.active
            if managesRuntime {
                resumeManagedSession()
                if let profiles = await catalog.freshMachines(), destinations.isRunning { destinations.refresh(profiles) }
            }
        }
        .background { DestinationWindowObserver(destinations: destinations).frame(width: 0, height: 0) }
        .background { IntegratedWindowObserver(chrome: chrome).frame(width: 0, height: 0) }
        .onChange(of: runtime.showsSetup) { _, showsSetup in
            guard managesRuntime else { return }
            // Setup held back the notification prompt.
            if !showsSetup { notifier.reloadSettings() }
            guard herdr.machine == nil else { return }
            if showsSetup {
                herdr.stop()
            } else if runtime.setupDismissed {
                destinations.start()
                window.commandStore = destinations.active
                loadMachines()
                shortcutStore.reload()
                resumeManagedSession()
            } else if let core = runtime.chosenCoreSession, runtime.connectedSession == nil {
                // herdr-core chosen instead of the TUI setup: no local Herdr session to open.
                if !destinations.isRunning { destinations.configureInitialSession(core, backend: .core) }
                destinations.start()
                destinations.openCore(session: core)
                window.commandStore = destinations.active
                shortcutStore.reload()
            } else {
                if !destinations.isRunning {
                    destinations.configureInitialSession(runtime.connectedSession ?? herdr.sessionName)
                }
                destinations.start()
                destinations.localSession(runtime.connectedSession ?? herdr.sessionName)
                window.commandStore = destinations.active
                loadMachines()
                shortcutStore.reload()
                if runtime.connectedSession == nil { resumeManagedSession() }
            }
        }
        .focusedSceneValue(\.woolooCommands, WoolooCommandContext(
            availability: commands.availability,
            showsSidebar: window.showsSidebar,
            showsFilesSidebar: window.showsFilesSidebar,
            perform: handleShortcut
        ))
        .onDisappear {
            destinations.stop()
            if managesRuntime { catalog.release() }
            Task {
                do { try await documentStore.flushPersistence() }
                catch { documentStore.persistenceError = error.localizedDescription }
            }
        }
        .overlay { pickers }
        .overlay { HerdrToastStack(notifier: notifier) }
        .overlay { InactiveWindowOverlay(background: theme.contentBackground) }
        .background { TerminalHostObserver(store: herdr, theme: theme).id(herdr.contextID).frame(width: 0, height: 0) }
        .background {
            // Outside the window's environment above, so its sheet is given the theme as the others are: it drew in the
            // default dark theme whatever the window's (#575).
            WorkspaceDiskComparisonPresenter(store: documentStore).frame(width: 0, height: 0)
                .environment(\.woolooTheme, theme)
                .environment(\.woolooTypography, textScale)
        }
        .background { WorkspaceSessionWindowGuard(store: documentStore).frame(width: 0, height: 0) }
    }

    private var windowStart: some View {
        followingPanels(windowContent)
        .onAppear { [destinations, documentStore, window] in
            documentStore.jumpsChanged = { [weak window] in window?.editor.invalidate() }
            documentStore.permitsBackgroundAccess = { [weak destinations] location in
                destinations?.canAccessFiles(at: location) == true
            }
            let configureNavigation = { [weak destinations, weak documentStore, weak window] in
                guard let destinations, let documentStore, let window else { return }
                for store in destinations.stores {
                    store.navigationContext = { [weak destinations, weak documentStore, weak window] in
                        guard let destinations, let documentStore, let window else { return "closed" }
                        return "\(destinations.navigation)|\(destinations.active.contextID)|\(documentStore.navigationRevision)|\(window.navigationRevision)|\(window.focusedPanel)"
                    }
                }
                documentStore.connectionAccessChanged()
            }
            configureNavigation()
            destinations.onConnectionsChanged = configureNavigation
            destinations.onOpenTerminal = { [documentStore, window, destinations] in
                let store = destinations.active
                documentStore.transition(targetContextID: store.contextID, targetSpace: store.selectedWorkspaceID, intent: .showTerminal)
                window.focusedPanel = .main
            }
            destinations.isTerminalVisible = { [documentStore, window] in
                documentStore.activeID == nil && window.focusedPanel == .main
            }
            notifier.reloadSettings(requestsAuthorization: !(managesRuntime && runtime.showsSetup))
        }
        .onReceive(NotificationCenter.default.publisher(for: .woolooLocalConfigSaved)) { _ in
            for store in destinations.stores { store.reloadAgentViewSettings() }
            notifier.reloadSettings()
            notifier.refreshDockBadge()
        }
    }

    // Apart from what starts the window: as one chain, the compiler takes seconds to find its type.
    private var windowBehavior: some View {
        windowStart
        .onChange(of: previousContextShortcut) { _, _ in shortcutStore.reload() }
        .onChange(of: herdr.hasTerminalFindTarget) { _, available in
            if !available { window.showsTerminalFind = false }
        }
        .onChange(of: herdr.selectedPaneID) { _, _ in destinations.acknowledgeVisiblePane() }
        .onChange(of: herdr.surfaceLayout) { _, _ in
            destinations.acknowledgeVisiblePane()
            window.terminalFindQueries.prune(connection: herdr.contextID,
                                             loadedPanes: herdr.snapshot?.panes.map(\.paneID))
        }
        // A connection the window closed takes its remembered queries with it (#485).
        .onChange(of: destinations.stores.map(\.contextID)) { _, _ in
            window.terminalFindQueries.keep(connections: Set(destinations.stores.map(\.contextID)).union([herdr.contextID]))
        }
        .onChange(of: activeDocumentID) { _, _ in destinations.acknowledgeVisiblePane() }
        .onChange(of: destinations.terminalRequestID) { _, _ in showSelectedSpace() }
        .onChange(of: herdr.surfaceLayout?.popupTerminalID) { _, terminalID in presentPopup(terminalID) }
        .onChange(of: workspaceContext, initial: true) { old, new in
            applyWorkspaceTransition(from: old, to: new)
        }
        // Editing a preview keeps it open, so later previews never replace unsaved work.
        .onChange(of: documents.contains { $0.isPreview && $0.isDirty }) { _, edited in
            if edited { documentStore.keepEditedPreviewsOpen() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            destinations.acknowledgeVisiblePane()
            documentStore.checkDisk()
            if managesRuntime { catalog.refresh() }
        }
        .onChange(of: catalog.generation) { _, _ in
            if managesRuntime && catalog.machinesLoaded { destinations.refresh(catalog.machines) }
        }
        .onChange(of: destinations.openedContextIDs) { _, _ in
            documentStore.connectionAccessChanged()
            if !destinations.canAccessActiveDestination { window.showsSettings = false }
        }
        .onReceive(Self.diskChanges) { checkDisk(after: $0) }
        .onReceive(ContentWindowModel.sheetChanges) { window.sheetChanged($0, in: destinations.nativeWindow) }
        // The poll skips a hidden window; one shown again is checked at once, as on activation.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { notification in
            guard let shown = notification.object as? NSWindow, shown === destinations.nativeWindow,
                  shown.occlusionState.contains(.visible), NSApp.isActive else { return }
            documentStore.checkDisk()
        }
        // A window minimized, on another desktop or covered by others has no tab anyone is reading.
        .task {
            await documentStore.pollRemoteDisk(isActive: { [destinations] in
                NSApp.isActive && destinations.nativeWindow?.occlusionState.contains(.visible) != false
            })
        }
    }

    private var windowSheets: some View {
        windowBehavior
        .sheet(item: $crewSpace) { space in
            CrewSpaceView(space: space, connected: liveCrew(space) != nil, previewOnOpen: previewCrew, bringUpOnOpen: bringUpCrew, initialRole: initialRole, request: { operation, draft, revision, preview in
                guard let space = liveCrew(space) else { throw WorkspaceFileError.message("Reconnect to this Space to continue.") }
                return try await space.backend.crew(operation, root: space.root, space: space.id,
                                                    draft: draft, revision: revision, preview: preview)
            }, focus: { address in
                liveCrew(space) != nil && focusPane(address)
            }, optionsPreview: { draft in
                guard let space = liveCrew(space) else { return nil }
                return try await space.backend.crewOptionsPreview(root: space.root, draft: draft)
            }, findOwner: { crew in
                guard let live = liveCrew(space), let id = try? await live.backend.crewOwner(of: crew) else { return nil }
                return CrewOwner(id: id, label: herdr.session?.spaces.first { $0.id == id }?.label ?? "another Space")
            }, goToSpace: { destinations.select(herdr, workspaceID: $0) },
            startCrew: { startCrew(space, plan: $0, acceptedOptions: $1, acceptedRemote: $2, freshRoles: $3) },
            requestFresh: crewFreshPlan(for: space), startBusy: crewStart.run != nil,
            showConnections: { window.showsSessionPicker = true }, placements: CrewPlacementModel.Work(load: {
                guard let space = liveCrew(space) else { throw WorkspaceFileError.message("Reconnect to this Space to continue.") }
                return try await space.backend.crewPlacements(root: space.root)
            }, save: { role, from, place, accepted in
                guard let space = liveCrew(space) else { throw WorkspaceFileError.message("Reconnect to this Space to continue.") }
                return try await space.backend.placeCrewRole(role, from: from, to: place, accepted: accepted, root: space.root)
            }))
            .environment(\.woolooTheme, theme)
            .environment(\.woolooTypography, textScale)
        }
        .sheet(item: $revokeSpace) { space in
            CrewRevokeSheet(space: space)
                .environment(\.woolooTheme, theme)
                .environment(\.woolooTypography, textScale)
        }
        .sheet(item: $boardSpace) { space in
            Group {
                if space.identity == selectedCrew?.identity {
                    CrewBoardView(space: space, model: crewBoard, shared: true, focus: focusPane,
                                  manageCrew: { openCrew($0, nil) })
                } else {
                    CrewBoardView(space: space, focus: focusPane,
                                  manageCrew: { openCrew($0, nil) })
                }
            }
            .environment(\.woolooTheme, theme)
            .environment(\.woolooTypography, textScale)
        }
        .onChange(of: selectedCrew?.identity, initial: true) { old, new in
            if old != new { boardSpace = nil }
            if let space = selectedCrew { lastCrew = space }
        }
        .onChange(of: crewBoardSettlementKey) { _, _ in
            guard crewApplies, !crewBoardLoading else { return }
            let settled = CrewBoardTabPolicy.fallbackAfterLoad(
                selected: agentsTab,
                boardAvailable: crewBoardActive,
                hasManifest: crewBoard.board?.state != .noManifest && crewBoard.board != nil
            )
            if agentsTab != settled { agentsTab = settled }
        }
        .task(id: selectedCrew?.identity) {
            if let space = selectedCrew { crewBoard.start(identity: space.identity) { try await space.read(.board) } }
            else { crewBoard.stop() }
        }
        .onDisappear { crewBoard.stop() }
        .sheet(isPresented: $window.showsSessionPicker) {
            HerdrConnectionsView(destinations: destinations, documents: documentStore,
                catalog: catalog, runtime: runtime, closeConnection: removeConnection)
                .environment(\.woolooTheme, theme)
                .environment(\.woolooTypography, textScale)
        }
        .sheet(isPresented: $window.showsEditorHelp) {
            EditorHelpView(topic: window.editorHelpTopic, label: EditorHelpView.keyLabel)
                .environment(\.woolooTheme, theme)
                .environment(\.woolooTypography, textScale)
        }
        .sheet(isPresented: $window.showsSettings) {
            if destinations.canAccessActiveDestination {
                // A herdr-core connection has no Herdr TUI to reload: its window edits this Mac's settings, and says so
                // (`HerdrSettingsScope`).
                HerdrSettingsView(socketPath: herdr.backendKind == .tui ? herdr.socketPath : "", sessionName: herdr.sessionName,
                              machine: herdr.backendKind == .tui ? herdr.machine : nil,
                              showShortcuts: window.settingsShowShortcuts,
                              showRemoteAccess: window.settingsShowRemoteAccess,
                              isCoreSession: herdr.backendKind != .tui,
                              // Help and Remote Access name their page; the gear returns to the last one.
                              initialCategory: window.settingsShowShortcuts || window.settingsShowRemoteAccess
                                  ? nil : window.settingsCategory,
                              onCategoryChange: { window.settingsCategory = $0 })
                    .environment(\.woolooTheme, theme)
                    .environment(\.woolooTypography, textScale)
            } else {
                VStack(spacing: 16) {
                    Text("Choose a connection before opening its settings.")
                    Button("Done") { window.showsSettings = false }.keyboardShortcut(.cancelAction)
                }.padding(24)
                    .font(.system(size: textScale.body))
                    .foregroundStyle(theme.text)
                    .tint(theme.accent)
                    .background(theme.contentBackground)
                    .preferredColorScheme(theme.colorScheme)
            }
        }
    }

    var body: some View {
        windowSheets
        .modifier(HerdrActionErrorPresenter(store: herdr, sidebarShown: window.showsSidebar))
        .alert("Editor session recovery", isPresented: Binding(
            get: { documentStore.persistenceError != nil },
            set: { if !$0 { documentStore.persistenceError = nil } }
        )) {
            Button("OK", role: .cancel) { documentStore.persistenceError = nil }
        } message: {
            Text(documentStore.persistenceError ?? "")
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: Binding(
            get: { window.pendingCloseDocumentID != nil },
            set: { if !$0 { window.pendingCloseDocumentID = nil } }
        )) {
            Button("Discard and close", role: .destructive) {
                if let id = window.pendingCloseDocumentID { closeDocument(id, force: true) }
                window.pendingCloseDocumentID = nil
            }
        }
        .confirmationDialog("Review Worktree", isPresented: Binding(
            get: { window.reviewChoices != nil }, set: { if !$0 { window.reviewChoices = nil } }
        )) {
            ForEach(window.reviewChoices ?? []) { worktree in
                Button([worktree.label, worktree.branch, worktree.agentStatus].compactMap { $0 }.joined(separator: " · ")) {
                    commands.openReview(root: worktree.path)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { window.saveAsDocumentID != nil }, set: { if !$0 { window.saveAsDocumentID = nil } }
        )) {
            if let id = window.saveAsDocumentID, let document = documentStore.document(id) {
                UntitledSaveSheet(title: document.title, location: document.location,
                                  save: { await commands.saveUntitled(as: $0) },
                                  cancel: { window.saveAsDocumentID = nil })
                    .environment(\.woolooTheme, theme)
                    .environment(\.woolooTypography, textScale)
            }
        }
        .alert(window.renameTarget?.title ?? "Rename", isPresented: Binding(
            get: { window.renameTarget != nil }, set: { if !$0 { window.renameTarget = nil } }
        )) {
            // An unnamed herdr-core Space or tab shows its automatic name while the field is empty.
            TextField(window.renameAutomaticName ?? "Name", text: $window.renameText)
            Button("Rename") { commitRename() }
            Button("Cancel", role: .cancel) { window.renameTarget = nil }
        }
        // Here rather than in the document's view, which a tab saved from its context menu lacks.
        .background { overwriteAlert }
        .confirmationDialog(window.closeTarget?.title ?? "Close?", isPresented: Binding(
            get: { window.closeTarget != nil }, set: { if !$0 { cancelClose() } }
        )) {
            Button(window.closeTarget?.isLastTab == true ? "Close Space" : "Close",
                   role: .destructive) { commitClose() }
            Button(window.closeTarget?.isLastTab == true ? "Keep Space" : "Cancel", role: .cancel) { cancelClose() }
        } message: {
            if case .lastTab = window.closeTarget {
                Text("This is the last terminal tab. Close the Space, or keep it with its active agent session.")
            } else {
                Text("Processes running in its terminals will be terminated.")
            }
        }
    }

    /// Go to File and the command palette, over the whole window.
    private var pickers: some View {
        ZStack {
            QuickOpenOverlay(model: window.quickOpen) { commands.openQuickOpenSelection() }
            CommandPaletteOverlay(model: window.commandPalette) { commands.runCommandPaletteSelection() }
        }
        .environment(\.woolooTheme, theme)
        .environment(\.woolooTypography, textScale)
    }

    private func content(totalWidth: CGFloat) -> some View {
        // Keep the terminal area usable however wide the sidebars are dragged.
        let mainMinimum = 360.0
        let left = window.showsSidebar ? sidebarWidth : 0
        let right = window.showsFilesSidebar ? filesSidebarWidth : 0
        return HStack(spacing: 0) {
            if window.showsSidebar {
                sidebar.frame(width: sidebarWidth)
                SidebarResizeHandle(width: $sidebarWidth, defaultWidth: 206, edge: .leading,
                                    range: 160...max(160, min(420, totalWidth - right - mainMinimum)))
            }
            mainArea
            if window.showsFilesSidebar && destinations.canAccessActiveDestination {
                SidebarResizeHandle(width: $filesSidebarWidth, defaultWidth: 244, edge: .trailing,
                                    range: 200...max(200, min(560, totalWidth - left - mainMinimum)))
                WorkspaceBrowserView(location: explorerLocation,
                                     machine: explorerMachine,
                                     refreshVersion: window.fileRefreshVersion,
                                     onOpenFile: { location, path, preview in
                                         openDocument(.file, path: path, at: location, preview: preview)
                                     },
                                     onOpenDiff: { location, path, originalPath, preview in
                                         openDocument(.change, path: path, at: location, originalPath: originalPath, preview: preview)
                                     },
                                     onNewTab: { [contextID = herdr.contextID] cwd in
                                         guard destinations.active === herdr, herdr.contextID == contextID else { return }
                                         guard !herdr.layoutLocked else { return commands.effects.beep() }
                                         herdr.createTab(cwd: cwd) { transitionToTerminal() }
                                     },
                                     onNewSpace: { [contextID = herdr.contextID] cwd, label in
                                         guard destinations.active === herdr, herdr.contextID == contextID else { return }
                                         guard !herdr.layoutLocked else { return commands.effects.beep() }
                                         destinations.createSpace(on: herdr, cwd: cwd,
                                                                  label: herdr.namesOpenedSpaces ? label : nil)
                                     },
                                     layoutLocked: herdr.layoutLocked,
                                     onFindInFolder: { location, path in
                                         guard canOpen(at: location) else { return }
                                         search.setLocation(location)
                                         search.options.include = path.isEmpty ? "" : path + "/**"
                                         search.showsFilters = !path.isEmpty
                                         openSearch(replace: false)
                                     },
                                     onOpenWorktree: { [contextID = herdr.contextID] path, repository in
                                         guard destinations.active === herdr, herdr.contextID == contextID else { return }
                                         openWorktree(path: path, repository: repository)
                                     },
                                     onOpenCommitFile: { location, commit, file in
                                         openDocument(.commit, path: file.path, at: location,
                                                      commit: commit.id, originalPath: file.originalPath)
                                     },
                                     activeFile: activeFile,
                                     onOpenScopedDiff: { location, path, originalPath, scope in
                                         openDocument(.change, path: path, at: location, originalPath: originalPath, scope: scope)
                                     },
                                     onOpenReview: { root, target in commands.openReview(root: root, entering: target) },
                                     canOpenReview: commands.canOpenReview,
                                     commandTarget: window.explorer,
                                     spaces: herdr.session?.spaces ?? [],
                                     panes: HistoryAgents.panes(of: herdr.session))
                    .frame(width: filesSidebarWidth)
            }
        }
    }

    @ViewBuilder
    private var globalActions: some View {
        Button("New Space on \(herdr.machine?.label ?? "Local") · \(herdr.sessionName)", systemImage: "plus.square") { commands.perform(.newWorkspace) }
            .disabled(!herdr.isConnected || herdr.layoutLocked)
        Button("New Tab", systemImage: "plus") { commands.perform(.newTab) }
            .disabled(!herdr.isConnected || herdr.selectedWorkspaceID == nil || herdr.layoutLocked)
        Divider()
        Button(window.showsSidebar ? "Hide Sidebar" : "Show Sidebar",
               systemImage: "sidebar.left") { commands.perform(.toggleSidebar) }
        Button(window.showsFilesSidebar ? "Hide Files and Changes" : "Show Files and Changes",
               systemImage: "sidebar.right") { commands.perform(.toggleFilesSidebar) }
        Button("Refresh Explorer", systemImage: "arrow.clockwise") { commands.perform(.refreshFiles) }
        Button("Find in Space…", systemImage: "magnifyingglass") { openSearch(replace: false) }
        Button("Replace in Space…", systemImage: "text.magnifyingglass") { openSearch(replace: true) }
        Button("Go to File…", systemImage: "doc.text.magnifyingglass") { commands.perform(.quickOpen) }
            .disabled(explorerLocation == nil)
        Button("Command Palette…", systemImage: "command") { commands.perform(.commandPalette) }
        Divider()
        Button("Keyboard Shortcuts…", systemImage: "keyboard") { commands.perform(.help) }
        Button("Settings…", systemImage: "gearshape") { commands.perform(.settings) }
        Button("Reload Herdr Config", systemImage: "arrow.triangle.2.circlepath") { commands.perform(.reloadConfig) }
            .disabled(!herdr.isConnected)
        Button("Back to Previous Context", systemImage: "arrow.uturn.backward") { destinations.goBack() }
            .disabled(destinations.previous == nil)
        if selectedWorkspace == nil || !destinations.isActiveDestinationOpen {
            Button("Connections…", systemImage: "network") { window.showsSessionPicker = true }
        }
    }

    private var sidebar: some View {
        GeometryReader { geometry in
            sidebarColumn(height: geometry.size.height)
        }
        .background(sidebarBackground)
    }

    private func sidebarColumn(height: CGFloat) -> some View {
        let agentRowsHeight = typography.metric(SidebarMeterFit.agentRowsHeight)
        let showsNotice = agentNavigationNotice != nil || herdr.actionError != nil || herdr.actionNotice != nil
        let collapsesMeters = SidebarMeterFit.collapses(sidebar: height, spaces: spacesHeight,
            agentsHeader: agentsHeaderHeight, agentRows: agentRowsHeight, meters: metersHeight,
            other: typography.metric(29) + (showsNotice ? noticeHeight : 0))
        return VStack(alignment: .leading, spacing: 0) {
            let groups = AgentListGroups(herdr.visibleAgents(inSelectedSpaceOnly: agentsInSelectedSpaceOnly,
                                                             followHerdrView: followsHerdrAgentView))
            let queues = agentQueues(groups)
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 0) {
                    let firstVisiblePane = groups.all.first?.paneID
                    VStack(alignment: .leading, spacing: 0) {
                        ScrollView {
                            spacesSection
                                .padding(.horizontal, SidebarMeterFit.padding)
                                .padding(.top, SidebarMeterFit.padding)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: spacesHeight > 0
                               ? min(spacesHeight + SidebarMeterFit.padding, max(typography.metric(96), height * 0.42))
                               : nil)
                        .fixedSize(horizontal: false, vertical: true)
                        agentsHeaderSection(groups)
                            .padding(.horizontal, SidebarMeterFit.padding)
                            .padding(.top, SidebarMeterFit.sectionSpacing)
                            .padding(.bottom, SidebarMeterFit.rowSpacing)
                        ScrollView {
                            agentsTabBody(groups, queues)
                                .padding(.horizontal, SidebarMeterFit.padding)
                                .padding(.bottom, SidebarMeterFit.padding)
                        }
                        .onChange(of: activeAgentsTab) { _, tab in
                            guard tab == .agents, let pane = focusAfterShowingAgents else { return }
                            focusAfterShowingAgents = nil
                            moveFocusToAgentRow(pane, using: proxy)
                        }
                        .onChange(of: focusAfterFilterReset) { _, requested in
                            guard requested else { return }
                            focusAfterFilterReset = false
                            if let firstVisiblePane {
                                moveFocusToAgentRow(firstVisiblePane, using: proxy)
                            }
                        }
                    }
                    // A floor for when even the summaries leave little room.
                    .frame(minHeight: min(agentRowsHeight, height / 2))
                    // Crew and Board hide the agent list, so there the jump is always on offer; otherwise it is when a
                    // waiting (or finished) row is out of view. `AgentQueues` decides; this only draws and goes.
                    if queues.needsYou != nil || queues.ready != nil {
                        Divider()
                        if let needsYou = queues.needsYou {
                            queueButton(.needsYou, needsYou, proxy: proxy)
                        }
                        if let ready = queues.ready {
                            queueButton(.ready, ready, proxy: proxy)
                        }
                    }
                }
            }
            // The list is what the window is for: HOST and QUOTAS give way to it.
            .layoutPriority(1)
            // The front connection's problems stay in view, whatever the list is scrolled to.
            VStack(spacing: 0) {
                HerdrActionNotice(store: herdr)
                if let agentNavigationNotice {
                    AgentNavigationNoticeView(message: agentNavigationNotice.message,
                                              disconnected: agentNavigationNotice.disconnected,
                                              showConnections: { window.showsSessionPicker = true },
                                              dismiss: { self.agentNavigationNotice = nil })
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { noticeHeight = $0 }

            if destinations.canAccessActiveDestination {
                VStack(alignment: .leading, spacing: 0) {
                    Divider()
                    HostStatsSection(machine: explorerMachine,
                        directory: explorerLocation?.machine?.id == explorerMachine?.id ? explorerLocation?.root : nil,
                        forcesSummary: collapsesMeters)
                        .padding(7)
                    Divider()
                    AgentQuotaSection(machine: explorerMachine, spaceProviders: quotaProvidersInSelectedSpace,
                                      spaceName: selectedWorkspace?.label, forcesSummary: collapsesMeters)
                        .padding(7)
                }
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: SidebarMeterFit.Measure.self) { geometry in
                    SidebarMeterFit.Measure(height: geometry.size.height, collapsed: collapsesMeters)
                } action: { measure in
                    // Only their own height counts: the summaries they are collapsed to would always fit.
                    if !measure.collapsed { metersHeight = measure.height }
                }
                // Until measured they take no room, so a short window never shows them expanded.
                .frame(height: metersHeight == nil ? 0 : nil, alignment: .top)
                .clipped()
            }
            Divider()
            HStack(spacing: 0) {
                sessionMenu
                if destinations.canAccessActiveDestination {
                    RemoteAccessIndicator { commands.perform("remote_access") }
                }
                Button {
                    window.settingsShowShortcuts = false
                    window.settingsShowRemoteAccess = false
                    window.showsSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .frame(width: 29, height: typography.metric(29))
                }.buttonStyle(.plain).help("Settings").accessibilityLabel("Settings")
                .disabled(!destinations.canAccessActiveDestination)
            }
        }
        // Another machine or text size changes their height: measure it again.
        .onChange(of: [explorerMachine?.id ?? "", "\(typography.base)"]) { _, _ in
            if collapsesMeters { metersHeight = nil }
        }
    }

    /// Switches to a connection of this window in one step; Connections… has the rest.
    private var sessionMenu: some View {
        let entries = HerdrSessionMenu(open: destinations.stores.map { HerdrWindowConnection($0) },
                                       closed: destinations.retired)
        return Menu {
            ForEach(entries.open) { sessionMenuItem($0) }
            if !entries.recent.isEmpty {
                Section("Recent") {
                    ForEach(entries.recent) { sessionMenuItem($0) }
                }
            }
            Divider()
            Button("Connections…", systemImage: "network") { window.showsSessionPicker = true }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "network")
                Text("Connections")
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: typography.tiny, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .font(.system(size: typography.secondary))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 11)
            .frame(height: typography.metric(29))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Switch to another connection")
        .accessibilityIdentifier("session-menu")
    }

    private func sessionMenuItem(_ connection: HerdrWindowConnection) -> some View {
        Toggle(connection.label, isOn: Binding(
            get: { destinations.canAccessActiveDestination && destinations.active.contextID == connection.id },
            set: { _ in show(connection) }))
    }

    private func show(_ connection: HerdrWindowConnection) {
        if let store = destinations.stores.first(where: { $0.contextID == connection.id }) {
            destinations.select(store)
            return
        }
        Task {
            if let problem = await destinations.reopen(connection, catalog: catalog) {
                agentNavigationNotice = AgentNavigationNotice(message: problem, disconnected: true)
                AccessibilityNotification.Announcement(problem).post()
            }
        }
    }

    private var spacesSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {
                sectionTitle("SPACES", icon: "square.stack")
                Spacer()
                // With several connections the button says where the Space goes.
                let addSpace = SidebarSpaceCopy.addSpace(connections: destinations.stores.count,
                    connection: SidebarSpaceCopy.connection(machine: herdr.machine?.label, session: herdr.sessionName))
                Button {
                    destinations.createSpace(on: herdr)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: typography.secondary, weight: .semibold))
                        .frame(width: 23, height: typography.metric(20))
                }
                .buttonStyle(.plain)
                .help(herdr.layoutLocked ? CoreLayoutRefusal.unreadable.errorDescription ?? "" : addSpace)
                .accessibilityLabel(addSpace)
                .disabled(!herdr.isConnected || herdr.layoutLocked)
            }
            ForEach(destinations.stores, id: \.contextID) { store in
                HerdrDestinationSection(store: store, notifier: notifier,
                    spaceDrag: window.spaceDrag, tabDrag: window.tabDrag,
                    active: store === herdr, grouped: true,
                    manage: { window.showsSessionPicker = true },
                    remove: { Task { await removeConnection(store) } },
                    offersCreate: destinations.stores.count > 1,
                    crewBoard: { boardSpace = $0 },
                    manageCrew: { manageCrew($0, on: store) },
                    portsChanged: { spacePorts[store.contextID] = $0 },
                    showsActionError: store !== herdr,
                    select: { destinations.select(store, workspaceID: $0) },
                    create: { destinations.createSpace(on: store) },
                    rename: { renameSpace($0, on: store) },
                    close: { closeSpace($0, on: store) },
                    collapsed: Binding(
                        get: { destinations.collapsedConnections.contains(store.contextID) },
                        set: { destinations.setCollapsed(store, $0) }))
            }
            if let error = destinations.catalogError {
                // With no connection open, the main panel has the button.
                SidebarNoticeView(message: error, actionTitle: destinations.canAccessActiveDestination ? "Connections…" : nil,
                                  action: { window.showsSessionPicker = true },
                                  dismiss: { destinations.dismissCatalogError() }, inset: 8)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { spacesHeight = $0 }
    }

    private func agentsHeaderSection(_ groups: AgentListGroups) -> some View {
        VStack(alignment: .leading, spacing: SidebarMeterFit.rowSpacing) {
            HStack(spacing: 0) {
                // Where Crew applies, the Agents tab below carries the icon.
                sectionTitle("AGENTS", icon: crewApplies ? nil : "terminal")
                    .layoutPriority(1)
                Spacer()
                if !showsNonAgentTab { agentFilters }
            }
            // The same switch as Files/Changes and Issues/Pull Requests, where Crew can run.
            if crewApplies {
                PanelTabStrip(
                    tabs: PanelTab.agents(crewDecisions: crewDecisionCount, showBoard: showsCrewBoardTab),
                    selection: Binding(
                        get: { activeAgentsTab.rawValue },
                        set: { agentsTab = AgentsSectionTab(rawValue: $0) ?? .agents }
                    ),
                    prefersTitles: showsCrewBoardTab
                )
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Agents section")
            }
            if !showsNonAgentTab, let scope = agentScopeCaption {
                Text(scope)
                    .font(.system(size: typography.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.top, 3)
                    .help(scope)
                    .accessibilityLabel(agentScopeSpoken ?? scope)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { agentsHeaderHeight = $0 }
    }

    @ViewBuilder
    private func agentsTabBody(_ groups: AgentListGroups, _ queues: AgentQueues) -> some View {
        switch activeAgentsTab {
        case .agents:
            VStack(alignment: .leading, spacing: SidebarMeterFit.rowSpacing) {
                agentRows(groups, queues)
            }
        case .crew:
            CrewRosterPanel(space: selectedCrew, unavailable: crewUnavailable,
                            editing: crewSpace != nil, showsBoardTab: showsCrewBoardTab,
                            boardModel: crewBoard, start: crewStart, restart: crewRestart,
                            restartRoles: { roles in if let space = selectedCrew { restartCrewRoles(space, roles: roles) } },
                            revoke: { revokeSpace = $0 }, lostSpace: lostCrew, revoking: revokeSpace != nil,
                            manage: openCrew, focus: focusPane,
                            board: {
                                if crewBoardActive { agentsTab = .board } else { boardSpace = selectedCrew }
                            },
                            fullBoard: { boardSpace = selectedCrew },
                            agentStates: Dictionary(herdr.session?.agents.map { ($0.paneID, $0.state) } ?? [],
                                                    uniquingKeysWith: { first, _ in first }),
                            activePaneID: herdr.selectedPaneID)
                .id(selectedCrew?.identity)
        case .board:
            CrewBoardPanel(space: selectedCrew, unavailable: crewUnavailable,
                           boardModel: crewBoard, terminals: selectedCrewLiveTerminals,
                           focus: focusPane,
                           openFullBoard: { boardSpace = selectedCrew },
                           manageCrew: { openCrew($0, nil) },
                           activePaneID: herdr.selectedPaneID)
                .id(selectedCrew?.identity)
        }
    }

    private func loadMachines() { catalog.refresh() }

    /// Opening wooloo starts the server of the session it manages; no other session is started.
    private func resumeManagedSession() {
        // The window's active store, which restoring the window may just have replaced.
        let store = destinations.active
        guard managesRuntime, store.machine == nil, store.backendKind == .tui else { return }
        let session = store.sessionName
        Task { await runtime.resumeManagedSession(session) }
    }

    private func removeConnection(_ store: HerdrStore) async {
        do {
            // A failed backup leaves the connection and its accessible editor in place.
            try await documentStore.flushPersistence()
            destinations.remove(store)
            if !destinations.canAccessActiveDestination {
                window.tabDrag.cancel()
                window.spaceDrag.cancel()
                window.quickOpen.dismiss()
                window.commandPalette.dismiss()
                search.setLocation(nil)
            }
        } catch { documentStore.persistenceError = error.localizedDescription }
    }

    private var mainArea: some View {
        VStack(spacing: 0) {
            Group {
                if destinations.canAccessActiveDestination { mainContent }
                else {
                    ContentUnavailableView {
                        Label(destinations.restorationFailure != nil ? HerdrConnectionWindowState.Failure.title
                              : destinations.isActiveDestinationOpen ? "Checking connection…" : "Connection closed in this window",
                              systemImage: "network")
                    } description: {
                        Text(destinations.restorationFailure?.message
                             ?? "Your drafts are preserved. Open a connection or save a copy from Connections.")
                            .textSelection(.enabled)
                    } actions: {
                        Button("Connections…") { window.showsSessionPicker = true }
                    }
                }
            }
            .id(herdr.contextID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            statusBar
        }
    }

    /// Under the panes, level with the sidebar's session bar: the sidebar toggles, the selected
    /// Space and the prefix and connection state.
    private var statusBar: some View {
        HStack(spacing: 8) {
            Button { window.showsSidebar.toggle() } label: {
                Image(systemName: "sidebar.left")
                    .frame(width: 22, height: typography.metric(29))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(window.showsSidebar ? "Hide sidebar" : "Show sidebar")
            .accessibilityLabel("Sidebar")
            .accessibilityValue(window.showsSidebar ? "Shown" : "Hidden")
            Text(destinations.canAccessActiveDestination ? "\(herdr.machine?.label ?? "Local") · \(herdr.sessionName)" : "No active connection")
                .lineLimit(1)
                .help(herdr.machine?.target ?? "This Mac")
            // Session, then the Space inside it: a path, not one phrase.
            if let crumb = SidebarSpaceCopy.crumb(space: selectedWorkspace?.label, backend: herdr.backendKind,
                                                  isOpen: destinations.canAccessActiveDestination) {
                Image(systemName: "chevron.right")
                    .font(.system(size: typography.tiny, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text(crumb)
                    .lineLimit(1)
            }
            if shortcutPrefixActive {
                Text("PREFIX")
                    .font(.system(size: typography.caption, weight: .semibold, design: .monospaced))
                    .foregroundStyle(theme.accent)
            }
            Spacer()
            if !herdr.isConnected {
                Text("Disconnected").foregroundStyle(theme.warningText)
            } else if herdr.showsTerminalConnecting(panelVisible: terminalVisible) {
                Text("Connecting terminal…").foregroundStyle(theme.warningText)
            }
            Button { window.showsFilesSidebar.toggle() } label: {
                Image(systemName: "sidebar.right")
                    .frame(width: 22, height: typography.metric(29))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(window.showsFilesSidebar ? "Hide Files and Changes" : "Show Files and Changes")
            .accessibilityLabel("Files and Changes Sidebar")
            .accessibilityValue(window.showsFilesSidebar ? "Shown" : "Hidden")
        }
        .font(.system(size: typography.secondary))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .frame(height: typography.metric(29))
        .background(sidebarBackground)
        .contentShape(Rectangle())
        .contextMenu {
            if let selectedWorkspace {
                spaceMenu(selectedWorkspace)
                Divider()
            }
            globalActions
        }
    }

    /// Keeps the split panels in step with the tabs: opening a tab that has a side panel focuses
    /// that panel, and closing a tab closes its panel.
    private func followingPanels(_ content: some View) -> some View {
        content
            .onChange(of: activeDocumentID) { old, new in commands.activeDocumentChanged(from: old, to: new) }
            .onChange(of: documentStore.documents.map(\.backupID)) { _, _ in commands.prunePanels() }
            .onChange(of: window.showsSearchTab) { _, _ in commands.prunePanels() }
    }

    /// What the main panel shows: its own terminals, or a document or Search in their place.
    private var mainPanelShows: PanelContent {
        let layout = commands.panelLayout
        return commands.mainPanelContent.flatMap { layout.contains($0) ? nil : $0 } ?? .main
    }

    private var terminalVisible: Bool { (herdr.isConnected || !documents.isEmpty) && mainPanelShows == .main }

    private var mainContent: some View {
        let layout = commands.panelLayout
        let mainShows = mainPanelShows
        let hasPanels = herdr.isConnected || !documents.isEmpty
        let terminalVisible = terminalVisible
        return VStack(spacing: 0) {
            if hasPanels {
                PanelLayoutView(layout: layout, mainShows: mainShows, drop: panelDrop,
                                setRatio: { path, ratio in setPanelRatio(ratio, at: path) }) { panel, shows in
                    contentPanel(panel, shows: shows)
                }
            } else {
                connectionState
            }
        }
        .background {
            Color.clear
                .onChange(of: terminalVisible, initial: true) { _, visible in
                    herdr.setTerminalPanelVisible(visible, in: ObjectIdentifier(window))
                }
                .onDisappear { herdr.setTerminalPanelVisible(false, in: ObjectIdentifier(window)) }
                .id(ObjectIdentifier(herdr))
        }
    }

    /// A panel's view. A document or Search has the same view in the main panel and in a side
    /// panel, where a header is added, so moving it between them keeps the view.
    @ViewBuilder
    private func contentPanel(_ panel: PanelContent, shows: PanelContent) -> some View {
        switch shows {
        case .main:
            // The panel counts as shown whatever it shows, the live surface or not: a herdr-core
            // presentation attaches no terminal while it is hidden, so tying this to the live
            // surface left a connection returned to without surface and terminals for good.
            // It also measures the terminals before the first surface, so they attach at the
            // panel's current size rather than the one they had when the window left them.
            GeometryReader { geometry in
                ZStack { terminalsPanel }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .onAppear { resizeSurface(to: geometry.size) }
                    .onChange(of: geometry.size) { _, size in resizeSurface(to: size) }
            }
            .id(ObjectIdentifier(herdr))
        case .search, .document:
            VStack(spacing: 0) {
                if panel != .main {
                    panelHeader(panel)
                    Divider()
                }
                if case .document(let backupID) = shows {
                    if let index = documentStore.documents.firstIndex(where: { $0.backupID == backupID }) {
                        documentView(at: index, focused: commands.focusedPanel == panel)
                    }
                } else {
                    searchView
                }
            }
            .background(theme.contentBackground)
        }
    }

    /// What became of typed text; it also shows while there is no live terminal.
    @ViewBuilder
    private var terminalInputError: some View {
        if let error = herdr.inputError { Text(error).padding(8).background(theme.contentBackground) }
    }

    /// The main panel showing the selected terminal tab.
    @ViewBuilder
    private var terminalsPanel: some View {
        if !herdr.isConnected {
            connectionState
                .overlay(alignment: .bottomLeading) { terminalInputError }
        } else if herdr.showsLiveSurface {
            GeometryReader { geometry in
                TerminalPaneView(
                    text: "",
                    paneID: herdr.selectedPaneID ?? selectedPanes[0].id,
                    surfaceFeed: herdr.surfaceFeed,
                    onPresentSurface: { herdr.acknowledgeAgentSurface($0) },
                    sendPopupInput: { event, id, boot in herdr.sendPopupInput(event, terminalID: id, bootID: boot) },
                    closePopup: { id, boot in herdr.closePopup(terminalID: id, bootID: boot) },
                    shortcutMap: shortcutMap,
                    onShortcut: handleShortcut,
                    onPrefixChanged: { shortcutPrefixActive = $0 },
                    selectPane: { id in herdr.select(paneID: id) },
                    sendText: { text, id in herdr.sendText(text, to: id) },
                    sendPaste: { text, id in herdr.sendPaste(text, to: id) },
                    sendKey: { key, id in herdr.sendKey(key, to: id) },
                    sendMouse: { mouse, id in herdr.sendMouse(mouse, to: id) },
                    setSplitRatio: { path, ratio in herdr.setSplitRatio(path: path, ratio: ratio) },
                    tabDrop: terminalTabDrop,
                    fileLinks: herdr.terminalFileLinks,
                    openFileLink: { file, paneID, resolved in commands.openTerminalFile(file, paneID: paneID, resolved: resolved) },
                    readSelectedText: { paneID, generation, startRow, startColumn, endRow, endColumn in
                        herdr.selectedTerminalText(in: paneID, generation: generation,
                                                   fromRow: startRow, column: startColumn,
                                                   toRow: endRow, column: endColumn)
                    },
                    onSelectionChanged: { selection in herdr.setTerminalSelection(selection) },
                    loadHistory: { paneID in herdr.loadTerminalHistory(in: paneID) },
                    forwardsCopyShortcut: herdr.backendKind == .core
                )
            }
            .overlay(alignment: .bottomLeading) {
                terminalInputError
            }
            .overlay(alignment: .topTrailing) {
                if herdr.hasTerminalFindTarget {
                    TerminalFindBar(store: herdr, isPresented: window.showsTerminalFind,
                                    established: herdr.presentationEstablished, paneID: herdr.selectedPaneID,
                                    queries: window.terminalFindQueries,
                                    returnFocus: window.terminalFindReturnFocus,
                                    onClose: { window.showsTerminalFind = false })
                        .padding(10)
                }
            }
        } else if let layout = herdr.selectedTabID.flatMap({ herdr.session?.layout(of: $0) }),
           !layout.panes.isEmpty {
            GeometryReader { geometry in
                ForEach(layout.panes, id: \.paneID) { item in
                    if let pane = selectedPanes.first(where: { $0.id == item.paneID }) {
                        let width = geometry.size.width * CGFloat(item.rect.width) / CGFloat(max(layout.area.width, 1))
                        let height = geometry.size.height * CGFloat(item.rect.height) / CGFloat(max(layout.area.height, 1))
                        let x = geometry.size.width * CGFloat(item.rect.x - layout.area.x) / CGFloat(max(layout.area.width, 1)) + width / 2
                        let y = geometry.size.height * CGFloat(item.rect.y - layout.area.y) / CGFloat(max(layout.area.height, 1)) + height / 2
                        terminalPane(pane)
                            .frame(width: max(width - 2, 1), height: max(height - 2, 1))
                            .position(x: x, y: y)
                    }
                }
            }
            .overlay(alignment: .bottomLeading) { terminalInputError }
        } else if let pane = selectedPanes.first {
            terminalPane(pane)
                .overlay(alignment: .bottomLeading) { terminalInputError }
        } else if herdr.backendKind == .core, herdr.session?.panes.isEmpty == true {
            ContentUnavailableView {
                Label("No running terminals", systemImage: "terminal")
            } actions: {
                Button("New Space and Terminal") { destinations.createSpace(on: herdr) }
                    .disabled(herdr.layoutLocked)
                    .help(herdr.layoutLocked ? CoreLayoutRefusal.unreadable.errorDescription ?? "" : "")
            }
        } else if herdr.isConnected && herdr.session?.spaces.isEmpty == true {
            ContentUnavailableView {
                Label("No Spaces in \(herdr.sessionName)", systemImage: "square.stack")
            } description: {
                Text("A Space keeps a folder, its terminals and its agents together.")
            } actions: {
                Button("New Space") { commands.perform(.newWorkspace) }
                    .disabled(herdr.layoutLocked)
            }
        } else {
            emptyState("This tab has no panes")
        }
    }

    private var searchView: some View {
        WorkspaceSearchView(model: search, expectedContext: workspaceContext) { location, path, line, range in
            openDocument(.file, path: path, at: location,
                         reveal: WorkspaceDocumentReveal(line: line, range: range))
        }
    }

    @ViewBuilder
    private func documentView(at index: Int, focused: Bool) -> some View {
        if documentStore.documents[index].kind == .review {
            reviewView(documentStore.documents[index], focused: focused)
        } else {
            editorView(at: index, focused: focused)
        }
    }

    private func reviewView(_ document: WorkspaceDocument, focused: Bool) -> some View {
        let space = explorerLocation
        return ReviewTab(session: commands.reviewSession(for: document.location, in: space),
                         space: space, panes: commands.reviewPanes,
                         focused: focused, commandTarget: window.review,
                         noteContext: commands.reviewNoteContext(for: document.location),
                         unsavedTabs: documentStore.unsavedFiles,
                         // The files an action wrote are the listing's paths, from the repository's top level.
                         onFilesChanged: { files in
                             let repository = window.reviews.repository(for: document.location)
                             for placed in ReviewTabPaths.placed(files, in: document.location, repository: repository) {
                                 documentStore.reloadAfterDiscard([placed.file], in: placed.location)
                             }
                         },
                         onOpenWorktree: { commands.openReview(root: $0) },
                         onOpenFile: { commands.openReviewFile($0, in: document.location) },
                         onOpenFileAtLine: { commands.openReviewFile($0, line: $1, in: document.location) })
            .id(document.id)
    }

    private func editorView(at index: Int, focused: Bool) -> some View {
        let id = documentStore.documents[index].id
        let document = documentStore.documents[index]
        var actions = EditorHostActions()
        actions.onSave = { saveDocument(id) }
        actions.onSaveThen = { then in commands.saveDocument(id, then: then) }
        actions.onReload = { documentStore.revert(id) }
        actions.onKeepEdits = { documentStore.keepEdits(id) }
        actions.onCompareDisk = { documentStore.compareWithDisk(id) }
        actions.onViewChanges = { documentStore.compareUnseen(id) }
        actions.onDismissChange = { documentStore.clearUnseen(id) }
        actions.onOpenFile = { [sourceID = document.backupID] path in
            commands.openRelatedDocument(.file, path: path, sourceID: sourceID)
        }
        actions.onOpenHelp = { commands.showEditorHelp($0) }
        actions.onJump = { documentStore.recordJump() }
        actions.onWalk = { documentStore.recordWalk(landingOn: $0) }
        actions.onGoBack = { documentStore.goBackInHistory() }
        actions.onGoForward = { documentStore.goForwardInHistory() }
        actions.canGoBack = { documentStore.canGoBackInHistory }
        actions.canGoForward = { documentStore.canGoForwardInHistory }
        actions.onScroll = { position, anchor in
            documentStore.recordScroll(id, position: position, anchor: anchor)
        }
        actions.onReplaceText = { revision, range, text in
            documentStore.replaceText(id, in: range, with: text, ifRevision: revision)
        }
        actions.liveDocument = { [document] in
            documentStore.binding(for: id, backupID: document.backupID, hint: index, fallback: document)
        }
        // Review also opens for a file on an SSH machine (#452): the worktree's root and the file's path come from the
        // helper, and `openReview(root:)` shows the worktree's one tab.
        actions.onReviewChange = document.kind == .file && !document.isUntitled
            ? { worktree, line, scope in commands.openReview(from: worktree, line: line, scope: scope) } : nil
        if document.kind == .file && !document.isUntitled {
            let location = document.location
            // The worktree as Review spells it and the file's path in it, so a note is in Review's inbox (#448). A file outside the
            // Space's folder that was opened from its Review keeps that Review's root (#489).
            actions.worktreeOfFile = EditorWorktree.worktreeOfFile(location: location, reviewRoot: document.reviewRoot)
            actions.diskVersion = { path in
                (try? await WorkspaceFiles.blocking(at: location) { WorkspaceFiles.diskVersions([path], at: location)[path] }) ?? nil
            }
            actions.onOpenNotes = { commands.openReview(root: $0, showingNotes: true) }
            actions.reviewSession = { commands.reviewNoteSession(root: $0) }
            actions.reviewIsShown = { root in
                guard let space = explorerLocation else { return false }
                let review = WorkspaceDocument(space: documentStore.space, location: commands.reviewLocation(root: root, in: space),
                                               path: ".", kind: .review)
                return tabIsVisible(review.id)
            }
            actions.walkStatus = window.walkStatus
            actions.onOpenNextFile = { commands.openNextReviewFile($1, root: $0) }
        }
        actions.onOpenInReview = document.kind == .change
            ? { [document] line in
                commands.openReview(root: document.location.root,
                                    entering: ReviewEntry.Target(path: document.path, stagedOnly: document.diffScope == .staged),
                                    line: line ?? 0)
            } : nil
        return WorkspaceDocumentView(
            // By id, not by index: a tab closed before this one moves its index, and what the view keeps (tasks, key monitors,
            // registered commands) would read or write another tab (#492).
            document: documentStore.binding(for: id, backupID: document.backupID, hint: index, fallback: document), actions: actions,
            previewScroll: document.supportsPreview ? documentStore.previewScroll(for: document.backupID) : nil,
            commandTarget: window.editor, symbolTarget: window.symbols, reviewTarget: window.review, isFocused: focused)
        .id(id)
    }

    private func panelHeader(_ content: PanelContent) -> some View {
        let id = commands.tabID(of: content)
        let document = id.flatMap(documentStore.document)
        let focused = commands.focusedPanel == content
        return HStack(spacing: 5) {
            Image(systemName: document?.icon ?? "magnifyingglass")
                .foregroundStyle(focused ? theme.accent : Color.secondary)
            Text(document?.title ?? search.title).lineLimit(1)
                .strikethrough(document?.isDeletedOnDisk == true)
                .foregroundStyle(focused ? .primary : .secondary)
            if document?.isDirty == true { Circle().fill(theme.warning).frame(width: 5, height: 5) }
            Spacer(minLength: 6)
            Button { if let id { commands.dropTab(id, on: .main, zone: .center) } } label: {
                Image(systemName: "rectangle.portrait.and.arrow.forward")
                    .frame(width: 22, height: typography.metric(25))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show in Main Panel")
            .accessibilityLabel("Show in Main Panel")
            Button { commands.closePanel(content) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: typography.tiny))
                    .frame(width: 22, height: typography.metric(25))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close Split (the tab stays open)")
            .accessibilityLabel("Close Split")
        }
        .font(.system(size: typography.body))
        .padding(.leading, 9)
        .padding(.trailing, 3)
        .frame(height: typography.metric(27))
        .background(barBackground)
        .overlay(alignment: .top) {
            if focused { Rectangle().fill(theme.accent).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .help(document.map { $0.isUntitled ? "\($0.title) · not saved yet" : "\($0.location.machineLabel) · \($0.path)" }
              ?? "Search in Space")
        .onDrag { window.tabDrag.begin(content == .search ? .search : .document, id: id ?? "") }
        .contextMenu {
            if let id {
                Button("Show in Main Panel", systemImage: "rectangle.portrait.and.arrow.forward") {
                    commands.dropTab(id, on: .main, zone: .center)
                }
            }
            Button("Close Split", systemImage: "rectangle.split.2x1.slash") { commands.closePanel(content) }
            Divider()
            if content == .search {
                Button("Close Search", systemImage: "xmark") { closeSearch() }
            } else if let id {
                Button("Close Tab", systemImage: "xmark") { closeDocument(id) }
            }
        }
    }

    /// Document and Search tabs dragged from the tab bar or a panel header onto the panels:
    /// the middle of a panel shows the tab there, a side splits the panel.
    private var panelDrop: PanelDropHandler {
        PanelDropHandler(
            dragged: { [drag = window.tabDrag] in drag.draggedPanelTab.flatMap(commands.panelContent(forTab:)) },
            accepts: { content, target, zone in
                PanelDrop.accepts(content, on: target, zone: zone, mainShows: commands.mainPanelContent)
            },
            drop: { [drag = window.tabDrag] target, zone in
                guard let id = drag.dropPanelTab() else { return false }
                return commands.dropTab(id, on: target, zone: zone)
            },
            focus: { commands.focusPanel($0) })
    }

    private func setPanelRatio(_ ratio: Double, at path: [Bool]) {
        let key = WorkspaceSessionPersistence.key(for: documentStore.space)
        guard let layout = window.panelLayouts[key] else { return }
        window.panelLayouts[key] = layout.settingRatio(ratio, at: path)
    }

    /// A tab's background: strong while its panel has focus, faint while it shows in another
    /// panel, none while hidden. Every tab type uses it.
    private func tabBackground(_ content: PanelContent?, inMain: Bool) -> Color {
        let focused = commands.focusedPanel
        let visible = inMain || content.map { $0 != .main && commands.panelLayout.contains($0) } == true
        guard visible else { return .clear }
        let hasFocus = inMain ? focused == .main : content == focused
        return Color.primary.opacity(hasFocus ? 0.09 : 0.045)
    }

    /// One titlebar across the window; tabs may use the space above the files sidebar, too.
    private var windowHeader: some View {
        HStack(spacing: 0) {
            WindowDragRegion()
                .frame(width: max(chrome.metrics.controlsWidth, window.showsSidebar ? sidebarWidth + 1 : 0))
            if managesRuntime && runtime.showsSetup {
                WindowDragRegion()
            } else {
                tabBar
            }
            // Always keep somewhere to grab the window, even when the tabs overflow.
            if managesRuntime && runtime.showsSetup {
                WindowDragRegion().frame(width: 44)
            } else {
                WindowDragRegion(onDoubleClick: newTerminalTab).frame(width: 44)
            }
        }
        .frame(height: max(textScale.metric(30), chrome.metrics.minimumHeight))
        .background(barBackground)
        .overlay(alignment: .bottom) { Color.primary.opacity(0.08).frame(height: 1) }
    }

    private var focusedTabID: String? { commands.focusedTabID }

    private func tabIsFocused(_ id: String) -> Bool { focusedTabID == id }

    private func tabIsVisible(_ id: String) -> Bool {
        if let content = commands.panelContent(forTab: id) {
            return activeDocumentID == id || commands.panelLayout.contains(content)
        }
        return activeDocumentID == nil && herdr.selectedTabID == id
    }

    private func tabAccessibilityState(_ id: String) -> String {
        tabIsFocused(id) ? "Focused" : tabIsVisible(id) ? "Visible in another panel" : "Hidden"
    }

    /// Terminal, Search and document tabs keep their independent drag groups. Creation and
    /// the all-tabs menu stay outside the scroll view so overflow cannot hide those controls.
    private var tabBar: some View {
        HStack(spacing: 0) {
            GeometryReader { viewport in
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(selectedTabs.enumerated()), id: \.element.id) { index, tab in
                                terminalTab(tab, index: index).id(tab.id)
                            }
                            if !documents.isEmpty || window.showsSearchTab {
                                Divider().frame(height: textScale.metric(17)).padding(.horizontal, 3)
                                    .frame(maxHeight: .infinity)
                                    .contentShape(Rectangle())
                                    .tabDropAtEnd(drag: window.tabDrag, [.terminal: terminalTabsEnd])
                            }
                            if window.showsSearchTab {
                                searchTab
                                    .fixedSize(horizontal: true, vertical: false)
                                    .id(WorkspaceSearchModel.tabID)
                            }
                            ForEach(Array(documents.enumerated()), id: \.element.id) { index, document in
                                documentTab(document, index: index).id(document.id)
                            }
                            WindowDragRegion(onDoubleClick: newTerminalTab)
                                .frame(minWidth: 16, maxWidth: .infinity)
                                .tabDropAtEnd(drag: window.tabDrag, [
                                    .terminal: terminalTabsEnd,
                                    .document: TabDropEnd(lastIndex: documents.count - 1, onMove: { documentStore.move($0, to: $1) })
                                ])
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabContentWidth = $0 }
                        .frame(minWidth: viewport.size.width, maxHeight: .infinity, alignment: .leading)
                    }
                    .onChange(of: focusedTabID, initial: true) { _, id in
                        if let id { scroll.scrollTo(id) }
                    }
                    .onChange(of: viewport.size.width) { _, _ in
                        if let id = focusedTabID { scroll.scrollTo(id) }
                    }
                    .onChange(of: tabContentWidth) { _, _ in
                        if let id = focusedTabID { scroll.scrollTo(id) }
                    }
                }
                // This native pane-detach target covers only the scroll viewport, never the
                // window controls, creation buttons or dedicated window drag region.
                .overlay {
                    TerminalPaneTabDropView(accent: NSColor(theme.accent), canDetach: { pane in
                        herdr.selectedPanes.count > 1 && herdr.selectedPanes.contains { $0.id == pane }
                    }, detach: { pane in
                        herdr.detachPane(pane) { transitionToTerminal() }
                    })
                }
                .clipped()
                .overlay(alignment: .trailing) {
                    if tabContentWidth > viewport.size.width + 1 {
                        Color.primary.opacity(0.12).frame(width: 1).allowsHitTesting(false)
                    }
                }
            }
            Button(action: newTerminalTab) {
                TabBarAddIcon(symbol: "terminal").frame(width: 28, height: textScale.metric(30))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(herdr.layoutLocked ? layoutLockedHelp : "New Terminal Tab")
            .accessibilityLabel("New Terminal Tab")
            .disabled(!canCreateTerminalTab)
            Button { commands.newUntitledFile() } label: {
                TabBarAddIcon(symbol: "doc").frame(width: 28, height: textScale.metric(30))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Untitled File")
            .accessibilityLabel("New Untitled File")
            .disabled(explorerLocation == nil)
            allTabsMenu
        }
    }

    private var canCreateTerminalTab: Bool { herdr.isConnected && herdr.selectedWorkspaceID != nil && !herdr.layoutLocked }

    /// Why a tab or pane change is off while wooloo can't read the layout; empty otherwise.
    private var layoutLockedHelp: String {
        herdr.layoutLocked ? CoreLayoutRefusal.unreadable.errorDescription ?? "" : ""
    }

    private func newTerminalTab() {
        guard canCreateTerminalTab else { return }
        commands.perform(.newTab)
    }

    private func tabMenuTitle(_ title: String, id: String) -> String {
        title + (tabIsVisible(id) && !tabIsFocused(id) ? " · Visible" : "")
    }

    private var allTabsMenu: some View {
        Menu {
            if !selectedTabs.isEmpty {
                Section("Terminals") {
                    ForEach(selectedTabs) { tab in
                        Button { herdr.select(tabID: tab.id); transitionToTerminal() } label: {
                            Label(tabMenuTitle(tab.label, id: tab.id), systemImage: tabIsFocused(tab.id) ? "checkmark" : "terminal")
                        }
                        .accessibilityLabel(terminalTabAccessibilityLabel(tab) + ", " + tabAccessibilityState(tab.id))
                    }
                }
            }
            if window.showsSearchTab {
                Button { commands.selectTab(WorkspaceSearchModel.tabID) } label: {
                    Label(tabMenuTitle(search.title, id: WorkspaceSearchModel.tabID),
                          systemImage: tabIsFocused(WorkspaceSearchModel.tabID) ? "checkmark" : "magnifyingglass")
                }
            }
            if !documents.isEmpty {
                Section("Documents") {
                    ForEach(documents) { document in
                        Button { commands.selectTab(document.id) } label: {
                            Label(documentMenuTitle(document),
                                  systemImage: tabIsFocused(document.id) ? "checkmark" : document.icon)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "chevron.down").frame(width: 24, height: textScale.metric(30))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .menuIndicator(.hidden)
        .help("All Tabs")
        .accessibilityLabel("All Tabs")
        .disabled(selectedTabs.isEmpty && documents.isEmpty && !window.showsSearchTab)
    }

    private func tabCloseButton(title: String, visible: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: textScale.tiny))
                .frame(width: 22, height: textScale.metric(30))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(visible ? 1 : 0.45)
        .help("Close \(title)")
        .accessibilityLabel("Close \(title)")
    }

    private var terminalTabsEnd: TabDropEnd {
        TabDropEnd(lastIndex: selectedTabs.count - 1, onMove: { herdr.moveTab($0, to: $1) })
    }

    private func terminalTabAccessibilityLabel(_ tab: WoolooTab) -> String {
        let marks = notifier.attentionCount(inTab: tab.id, session: herdr.session, contextID: herdr.contextID)
        var label = "Terminal: \(tab.label)"
        if marks.requests > 0 { label += ", \(marks.requests) attention requests" }
        if marks.done > 0 { label += ", \(marks.done) completed" }
        return label
    }

    private func terminalTab(_ tab: WoolooTab, index: Int) -> some View {
        HStack(spacing: 0) {
            Button {
                herdr.select(tabID: tab.id)
                transitionToTerminal()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "terminal")
                        .font(.system(size: textScale.secondary))
                    Text(tab.label).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: textScale.base * 12)
                    let marks = notifier.attentionCount(inTab: tab.id, session: herdr.session, contextID: herdr.contextID)
                    HerdrAttentionBadge(requests: marks.requests, done: marks.done)
                }
                .font(.system(size: textScale.body))
                .padding(.leading, 8)
                .padding(.trailing, 3)
                .frame(height: textScale.metric(30))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(terminalTabAccessibilityLabel(tab))
            .accessibilityValue(tabAccessibilityState(tab.id))
            .accessibilityAddTraits(tabIsFocused(tab.id) ? .isSelected : [])
            .simultaneousGesture(TapGesture(count: 2).onEnded { if !herdr.layoutLocked { commands.requestRenameTab(tab) } })
            tabCloseButton(title: tab.label, visible: hoveredTabID == tab.id || tabIsFocused(tab.id)) { closeTerminalTab(tab) }
                .disabled(herdr.layoutLocked)
        }
        .modifier(EditorTabStyle(selected: tabIsFocused(tab.id),
                                 presence: tabBackground(nil, inMain: activeDocumentID == nil && herdr.selectedTabID == tab.id)))
        .fixedSize(horizontal: true, vertical: false)
        .help(herdr.layoutLocked ? layoutLockedHelp : tab.label)
        .onHover { hoveredTabID = $0 ? tab.id : nil }
        .onMiddleClick { if !herdr.layoutLocked { closeTerminalTab(tab) } }
        .contextMenu {
            Button("New Tab", systemImage: "plus") {
                herdr.createTab { transitionToTerminal() }
            }
            .disabled(herdr.layoutLocked).help(layoutLockedHelp)
            Button("Rename Tab…", systemImage: "pencil") {
                commands.requestRenameTab(tab)
            }
            .disabled(herdr.layoutLocked).help(layoutLockedHelp)
            Divider()
            Button("Close Tab…", systemImage: "xmark", role: .destructive) { closeTerminalTab(tab) }
                .disabled(herdr.layoutLocked).help(layoutLockedHelp)
        }
        .tabReorder(.terminal, id: tab.id, index: index, drag: window.tabDrag,
                    connection: HerdrActionConnection(herdr), destinations: destinations,
                    shouldFollow: { [weak documentStore, weak window, weak destinations, weak herdr,
                                     documentRevision = documentStore.navigationRevision,
                                     panelRevision = window.navigationRevision] in
                        guard let documentStore, let window, let destinations, let herdr else { return false }
                        return documentStore.activeID == nil && window.focusedPanel == .main
                            && documentStore.navigationRevision == documentRevision
                            && window.navigationRevision == panelRevision && destinations.active === herdr
                    },
                    onMove: { herdr.moveTab($0, to: $1) })
    }

    /// A single-pane terminal tab dragged from the tab bar onto the selected tab's panes splits
    /// next to the pane under the pointer. Other drags, and tabs that cannot move, are ignored.
    private var terminalTabDrop: TerminalTabDropHandler {
        TerminalTabDropHandler(
            accepts: { [herdr, drag = window.tabDrag] in
                !herdr.layoutLocked && (drag.draggedTerminalTab.map { herdr.canSplit(tabID: $0) } ?? false)
            },
            drop: { [herdr, drag = window.tabDrag] paneID, edge in
                guard let tabID = drag.dropTerminalTab() else { return false }
                return herdr.splitTab(tabID, nextTo: paneID, edge: edge)
            },
            targets: { [herdr] source in
                herdr.selectedPanes.filter { herdr.canMovePane(source, nextTo: $0.id) }
                    .map { (id: $0.id, title: $0.id) }
            },
            movePane: { [herdr] in herdr.movePane($0, nextTo: $1, edge: $2) },
            canDetach: { [herdr] source in
                herdr.selectedPanes.count > 1 && herdr.selectedPanes.contains { $0.id == source }
            },
            detach: { [herdr] in herdr.detachPane($0) })
    }

    /// Asks before closing a terminal tab, or its Space when this is the last tab.
    private func closeTerminalTab(_ tab: WoolooTab) {
        commands.requestCloseTab(tab)
    }

    private var searchTab: some View {
        HStack(spacing: 0) {
            Button { openSearch(replace: false) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(theme.accent)
                    Text(search.title).lineLimit(1).truncationMode(.middle).frame(maxWidth: textScale.base * 12)
                }
                .font(.system(size: textScale.body))
                .padding(.leading, 8)
                .padding(.trailing, 3)
                .frame(height: textScale.metric(30))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search: \(search.title)")
            .accessibilityValue(tabAccessibilityState(WorkspaceSearchModel.tabID))
            .accessibilityAddTraits(tabIsFocused(WorkspaceSearchModel.tabID) ? .isSelected : [])
            tabCloseButton(title: search.title, visible: hoveredTabID == WorkspaceSearchModel.tabID || tabIsFocused(WorkspaceSearchModel.tabID)) { closeSearch() }
        }
        .modifier(EditorTabStyle(selected: tabIsFocused(WorkspaceSearchModel.tabID),
                                 presence: tabBackground(.search, inMain: activeDocumentID == WorkspaceSearchModel.tabID)))
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hoveredTabID = $0 ? WorkspaceSearchModel.tabID : nil }
        .help("Search in Space")
        .onMiddleClick { closeSearch() }
        .onDrag { window.tabDrag.begin(.search, id: WorkspaceSearchModel.tabID) }
        .contextMenu {
            splitActions(WorkspaceSearchModel.tabID)
            Divider()
            Button("Close Search", systemImage: "xmark") { closeSearch() }
        }
    }

    /// Whether a tab that is not the one shown has a file that changed on disk since the person last looked.
    private func changedOnDisk(_ document: WorkspaceDocument) -> Bool {
        document.unseen != nil && !tabIsVisible(document.id)
    }

    /// The tab menu's line for a document. Built from parts, not a chain of `+` and ternaries, which the compiler
    /// cannot type-check in reasonable time once a feature adds one more.
    private func documentMenuTitle(_ document: WorkspaceDocument) -> String {
        var title = tabMenuTitle(document.tabTitle(among: documents), id: document.id)
        if document.isDirty { title += " • Unsaved" }
        if changedOnDisk(document) { title += " • \(EditorDiskChangeNotice.tabLabel)" }
        return title
    }

    /// What VoiceOver reads for a document's tab: its title, then what is true of it, each after a comma.
    private func documentTabAccessibilityLabel(_ document: WorkspaceDocument) -> String {
        var parts = ["Document: \(document.tabTitle(among: documents))"]
        if document.isDirty { parts.append("unsaved changes") }
        if document.isPreview { parts.append("preview") }
        if document.isDeletedOnDisk { parts.append("deleted on disk") }
        if changedOnDisk(document) { parts.append(EditorDiskChangeNotice.tabLabel.lowercased()) }
        return parts.joined(separator: ", ")
    }

    private func documentTab(_ document: WorkspaceDocument, index: Int) -> some View {
        HStack(spacing: 0) {
            Button { commands.selectTab(document.id) } label: {
                HStack(spacing: 5) {
                    Image(systemName: document.icon)
                        .foregroundStyle(tabIsFocused(document.id) ? theme.accent : Color.secondary)
                    Text(document.tabTitle(among: documents)).lineLimit(1).truncationMode(.middle)
                        .italic(document.isPreview).strikethrough(document.isDeletedOnDisk)
                        .frame(maxWidth: textScale.base * 12)
                    if document.isDirty { Circle().fill(theme.warning).frame(width: 5, height: 5) }
                    // A tab that is not shown and whose file changed on disk (#444): a ring, not the unsaved dot.
                    if changedOnDisk(document) {
                        Circle().strokeBorder(theme.accent, lineWidth: 1.5).frame(width: 6, height: 6)
                    }
                }
                .font(.system(size: textScale.body))
                .padding(.leading, 8)
                .padding(.trailing, 3)
                .frame(height: textScale.metric(30))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(documentTabAccessibilityLabel(document))
            .accessibilityValue(tabAccessibilityState(document.id))
            .accessibilityAddTraits(tabIsFocused(document.id) ? .isSelected : [])
            .simultaneousGesture(TapGesture(count: 2).onEnded { keepDocumentOpen(document.id) })
            tabCloseButton(title: document.tabTitle(among: documents), visible: hoveredTabID == document.id || tabIsFocused(document.id)) { closeDocument(document.id) }
        }
        .modifier(EditorTabStyle(selected: tabIsFocused(document.id),
                                 presence: tabBackground(.document(document.backupID), inMain: activeDocumentID == document.id)))
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hoveredTabID = $0 ? document.id : nil }
        .help(document.isUntitled ? "\(document.title) · not saved yet"
              : "\(document.location.machineLabel) · \(document.location.workspaceLabel) · \(document.location.absolutePath(document.path))")
        .onMiddleClick { closeDocument(document.id) }
        .contextMenu { documentActions(document) }
        .tabReorder(.document, id: document.id, index: index, drag: window.tabDrag,
                    onMove: { documentStore.move($0, to: $1) })
    }

    private func terminalPane(_ pane: WoolooPane) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "terminal")
                Text(pane.id).fontWeight(.medium)
                Spacer(minLength: 5)
                if let error = herdr.inputError {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(theme.warning)
                        .help(error)
                }
                Text(pane.cwd ?? "")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: typography.secondary, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(height: typography.metric(26))
            .background(barBackground)
            .pickerRow(selected: herdr.selectedPaneID == pane.id) { herdr.selectedPaneID = pane.id }
            .accessibilityLabel("Pane \(pane.id)")
            .accessibilityValue([herdr.inputError, pane.cwd].compactMap { $0 }.joined(separator: ", "))
            .contextMenu {
                Button("Split Right", systemImage: "rectangle.split.2x1") {
                    herdr.selectedPaneID = pane.id
                    herdr.splitPane("right")
                }
                .disabled(herdr.layoutLocked).help(layoutLockedHelp)
                Button("Split Down", systemImage: "rectangle.split.1x2") {
                    herdr.selectedPaneID = pane.id
                    herdr.splitPane("down")
                }
                .disabled(herdr.layoutLocked).help(layoutLockedHelp)
                Button("Zoom Pane", systemImage: "arrow.up.left.and.arrow.down.right") {
                    herdr.selectedPaneID = pane.id
                    herdr.zoomPane()
                }
                if let cwd = pane.cwd {
                    Divider()
                    Button("Copy Working Directory", systemImage: "doc.on.doc") { AppActions.copy(cwd) }
                    Button("Reveal in Finder", systemImage: "folder") { AppActions.reveal(cwd) }
                }
                Divider()
                Button("Close Pane…", systemImage: "xmark.square", role: .destructive) {
                    commands.requestClosePane(pane.id)
                }
            }
            Divider()
            TerminalPaneView(
                text: herdr.paneText[pane.id] ?? "Reading pane…",
                paneID: pane.id,
                shortcutMap: shortcutMap,
                onShortcut: handleShortcut,
                onPrefixChanged: { shortcutPrefixActive = $0 },
                sendText: { text, id in herdr.sendText(text, to: id) },
                sendPaste: { text, id in herdr.sendPaste(text, to: id) },
                sendKey: { key, id in herdr.sendKey(key, to: id) },
                sendMouse: { mouse, id in herdr.sendMouse(mouse, to: id) },
                setSplitRatio: { path, ratio in herdr.setSplitRatio(path: path, ratio: ratio) },
                tabDrop: terminalTabDrop
            )
            .id(pane.id)
        }
        .background(theme.contentBackground)
        .overlay {
            Rectangle()
                .stroke(pane.id == herdr.selectedPaneID ? theme.accent.opacity(0.45) : Color.clear, lineWidth: 1)
        }
    }

    private func openDocument(_ kind: WorkspaceDocumentKind, path: String, at location: WorkspaceFileLocation,
                              reveal: WorkspaceDocumentReveal? = nil,
                              commit: String? = nil, originalPath: String? = nil,
                              scope: WorkspaceDiffScope? = nil, preview: Bool = false) {
        guard canOpen(at: location) else { return }
        documentStore.open(kind, path: path, at: location, reveal: reveal, commit: commit,
                           originalPath: originalPath, scope: scope, preview: preview)
    }

    private func keepDocumentOpen(_ id: String) {
        documentStore.keepOpen(id)
    }

    /// Posted when the explorer reloads its Space, on file events here and its polls over SSH,
    /// on file events its listing skips, and after Git and file operations.
    private static let diskChanges = NotificationCenter.default.publisher(for: WorkspaceFiles.repositoryDidChange)
        .merge(with: NotificationCenter.default.publisher(for: WorkspaceFiles.filesDidChange))
        .receive(on: DispatchQueue.main)

    /// Open files may have changed on disk: at one location, or anywhere without one.
    private func checkDisk(after notification: Notification) {
        documentStore.checkDisk(at: notification.object as? String)
    }

    private var overwriteAlert: some View {
        let target = commands.overwriteTarget
        return Color.clear.alert(target.map(DocumentOverwriteChoice.title) ?? "", isPresented: Binding(
            get: { target != nil },
            // Each button, Cancel also for Escape, settles its own document.
            set: { _ in }
        ), presenting: target) { document in
            ForEach(DocumentOverwriteChoice.allCases, id: \.self) { choice in
                Button(choice.title, role: choice.role) { commands.resolveOverwrite(document.id, choice) }
            }
        } message: { _ in
            Text(DocumentOverwriteChoice.message)
        }
    }

    private func saveDocument(_ id: String) {
        commands.saveDocument(id)
    }

    private var commands: ContentCommands {
        ContentCommands(window: window, herdr: herdr, documents: documentStore, search: search,
                        explorerLocation: explorerLocation, workspaceContext: workspaceContext,
                        effects: ContentCommandEffects(reloadAppConfig: {
                            shortcutStore.reload()
                            themes.reload()
                        }, previousContext: { destinations.goBack() },
                        focusAgent: { focusAgent($0) },
                        createWorkspace: { destinations.createSpace(on: herdr) },
                        isCurrentDestination: { [contextID = herdr.contextID] in
                            destinations.canAccessActiveDestination && destinations.active === herdr && herdr.contextID == contextID
                        }, expandActiveConnection: { destinations.expand(herdr) },
                        openCrew: { runCrewCommand($0) },
                        releaseTerminalKeyboard: {
                            TerminalFindBar.releaseKeyboard(in: destinations.nativeWindow ?? NSApp.keyWindow)
                        }),
                        bindingLabel: { [shortcutMap] in shortcutMap.displayLabel(for: $0) },
                        hasCrew: CrewCommandGate.offers(applies: crewApplies, hasCrewSpace: selectedCrew != nil,
                                                        crewSheetOpen: crewSpace != nil, boardSheetOpen: boardSpace != nil))
    }

    private func openSearch(replace: Bool) {
        commands.openSearch(replace: replace)
    }

    private func closeSearch() {
        commands.closeSearch()
    }

    private func closeDocument(_ id: String, force: Bool = false) {
        commands.closeDocument(id, force: force)
    }

    /// What limits the list, in one line under AGENTS: the connection once there are several, and
    /// the Space while the filter is on. Nothing when the list is simply all agents of the one connection.
    private var agentScopeCaption: String? {
        AgentListScope.caption(
            connection: destinations.stores.count > 1
                ? SidebarSpaceCopy.connection(machine: herdr.machine?.label, session: herdr.sessionName) : nil,
            space: agentsInSelectedSpaceOnly ? selectedWorkspace?.label : nil)
    }

    /// The same, built from its parts for VoiceOver rather than read from the visual line.
    private var agentScopeSpoken: String? {
        AgentListScope.spoken(
            connection: destinations.stores.count > 1 ? (machine: herdr.machine?.label, session: herdr.sessionName) : nil,
            space: agentsInSelectedSpaceOnly ? selectedWorkspace?.label : nil)
    }

    @ViewBuilder private var agentFilters: some View {
        if let state = herdr.agentViewState, let label = state.label {
            let scope = agentsInSelectedSpaceOnly
                ? "Showing agents in the selected Space."
                : "Showing all agents in this connection."
            let viewStatus = state.unavailable ? "Herdr view unavailable. " + scope
                : (followsHerdrAgentView ? "Following Herdr’s view." : scope)
            let viewLabel = AgentViewCopy.label(label: label, unavailable: state.unavailable,
                                                following: followsHerdrAgentView)
            Menu {
                Text("Herdr agent view: \(label)")
                if let source = state.view?.source { Text("From \(source)") }
                if state.unavailable {
                    Text("Herdr sent a view wooloo can’t apply, so all agents show.")
                } else {
                    Toggle("Filter Agents by This View", isOn: $followsHerdrAgentView)
                    Text("Herdr’s agent view filters and sorts this list as in Herdr’s agent panel.")
                }
            } label: {
                Text(viewLabel)
                    .font(.system(size: typography.caption))
                    .foregroundStyle(state.unavailable || !followsHerdrAgentView ? .secondary : theme.accent)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // A plugin's view name can be long: the menu and the tooltip carry all of it.
                    .frame(maxWidth: 120)
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: false, vertical: true)
            .help("\(label) — \(state.view?.source ?? "Herdr"). \(viewStatus)")
            .accessibilityLabel("Herdr Agent View")
            .accessibilityValue(AgentViewCopy.spoken(label: label, unavailable: state.unavailable,
                                                     following: followsHerdrAgentView))
            .accessibilityIdentifier("herdr-agent-view")
        }
        Button {
            agentsInSelectedSpaceOnly.toggle()
        } label: {
            Image(systemName: agentsInSelectedSpaceOnly
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
                .font(.system(size: typography.body, weight: .semibold))
                .foregroundStyle(agentsInSelectedSpaceOnly ? theme.accent : .secondary)
                .frame(width: 23, height: typography.metric(20))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("agents-space-filter")
        .accessibilityLabel("Agents in Selected Space Only")
        .accessibilityValue(agentsInSelectedSpaceOnly ? selectedWorkspace?.label ?? "" : "")
        .accessibilityAddTraits(agentsInSelectedSpaceOnly ? .isSelected : [])
        .help(AgentListScope.agentsFunnelHelp(spaceOnly: agentsInSelectedSpaceOnly, space: selectedWorkspace?.label))
    }

    /// Every agent of the connection, whatever the Space filter and the Herdr view show: the keys reach them all.
    private var allAgentGroups: AgentListGroups {
        AgentListGroups(herdr.visibleAgents(inSelectedSpaceOnly: false, followHerdrView: false))
    }

    /// What the counters and the line above the list say (#500). The view only tells which rows are not fully in view.
    private func agentQueues(_ groups: AgentListGroups) -> AgentQueues {
        let all = allAgentGroups
        let listed = Set(groups.all.map(\.paneID))
        // Only the rows of this list count: the set also holds rows that left it (or the filter) since they reported.
        return AgentQueues(listed: groups.all, listShown: !showsNonAgentTab,
                           notFullyInView: agentRowsNotInView.intersection(listed),
                           hiddenWaiting: all.needsYou.filter { !listed.contains($0.paneID) }.count,
                           hiddenFinished: all.readyToReview.filter { !listed.contains($0.paneID) }.count)
    }

    private enum AgentQueue {
        case needsYou, ready

        var state: AgentState { self == .needsYou ? .blocked : .done }
        var title: String { self == .needsYou ? "Needs you" : "Ready" }
        var shortcut: String { self == .needsYou ? "⌥⌘J" : "⇧⌥⌘J" }
        var help: String {
            self == .needsYou ? "Show the next agent waiting for you. ⌥⌘J opens the one after it."
                : "Show the next finished agent. ⇧⌥⌘J opens the one after it."
        }
        var spoken: String {
            self == .needsYou ? "Agents that need you" : "Agents ready to review"
        }
    }

    /// "Needs you · N" and "Ready · N" stand where the sections' titles were: they go to the first such row that is not
    /// in view. "Needs you" is the stronger of the two.
    private func queueButton(_ queue: AgentQueue, _ counter: AgentQueues.Counter, proxy: ScrollViewProxy) -> some View {
        Button {
            if showsNonAgentTab {
                // The list is not drawn yet: the switch itself moves the focus.
                focusAfterShowingAgents = counter.target
                agentsTab = .agents
            } else {
                moveFocusToAgentRow(counter.target, using: proxy)
            }
        } label: {
            // The rows' own mark, so it reads as the way to them.
            HStack(spacing: 7) {
                AgentStatusDot(state: queue.state)
                Text("\(queue.title) · \(counter.count)")
                    .font(.system(size: typography.secondary, weight: queue == .needsYou ? .semibold : .regular))
                    .foregroundStyle(queue == .needsYou ? theme.text : theme.subtext)
                Spacer(minLength: 0)
                Text(queue.shortcut)
                    .font(.system(size: typography.caption))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .sidebarRow(selected: false, height: 27)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .help(queue.help)
        .accessibilityLabel("\(queue.spoken), \(counter.count)")
        .accessibilityHint("Moves focus to the first one that is out of view. \(queue.shortcut) opens the next.")
    }

    /// A waiting or finished row reports whether it is fully in view, for the counters.
    @ViewBuilder private func trackedAgentRow(_ agent: WoolooAgent) -> some View {
        if agent.state.needsYou || agent.state == .done {
            agentRow(agent)
                .onGeometryChange(for: Bool.self) { geometry in
                    guard let viewport = geometry.bounds(of: .scrollView) else { return false }
                    return AgentRequestVisibility.isClipped(rowHeight: geometry.size.height, viewport: viewport)
                } action: { clipped in
                    if clipped { agentRowsNotInView.insert(agent.paneID) } else { agentRowsNotInView.remove(agent.paneID) }
                }
                // Also when the row stops being waiting or finished, or leaves the list: it no longer reports.
                .onDisappear { agentRowsNotInView.remove(agent.paneID) }
        } else {
            agentRow(agent)
        }
    }

    @ViewBuilder private func agentRows(_ groups: AgentListGroups, _ queues: AgentQueues) -> some View {
        let all = allAgentGroups
        if let line = queues.hiddenLine {
            Text(line)
                .font(.system(size: typography.caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .help("Hidden by the Space filter or the Herdr view. ⌥⌘J and ⇧⌥⌘J still reach them.")
                .accessibilityLabel("\(line). The next-agent shortcuts still reach them.")
        }
        if groups.isEmpty {
            let filtersByView = followsHerdrAgentView && herdr.agentViewState?.view?.filter != nil
            Text(AgentListEmptyState.title(filtersByView: filtersByView, selectedSpaceOnly: agentsInSelectedSpaceOnly,
                                           space: selectedWorkspace?.label))
                .font(.system(size: typography.body))
                .dimForeground()
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
            if let hint = AgentListEmptyState.hint(filtersByView: filtersByView, connectionHasAgents: !all.isEmpty,
                                                   connectionHasSpaces: herdr.session?.spaces.isEmpty == false) {
                Text(hint)
                    .font(.system(size: typography.secondary))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
            }
            if (agentsInSelectedSpaceOnly || filtersByView), !all.isEmpty {
                Button {
                    focusAfterFilterReset = true
                    agentsInSelectedSpaceOnly = false
                    if filtersByView { followsHerdrAgentView = false }
                } label: {
                    // Wrapped lines start at the left edge, like the message above.
                    Text("Show all agents in this connection")
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.link)
                .font(.system(size: typography.secondary))
                .padding(.horizontal, 8)
            }
        }
        // One list, in the order of the tabs: a state never moves a row.
        ForEach(groups.all) { trackedAgentRow($0) }
    }

    private func agentRow(_ agent: WoolooAgent) -> some View {
        let location = agentLocation(agent)
        return Button {
            focusAgent(agent)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    AgentStatusDot(state: agent.state)
                    Text(location)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(agent.statusLabel)
                        .lineLimit(1)
                }
                .font(.system(size: typography.secondary))
                .foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    if agent.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: typography.caption))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Pinned")
                    }
                    Text(agent.name)
                        .font(.system(size: typography.body, weight: .medium))
                        .lineLimit(1)
                    if let alert = notifier.attention(for: agent.paneID, contextID: herdr.contextID) {
                        AgentAttentionBadge(alert: alert)
                    }
                }
                .padding(.leading, 13)
                if let detail = agent.detail {
                    // A blocked agent's detail is usually its question: show it at full strength.
                    Text(detail)
                        .font(.system(size: typography.secondary))
                        .foregroundStyle(agent.state.needsYou ? theme.text : theme.subtext)
                        .lineLimit(agent.state.needsYou ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 13)
                }
            }
            // Only rows taller than their minimum, such as a two-line question, gain space.
            .padding(.vertical, 3)
            .sidebarRow(selected: agent.paneID == herdr.selectedPaneID,
                        height: agent.detail == nil ? 44 : 59,
                        focused: keyboardFocusedAgent == agent.paneID || flashedAgent == agent.paneID)
        }
        .buttonStyle(.plain)
        // The row draws its own focus outline.
        .focusEffectDisabled()
        .id(agent.paneID)
        .focused($keyboardFocusedAgent, equals: agent.paneID)
        .accessibilityFocused($voiceOverFocusedAgent, equals: agent.paneID)
        .accessibilityAddTraits(agent.paneID == herdr.selectedPaneID ? .isSelected : [])
        .help(agentTooltip(agent, location: location))
        .accessibilityHint("Opens this agent’s terminal pane.")
        .contextMenu {
            Button("Focus Pane", systemImage: "scope") { focusAgent(agent) }
            Button("Focus and Zoom", systemImage: "arrow.up.left.and.arrow.down.right") {
                if focusAgent(agent) { herdr.zoomPane() }
            }
            Divider()
            Button("Rename Agent…", systemImage: "pencil") {
                window.renameTarget = .agent(agent.paneID)
                window.prefillRename(agent.name, automatic: false, on: herdr)
            }
            Button("Copy Agent Name", systemImage: "doc.on.doc") {
                AppActions.copy(agent.name)
            }
            if herdr.backendKind == .core {
                // herdr-core labels every client shares (herdr-app's labels.md).
                Divider()
                Button(agent.pinned ? "Unpin Agent" : "Pin Agent",
                       systemImage: agent.pinned ? "pin.slash" : "pin") {
                    herdr.setAgentPinned(agent.paneID, !agent.pinned)
                }
                Button("Mark as Unread", systemImage: "envelope.badge") {
                    herdr.markAgentUnread(agent.paneID)
                }
                .disabled(agent.state != .idle)
            }
            Divider()
            Button("Close Pane…", systemImage: "xmark.square", role: .destructive) {
                commands.requestClosePane(agent.paneID)
            }
        }
    }

    private var selectedCrew: CrewSpace? {
        guard let workspace = selectedWorkspace, let session = herdr.session,
              herdr.isConnected, herdr.machine == nil, let backend = herdr.backend as? CoreSessionBackend,
              let root = WorkspaceFiles.location(in: session, spaceID: workspace.id,
                  session: herdr.sessionName, machine: nil)?.root else { return nil }
        return CrewSpace(id: workspace.id, label: workspace.label, root: root, context: herdr.contextID, backend: backend)
    }

    /// The crew that was here before this connection was lost.
    private var lostCrew: CrewSpace? {
        guard !herdr.isConnected, let lastCrew, lastCrew.context == herdr.contextID else { return nil }
        return lastCrew
    }

    private func liveCrew(_ space: CrewSpace) -> CrewSpace? {
        guard herdr.isConnected, herdr.contextID == space.context, let session = herdr.session,
              let backend = herdr.backend as? CoreSessionBackend,
              WorkspaceFiles.location(in: session, spaceID: space.id, session: herdr.sessionName, machine: nil)?.root == space.root
        else { return nil }
        return CrewSpace(id: space.id, label: space.label, root: space.root, context: space.context, backend: backend)
    }

    /// Crew runs only in Spaces of a local herdr-core session; elsewhere its tab and status stay hidden.
    private var crewApplies: Bool { herdr.isConnected && herdr.machine == nil && herdr.backendKind == .core }

    private var selectedCrewLiveTerminals: [CoreTerminal] {
        // Reading `herdr.session` links this computed property to Core watcher snapshots.
        guard crewApplies, herdr.session != nil, let space = selectedCrew,
              crewBoard.identity == space.identity, let crewID = crewBoard.crew else { return [] }
        return space.backend.cachedLiveCrewTerminals(crew: crewID)
    }

    private var crewBoardLoading: Bool {
        crewApplies && selectedCrew != nil
            && (crewBoard.identity != selectedCrew?.identity
                || (crewBoard.isRefreshing && crewBoard.board == nil && crewBoard.message == nil))
    }

    private var crewBoardActive: Bool {
        guard crewApplies, let space = selectedCrew, crewBoard.identity == space.identity else { return false }
        return CrewBoardTabPolicy.isActive(
            hasLiveTerminals: !selectedCrewLiveTerminals.isEmpty,
            isStarting: crewStart.run?.identity == space.identity,
            boardState: crewBoard.board?.state,
            hasBoardError: crewBoard.message != nil || crewBoard.invalidPath != nil
        )
    }

    private var showsCrewBoardTab: Bool {
        crewApplies && CrewBoardTabPolicy.showsBoardTab(
            selected: agentsTab, boardAvailable: crewBoardActive, isLoadingBoard: crewBoardLoading
        )
    }

    private var activeAgentsTab: AgentsSectionTab {
        CrewBoardTabPolicy.effectiveTab(
            selected: agentsTab, crewApplies: crewApplies,
            boardAvailable: crewBoardActive, isLoadingBoard: crewBoardLoading
        )
    }

    private var showsNonAgentTab: Bool { activeAgentsTab != .agents }

    private var crewBoardSettlementKey: String {
        "\(selectedCrew?.identity.joined(separator: "|") ?? "")|\(crewBoardLoading)|\(crewBoardActive)|\(crewBoard.board?.state.rawValue ?? "")"
    }

    /// The decisions the selected Space's crew waits on its owner for, once its board is read.
    private var crewDecisionCount: Int {
        guard crewApplies, let space = selectedCrew, crewBoard.identity == space.identity else { return 0 }
        return CrewRoster.decisions(crewBoard.board?.content).count
    }

    private var crewUnavailable: String {
        if !herdr.isConnected { return "Connect to a local herdr-core session to use Crew." }
        if herdr.machine != nil || herdr.backendKind != .core { return "Crew requires a local herdr-core connection." }
        return "Select a Space with a local folder."
    }

    /// The plan with a new conversation for some roles.
    private func crewFreshPlan(for space: CrewSpace) -> ((String?, Set<String>) async throws -> CrewReply)? {
        { revision, fresh in
            guard let live = liveCrew(space) else { throw WorkspaceFileError.message("Reconnect to this Space to continue.") }
            return try await live.backend.crew(.plan, root: live.root, space: live.id,
                                               revision: revision, freshRoles: fresh)
        }
    }

    /// Starts the planned crew in the background: the Crew tab shows it, whatever the sheet does.
    private func startCrew(_ space: CrewSpace, plan: CrewReply, acceptedOptions: String?, acceptedRemote: String?, freshRoles: Set<String> = []) {
        guard let token = plan.preview else { return }
        window.showsSidebar = true
        agentsTab = .crew
        crewStart.begin(identity: space.identity, space: space.label, roles: CrewPlanWords.rolesToStart(plan.actions, roles: plan.roles.map(\.name)),
                        board: CrewPlanWords.boardToStart(plan.actions, roles: plan.roles.map(\.name)),
                        start: { cancellation in
            guard let live = liveCrew(space) else { throw WorkspaceFileError.message("Reconnect to this Space to continue.") }
            return try await live.backend.crew(.start, root: live.root, space: live.id,
                                               revision: plan.revision, preview: token, acceptedOptions: acceptedOptions,
                                               acceptedRemote: acceptedRemote, freshRoles: freshRoles, cancellation: cancellation)
        }, live: {
            Set(try await space.liveTerminals(crew: plan.crew).compactMap { $0.labels["crew.tab"] })
        })
    }

    /// Restarts roles' Claude to apply an update, in the background: the Crew tab shows it. Never while a start runs.
    private func restartCrewRoles(_ space: CrewSpace, roles: [String]) {
        guard crewStart.run == nil else { return }
        window.showsSidebar = true
        agentsTab = .crew
        crewRestart.begin(identity: space.identity, space: space.label, roles: roles) { cancellation in
            guard let live = liveCrew(space) else { throw WorkspaceFileError.message("Reconnect to this Space to continue.") }
            let report = try await live.backend.restartCrewRoles(roles, root: live.root, space: live.id, cancellation: cancellation)
            // The Claude that is installed may have changed since it was read: look again for the roster.
            _ = await CrewClaudeAvailability.installedVersion(force: true)
            return report
        }
    }

    private func openCrew(_ preview: Bool, _ role: String?) {
        previewCrew = preview
        bringUpCrew = false
        initialRole = role
        crewSpace = selectedCrew
    }

    /// The Crew commands of the menu bar and the palette, for the selected Space.
    private func runCrewCommand(_ command: CrewCommand) {
        guard let space = selectedCrew else { return }
        switch command {
        case .manage: openCrew(false, nil)
        case .board: boardSpace = space
        case .bringUp:
            previewCrew = false
            bringUpCrew = true
            initialRole = nil
            crewSpace = space
        }
    }

    /// The status bar's menu for the selected Space: the same as its sidebar row's.
    private func spaceMenu(_ workspace: WoolooSpace) -> some View {
        SpaceMenu(store: herdr, space: workspace,
                  ports: spacePorts[herdr.contextID]?[workspace.id] ?? [],
                  showsHostActions: destinations.isActiveDestinationOpen,
                  newTab: { herdr.createTab(in: workspace.id) { transitionToTerminal() } },
                  rename: { renameSpace(workspace, on: herdr) },
                  close: { closeSpace(workspace, on: herdr) },
                  crewBoard: { boardSpace = $0 },
                  manageCrew: { manageCrew($0, on: herdr) },
                  manage: { window.showsSessionPicker = true },
                  remove: { Task { await removeConnection(herdr) } })
    }

    private func renameSpace(_ space: WoolooSpace, on store: HerdrStore) {
        window.renameTarget = .workspace(space.id)
        window.renameConnection = HerdrActionConnection(store)
        window.prefillRename(space.label, automatic: space.automaticName, on: store)
    }

    private func closeSpace(_ space: WoolooSpace, on store: HerdrStore) {
        window.closeTarget = .workspace(space.id, space.label)
        window.closeConnection = HerdrActionConnection(store)
    }

    private func manageCrew(_ space: CrewSpace, on store: HerdrStore) {
        // The Crew sheet works on the connection in front.
        if store !== herdr { destinations.select(store, workspaceID: space.id) }
        previewCrew = false
        bringUpCrew = false
        initialRole = nil
        crewSpace = space
    }

    @ViewBuilder
    private func documentActions(_ document: WorkspaceDocument) -> some View {
        if document.isPreview {
            Button("Keep Open", systemImage: "pin") { keepDocumentOpen(document.id) }
            Divider()
        }
        if document.isUntitled {
            Button("Save As…", systemImage: "square.and.arrow.down") { saveDocument(document.id) }
        } else if document.kind == .file {
            Button("Save", systemImage: "square.and.arrow.down") { saveDocument(document.id) }
                .disabled(!document.canSave)
            Button("Open Changes", systemImage: "arrow.left.arrow.right") {
                commands.openRelatedDocument(.change, path: document.path, sourceID: document.backupID)
            }
        } else {
            Button("Open File", systemImage: "doc.text") {
                commands.openRelatedDocument(.file, path: document.path, sourceID: document.backupID)
            }
        }
        Divider()
        splitActions(document.id)
        if !document.isUntitled {
            Divider()
            Button("Copy Path", systemImage: "doc.on.doc") { AppActions.copy(document.location.absolutePath(document.path)) }
            Button("Copy Relative Path") { AppActions.copy(document.path) }
        }
        if document.location.isLocal && !document.isUntitled {
            Button("Reveal in Finder", systemImage: "folder") {
                AppActions.reveal(document.location.absolutePath(document.path))
            }
        }
        Divider()
        Button("Close", systemImage: "xmark") { closeDocument(document.id) }
        Button("Close Others") {
            for other in documents where other.id != document.id { closeDocument(other.id) }
        }
            .disabled(documents.count < 2)
        Button("Close All") {
            for other in documents { closeDocument(other.id) }
        }
    }

    /// Opening a document or Search tab in a panel of its own, beside the focused panel, or
    /// putting it back in the main panel.
    @ViewBuilder
    private func splitActions(_ id: String) -> some View {
        Button("Split Right", systemImage: "rectangle.split.2x1") { commands.splitTab(id, edge: .right) }
        Button("Split Down", systemImage: "rectangle.split.1x2") { commands.splitTab(id, edge: .bottom) }
        if let content = commands.panelContent(forTab: id), commands.panelLayout.contains(content) {
            Button("Show in Main Panel", systemImage: "rectangle.portrait.and.arrow.forward") {
                commands.dropTab(id, on: .main, zone: .center)
            }
        }
    }

    /// Focuses the Space already open on a worktree, or opens a new one there.
    private func openWorktree(path: String, repository: String?) {
        herdr.openWorktree(path, repository: repository) { transitionToTerminal() }
    }

    private func moveFocusToAgentRow(_ paneID: String, using proxy: ScrollViewProxy) {
        proxy.scrollTo(paneID, anchor: .top)
        keyboardFocusedAgent = paneID
        voiceOverFocusedAgent = paneID
        // Without keyboard navigation the focus above shows nothing: outline the row briefly.
        flashedAgent = paneID
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if flashedAgent == paneID { flashedAgent = nil }
        }
    }

    @discardableResult private func focusAgent(_ agent: WoolooAgent) -> Bool {
        if focusPane(agent.paneID) {
            agentNavigationNotice = nil
            return true
        }
        let message = herdr.isConnected
            ? "The pane for \(agent.name) is no longer available."
            : "Disconnected. Reconnect to return to \(agent.name)."
        agentNavigationNotice = AgentNavigationNotice(message: message, disconnected: !herdr.isConnected)
        AccessibilityNotification.Announcement(message).post()
        return false
    }

    @discardableResult private func focusPane(_ paneID: String) -> Bool {
        guard herdr.isConnected, let pane = herdr.session?.panes.first(where: { $0.id == paneID }) else { return false }
        destinations.expand(herdr)
        herdr.select(workspaceID: pane.spaceID, tabID: pane.tabID, paneID: pane.id)
        transitionToTerminal()
        notifier.acknowledge(paneID: paneID, contextID: herdr.contextID)
        return true
    }

    /// Applies navigation effects once, without waiting for any panel's asynchronous load.
    private func applyWorkspaceTransition(from old: WorkspaceContext, to new: WorkspaceContext) {
        search.currentFileIdentity = { [destinations] in
            WorkspaceContext(store: destinations.active).fileIdentity
        }
        if old.destinationID != new.destinationID {
            destinationPanels[old.destinationID] = window.focusedPanel
            window.commandStore = herdr
            agentNavigationNotice = nil
            followsHerdrAgentView = true
        }
        if old.destinationID != new.destinationID || old.space != new.space || documentStore.space != new.space {
            window.tabDrag.cancel()
            window.spaceDrag.cancel()
            window.commandPalette.dismiss()
            window.quickOpen.dismiss()
            showSelectedSpace()
        } else if old.fileIdentity != new.fileIdentity {
            window.quickOpen.dismiss()
        }
        search.setLocation(new.location)
    }

    private func canOpen(at location: WorkspaceFileLocation) -> Bool {
        let context = WorkspaceContext(store: destinations.active)
        return destinations.canAccessActiveDestination && destinations.active === herdr && context.space == documentStore.space
            && context.fileIdentity == location.identity
    }

    private func transitionToTerminal() {
        documentStore.transition(targetContextID: herdr.contextID, targetSpace: herdr.selectedWorkspaceID,
                                 intent: .showTerminal, legacyContextID: herdr.machine != nil ? herdr.legacyContextID : nil,
                                 machine: herdr.machine)
        commands.focusPanel(.main)
    }

    private func showSelectedSpace() {
        documentStore.transition(targetContextID: herdr.contextID, targetSpace: herdr.selectedWorkspaceID,
                                 intent: destinations.wantsTerminal ? .showTerminal : .restoreDocument,
                                 legacyContextID: herdr.machine != nil ? herdr.legacyContextID : nil, machine: herdr.machine)
        window.focusedPanel = destinations.wantsTerminal ? .main : destinationPanels[herdr.contextID] ?? .main
    }

    private func commitRename() {
        commands.commitRename()
    }

    private func cancelClose() { commands.cancelClose() }

    private func commitClose() {
        commands.commitClose()
    }

    private func handleShortcut(_ action: String) {
        if !destinations.canAccessActiveDestination, ["settings", "help", "remote_access"].contains(action) {
            window.showsSessionPicker = true
            return
        }
        if action == "previous_context" { destinations.goBack() }
        else { commands.perform(action) }
    }

    private func resizeSurface(to size: CGSize) {
        guard size.width.isFinite, size.height.isFinite, size.width > 20, size.height > 18 else { return }
        let cols = Int((size.width - 20) / TerminalPaneView.cellWidth)
        let rows = Int((size.height - 18) / TerminalPaneView.cellHeight)
        guard cols > 0, rows > 0 else { return }
        herdr.resizeSurface(cols: cols, rows: rows,
                            cellWidth: Int(TerminalPaneView.cellWidth.rounded()),
                            cellHeight: Int(TerminalPaneView.cellHeight.rounded()))
    }

    /// Shown until the session connects. A stopped server can be started from here.
    @ViewBuilder
    private var connectionState: some View {
        if herdr.backendKind == .core, herdr.isServerStopped {
            ContentUnavailableView {
                Label("Disconnected", systemImage: "network.slash")
            } description: {
                if let detail = herdr.connectionDetail { HerdrConnectionDetailView(detail: detail) }
            }
        } else if managesRuntime && herdr.machine == nil && herdr.isServerStopped {
            VStack(spacing: 8) {
                Image(systemName: "power")
                    .font(.system(size: typography.metric(24), weight: .light))
                Text("The \(herdr.sessionName) session is not running")
                    .font(.system(size: typography.heading, weight: .semibold))
                    .foregroundStyle(theme.text)
                Text("Start its Herdr server, or choose another session in the sidebar.")
                    .font(.system(size: typography.body))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                Button {
                    let session = herdr.sessionName
                    Task { await runtime.startServer(session: session) }
                } label: {
                    if runtime.isStartingServer {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Starting Herdr…")
                        }
                    } else {
                        Text("Start Herdr")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(runtime.isStartingServer)
                .padding(.top, 4)
                if let failure = runtime.serverStartFailure, failure.session == herdr.sessionName {
                    Text(failure.message)
                        .font(.system(size: typography.caption))
                        .foregroundStyle(theme.errorText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                        .textSelection(.enabled)
                    if let log = failure.log {
                        Button("Show Log") { AppActions.reveal(log.path) }
                    }
                }
                Text(herdr.socketPath)
                    .font(.system(size: typography.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptyState(herdr.errorMessage ?? "Connecting to \(herdr.sessionName) session…")
        }
    }

    private func emptyState(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "network")
                .font(.system(size: typography.metric(24), weight: .light))
            Text(message)
                .font(.system(size: typography.body))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            if let detail = herdr.connectionDetail { HerdrConnectionDetailView(detail: detail) }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Matches the EXPLORER and GITHUB headers of the files sidebar.
    private func sectionTitle(_ title: String, icon: String?) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: typography.secondary, weight: .semibold))
                .tracking(0.7)
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: typography.secondary))
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
    }

    private func agentLocation(_ agent: WoolooAgent) -> String {
        let workspace = herdr.session?.spaces.first { $0.id == agent.spaceID }?.label
            ?? agent.spaceID ?? "Space"
        let tabs = agent.spaceID.map { herdr.session?.tabs(in: $0) ?? [] } ?? []
        let tab = tabs.first { $0.id == agent.tabID }?.label
        return AgentLocation.text(space: workspace, tab: tab, tabsInSpace: tabs.count)
    }

    private func agentTooltip(_ agent: WoolooAgent, location: String) -> String {
        var lines = [agent.name, location, agent.statusLabel]
        if let detail = agent.detail { lines.append(detail) }
        return lines.joined(separator: "\n")
    }
}

extension View {
    func sidebarRow(selected: Bool, height: CGFloat = 27, focused: Bool = false) -> some View {
        modifier(SidebarRowModifier(selected: selected, height: height, focused: focused))
    }
}

private struct SidebarRowModifier: ViewModifier {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    @State private var hovering = false
    let selected: Bool
    /// Height at 11 pt text; grows with the interface text size.
    let height: CGFloat
    let focused: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(minHeight: typography.metric(height))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Color.primary.opacity(0.08) : hovering ? theme.rowHover : Color.clear,
                in: RoundedRectangle(cornerRadius: 4)
            )
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(theme.accent, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            // Plain buttons only hit-test drawn pixels; make the whole row clickable.
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Dim the whole window when another app or window is active, keeping live output readable.
/// Observe activity here so focus changes do not invalidate the terminal/editor hierarchy.
private struct InactiveWindowOverlay: View {
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("DimInactiveWindows") private var dimsInactiveWindows = true
    let background: Color

    var body: some View {
        background
            .opacity(dimsInactiveWindows && activeState == .inactive ? 0.35 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: activeState)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// What limits the Agents list and QUOTAS, in words.
enum AgentListScope {
    /// "On Local · work", "In greeter" or "Local · work › greeter"; nil when nothing limits the list.
    /// `connection` is given only while several connections are open, `space` only while the filter is on.
    static func caption(connection: String?, space: String?) -> String? {
        switch (connection, space) {
        case (nil, nil): nil
        case (let connection?, nil): "On \(connection)"
        case (nil, let space?): "In \(space)"
        case (let connection?, let space?): "\(connection) › \(space)"
        }
    }

    /// What VoiceOver says for the same line: "Showing agents on Local, work, in greeter".
    static func spoken(connection: (machine: String?, session: String)?, space: String?) -> String? {
        guard connection != nil || space != nil else { return nil }
        let place = connection.map { " on \($0.machine ?? "Local"), \($0.session)" } ?? ""
        // After a connection the Space is a new clause: "on Local, work, in greeter".
        return "Showing agents" + place + (space.map { (connection == nil ? " in " : ", in ") + $0 } ?? "")
    }

    static func agentsFunnelHelp(spaceOnly: Bool, space: String?) -> String {
        spaceOnly ? "Show Agents in All Spaces" : "Show Only Agents in \(space ?? "the Selected Space")"
    }

    static func quotasFunnelHelp(spaceOnly: Bool, space: String?) -> String {
        spaceOnly ? "Show All Quotas" : "Show Only Quotas for Agents in \(space ?? "This Space")"
    }
}

/// The Herdr agent view's name on the AGENTS header.
enum AgentViewCopy {
    /// Accent while the list follows it, "· Off" while it does not.
    static func label(label: String, unavailable: Bool, following: Bool) -> String {
        unavailable ? "View unavailable" : following ? label : "\(label) · Off"
    }

    /// The same for VoiceOver, which would read the dot aloud.
    static func spoken(label: String, unavailable: Bool, following: Bool) -> String {
        unavailable ? "View unavailable" : following ? label : "\(label), off"
    }
}

/// What the Agents list says when it has no rows.
enum AgentListEmptyState {
    /// `space` is the selected Space's name, when there is one.
    static func title(filtersByView: Bool, selectedSpaceOnly: Bool, space: String? = nil) -> String {
        let place = space ?? "this Space"
        return filtersByView
            ? (selectedSpaceOnly ? "No agents match this view in \(place)" : "No agents match this view")
            : (selectedSpaceOnly ? "No agents in \(place)" : "No agents")
    }

    /// How to get a first agent, while the connection has none at all. Without a Space there is
    /// no terminal to start one in: SPACES offers New Space instead.
    static func hint(filtersByView: Bool, connectionHasAgents: Bool, connectionHasSpaces: Bool) -> String? {
        filtersByView || connectionHasAgents || !connectionHasSpaces ? nil
            : "Start an agent CLI such as claude or codex in a terminal. It shows here with its state."
    }
}

enum AppActions {
    static func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    static func reveal(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }
}

private struct SidebarResizeHandle: View {
    @Environment(\.woolooTypography) private var typography
    @Binding var width: Double
    let defaultWidth: Double
    /// The side of the window the sidebar sits on; dragging away from it widens the sidebar.
    let edge: HorizontalEdge
    let range: ClosedRange<Double>

    @State private var dragStartWidth: Double?

    var body: some View {
        Divider()
            .overlay {
                // An AppKit view, so the resize cursor wins over the hosting view's arrow and the
                // neighbouring text views' I-beam; SwiftUI's onHover with NSCursor.push loses to both.
                ResizeHandleArea(
                    onDrag: { translation in
                        let start = dragStartWidth ?? width
                        dragStartWidth = start
                        let delta = edge == .leading ? translation : -translation
                        width = min(max(start + delta, range.lowerBound), range.upperBound)
                    },
                    onDragEnd: { dragStartWidth = nil },
                    onReset: { width = defaultWidth }
                )
                .frame(width: 9)
            }
            .zIndex(1)
            .onChange(of: range) { _, range in
                width = min(max(width, range.lowerBound), range.upperBound)
            }
    }
}

/// A resize handle as an AppKit view, so its cursor wins over the hosting view's arrow and the
/// neighbouring text views' I-beam. `vertical` handles resize heights.
struct ResizeHandleArea: NSViewRepresentable {
    var vertical = false
    var tooltip = "Drag to resize · double-click to reset"
    let onDrag: (Double) -> Void
    let onDragEnd: () -> Void
    let onReset: () -> Void

    func makeNSView(context: Context) -> ResizeHandleView {
        let view = ResizeHandleView()
        view.toolTip = tooltip
        return view
    }

    func updateNSView(_ view: ResizeHandleView, context: Context) {
        view.vertical = vertical
        view.toolTip = tooltip
        view.onDrag = onDrag
        view.onDragEnd = onDragEnd
        view.onReset = onReset
    }
}

final class ResizeHandleView: NSView {
    /// Resizes heights: dragging down is positive.
    var vertical = false {
        didSet { if vertical != oldValue { window?.invalidateCursorRects(for: self) } }
    }
    var onDrag: (Double) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
    var onReset: () -> Void = {}
    private var dragStart: CGFloat?
    private var cursorTrackingArea: NSTrackingArea?
    private var cursor: NSCursor { vertical ? .resizeUpDown : .resizeLeftRight }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        cursorTrackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        cursor.set()
    }

    /// Window coordinates grow upwards; heights grow as the pointer goes down.
    private func position(_ event: NSEvent) -> CGFloat {
        vertical ? -event.locationInWindow.y : event.locationInWindow.x
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            dragStart = nil
            onReset()
        } else {
            dragStart = position(event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        // The pointer leaves the handle while the view catches up; keep the cursor until mouse up.
        cursor.set()
        onDrag(position(event) - dragStart)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        onDragEnd()
    }
}

/// Whether HOST and QUOTAS show their summaries, whatever their saved state, so that about
/// three agent rows show under SPACES. Nothing is saved.
enum SidebarMeterFit {
    /// About three agent rows at 11 pt text.
    static let agentRowsHeight: CGFloat = 150
    /// The list's layout, which `sidebarSections` follows.
    static let padding: CGFloat = 7
    static let sectionSpacing: CGFloat = 13
    static let rowSpacing: CGFloat = 3
    /// The most of the sidebar the list asks for.
    static let listShare: CGFloat = 0.6

    struct Measure: Equatable, Sendable {
        let height: CGFloat
        let collapsed: Bool
    }

    /// The height the list needs: down to the last of those agent rows, but never more than
    /// `listShare` of the sidebar, however long SPACES is.
    static func listMinimum(sidebar: CGFloat, spaces: CGFloat, agentsHeader: CGFloat, agentRows: CGFloat) -> CGFloat {
        min(padding + spaces + sectionSpacing + agentsHeader + rowSpacing + agentRows, sidebar * listShare)
    }

    /// `meters` is the height HOST and QUOTAS take as the user keeps them, once measured, and
    /// `other` what else sits under the list. None of the list's parts depends on the answer.
    static func collapses(sidebar: CGFloat, spaces: CGFloat, agentsHeader: CGFloat, agentRows: CGFloat,
                          meters: CGFloat?, other: CGFloat) -> Bool {
        guard let meters, sidebar > 0 else { return false }
        return sidebar - other - meters < listMinimum(sidebar: sidebar, spaces: spaces,
                                                      agentsHeader: agentsHeader, agentRows: agentRows)
    }
}

enum AgentRequestVisibility {
    // The viewport is expressed in row-local coordinates. In a very short window,
    // showing as much of the row as fits is sufficient to dismiss the shortcut.
    static func isClipped(rowHeight: CGFloat, viewport: CGRect) -> Bool {
        guard rowHeight > 0, viewport.height > 0 else { return true }
        let visibleHeight = min(rowHeight, viewport.maxY) - max(0, viewport.minY)
        return visibleHeight < min(rowHeight, viewport.height) - 0.5
    }
}

struct AgentAttentionBadge: View {
    let alert: HerdrAlertKind
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        // The icon in the agent dots' hue for the same state; the word stays readable text.
        let color = theme.agentStateColor(alert == .request ? .blocked : .done)
        Label {
            Text(alert.label).foregroundStyle(theme.subtext)
        } icon: {
            Image(systemName: alert.icon).foregroundStyle(color)
        }
        .font(.system(size: typography.caption, weight: .semibold))
        .fixedSize()
    }
}

/// A Space's or agent's state as Herdr's sidebar draws it: a dot while working, blocked or
/// finished and unseen, a ring once seen. Herdr marks panes seen when their tab is focused,
/// which selecting a Space, tab or pane here does.
struct AgentStatusDot: View {
    let state: AgentState?
    @Environment(\.woolooTheme) private var theme

    init(state: AgentState?) { self.state = state }
    /// A Herdr status string, such as a Space's aggregate `agent_status`.
    init(status: String?) { state = status.map { AgentState($0) } }

    var body: some View {
        let color = theme.agentStateColor(state)
        Group {
            switch WoolooTheme.agentStateMark(state) {
            case .dot: Circle().fill(color)
            case .ring: Circle().strokeBorder(color, lineWidth: 1.25)
            case .faint: Circle().fill(color).padding(1.5)
            }
        }
        .frame(width: 6, height: 6)
    }
}

/// What a window whose connection is down says below its message. The command is code: monospaced, on lines of its own
/// and one click to copy.
struct HerdrConnectionDetailView: View {
    let detail: HerdrConnectionDetail
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        VStack(spacing: 8) {
            Text(detail.text)
                .font(.system(size: typography.caption, design: detail.isPath ? .monospaced : .default))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            if let command = detail.command {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(command)
                        .font(typography.swiftUICodeFont)
                        .foregroundStyle(theme.text)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Copy") { AppActions.copy(command) }
                        .controlSize(.small)
                        .accessibilityLabel("Copy the start command")
                }
                // Wider than the prose: the command stays on one line where the view around it has room.
                .frame(maxWidth: 640)
            }
            if let next = detail.next {
                Text(next)
                    .font(.system(size: typography.caption))
                    .multilineTextAlignment(.center)
            }
        }
        .textSelection(.enabled)
    }
}

/// Why the sidebar could not open an agent's pane or connection. It stays until dismissed or
/// the next agent opens, and offers Connections when the connection dropped.
struct AgentNavigationNoticeView: View {
    let message: String
    let disconnected: Bool
    let showConnections: () -> Void
    let dismiss: () -> Void

    var body: some View {
        SidebarNoticeView(message: message, actionTitle: disconnected ? "Connections…" : nil,
                          action: showConnections, dismiss: dismiss)
    }
}

/// A problem in the sidebar: what failed, a way forward where there is one, and a dismiss
/// button. It stays until dismissed, so it can be read at any pace.
struct SidebarNoticeView: View {
    let message: String
    var actionTitle: String? = nil
    var action: () -> Void = {}
    /// Nil for a notice that goes by itself when the problem does, such as the Crew sheet's.
    var dismiss: (() -> Void)?
    /// The sidebar's own edge to the text; sections already add part of it.
    var inset: CGFloat = 15
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(message)
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle {
                    Button(actionTitle, action: action)
                        .buttonStyle(.link)
                }
            }
            Spacer(minLength: 0)
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: typography.caption, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
        .font(.system(size: typography.secondary))
        .padding(.horizontal, inset)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// A failed action shows as the sidebar's notice. With the sidebar hidden, an alert says it.
private struct HerdrActionErrorPresenter: ViewModifier {
    @ObservedObject var store: HerdrStore
    let sidebarShown: Bool
    @State private var alerts = false

    private var message: String {
        store.actionError.map {
            SidebarSpaceCopy.actionFailed(action: store.failedAction,
                connection: SidebarSpaceCopy.connection(machine: store.machine?.label, session: store.sessionName),
                error: $0)
        } ?? ""
    }

    func body(content: Content) -> some View {
        content
            // Only an error that arrives unseen: hiding the sidebar over a notice says nothing again.
            .onChange(of: store.actionError) { _, error in
                if error == nil { alerts = false }
                else if sidebarShown { AccessibilityNotification.Announcement(message).post() }
                else { alerts = true }
            }
            // A notice is not a failure: it waits in the sidebar, and VoiceOver hears it now.
            .onChange(of: store.actionNotice) { _, notice in
                if let notice { AccessibilityNotification.Announcement(notice).post() }
            }
            .alert("Herdr action failed", isPresented: $alerts) {
                Button("OK", role: .cancel) { store.clearActionError() }
            } message: {
                Text(message)
            }
    }
}

/// Keep window-focus observation outside the terminal hierarchy, like the inactive overlay.
private struct TerminalHostObserver: View {
    @Environment(\.controlActiveState) private var activeState
    let store: HerdrStore
    let theme: WoolooTheme

    var body: some View {
        Color.clear
            .onChange(of: theme, initial: true) { _, theme in
                store.updateTerminalHost(theme: theme, focused: activeState == .key)
            }
            .onChange(of: activeState) { _, state in
                store.updateTerminalHost(theme: theme, focused: state == .key)
            }
    }
}
