import AppKit
import Combine
import SwiftUI

/// Checked on the worker after acquiring its machine slot, before sending any request.
final class HerdrRequestToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isValid: Bool { lock.withLock { !cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
    func check() throws { if !isValid { throw CancellationError() } }
}

/// A reference captured when an action opens a dialog, rather than when it is confirmed.
@MainActor
struct HerdrActionConnection {
    let store: HerdrStore
    let generation: Int
    let epoch: UUID

    init(_ store: HerdrStore) {
        self.store = store
        generation = store.generation
        epoch = store.actionEpoch
    }

    var validStore: HerdrStore? { store.generation == generation && store.actionEpoch == epoch && store.isConnected ? store : nil }
}

/// One passive API subscription and SSH bridge per destination across all windows.
/// A lease lasts until the destination is removed or its last window closes.
@MainActor
final class HerdrMetadataPool {
    static let shared = HerdrMetadataPool()
    private struct Entry {
        let store: HerdrStore
        let subscription: AnyCancellable
        var users: Int
    }
    private var entries: [String: Entry] = [:]
    private let notifier: HerdrNotifier
    let profiles = CurrentValueSubject<[HerdrMachineProfile]?, Never>(nil)

    init(notifier: HerdrNotifier? = nil) { self.notifier = notifier ?? .shared }

    private func key(machine: HerdrMachineProfile?, session: String) -> String {
        // Target changes invalidate the live connection even when the saved profile ID stays.
        [machine?.id ?? "local", session, machine?.target ?? ""].map { "\($0.utf8.count):\($0)" }.joined()
    }

    func acquire(machine: HerdrMachineProfile?, session: String) -> HerdrStore {
        let id = key(machine: machine, session: session)
        if var entry = entries[id] {
            entry.users += 1
            entries[id] = entry
            if let machine { entry.store.updateProfile(machine) }
            return entry.store
        }
        let store = HerdrStore()
        store.setPresentationActive(false)
        if let machine { store.connect(to: machine) } else { store.connect(to: session, remember: false) }
        let subscription = store.snapshotPublisher.sink { [weak self, weak store] snapshot in
            guard let self, let store else { return }
            notifier.process(session: snapshot?.session(backend: .tui(contextID: store.contextID)), selectedPaneID: nil,
                             contextID: store.contextID)
        }
        entries[id] = Entry(store: store, subscription: subscription, users: 1)
        return store
    }

    func release(_ store: HerdrStore) {
        guard let id = entries.first(where: { $0.value.store === store })?.key,
              var entry = entries[id] else { return }
        entry.users -= 1
        if entry.users == 0 {
            store.stop()
            notifier.forget(contextID: store.contextID)
            entries[id] = nil
        }
        else { entries[id] = entry }
    }
}

/// Metadata and selection survive a window switching to another destination. A background
/// store subscribes only to the JSON API: it never opens a terminal endpoint or polls pane text.
@MainActor
final class HerdrDestinations: ObservableObject {
    @Published private(set) var stores: [HerdrStore]
    @Published private(set) var active: HerdrStore
    @Published private(set) var previous: HerdrStore?
    private(set) var lastLocal: HerdrStore?
    @Published private(set) var catalogError: String?
    @Published private(set) var sessionSelectionError: String?
    @Published private(set) var retired: [HerdrWindowConnection] = []
    /// The connections whose Spaces this window shows collapsed, by context ID.
    @Published private(set) var collapsedConnections: Set<String> = []
    var isActiveDestinationOpen: Bool { stores.contains { $0 === active } }
    var canAccessActiveDestination: Bool { isActiveDestinationOpen && active.destinationEnabled }
    var openedContextIDs: Set<String> { Set(stores.filter(\.destinationEnabled).map(\.contextID)) }
    func canAccessFiles(at location: WorkspaceFileLocation) -> Bool {
        openedContextIDs.contains(location.connectionContextID)
    }
    var recoverySpaces: [String] { Array(Set(retired.flatMap(\.spaces))).sorted() }
    private var retiredStores: [String: HerdrStore] = [:]
    private var knownSpaces: [String: Set<String>] = [:]
    private var savedMachines: [HerdrMachineProfile] = []
    private var requiresFreshCatalog = false
    private var restorationKey: String?
    private var restorationDefaults: UserDefaults?
    /// Why the window's saved connections were not opened, until a connection is opened. The main panel says it, not
    /// the sidebar's `catalogError`: there is one way on, and it is there.
    @Published private(set) var restorationFailure: HerdrConnectionWindowState.Failure?
    private var hasWindowClaim = false
    private static var claimedWindows: Set<String> = []
    /// The window last brought to the front: a new window opens its connection.
    private static weak var frontmost: HerdrDestinations?
    private(set) var isRunning = false
    private var subscriptions: [ObjectIdentifier: AnyCancellable] = [:]
    private var catalogSubscription: AnyCancellable?
    private(set) var navigation = UUID()
    private var previousSelection: (space: String?, tab: String?, pane: String?)?
    @Published private(set) var terminalRequestID = UUID()
    private var terminalRequest: (context: String, pane: String)?
    private var acknowledgeTask: Task<Void, Never>?
    var onOpenTerminal: () -> Void = {}
    var onConnectionsChanged: () -> Void = {}
    var isTerminalVisible: () -> Bool = { true }
    private let notifier: HerdrNotifier
    private let pool: HerdrMetadataPool?
    let windowID = UUID()
    weak var nativeWindow: NSWindow?

    /// SceneStorage supplies the system-restored identity. After an explicit last-window
    /// close, use the last record once; additional new windows receive independent records.
    @discardableResult
    func restoreWindow(_ preferred: String, defaults: UserDefaults = .standard) -> String {
        if let restorationKey { return restorationKey }
        let lastKey = "HerdrConnectionsLastWindow"
        let candidate = preferred.isEmpty && Self.claimedWindows.isEmpty ? defaults.string(forKey: lastKey) : preferred
        let key = candidate.flatMap { !$0.isEmpty && !Self.claimedWindows.contains($0) ? $0 : nil }
            ?? UUID().uuidString
        Self.claimedWindows.insert(key)
        hasWindowClaim = true
        restorationKey = key
        requiresFreshCatalog = true
        restorationDefaults = defaults
        defaults.set(key, forKey: lastKey)
        let storageKey = "HerdrConnectionsWindow.\(key)"
        if let data = defaults.data(forKey: storageKey) {
            let state: HerdrConnectionWindowState
            switch HerdrConnectionWindowState.load(data, root: HerdrStore.sessionRoot.standardizedFileURL.path) {
            case .success(let saved): state = saved
            case .failure(let failure):
                stores = []
                active.setDestinationEnabled(false, reason: "Window connections could not be restored.")
                lastLocal = nil
                restorationFailure = failure
                return key
            }
            for descriptor in state.opened + state.retired {
                knownSpaces[descriptor.id, default: []].formUnion(descriptor.spaces)
            }
            stores = state.opened.map { makeStore($0) }
            retired = state.retired
            // An ID this window no longer knows is dropped, not a reason to refuse the record.
            collapsedConnections = Set(state.collapsed ?? []).intersection((state.opened + state.retired).map(\.id))
            if let selected = state.selected, let store = stores.first(where: { $0.contextID == selected }) {
                active = store
            } else if state.selected != nil, let first = stores.first {
                active = first
            } else if let descriptor = state.retired.last {
                active = makeStore(descriptor)
                retiredStores[active.contextID] = active
                active.setDestinationEnabled(false, reason: "Connection closed in this window.")
            } else {
                active.setDestinationEnabled(false, reason: "No connections are open in this window.")
            }
            lastLocal = stores.first { $0.machine == nil && $0.backendKind == .tui }
        } else if let source = Self.frontmost, source !== self, source.isRunning, source.isActiveDestinationOpen {
            // A new window, such as File → New Window, opens the connection of the window in
            // front rather than the last local Herdr session, which may be another session.
            let store = makeStore(source.descriptor(source.active))
            stores = [store]
            active = store
            lastLocal = store.machine == nil && store.backendKind == .tui ? store : nil
        }
        persistWindow()
        return key
    }

    /// Records that this window came to the front. A window counts once it runs: a new window
    /// comes to the front before it reads the connection of the one it was opened from.
    func becameFrontmost() {
        guard isRunning else { return }
        Self.frontmost = self
        // What came while another window, Settings or a sheet had the keyboard is in view now. A mark that stays past this
        // visit would keep the next question silent (#497).
        acknowledgeVisiblePane()
    }

    private func makeStore(_ descriptor: HerdrWindowConnection) -> HerdrStore {
        let store = HerdrStore(sessionDefaults: active.sessionDefaults)
        store.requiresSurfaceForInput = true
        store.setPresentationActive(false)
        if descriptor.backendKind == .core {
            store.connect(toCore: descriptor.session, machine: descriptor.machine, startImmediately: false)
        } else if let machine = descriptor.machine {
            store.connect(to: machine, startImmediately: false)
            store.setDestinationEnabled(false, reason: "Checking saved SSH profile…")
        } else {
            store.connect(to: descriptor.session, remember: false, startImmediately: false)
        }
        return store
    }

    func configureInitialSession(_ name: String, backend: BackendKind = .tui) {
        guard !isRunning, HerdrSessionName.isValid(name) else { return }
        let store = makeStore(HerdrWindowConnection(session: name, backend: backend == .tui ? nil : backend))
        stores = [store]
        active = store
        lastLocal = store
        persistWindow()
    }

    /// Opens a connection's folded Spaces, for what the user does in it without choosing a connection
    /// (focusing an agent's pane, cancelling a close). Remembered with the rest of the window.
    func expand(_ store: HerdrStore) {
        guard collapsedConnections.contains(store.contextID) else { return }
        collapsedConnections.remove(store.contextID)
        persistWindow()
    }

    /// Whether a connection's Spaces are collapsed in this window; remembered with its other state.
    func setCollapsed(_ store: HerdrStore, _ collapsed: Bool) {
        let id = store.contextID
        guard collapsedConnections.contains(id) != collapsed else { return }
        if collapsed { collapsedConnections.insert(id) } else { collapsedConnections.remove(id) }
        persistWindow()
    }

    private func persistWindow() {
        guard hasWindowClaim, restorationFailure == nil, let restorationKey, let defaults = restorationDefaults else { return }
        // Only connections this window still has, opened or retired.
        let known = Set(stores.map(\.contextID)).union(retired.map(\.id))
        let collapsed = collapsedConnections.intersection(known)
        if collapsed != collapsedConnections { collapsedConnections = collapsed }
        let state = HerdrConnectionWindowState(root: HerdrStore.sessionRoot.standardizedFileURL.path,
            opened: stores.map(descriptor), retired: retired,
            selected: isActiveDestinationOpen ? active.contextID : nil,
            collapsed: collapsed.isEmpty ? nil : collapsed.sorted())
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: "HerdrConnectionsWindow.\(restorationKey)")
        }
    }

    private func descriptor(_ store: HerdrStore) -> HerdrWindowConnection {
        var value = HerdrWindowConnection(store)
        knownSpaces[value.id, default: []].formUnion(value.spaces)
        value.spaces = Array(knownSpaces[value.id] ?? []).sorted()
        return value
    }

    init(store: HerdrStore? = nil, notifier: HerdrNotifier? = nil,
         pool: HerdrMetadataPool? = nil) {
        let store = store ?? HerdrStore()
        active = store
        lastLocal = store.machine == nil && store.backendKind == .tui ? store : nil
        stores = [store]
        self.notifier = notifier ?? .shared
        self.pool = pool
        store.requiresSurfaceForInput = true
    }

    func start() {
        if let restorationKey {
            Self.claimedWindows.insert(restorationKey)
            hasWindowClaim = true
        }
        isRunning = true
        if Self.frontmost == nil || nativeWindow?.isKeyWindow == true { Self.frontmost = self }
        if catalogSubscription == nil, let pool {
            catalogSubscription = pool.profiles.sink { [weak self] profiles in
                guard let self, !requiresFreshCatalog else { return }
                if let profiles { applyCatalog(profiles) }
            }
        }
        for store in stores {
            attachMetadata(store)
            observe(store)
            store.start()
        }
        active.setPresentationActive(isActiveDestinationOpen)
        notifier.register(windowID, window: { [weak self] in self?.nativeWindow },
                          watched: { [weak self] in
            guard let self, nativeWindow?.isKeyWindow == true, active.inputReady, isTerminalVisible(),
                  let pane = active.selectedPaneID, active.surface?.focusedPaneID == pane else { return nil }
            return (active.contextID, pane)
        }, open: { [weak self] context, pane in self?.open(context: context, pane: pane) ?? false })
    }

    func stop() {
        persistWindow()
        if hasWindowClaim, let restorationKey {
            Self.claimedWindows.remove(restorationKey)
            hasWindowClaim = false
            if Self.claimedWindows.isEmpty {
                restorationDefaults?.set(restorationKey, forKey: "HerdrConnectionsLastWindow")
            }
        }
        isRunning = false
        if Self.frontmost === self { Self.frontmost = nil }
        acknowledgeTask?.cancel()
        navigation = UUID()
        notifier.unregister(windowID)
        subscriptions.removeAll()
        catalogSubscription?.cancel()
        catalogSubscription = nil
        for store in stores {
            store.stop()
            if let source = store.metadataSource { pool?.release(source) }
            store.metadataSource = nil
            if store.backendKind == .core, pool != nil { notifier.detach(contextID: store.contextID, owner: windowID) }
        }
    }

    private func attachMetadata(_ store: HerdrStore) {
        guard store.destinationEnabled, store.backendKind == .tui, let pool, store.metadataSource == nil else { return }
        store.metadataSource = pool.acquire(machine: store.machine, session: store.sessionName)
    }

    private func observe(_ store: HerdrStore) {
        let key = ObjectIdentifier(store)
        guard subscriptions[key] == nil else { return }
        subscriptions[key] = store.snapshotPublisher.sink { [weak self, weak store] snapshot in
            guard let self, let store else { return }
            // The pool alerts for TUI sessions through the store it holds; it never takes a herdr-core one, so this
            // window's own store does (#497). With several windows on one core session, the notifier follows the first
            // that attached (`attach`), so they do not alert twice or clear each other's marks.
            if store.backendKind == .core, self.pool != nil {
                notifier.attach(contextID: store.contextID, owner: windowID)
                notifier.process(session: snapshot?.session(backend: .tui(contextID: store.contextID)), selectedPaneID: nil,
                                 contextID: store.contextID, owner: windowID)
            } else if self.pool == nil {
                notifier.process(session: snapshot?.session(backend: .tui(contextID: store.contextID)), selectedPaneID: nil,
                                 contextID: store.contextID)
            }
            self.persistWindow()
        }
    }

    func refresh(_ machines: [HerdrMachineProfile]) {
        guard isRunning else { return }
        requiresFreshCatalog = false
        if let pool { pool.profiles.send(machines) }
        else { applyCatalog(machines) }
    }

    private func applyCatalog(_ machines: [HerdrMachineProfile]) {
        guard isRunning else { return }
        catalogError = nil
        let enabled = machines.filter(\.enabled)
        guard enabled.allSatisfy({ HerdrSessionName.isValid($0.session) }) else {
            catalogError = "A saved host has an invalid Herdr session. Current connections were kept unchanged."
            return
        }
        savedMachines = machines
        // Hosts wooloo keeps itself are not in Herdr's catalog.
        for store in stores where store.machine.map({ !WoolooHostProfiles.isOwned($0) }) ?? false {
            guard let profile = enabled.first(where: { $0.id == store.machine?.id }),
                  profile.target == store.machine?.target,
                  store.backendKind == .core || profile.session == store.machine?.session else {
                remove(store)
                continue
            }
            store.updateProfile(profile)
            if !store.destinationEnabled {
                store.setDestinationEnabled(true, startImmediately: false)
                attachMetadata(store)
                store.start()
            }
            store.metadataSource?.updateProfile(profile)
        }
        persistWindow()
    }

    /// Releases only this window's lease. The archived active store retains editor identity,
    /// but cannot send input, actions, or notifications and is never redirected to Local.
    func remove(_ store: HerdrStore) {
        guard stores.contains(where: { $0 === store }) else { return }
        var descriptor = descriptor(store)
        descriptor.spaces = Array(Set(descriptor.spaces + (retired.first { $0.id == descriptor.id }?.spaces ?? []))).sorted()
        retired.removeAll { $0.id == descriptor.id }
        retired.append(descriptor)
        retiredStores[store.contextID] = store
        navigation = UUID()
        terminalRequest = nil
        terminalRequestID = UUID()
        acknowledgeTask?.cancel()
        previous = nil
        previousSelection = nil
        store.setPresentationActive(false)
        store.setDestinationEnabled(false, reason: "Connection closed in this window. Open it again in Connections.")
        if let source = store.metadataSource { pool?.release(source) }
        store.metadataSource = nil
        if store.backendKind == .core, pool != nil { notifier.detach(contextID: store.contextID, owner: windowID) }
        subscriptions.removeValue(forKey: ObjectIdentifier(store))
        stores.removeAll { $0 === store }
        onConnectionsChanged()
        if lastLocal === store { lastLocal = stores.first { $0.machine == nil && $0.backendKind == .tui } }
        persistWindow()
    }

    func openMachine(_ profile: HerdrMachineProfile) {
        guard isRunning, let current = savedMachines.first(where: { $0.id == profile.id }),
              current == profile, current.enabled else { return }
        if let store = stores.first(where: { $0.backendKind == .tui && $0.machine?.id == profile.id }) { select(store); return }
        open(HerdrWindowConnection(session: profile.session, machine: profile))
    }

    /// Opens a herdr-core session in this window, or shows it when it is open already.
    func openCore(session: String, machine: HerdrMachineProfile? = nil) {
        let descriptor = HerdrWindowConnection(session: session, machine: machine, backend: .core)
        if let store = stores.first(where: { $0.contextID == descriptor.id }) { select(store); return }
        open(descriptor)
    }

    private func open(_ descriptor: HerdrWindowConnection) {
        if restorationFailure != nil, let restorationKey, let defaults = restorationDefaults {
            // An explicit Open starts a fresh record, preserving the unreadable original.
            defaults.set(defaults.data(forKey: "HerdrConnectionsWindow.\(restorationKey)"),
                         forKey: "HerdrConnectionsWindowBackup.\(restorationKey)")
            restorationFailure = nil
            catalogError = nil
        }
        let store = retiredStores.removeValue(forKey: descriptor.id) ?? makeStore(descriptor)
        if let profile = descriptor.machine { store.updateProfile(profile) }
        store.setDestinationEnabled(true, startImmediately: false)
        retired.removeAll { $0.id == descriptor.id }
        stores.append(store)
        onConnectionsChanged()
        attachMetadata(store)
        observe(store)
        select(store)
    }

    func reportCatalogError(_ error: Error) { catalogError = error.localizedDescription }
    func dismissCatalogError() { catalogError = nil }

    /// Opens a connection this window closed, with the checks Connections makes; no server is
    /// started. Returns why it could not.
    func reopen(_ connection: HerdrWindowConnection, catalog: HerdrConnectionCatalog,
                coreHosts: () -> [HerdrMachineProfile] = { WoolooHostProfiles.load() }) async -> String? {
        guard isRunning else { return nil }
        guard let machine = connection.machine else {
            if connection.backendKind == .core { openCore(session: connection.session) }
            else { localSession(connection.session) }
            return nil
        }
        let intent = navigation
        let profiles: [HerdrMachineProfile]?
        if WoolooHostProfiles.isOwned(machine) { profiles = coreHosts() }
        else { profiles = await catalog.freshMachines() }
        // The window moved on while the profile was checked.
        guard isRunning, navigation == intent else { return nil }
        let problem = "Couldn’t open \(connection.label): its saved machine changed or is unavailable."
        if connection.backendKind == .core {
            guard let current = machine.enabledProfile(in: profiles ?? []) else { return problem }
            openCore(session: connection.session, machine: current)
        } else {
            guard let profiles, machine.enabled, profiles.contains(machine) else { return problem }
            refresh(profiles)
            openMachine(machine)
        }
        return nil
    }

    func select(_ store: HerdrStore, workspaceID: String? = nil) {
        guard stores.contains(where: { $0 === store }), store.destinationEnabled else { return }
        terminalRequest = nil
        navigation = UUID()
        if store !== active || (workspaceID != nil && workspaceID != active.selectedWorkspaceID) {
            previous = canAccessActiveDestination ? active : nil
            previousSelection = previous.map { ($0.selectedWorkspaceID, $0.selectedTabID, $0.selectedPaneID) }
        }
        if store !== active {
            active.setPresentationActive(false)
            active = store
        }
        // Choosing something in a folded connection opens it. Selections the server makes (the
        // first snapshot after a relaunch) never do.
        if collapsedConnections.contains(store.contextID) { collapsedConnections.remove(store.contextID) }
        if store.machine == nil, store.backendKind == .tui {
            lastLocal = store
            store.rememberLocalSession()
        }
        if let workspaceID { store.select(workspaceID: workspaceID) }
        store.setPresentationActive(true)
        store.start()
        persistWindow()
    }

    func goBack() {
        guard let previous, stores.contains(where: { $0 === previous }) else { return }
        let selection = previousSelection
        select(previous, workspaceID: selection?.space)
        if let tab = selection?.tab, previous.session?.tabs.contains(where: { $0.id == tab && $0.spaceID == previous.selectedWorkspaceID }) == true {
            previous.select(tabID: tab)
        }
        if let pane = selection?.pane { previous.select(paneID: pane) }
    }

    func localSession(_ requestedName: String) {
        guard isRunning else { return }
        let name = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard HerdrSessionName.isValid(name) else {
            sessionSelectionError = "Use 1–64 letters, numbers, dots, hyphens, or underscores"
            return
        }
        sessionSelectionError = nil
        if let store = stores.first(where: { $0.machine == nil && $0.backendKind == .tui && $0.sessionName == name }) {
            select(store)
            return
        }
        open(HerdrWindowConnection(session: name))
    }

    func createSpace(on store: HerdrStore, cwd: String? = nil, label: String? = nil) {
        guard stores.contains(where: { $0 === store }), store.destinationEnabled, !store.layoutLocked else { return }
        let intent = navigation
        let mayFollow = store.navigationContext
        let previousNavigation = mayFollow()
        let previousContext = (active.contextID, active.selectedWorkspaceID, active.selectedTabID, active.selectedPaneID)
        store.createWorkspace(cwd: cwd, label: label, selectOnOpen: false) { [weak self, weak store] id in
            guard let self, let store, navigation == intent, mayFollow() == previousNavigation,
                  active.contextID == previousContext.0, active.selectedWorkspaceID == previousContext.1,
                  active.selectedTabID == previousContext.2, active.selectedPaneID == previousContext.3 else { return }
            select(store, workspaceID: id)
        }
    }

    /// The window's navigation intent includes switches away and back to the same server.
    /// Store selection alone cannot distinguish that from uninterrupted terminal viewing.
    @discardableResult
    func moveTab(_ tabID: String, toWorkspace workspaceID: String?, on store: HerdrStore,
                 shouldFollow: @escaping () -> Bool = { true }) -> Bool {
        guard active === store else { return false }
        let intent = navigation
        return store.moveTab(tabID, toWorkspace: workspaceID, shouldFollow: { [weak self, weak store] in
            guard let self, let store else { return false }
            return navigation == intent && active === store && shouldFollow()
        }, onFollow: { [weak self, weak store] pane in
            guard let self, let store, active === store else { return }
            requestTerminal(context: store.contextID, pane: pane.id)
        })
    }

    private func requestTerminal(context: String, pane: String) {
        terminalRequest = (context, pane)
        terminalRequestID = UUID()
        onOpenTerminal()
        acknowledgeVisiblePane()
    }

    private func open(context: String, pane: String) -> Bool {
        guard let store = stores.first(where: { $0.contextID == context }),
              let target = store.session?.panes.first(where: { $0.id == pane }) else { return false }
        nativeWindow?.makeKeyAndOrderFront(nil)
        select(store, workspaceID: target.spaceID)
        store.select(tabID: target.tabID)
        store.select(paneID: pane)
        requestTerminal(context: context, pane: pane)
        return true
    }

    var wantsTerminal: Bool {
        terminalRequest?.context == active.contextID && terminalRequest?.pane == active.selectedPaneID
    }

    func acknowledgeVisiblePane() {
        acknowledgeTask?.cancel()
        let store = active
        let intent = navigation
        guard let pane = store.selectedPaneID else { return }
        acknowledgeTask = Task { [weak self, weak store] in
            for _ in 0..<60 {
                guard !Task.isCancelled, let self, let store, navigation == intent,
                      nativeWindow?.isKeyWindow == true else { return }
                if store.inputReady, store.surface?.focusedPaneID == pane, isTerminalVisible() {
                    notifier.acknowledge(paneID: pane, contextID: store.contextID)
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

}

/// Captures the actual window so a notification opens in one window and watched panes are
/// acknowledged only in the frontmost window, rather than in every open destination.
struct DestinationWindowObserver: NSViewRepresentable {
    let destinations: HerdrDestinations
    func makeNSView(context: Context) -> WindowView { WindowView(destinations) }
    func updateNSView(_ nsView: WindowView, context: Context) {}

    final class WindowView: NSView {
        let destinations: HerdrDestinations
        init(_ destinations: HerdrDestinations) {
            self.destinations = destinations
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        nonisolated(unsafe) private var keyObserver: NSObjectProtocol?
        override func viewDidMoveToWindow() {
            destinations.nativeWindow = window
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
            keyObserver = window.map { window in
                NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                       queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.destinations.becameFrontmost() }
                }
            }
            if window?.isKeyWindow == true { destinations.becameFrontmost() }
        }
        deinit { if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) } }
    }
}

/// What the session bar's menu switches between: the connections this window has open, then
/// those it closed, the latest first.
struct HerdrSessionMenu: Equatable {
    static let recentLimit = 5
    let open: [HerdrWindowConnection]
    let recent: [HerdrWindowConnection]

    init(open: [HerdrWindowConnection], closed: [HerdrWindowConnection]) {
        self.open = open
        let opened = Set(open.map(\.id))
        recent = Array(closed.reversed().filter { !opened.contains($0.id) }.prefix(Self.recentLimit))
    }
}

/// The wording of SPACES that depends on the connections.
enum SidebarSpaceCopy {
    static let noSpaces = "No Spaces ·"

    static func connection(machine: String?, session: String) -> String {
        "\(machine ?? "Local") · \(session)"
    }

    /// The status bar's last step, after the connection: the Space shown or, with none, the server that would have it;
    /// nil when no connection is open.
    static func crumb(space: String?, backend: BackendKind, isOpen: Bool) -> String? {
        guard isOpen else { return nil }
        return space ?? (backend == .core ? "herdr-core" : "Herdr")
    }

    static func addSpace(connections: Int, connection: String) -> String {
        connections > 1 ? "New Space on \(connection)" : "New Space"
    }

    /// What VoiceOver hears once a Space shifts one place: "Moved work up".
    static func moved(_ space: String, by offset: Int) -> String {
        "Moved \(space) \(offset < 0 ? "up" : "down")"
    }

    /// Only a connected session that has reported its Spaces can be said to have none.
    static func showsNoSpaces(connected: Bool, spaces: Int?) -> Bool { connected && spaces == 0 }

    /// "3 commits ahead, 1 behind upstream": the row's ↑ and ↓ counts in words.
    static func gitDivergence(ahead: UInt64, behind: UInt64) -> String? {
        func commits(_ count: UInt64) -> String { count == 1 ? "1 commit" : "\(count) commits" }
        switch (ahead > 0, behind > 0) {
        case (true, true): return "\(commits(ahead)) ahead, \(behind) behind upstream"
        case (true, false): return "\(commits(ahead)) ahead of upstream"
        case (false, true): return "\(commits(behind)) behind upstream"
        case (false, false): return nil
        }
    }

    /// What hovering a Space row says: its name, where it is, and how far its branch is from upstream.
    static func spaceTooltip(label: String, path: String?, divergence: String?) -> String {
        [label, path, divergence].compactMap { $0 }.joined(separator: "\n")
    }

    /// `action` completes "Couldn't …"; without one the error already says what happened.
    static func actionFailed(action: String?, connection: String, error: String) -> String {
        action.map { "Couldn’t \($0) on \(connection). \(error)" } ?? "\(connection): \(error)"
    }

    /// "~/x no longer exists, so the new tab opened in ~." `home`, when known, shortens paths
    /// under it; an unknown folder used is the home folder of the machine.
    static func folderFallback(missing: String, used: String?, item: String, home: String?) -> String {
        func short(_ path: String) -> String {
            guard let home, !home.isEmpty else { return path }
            if path == home { return "~" }
            let prefix = home.hasSuffix("/") ? home : home + "/"
            return path.hasPrefix(prefix) ? "~/" + path.dropFirst(prefix.count) : path
        }
        return "\(short(missing)) no longer exists, so the new \(item) opened in \(used.map(short) ?? "the home folder")."
    }
}

/// What marks a Space as needing a person: Herdr's unseen alerts, and its agents that are blocked
/// right now, since an alert for the focused pane is never raised.
enum SpaceAttention {
    /// The bell counts the larger of the two, not their sum: one blocked agent usually has one alert.
    static func marks(alerts: (requests: Int, done: Int), blockedAgents: Int) -> (requests: Int, done: Int) {
        (max(alerts.requests, blockedAgents), alerts.done)
    }

    /// Blocked agents per Space.
    static func blockedAgents(in agents: [WoolooAgent]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for agent in agents where agent.state.needsYou {
            if let space = agent.spaceID { counts[space, default: 0] += 1 }
        }
        return counts
    }

    static func help(requests: Int) -> String? {
        requests == 0 ? nil : requests == 1 ? "1 agent needs you" : "\(requests) agents need you"
    }
}

/// A connection's failed action: what could not be done, and Reconnect while it is disconnected.
struct HerdrActionNotice: View {
    @ObservedObject var store: HerdrStore
    var inset: CGFloat = 15

    var body: some View {
        if let error = store.actionError {
            SidebarNoticeView(
                message: SidebarSpaceCopy.actionFailed(action: store.failedAction,
                    connection: SidebarSpaceCopy.connection(machine: store.machine?.label, session: store.sessionName),
                    error: error),
                actionTitle: store.isConnected || !store.destinationEnabled ? nil : "Reconnect",
                action: { store.stop(); store.start() },
                dismiss: { store.clearActionError() }, inset: inset)
        } else if let notice = store.actionNotice {
            SidebarNoticeView(message: notice, dismiss: { store.clearActionNotice() }, inset: inset)
        }
    }
}

/// The items of a Space's menu and of its connection's, in order.
enum SpaceMenuItem: Hashable {
    case newTab, rename, crewBoard, manageCrew, moveUp, moveDown, copyPath, reveal, portForwarding, close
    case connections, removeHost, reconnect

    static func hostActions(connected: Bool) -> [SpaceMenuItem] {
        [.connections, .removeHost] + (connected ? [] : [.reconnect])
    }

    /// Groups separated by dividers: what acts in the Space, where it sits in the list, its folder
    /// and ports, closing it, and its connection.
    static func groups(crew: Bool, path: Bool, local: Bool, forwarding: Bool, host: Bool,
                       connected: Bool) -> [[SpaceMenuItem]] {
        let actions: [SpaceMenuItem] = [.newTab, .rename] + (crew ? [.crewBoard, .manageCrew] : [])
        var folder: [SpaceMenuItem] = path ? [.copyPath] : []
        if path && local { folder.append(.reveal) }
        if forwarding { folder.append(.portForwarding) }
        return [actions, [.moveUp, .moveDown], folder, [.close], host ? hostActions(connected: connected) : []]
            .filter { !$0.isEmpty }
    }
}

/// A Space's menu, the same on its sidebar row and the status bar.
struct SpaceMenu: View {
    let store: HerdrStore
    let space: WoolooSpace
    /// The Space's listening ports: on an SSH machine, those no browser opens forward from here.
    let ports: [ListeningPort]
    var showsHostActions = true
    let newTab: () -> Void
    let rename: () -> Void
    let close: () -> Void
    let crewBoard: (CrewSpace) -> Void
    let manageCrew: (CrewSpace) -> Void
    let manage: () -> Void
    let remove: () -> Void

    /// Why a layout change is off while wooloo can't read the layout.
    private var lockedHelp: String { store.layoutLocked ? CoreLayoutRefusal.unreadable.errorDescription ?? "" : "" }

    private var location: WorkspaceFileLocation? {
        store.session.flatMap {
            WorkspaceFiles.location(in: $0, spaceID: space.id, session: store.sessionName, machine: store.machine)
        }
    }

    /// Crew runs only in Spaces of a connected local herdr-core session with a folder.
    private func crew(at location: WorkspaceFileLocation?) -> CrewSpace? {
        guard store.isConnected, store.machine == nil, let root = location?.root,
              let backend = store.backend as? CoreSessionBackend else { return nil }
        return CrewSpace(id: space.id, label: space.label, root: root, context: store.contextID, backend: backend)
    }

    var body: some View {
        let location = self.location
        let crewSpace = crew(at: location)
        let forwards = store.machine == nil ? [] : ports.filter { !$0.offersBrowserShortcut }
        let groups = SpaceMenuItem.groups(crew: crewSpace != nil, path: location != nil, local: location?.isLocal == true,
                                          forwarding: !forwards.isEmpty, host: showsHostActions,
                                          connected: store.isConnected)
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group, id: \.self) { item in
                switch item {
                case .newTab:
                    Button("New Tab in Space", systemImage: "plus", action: newTab)
                        .disabled(!store.isConnected || store.layoutLocked).help(lockedHelp)
                case .rename:
                    Button("Rename Space…", systemImage: "pencil", action: rename)
                        .disabled(!store.isConnected || store.layoutLocked).help(lockedHelp)
                case .crewBoard:
                    if let crewSpace {
                        Button("Crew Board…", systemImage: "list.bullet.rectangle") { crewBoard(crewSpace) }
                    }
                case .manageCrew:
                    if let crewSpace {
                        Button("Manage Crew…", systemImage: "person.3") { manageCrew(crewSpace) }
                    }
                case .moveUp, .moveDown:
                    let offset = item == .moveUp ? -1 : 1
                    Button(item == .moveUp ? "Move Up" : "Move Down", systemImage: item == .moveUp ? "arrow.up" : "arrow.down") {
                        if store.moveWorkspace(space.id, by: offset) {
                            AccessibilityNotification.Announcement(SidebarSpaceCopy.moved(space.label, by: offset)).post()
                        }
                    }
                    .disabled(!store.canMoveWorkspace(space.id, by: offset))
                    .help(lockedHelp)
                case .copyPath:
                    if let root = location?.root {
                        Button("Copy Path", systemImage: "doc.on.doc") { AppActions.copy(root) }
                    }
                case .reveal:
                    if let root = location?.root {
                        Button("Reveal in Finder", systemImage: "folder") { AppActions.reveal(root) }
                    }
                case .portForwarding:
                    if let machine = store.machine {
                        Menu("TCP Port Forwarding") {
                            ForEach(forwards) { port in
                                Menu("\(port.process) · \(String(port.port))") {
                                    PortForwardActions(port: port, machine: machine)
                                }
                            }
                        }
                    }
                case .close:
                    Button("Close Space…", systemImage: "xmark", role: .destructive, action: close)
                        .disabled(!store.isConnected || store.layoutLocked).help(lockedHelp)
                case .connections, .removeHost, .reconnect:
                    HostMenuItem(item: item, store: store, manage: manage, remove: remove)
                }
            }
        }
    }
}

/// One of a connection's actions, in its header's menu and at the end of its Spaces' menus.
struct HostMenuItem: View {
    let item: SpaceMenuItem
    let store: HerdrStore
    let manage: () -> Void
    let remove: () -> Void

    var body: some View {
        switch item {
        case .connections:
            Button("Connections…", systemImage: "network", action: manage)
        case .removeHost:
            Button("Remove Host from This Window", systemImage: "xmark", action: remove)
        case .reconnect:
            Button("Reconnect", systemImage: "arrow.clockwise") { store.stop(); store.start() }
                .disabled(!store.destinationEnabled)
        default:
            EmptyView()
        }
    }
}

struct HerdrDestinationSection: View {
    @ObservedObject var store: HerdrStore
    @ObservedObject var notifier: HerdrNotifier
    @ObservedObject var spaceDrag: SpaceDragModel
    @ObservedObject var tabDrag: TabDragModel
    let active: Bool
    let grouped: Bool
    var manage: () -> Void = {}
    var remove: () -> Void = {}
    /// Off when this is the only connection: the SPACES header's "+" already creates here.
    var offersCreate = true
    var crewBoard: (CrewSpace) -> Void = { _ in }
    var manageCrew: (CrewSpace) -> Void = { _ in }
    /// The listening ports found, by Space, for the status bar's menu.
    var portsChanged: ([String: [ListeningPort]]) -> Void = { _ in }
    /// Off for the front connection, whose failed action shows under the list.
    var showsActionError = true
    let select: (String) -> Void
    let create: () -> Void
    let rename: (WoolooSpace) -> Void
    let close: (WoolooSpace) -> Void
    /// Whether this connection's Spaces are folded away, kept by the window.
    @Binding var collapsed: Bool
    @FocusState private var focusedSpace: String?
    @StateObject private var ports = ListeningPortsMonitor()
    @Environment(\.woolooTheme) private var theme
    @Environment(\.woolooTypography) private var typography
    @Environment(\.controlActiveState) private var activeState

    /// Ports are scanned while the connection is up and its window is active.
    private var portTarget: ListeningPortsMonitor.Target? {
        guard store.isConnected, activeState != .inactive else { return nil }
        return .init(machine: store.machine, session: store.sessionName)
    }

    private var connectionName: String {
        SidebarSpaceCopy.connection(machine: store.machine?.label, session: store.sessionName)
    }

    /// The connection's Spaces, or the last known ones while it is disconnected.
    private var spaces: [WoolooSpace] { store.displaySession?.spaces ?? [] }

    /// Each Space's mark, the most urgent of Herdr's aggregate and its agents' states, so a
    /// Space with a waiting agent never reads as only busy.
    private var spaceStates: [String: AgentState] {
        guard let session = store.displaySession else { return [:] }
        let agents = Dictionary(grouping: session.agents.filter { $0.spaceID != nil }, by: { $0.spaceID! })
        var states: [String: AgentState] = [:]
        for space in session.spaces {
            let candidates = [space.state].compactMap { $0 } + (agents[space.id]?.map(\.state) ?? [])
            if let state = AgentState.mostUrgent(candidates) { states[space.id] = state }
        }
        return states
    }

    /// Blocked agents per Space, counted once for the rows, the collapsed header and VoiceOver.
    /// None while disconnected, when the last known states may be stale.
    private var blockedAgents: [String: Int] {
        guard store.isConnected, let session = store.displaySession else { return [:] }
        return SpaceAttention.blockedAgents(in: session.agents)
    }

    /// A Space's bell and checkmark counts: its unseen alerts, and the agents waiting right now.
    private func spaceMarks(_ space: WoolooSpace, blocked: [String: Int]) -> (requests: Int, done: Int) {
        SpaceAttention.marks(
            alerts: notifier.attentionCount(inWorkspace: space.id, session: store.displaySession,
                                            contextID: store.contextID),
            blockedAgents: blocked[space.id] ?? 0)
    }

    /// The row's state and alerts in words: its dot and badge draw them only as marks.
    private func spaceAccessibilityValue(_ space: WoolooSpace, state: AgentState?,
                                         blocked: [String: Int], git: SpaceGitDivergence?) -> String {
        guard store.isConnected else { return "disconnected" }
        let marks = spaceMarks(space, blocked: blocked)
        return [(state ?? space.state)?.spokenName,
                HerdrAttentionBadge.spokenCounts(requests: marks.requests, done: marks.done),
                git?.text]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// VoiceOver's Move Up and Move Down: the row stays where focus is, as the Space moves.
    private func moveSpace(_ space: WoolooSpace, by offset: Int) {
        if store.moveWorkspace(space.id, by: offset) {
            AccessibilityNotification.Announcement(SidebarSpaceCopy.moved(space.label, by: offset)).post()
        }
    }

    /// A note about the layout, led by the mark that says it is information, not an error.
    private func layoutNote(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "info.circle").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: typography.caption)).dimForeground()
        .padding(.horizontal, 8)
    }

    /// Hovering a Space: its name, its folder on this Mac, and how far its branch is from upstream.
    private func spaceHelp(_ space: WoolooSpace, git: SpaceGitDivergence?) -> String {
        if let tab = tabDrag.draggedTerminalTab {
            return store.tabSpaceMoveRefusal(tab, to: space.id) ?? "Drop to move the tab to \(space.label)"
        }
        let path = location(of: space).flatMap { $0.isLocal ? ($0.root as NSString).abbreviatingWithTildeInPath : nil }
        return SidebarSpaceCopy.spaceTooltip(label: space.label, path: path, divergence: git?.text)
    }

    private func location(of space: WoolooSpace) -> WorkspaceFileLocation? {
        store.displaySession.flatMap {
            WorkspaceFiles.location(in: $0, spaceID: space.id, session: store.sessionName, machine: store.machine)
        }
    }

    private func updatePorts(_ target: ListeningPortsMonitor.Target?) {
        if let target { ports.start(target) } else { ports.stop() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if grouped {
                HStack(spacing: 4) {
                    Button { collapsed.toggle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: typography.tiny, weight: .semibold))
                            Text(connectionName).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(store.errorMessage ?? "Expand or collapse Spaces")
                    if collapsed {
                        if store.isConnected, let state = AgentState.mostUrgent(spaceStates.values),
                           state == .working {
                            // Requests and finished agents show in the badge beside it.
                            AgentStatusDot(state: .working)
                                .accessibilityLabel("Working")
                        }
                        let blocked = blockedAgents
                        let marks = spaces.reduce((requests: 0, done: 0)) { sum, space in
                            let count = spaceMarks(space, blocked: blocked)
                            return (sum.requests + count.requests, sum.done + count.done)
                        }
                        HerdrAttentionBadge(requests: marks.requests, done: marks.done)
                    }
                    // Silent while connected; a mark only when something is wrong.
                    if !store.isConnected {
                        Image(systemName: "exclamationmark.circle")
                            .font(.system(size: typography.caption))
                            .foregroundStyle(theme.warning)
                            .help(store.errorMessage ?? "Connecting")
                            .accessibilityLabel("Not connected")
                            .accessibilityValue(store.errorMessage ?? "Connecting")
                    }
                    if offersCreate {
                        Button(action: create) { Image(systemName: "plus") }
                            .buttonStyle(.plain).disabled(!store.isConnected || store.layoutLocked)
                            .help(store.layoutLocked ? CoreLayoutRefusal.unreadable.errorDescription ?? ""
                                                     : "New Space on \(connectionName)")
                            .accessibilityLabel("New Space on \(connectionName)")
                    }
                }
                .font(.system(size: typography.secondary, weight: .medium))
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .contextMenu {
                    ForEach(SpaceMenuItem.hostActions(connected: store.isConnected), id: \.self) {
                        HostMenuItem(item: $0, store: store, manage: manage, remove: remove)
                    }
                }
            }
            if !collapsed || !grouped {
                let states = spaceStates
                let blocked = blockedAgents
                if !store.isConnected {
                    Text(store.displaySession == nil ? "Connecting…" : "Disconnected · last known Spaces")
                        .font(.system(size: typography.caption)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                    if store.errorMessage != nil {
                        Button("Reconnect") { store.stop(); store.start() }.buttonStyle(.link)
                            .font(.system(size: typography.caption)).disabled(!store.destinationEnabled)
                            .padding(.horizontal, 8)
                    }
                }
                if SidebarSpaceCopy.showsNoSpaces(connected: store.isConnected, spaces: store.session?.spaces.count) {
                    HStack(spacing: 4) {
                        Text(SidebarSpaceCopy.noSpaces).dimForeground()
                        Button("New Space", action: create).buttonStyle(.link)
                            .disabled(store.layoutLocked)
                            .help(store.layoutLocked ? CoreLayoutRefusal.unreadable.errorDescription ?? "" : "")
                    }
                    .font(.system(size: typography.secondary))
                    .padding(.horizontal, 8)
                }
                // Said before anything is tried: the terminals are all that can be shown.
                if store.layoutLocked {
                    layoutNote("This machine’s Space layout can’t be read, so wooloo shows its terminals here and won’t change the layout.")
                }
                if let notice = (store.snapshot ?? store.cachedSnapshot)?.layoutNotice {
                    layoutNote(notice)
                }
                ForEach(spaces) { space in
                    let spacePorts = ports.ports(inSpace: space.id)
                    let browserPorts = spacePorts.filter(\.offersBrowserShortcut)
                    HStack(spacing: 4) {
                        SpaceGitRow(location: store.isConnected ? location(of: space) : nil, herdr: store.workspaceGitStatuses[space.id]) { git in
                            Button { select(space.id) } label: {
                                HStack(spacing: 7) {
                                    // Herdr's own mark: a dot while working, as in its sidebar.
                                    // Disconnected, the last known state may be stale: the faint mark.
                                    AgentStatusDot(state: store.isConnected ? states[space.id] ?? space.state : nil)
                                    Text(space.label).lineLimit(1).layoutPriority(1)
                                    Spacer(minLength: 0)
                                    if let git, git.ahead > 0 || git.behind > 0 {
                                        // The counts go before the name truncates.
                                        ViewThatFits(in: .horizontal) {
                                            HStack(spacing: 4) {
                                                if git.ahead > 0 { Text("↑\(git.ahead)") }
                                                if git.behind > 0 { Text("↓\(git.behind)") }
                                            }
                                            .font(.system(size: typography.secondary)).monospacedDigit()
                                            .foregroundStyle(.secondary).fixedSize()
                                            // Said in the row's value, in words.
                                            .accessibilityHidden(true)
                                            Color.clear.frame(width: 0, height: 0)
                                        }
                                    }
                                    let marks = spaceMarks(space, blocked: blocked)
                                    // No tooltip of its own unless it has something to say: it would hide the row's.
                                    if let help = SpaceAttention.help(requests: marks.requests) {
                                        HerdrAttentionBadge(requests: marks.requests, done: marks.done).help(help)
                                    } else {
                                        HerdrAttentionBadge(requests: marks.requests, done: marks.done)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(spaceAccessibilityValue(space, state: states[space.id], blocked: blocked, git: git))
                            .accessibilityActions {
                                if store.canMoveWorkspace(space.id, by: -1) {
                                    Button("Move Up") { moveSpace(space, by: -1) }
                                }
                                if store.canMoveWorkspace(space.id, by: 1) {
                                    Button("Move Down") { moveSpace(space, by: 1) }
                                }
                            }
                            .onDrag { spaceDrag.begin(space.id, store: store) }
                            .help(spaceHelp(space, git: git))
                            .focused($focusedSpace, equals: space.id)
                            // The row draws its own focus outline.
                            .focusEffectDisabled()
                            .contextMenu {
                                SpaceMenu(store: store, space: space, ports: spacePorts, showsHostActions: grouped,
                                          newTab: { store.createTab(in: space.id) { select(space.id) } },
                                          rename: { rename(space) }, close: { close(space) },
                                          crewBoard: crewBoard, manageCrew: manageCrew,
                                          manage: manage, remove: remove)
                            }
                        }
                        // Beside the row's button rather than in it, so a tag's click is its own.
                        if !browserPorts.isEmpty {
                            SpacePortTags(ports: browserPorts, machine: store.machine)
                        }
                    }
                    .font(.system(size: typography.body, weight: .medium))
                    .sidebarRow(selected: active && store.selectedWorkspaceID == space.id,
                                focused: focusedSpace == space.id)
                    .modifier(SpaceDropModifier(store: store, spaces: spaceDrag, tabs: tabDrag, workspaceID: space.id))
                    // Dimmed text, not transparency, keeps the names above the contrast floor.
                    .modifier(DisconnectedDim(disconnected: !store.isConnected))
                }
                if tabDrag.isDraggingTerminalTab,
                   tabDrag.spaceConnection?.validStore === store {
                    Label("Drop terminal tab here for a new Space", systemImage: "plus.square.dashed")
                        .font(.system(size: typography.caption))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                        .modifier(SpaceDropModifier(store: store, spaces: spaceDrag, tabs: tabDrag, workspaceID: nil))
                        .help(tabDrag.draggedTerminalTab.flatMap { store.tabSpaceMoveRefusal($0, to: nil) }
                              ?? "Move a single-pane terminal tab into a new Space")
                }
            }
            // Also under a collapsed header: the failure would otherwise go unseen.
            if showsActionError { HerdrActionNotice(store: store, inset: 8) }
        }
        .onAppear { updatePorts(portTarget) }
        .onChange(of: portTarget) { _, target in updatePorts(target) }
        .onChange(of: ports.scan.spaces) { _, spaces in portsChanged(spaces) }
        .onDisappear {
            ports.stop()
            portsChanged([:])
        }
    }
}

private struct DisconnectedDim: ViewModifier {
    let disconnected: Bool

    func body(content: Content) -> some View {
        if disconnected { content.dimForeground() } else { content }
    }
}
