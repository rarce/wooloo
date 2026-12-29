import Foundation

/// How to reach a core: the command whose stdio speaks the protocol (`hc connect --session`,
/// locally or at the end of an `ssh` command), and the line a remote script prints before it.
struct CoreTarget: Hashable, Sendable {
    let executable: String
    let arguments: [String]
    let banner: String?

    static let banner = "wooloo-core-ready"

    /// At the end of an SSH line, whose script prints the banner.
    var isRemote: Bool { banner != nil }

    static func local(hc: String, session: String) -> CoreTarget {
        CoreTarget(executable: hc, arguments: ["connect", "--session", session], banner: nil)
    }
}

/// A herdr-core session (docs/proposals/herdr-core-backend.md, Phases 3 and 5). Core keeps
/// terminals, not layout: wooloo arranges them in Spaces, tabs and splits in its own `wooloo`
/// document in the core (`CoreStructure`), and every change to that arrangement is a
/// compare-and-set write. Terminals no tab holds appear in the Space their label names, or in
/// Unfiled. Live terminals are drawn by `CoreTerminalPresentation`; `paneText` and
/// `sendInput` are the fallback while no live surface is up.
final class CoreSessionBackend: SessionBackend, @unchecked Sendable {
    static let capabilities = BackendCapabilities(
        zoomedTabsRefuseMoves: false, onlySinglePaneTabsMove: false, movesTabsBetweenSpaces: true,
        opensWorktrees: true, serverAgentViews: false, reloadsConfig: false, serverScrollback: false)

    let target: CoreTarget
    /// Kitty images of terminals a window left, kept here because presentations are rebuilt on every
    /// reconnect and this object is not. Memory only; see `CoreImageStore`.
    let imageBox = CoreImageStoreBox()
    /// What is typed and can't go yet, and what was lost of it, kept here for the same reason: the end of a command must not reach the
    /// terminal through the next connection (#562).
    let heldInputs = HeldTerminalInputs()
    /// Set only by tests, before a presentation runs.
    var heldInputTimes: HeldTerminalInputTimes {
        get { heldInputs.times }
        set { heldInputs.times = newValue }
    }
    private let layoutStoreProvider: @Sendable () -> CoreLayoutStore
    private let makeTransport: @Sendable (CoreTarget) throws -> CoreTransport
    private let now: @Sendable () -> Date
    /// The hub's role of a crew with roles on machines, from the directory one of its terminals was started in.
    private let crewHubRole: @Sendable (_ crew: String, _ directory: String) -> String?
    /// Where automatic Space names come from.
    let folders: CoreFolders
    private let lock = NSLock()
    private var shared: CoreConnection?
    // A newly opened Space can be connected solely through its metadata watcher.
    private weak var observed: CoreConnection?
    private var latestTerminals: [CoreTerminal] = []
    /// Terminals this client is opening or closing in the shared layout: not placed meanwhile.
    private var inFlight: [String: Int] = [:]
    /// Terminals the core refused to keep, with why and when: not adopted for a while.
    private var refusedKeeps: [String: (reason: String, at: Date)] = [:]
    /// A refusal may pass, as while the core restarts, so it is asked again after this.
    static let keepRetryDelay: TimeInterval = 60

    var currentLayoutStore: CoreLayoutStore { layoutStoreProvider() }

    fileprivate func useObservedConnection(_ connection: CoreConnection) {
        lock.withLock { observed = connection }
    }

    init(target: CoreTarget,
         layoutStore: @escaping @Sendable () -> CoreLayoutStore = { .shared },
         makeTransport: @escaping @Sendable (CoreTarget) throws -> CoreTransport = {
             let environment = $0.banner == nil ? ProcessInfo.processInfo.environment.filter { $0.key != "HC_SOCKET" } : nil
             return try ProcessCoreTransport(executable: $0.executable, arguments: $0.arguments, environment: environment)
         },
         now: @escaping @Sendable () -> Date = { Date() },
         folders: CoreFolders = .local,
         crewHubRole: @escaping @Sendable (_ crew: String, _ directory: String) -> String? = {
             CrewPlanner.hubRoleOfPlacedCrew($0, startedIn: $1)
         }) {
        self.crewHubRole = crewHubRole
        self.target = target
        self.layoutStoreProvider = layoutStore
        self.makeTransport = makeTransport
        self.now = now
        self.folders = folders
    }

    var kind: BackendKind { .core }
    /// The core's identity, once a connection has said hello.
    var core: CoreInfo? { lock.withLock { shared?.hello?.core } }

    /// A new connection, after its handshake.
    func connect() throws -> CoreConnection {
        let connection = CoreConnection(transport: try makeTransport(target))
        do { try connection.open(banner: target.banner) } catch { connection.close(); throw error }
        return connection
    }

    /// The connection commands share, reopened after it ends.
    func connection() throws -> CoreConnection {
        if let current = lock.withLock({ shared }), !current.isClosed { return current }
        let fresh = try connect()
        lock.withLock { shared = fresh }
        return fresh
    }

    /// Reading a crew preview must never open a transport: hc connect can start a daemon.
    func connectedCrewSession() throws -> CoreConnection {
        guard let connection = lock.withLock({ [observed, shared].compactMap { $0 }.first { !$0.isClosed } }) else {
            throw WorkspaceFileError.message("Connect to the local herdr-core session before planning a crew.")
        }
        return connection
    }

    func disconnect() {
        let current = lock.withLock { () -> CoreConnection? in
            defer { shared = nil; observed = nil; latestTerminals = [] }
            return shared
        }
        current?.close()
    }

    /// Live crew terminals of this Mac from the most recent Core snapshot/event without issuing an extra RPC. Those of roles on machines are left
    /// out: which ones count is in a file (`crewRosterNow`), and what asks for these opens them or reads the hub's mark.
    func cachedLiveCrewTerminals(crew: String) -> [CoreTerminal] {
        lock.withLock { latestTerminals }.filter { terminal in
            terminal.crewID == crew
                && !terminal.address.contains("/") && terminal.state == "live" && terminal.labels["crew.tab"] != nil
        }
    }

    // MARK: - State

    /// The core's terminals with wooloo's arrangement of them, read on `connection`.
    struct Arrangement {
        let terminals: [CoreTerminal]
        let structure: CoreStructure
        let document: Any?
        let version: Int
        let layoutStore: CoreLayoutStore
        let metadataDocument: Any?
        let metadataVersion: Int
        let visibleAppSpaces: [CoreStructure.Space]
        /// What a shared-mode write is made over: `document` with `adopted` placed in it.
        var base: Any? = nil
        var adopted: [String] = []
        /// Terminals left out of adoption because the core would not keep them, and what to
        /// say about it.
        var refused: Set<String> = []
        var notice: String? = nil
        /// The terminals that have not ended; the app drops the panes only of those that
        /// exited or were killed.
        var open: Set<String> {
            Set(terminals.filter { $0.state == "live" || !["exited", "killed"].contains($0.reason ?? "") }.map(\.address))
        }
        /// The shared layout is there but cannot be read, so it is not changed.
        var layoutUnreadable: Bool { layoutStore == .shared && !HerdrAppStructure.isReadable(document) }
    }

    /// `retryingKeeps` is for a change being made: it first asks again about old refusals.
    func arrangement(on connection: CoreConnection, retryingKeeps: Bool = false) throws -> Arrangement {
        let mode = currentLayoutStore
        switch mode {
        case .shared:
            if retryingKeeps { try retryRefusedKeeps(on: connection) }
            // Documents first: every terminal they name was started before the list is taken,
            // so a Space another window just wrote is not dropped as having no live terminal.
            let (appDoc, appVersion) = try Self.document(HerdrAppStructure.documentName, on: connection)
            let (metaDoc, metaVersion) = try Self.document(CoreStructure.sharedMetadataDocumentName, on: connection)
            let list = try connection.call("terminal.list", [:], as: CoreListResult.self)
            // A refused terminal is forgotten once it ends or once a client places it.
            let live = Set(list.terminals.filter { $0.state == "live" }.map(\.address))
            let placed = HerdrAppStructure.addresses(in: appDoc)
            let (excluding, refused) = lock.withLock { () -> (Set<String>, [String: String]) in
                refusedKeeps = refusedKeeps.filter { live.contains($0.key) && !placed.contains($0.key) }
                return (Set(inFlight.keys), refusedKeeps.mapValues { $0.reason })
            }
            let reading = CoreStructure.reconciledShared(app: appDoc, metadata: metaDoc, terminals: list.terminals,
                                                         excluding: excluding, notAdopting: Set(refused.keys))
            return Arrangement(terminals: list.terminals, structure: reading.structure, document: appDoc,
                               version: appVersion, layoutStore: .shared, metadataDocument: metaDoc,
                               metadataVersion: metaVersion, visibleAppSpaces: reading.visibleAppSpaces,
                               base: reading.document, adopted: reading.adopted,
                               refused: Set(refused.keys), notice: Self.notice(refused))
        case .wooloo:
            // The document first: every terminal it names was started before the list is taken,
            // so a Space another window just wrote is not dropped as having no live terminal.
            let (document, version) = try Self.document(on: connection)
            let list = try connection.call("terminal.list", [:], as: CoreListResult.self)
            // The official app's structure, read only; a core without it, or a broken one, adds nothing.
            let app = try? Self.document(HerdrAppStructure.documentName, on: connection).0
            let structure = (CoreStructure.decode(document) ?? CoreStructure()).reconciled(with: list.terminals, app: app)
            return Arrangement(terminals: list.terminals, structure: structure, document: document, version: version,
                               layoutStore: .wooloo, metadataDocument: nil, metadataVersion: 0, visibleAppSpaces: [])
        }
    }

    /// Asks again about the refusals old enough to have passed. A terminal stays out of its
    /// Space, also in snapshots, until the core does keep it.
    private func retryRefusedKeeps(on connection: CoreConnection) throws {
        let time = now()
        let due = lock.withLock {
            refusedKeeps.filter { time.timeIntervalSince($0.value.at) >= Self.keepRetryDelay }.map { $0.key }
        }
        for address in due.sorted() {
            do {
                try Self.writeRecord("terminal.keep", ["terminal": address, "keep": true], on: connection)
                lock.withLock { refusedKeeps[address] = nil }
            } catch CoreProtocolError.remote(_, let message) {
                lock.withLock { refusedKeeps[address] = (message, time) }
            }
        }
    }

    private static func notice(_ refused: [String: String]) -> String? {
        guard let reason = refused.min(by: { $0.key < $1.key })?.value else { return nil }
        let what = refused.count == 1 ? "A terminal couldn’t be added to its Space, so it shows"
            : "\(refused.count) terminals couldn’t be added to their Spaces, so they show"
        return "\(what) in Unfiled: \(reason)"
    }

    static func document(_ name: String = CoreStructure.documentName, on connection: CoreConnection) throws -> (Any?, Int) {
        let reply = try connection.callRaw("doc.get", ["name": name])
        _ = try CoreConnection.result(DocVersion.self, from: reply)
        let object = try JSONSerialization.jsonObject(with: reply) as? [String: Any]
        let result = object?["result"] as? [String: Any]
        let value = result?["value"]
        return (value is NSNull ? nil : value, result?["version"] as? Int ?? 0)
    }

    private struct TerminalCommandReply: Decodable {}

    private struct DocVersion: Decodable { let version: Int }

    /// Changes the arrangement with compare-and-set on the document's version: a write that
    /// lost to another client reads the document again and applies `change` to it, at most
    /// three times. `change` sees the reconciled arrangement and the live terminals.
    @discardableResult
    func mutate<Result>(_ change: (inout CoreStructure, [CoreTerminal]) throws -> Result) throws -> Result {
        try mutateWithMode { structure, current in try change(&structure, current.terminals) }.result
    }

    /// `mutate` with the whole arrangement the change was made to. `renamedTabs` maps the tabs
    /// the write gave new ids to. `editingApp` changes the app's document just before a
    /// shared-layout write, for what the arrangement does not model.
    @discardableResult
    private func mutateWithMode<Result>(editingApp: ((inout [String: Any]) -> Void)? = nil,
                                        _ change: (inout CoreStructure, Arrangement) throws -> Result) throws
        -> (result: Result, renamedTabs: [String: String]) {
        let connection = try connection()
        var conflicts = 0
        while conflicts < 3 {
            let current = try arrangement(on: connection, retryingKeeps: true)
            try Self.requireReadableLayout(current)
            var structure = current.structure
            let result = try change(&structure, current)
            switch current.layoutStore {
            case .shared:
                try Self.requireRolesFreeToUnfile(structure, changedFrom: current)
                HerdrAppStructure.leaveOutTransientLooseTabs(&structure, visibleBefore: current.visibleAppSpaces,
                                                           terminals: current.terminals)
                // A terminal that could not be adopted only passes through Unfiled: saved
                // there, it would never be adopted.
                if let index = structure.spaces.firstIndex(where: { $0.id == CoreStructure.unfiledID }) {
                    structure.spaces[index].tabs.removeAll {
                        $0.isUntouchedLoose && $0.root.terminals.allSatisfy(current.refused.contains)
                    }
                }
                let renamed = HerdrAppStructure.giveAppTabIDs(&structure, visibleBefore: current.visibleAppSpaces)
                var written = try HerdrAppStructure.documents(for: structure, over: current.base,
                                                              visibleBefore: current.visibleAppSpaces,
                                                              metadata: current.metadataDocument, open: current.open)
                editingApp?(&written.app)
                let hasMetadata = written.metadata.keys.contains { $0 != "schema" }
                let metaNeedsWrite = (current.metadataDocument != nil || hasMetadata)
                    && (current.metadataDocument as? NSDictionary)?.isEqual(to: written.metadata) != true
                let appNeedsWrite = (current.document as? NSDictionary)?.isEqual(to: written.app) != true
                if !metaNeedsWrite && !appNeedsWrite { return (result, renamed) }
                // One terminal the core won't keep is left out of adoption, not the whole change:
                // it is made again without it.
                guard try keepAdopted(in: structure, from: current, on: connection) else { continue }
                do {
                    try Self.clearPlaces(structure, changedFrom: current, on: connection)
                    if metaNeedsWrite {
                        _ = try connection.call("doc.set", ["name": CoreStructure.sharedMetadataDocumentName,
                                                            "value": written.metadata, "version": current.metadataVersion],
                                                as: DocVersion.self)
                    }
                    if appNeedsWrite {
                        _ = try connection.call("doc.set", ["name": HerdrAppStructure.documentName,
                                                            "value": written.app, "version": current.version],
                                                as: DocVersion.self)
                    }
                    try Self.labelMoved(structure, changedFrom: current, on: connection)
                    return (result, renamed)
                } catch CoreProtocolError.remote(kind: "conflict", _) {
                    conflicts += 1
                }
            case .wooloo:
                // The app's Spaces stay the app's until a change touches one; then wooloo keeps it,
                // also through later writes that do not touch it.
                let kept = Set(CoreStructure.decode(current.document)?.spaces.map(\.id) ?? [])
                let crewOwners = Set(structure.crewSpaces.values)
                structure.spaces.removeAll { space in
                    space.id.hasPrefix(HerdrAppStructure.idPrefix) && !kept.contains(space.id) && !crewOwners.contains(space.id)
                        && current.structure.spaces.contains(space)
                }
                Self.leaveOutAppTerminalsInUnfiled(&structure, terminals: current.terminals)
                let value = structure.encoded(over: current.document)
                // A change that leaves the document as it is writes nothing, so other windows are
                // not sent a `doc` event or made to retry their own writes.
                if (current.document as? NSDictionary)?.isEqual(to: value) == true { return (result, [:]) }
                do {
                    _ = try connection.call("doc.set", ["name": CoreStructure.documentName, "value": value,
                                                        "version": current.version], as: DocVersion.self)
                    return (result, [:])
                } catch CoreProtocolError.remote(kind: "conflict", _) {
                    conflicts += 1
                }
            }
        }
        throw CoreProtocolError.remote(kind: "conflict", message: "Another client kept changing the layout. Try again.")
    }

    /// Keeps the terminals about to be adopted, as the app does before placing them. False when
    /// the core refused one, which is remembered so that it is not adopted.
    private func keepAdopted(in structure: CoreStructure, from current: Arrangement,
                             on connection: CoreConnection) throws -> Bool {
        let placed = structure.terminals
        let kept = Set(current.terminals.filter { $0.keep == true }.map(\.address))
        var refused: [String: String] = [:]
        for address in current.adopted where placed.contains(address) && !kept.contains(address) {
            do {
                try Self.writeRecord("terminal.keep", ["terminal": address, "keep": true], on: connection)
            } catch CoreProtocolError.remote(_, let message) {
                refused[address] = message
            }
        }
        guard !refused.isEmpty else { return true }
        let time = now()
        lock.withLock { for (address, reason) in refused { refusedKeeps[address] = (reason, time) } }
        return false
    }

    /// Takes the place labels off the terminals leaving for Unfiled before the layout is
    /// written, or they would be adopted back. Until the write lands the document still holds
    /// their panes. A failure stops the write.
    private static func clearPlaces(_ structure: CoreStructure, changedFrom before: Arrangement,
                                    on connection: CoreConnection) throws {
        for change in relabels(structure, changedFrom: before) where change.unfiled {
            try writeRecord("terminal.label", ["terminal": change.terminal, "labels": change.labels], on: connection)
        }
    }

    /// Labels the other terminals a written layout moved with where they are now.
    private static func labelMoved(_ structure: CoreStructure, changedFrom before: Arrangement,
                                   on connection: CoreConnection) throws {
        var failure: Error?
        for change in relabels(structure, changedFrom: before) where !change.unfiled {
            do {
                try writeRecord("terminal.label", ["terminal": change.terminal, "labels": change.labels], on: connection)
            } catch {
                failure = failure ?? error
            }
        }
        if let failure {
            throw WorkspaceFileError.message(
                "The layout was saved, but a terminal couldn’t be labelled with its new place: \(failure.localizedDescription)")
        }
    }

    private static func hasCrewProject(_ record: CoreTerminal) -> Bool {
        record.labels["crew.project"]?.isEmpty == false
    }

    /// The Crew terminals whose labels a move leaves as they are. Helpers of a crew from before
    /// `crew.project` find it by `herdr.space`, and a Codex role's hooks are tied to its labels.
    private static func keepingLabels(_ terminals: [CoreTerminal]) -> Set<String> {
        let roles = terminals.filter { $0.labels["crew.core"] != nil }
        let olderCrews = Set(roles.filter { $0.state == "live" && !hasCrewProject($0) }.compactMap(\.crewID))
        return Set(roles.filter {
            !hasCrewProject($0) || $0.labels["crew.kind"] == "codex" || olderCrews.contains($0.crewID ?? "")
        }.map(\.address))
    }

    /// Why a role cannot go to Unfiled in the shared layout, by terminal: those `keepingLabels`
    /// keeps that still say which Space they are in.
    static func unfileRefusals(_ terminals: [CoreTerminal]) -> [String: String] {
        let kept = keepingLabels(terminals)
        var reasons: [String: String] = [:]
        for terminal in terminals where kept.contains(terminal.address)
            && terminal.labels[HerdrAppStructure.spaceLabel]?.isEmpty == false {
            let codex = hasCrewProject(terminal) && terminal.labels["crew.kind"] == "codex"
            reasons[terminal.address] = (codex ? CoreLayoutRefusal.codexRole : CoreLayoutRefusal.olderCrewRole).errorDescription
        }
        return reasons
    }

    /// A role that keeps its `herdr.space` cannot go to Unfiled: a running app would take it
    /// back from there.
    private static func requireRolesFreeToUnfile(_ structure: CoreStructure, changedFrom before: Arrangement) throws {
        func unfiled(_ structure: CoreStructure) -> Set<String> {
            Set(structure.spaces.filter { $0.id == CoreStructure.unfiledID }.flatMap(\.tabs).flatMap(\.root.terminals))
        }
        let arriving = unfiled(structure).subtracting(unfiled(before.structure))
        let kept = keepingLabels(before.terminals)
        if before.terminals.contains(where: {
            arriving.contains($0.address) && kept.contains($0.address)
                && $0.labels[HerdrAppStructure.spaceLabel]?.isEmpty == false
        }) {
            throw CoreLayoutRefusal.crewRole
        }
    }

    /// The place labels a change of the layout makes stale, with their new values: empty for a
    /// terminal now in Unfiled. A crew's terminal only says anew which Space it is in: its tab
    /// is the engine's. Those `keepingLabels` names are left alone.
    private static func relabels(_ structure: CoreStructure, changedFrom before: Arrangement)
        -> [(terminal: String, unfiled: Bool, labels: [String: String])] {
        func places(_ structure: CoreStructure) -> [String: [String]] {
            var result: [String: [String]] = [:]
            for space in structure.spaces {
                for tab in space.tabs {
                    for address in tab.root.terminals {
                        result[address] = space.id == CoreStructure.unfiledID ? ["", ""] : [space.id, tab.id]
                    }
                }
            }
            return result
        }
        let old = places(before.structure)
        let records = Dictionary(before.terminals.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = keepingLabels(before.terminals)
        return places(structure).sorted { $0.key < $1.key }.compactMap { address, place in
            guard old[address] != place, let record = records[address], record.state == "live",
                  !address.contains("/") else { return nil }
            var labels = [HerdrAppStructure.spaceLabel: place[0], HerdrAppStructure.tabLabel: place[1]]
            if record.labels["crew.core"] != nil {
                guard !kept.contains(address) else { return nil }
                labels[HerdrAppStructure.tabLabel] = nil
            }
            guard labels.contains(where: { record.labels[$0.key] ?? "" != $0.value }) else { return nil }
            return (address, place[0].isEmpty, labels)
        }
    }

    /// Writes to a terminal's record; one that has ended meanwhile has none to write.
    private static func writeRecord(_ method: String, _ params: [String: Any], on connection: CoreConnection) throws {
        do {
            _ = try connection.call(method, params, as: TerminalCommandReply.self)
        } catch CoreProtocolError.remote(kind: "not_found", _) {}
    }

    /// The Herdr app's id of a Space, to label Crew terminals with; nil for Unfiled and for a
    /// Space only wooloo's own layout has, whose id the app would make a Space of.
    func appSpaceID(of space: String) -> String? {
        if space == CoreStructure.unfiledID { return nil }
        if currentLayoutStore == .shared { return space }
        let prefix = HerdrAppStructure.idPrefix
        return space.hasPrefix(prefix) ? String(space.dropFirst(prefix.count)) : nil
    }

    private func hold(_ terminals: [String]) {
        lock.withLock { for terminal in terminals { inFlight[terminal, default: 0] += 1 } }
    }

    private func release(_ terminals: [String]) {
        lock.withLock {
            for terminal in terminals {
                let count = (inFlight[terminal] ?? 0) - 1
                inFlight[terminal] = count > 0 ? count : nil
            }
        }
    }

    /// A shared layout that cannot be read is not changed, nor written over.
    private static func requireReadableLayout(_ arrangement: Arrangement) throws {
        guard !arrangement.layoutUnreadable else { throw CoreLayoutRefusal.unreadable }
    }

    /// Records a shell just started for a change; one the layout refuses is closed again.
    private func placing<Result>(_ terminal: String, _ change: () throws -> Result) throws -> Result {
        hold([terminal])
        defer { release([terminal]) }
        do {
            return try change()
        } catch let refusal as CoreLayoutRefusal {
            _ = try? kill([terminal])
            throw refusal
        }
    }

    /// In wooloo's own layout, a terminal the official app started (`herdr.space`) but has not
    /// placed in its document yet shows in Unfiled only until the app does. Saved there, the
    /// document would keep it in Unfiled for good, so its own Unfiled tab is left out of the
    /// write while nobody has named, split or moved it.
    static func leaveOutAppTerminalsInUnfiled(_ structure: inout CoreStructure, terminals: [CoreTerminal]) {
        guard let unfiled = structure.spaces.firstIndex(where: { $0.id == CoreStructure.unfiledID }) else { return }
        let owners = structure.crewSpaces
        let appTerminals = Set(terminals.compactMap { terminal -> String? in
            guard let project = terminal.labels[HerdrAppStructure.spaceLabel] else { return nil }
            if terminal.labels["crew.core"] != nil, owners[terminal.crewID ?? project] != nil { return nil }
            return terminal.address
        })
        structure.spaces[unfiled].tabs.removeAll { tab in
            guard case .terminal(let address) = tab.root else { return false }
            return !tab.explicitlyFiled && tab.id == "tab-\(address)" && tab.name == nil && appTerminals.contains(address)
        }
        if structure.spaces[unfiled].tabs.isEmpty && !owners.values.contains(CoreStructure.unfiledID) {
            structure.spaces.remove(at: unfiled)
        }
    }

    /// Where the window should go after the last split or new tab, shown once.
    private var pendingFocus: (space: String, tab: String, pane: String)?

    /// The pane each tab shows alone. Zoom is this window's own view (one backend per store),
    /// so it is not written to the shared document.
    private var zoomed: [String: String] = [:]

    func zoomedPane(in tabID: String) -> String? { lock.withLock { zoomed[tabID] } }

    /// The state after a command: it carries the focus a split asks for, once.
    func snapshot() throws -> HerdrSnapshot {
        let connection = try connection()
        let focus = lock.withLock { () -> (space: String, tab: String, pane: String)? in
            defer { pendingFocus = nil }
            return pendingFocus
        }
        return try snapshot(on: connection, focus: focus)
    }

    /// The state the watcher reports, which never moves the window's focus.
    func snapshot(on connection: CoreConnection,
                  focus: (space: String, tab: String, pane: String)? = nil) throws -> HerdrSnapshot {
        let current = try arrangement(on: connection)
        let zoom = lock.withLock { () -> [String: String] in
            latestTerminals = current.terminals
            // A zoomed pane that left its tab ends the zoom.
            zoomed = zoomed.filter { tab, pane in
                current.structure.tab(tab).map { current.structure.spaces[$0.space].tabs[$0.tab].root.terminals.contains(pane) } == true
            }
            return zoomed
        }
        return Self.snapshot(of: current.structure, terminals: current.terminals, core: connection.hello?.core,
                             focus: focus, zoomed: zoom, layoutUnreadable: current.layoutUnreadable,
                             layoutNotice: current.notice, folders: folders, shared: current.layoutStore == .shared,
                             paneTitles: current.layoutStore == .shared ? HerdrAppStructure.paneTitles(in: current.document) : [:])
    }

    /// The state `HerdrStore` keeps, from wooloo's arrangement of the core's live terminals.
    static func snapshot(of structure: CoreStructure, terminals: [CoreTerminal], core: CoreInfo?,
                         focus: (space: String, tab: String, pane: String)? = nil,
                         zoomed: [String: String] = [:], layoutUnreadable: Bool = false,
                         layoutNotice: String? = nil, folders: CoreFolders = .local,
                         shared: Bool = false, paneTitles: [String: String] = [:]) -> HerdrSnapshot {
        let byAddress = Dictionary(terminals.map { ($0.address, $0) }, uniquingKeysWith: { first, _ in first })
        var workspaces: [HerdrWorkspace] = [], tabs: [HerdrTab] = [], panes: [HerdrPane] = []
        var agents: [HerdrAgent] = [], layouts: [HerdrLayout] = []
        let refusals = shared ? unfileRefusals(terminals) : [:]
        for space in structure.spaces {
            let label = space.automaticName
                ? CoreNaming.spaceName(first: space.tabs.flatMap(\.root.terminals).first.flatMap { byAddress[$0] },
                                       folder: space.folder, folders: folders)
                : space.name
            workspaces.append(HerdrWorkspace(workspaceID: space.id, label: label, agentStatus: nil,
                                             activeTabID: space.tabs.first?.id,
                                             worktree: structure.worktrees[space.id].map { HerdrWorktree(checkoutPath: $0) },
                                             automaticName: space.automaticName))
            for tab in space.tabs {
                let addresses = tab.root.terminals
                let first = addresses.first.flatMap { byAddress[$0] }
                let records = addresses.compactMap { byAddress[$0] }
                // Outside the shared layout, a name wooloo or the core gave the terminal comes first.
                let given = shared ? nil : first.flatMap(givenName(of:))
                tabs.append(HerdrTab(tabID: tab.id, workspaceID: space.id,
                                     label: CoreNaming.tabLabel(name: tab.name ?? given, terminals: records),
                                     agentStatus: nil, automaticName: tab.name == nil,
                                     unfileRefusal: addresses.lazy.compactMap { refusals[$0] }.first))
                let area = HerdrRect(x: 0, y: 0, width: max(first?.cols ?? 80, 1), height: max(first?.rows ?? 24, 1))
                let zoom = zoomed[tab.id]
                let placed = Dictionary(CoreLayout.panes(CoreLayout.visible(tab.root, zoomed: zoom), in: area)
                    .map { ($0.terminal, $0.rect) }, uniquingKeysWith: { first, _ in first })
                let hidden = HerdrRect(x: 0, y: 0, width: 0, height: 0)
                layouts.append(HerdrLayout(tabID: tab.id, area: area,
                                           panes: addresses.map { HerdrLayoutPane(paneID: $0, rect: placed[$0] ?? hidden) },
                                           zoomed: zoom != nil))
                for address in addresses {
                    let terminal = byAddress[address]
                    let effective = terminal.flatMap { effectiveStatus(of: $0) }
                    let state = effective?.state
                    panes.append(HerdrPane(paneID: address, workspaceID: space.id, tabID: tab.id,
                                           cwd: terminal?.currentDirectory, agentStatus: state))
                    if let terminal, let status = effective {
                        agents.append(HerdrAgent(paneID: address, workspaceID: space.id, tabID: tab.id,
                                                 agent: status.app, name: terminal.name,
                                                 title: AgentStatusRules.detail(of: status, terminalTitle: terminal.title),
                                                 terminalTitleStripped: nil,
                                                 // `wooloo.name`: the private layout's, Unfiled's, and names given
                                                 // before the shared layout used the app's pane titles.
                                                 displayAgent: displayName(of: terminal, status: status, paneTitle: paneTitles[address]),
                                                 agentStatus: state, stateLabels: nil, tokens: nil,
                                                 stateChangeSeq: terminal.turn ?? 0,
                                                 pinned: terminal.labels["herdr.pinned"] == "1",
                                                 processID: terminal.foreground?.pid,
                                                 question: state == "blocked" ? AgentQuestion(kind: status.kind, text: status.msg) : nil,
                                                 topic: CoreNaming.topic(of: terminal)
                                                     ?? (state == "blocked" || state == "error" ? "" : status.msg ?? "")))
                    }
                }
            }
        }
        _ = core
        return HerdrSnapshot(workspaces: workspaces, tabs: tabs, panes: panes, agents: agents, layouts: layouts,
                             focusedWorkspaceID: focus?.space, focusedTabID: focus?.tab, focusedPaneID: focus?.pane,
                             layoutUnreadable: layoutUnreadable, layoutNotice: layoutNotice)
    }

    /// The name of an agent's row: a name someone gave, else the app it reports, the terminal's name, and the program that
    /// runs there. Never the row's detail, which for a blocked agent without an app would be "Waiting for permission".
    private static func displayName(of terminal: CoreTerminal, status: AgentStatusRules.Effective, paneTitle: String?) -> String {
        if let paneTitle { return paneTitle }
        if let given = terminal.labels["wooloo.name"], !given.isEmpty { return given }
        if let app = status.app, !app.isEmpty { return app }
        return terminal.name ?? CoreProgram(terminal).name
    }

    /// An agent's state as wooloo shows it (`AgentStatusRules`, #497): a blocked record, root or child, means blocked;
    /// an error stays an error; a state word wooloo does not know stays as it came; only `idle` and `done` go through
    /// `herdr.seen` (done while a finished turn has not been seen, as herdr-app's labels document says, else idle).
    /// Without the label, the report stands.
    static func agentState(_ terminal: CoreTerminal) -> String? {
        effectiveStatus(of: terminal)?.state
    }

    /// The state and the words of an agent's row, from the terminal's root record and its child records.
    static func effectiveStatus(of terminal: CoreTerminal) -> AgentStatusRules.Effective? {
        AgentStatusRules.effective(root: terminal.status, records: terminal.records, turn: terminal.turn,
                                   seen: terminal.labels["herdr.seen"].flatMap(UInt64.init))
    }

    /// What the agent of a terminal asks the person, in its words or by the kind of its question; nil while it asks nothing.
    static func question(_ terminal: CoreTerminal) -> String? {
        guard let status = effectiveStatus(of: terminal), status.state == "blocked" else { return nil }
        return status.msg.flatMap { $0.isEmpty ? nil : $0 } ?? AgentStatusRules.blockedDetail(kind: status.kind)
    }

    /// Records that a person looked at a terminal's last finished turn, for every client that
    /// reads `herdr.seen`. Only raises it, as the labels document asks.
    func markSeen(_ terminal: String) throws {
        let connection = try connection()
        let list = try connection.call("terminal.list", [:], as: CoreListResult.self)
        guard let record = list.terminals.first(where: { $0.address == terminal }), let turn = record.turn else { return }
        if let seen = record.labels["herdr.seen"].flatMap(UInt64.init), seen >= turn { return }
        _ = try connection.call("terminal.label", ["terminal": terminal, "labels": ["herdr.seen": String(turn)]], as: TerminalCommandReply.self)
    }

    /// Shows a terminal's last finished turn as unread again, for every client: labels.md's
    /// "a lower write means mark unread" (`herdr.seen` = turn − 1).
    func markUnread(_ terminal: String) throws {
        let connection = try connection()
        let list = try connection.call("terminal.list", [:], as: CoreListResult.self)
        guard let turn = list.terminals.first(where: { $0.address == terminal })?.turn, turn > 0 else { return }
        _ = try connection.call("terminal.label", ["terminal": terminal, "labels": ["herdr.seen": String(turn - 1)]], as: TerminalCommandReply.self)
    }

    /// Pins or unpins an agent with labels.md's `herdr.pinned=1`; an empty value removes a label.
    func setPinned(_ terminal: String, _ pinned: Bool) throws {
        _ = try connection().call("terminal.label", ["terminal": terminal, "labels": ["herdr.pinned": pinned ? "1" : ""]], as: TerminalCommandReply.self)
    }

    static func givenName(of terminal: CoreTerminal) -> String? {
        if let label = terminal.labels["wooloo.name"], !label.isEmpty { return label }
        return terminal.name.flatMap { $0.isEmpty ? nil : $0 }
    }


    func makeWatcher() -> any SessionWatcher { CoreSessionWatcher(backend: self) }

    func paneDirectory(_ paneID: String) throws -> String? {
        let list = try connection().call("terminal.list", [:], as: CoreListResult.self)
        return list.terminals.first { $0.address == paneID }?.currentDirectory
    }

    func paneText(_ paneID: String) throws -> String {
        try connection().call("terminal.read", ["terminal": paneID, "lines": 0], as: CoreReadResult.self).text
    }

    /// Named keys go through `terminal.keys`, which encodes them for the program's keyboard
    /// modes. Text needs a stream: a short attach at the terminal's own size, so the size stays.
    func sendInput(to paneID: String, text: String?, keys: [String]) throws {
        let connection = try connection()
        if !keys.isEmpty {
            struct Keys: Decodable { let turn: UInt64 }
            _ = try connection.call("terminal.keys", ["terminal": paneID, "keys": keys], as: Keys.self)
        }
        guard let text, !text.isEmpty else { return }
        let list = try connection.call("terminal.list", [:], as: CoreListResult.self)
        guard let terminal = list.terminals.first(where: { $0.address == paneID }) else {
            throw CoreProtocolError.remote(kind: "not_found", message: "The terminal \(paneID) is gone.")
        }
        let attached = try connection.call("terminal.attach", [
            "terminal": paneID, "cols": max(terminal.cols, 1), "rows": max(terminal.rows, 1), "history": 0,
        ], as: CoreAttachResult.self)
        connection.route(channel: attached.channel, onData: { _ in }, onClose: {})
        guard let generation = connection.channelGeneration(attached.channel) else { throw CoreProtocolError.closed }
        try connection.send(CoreFrame(channel: attached.channel, kind: .data, payload: Data(text.utf8)), ifActiveGeneration: generation)
        connection.discard(channel: attached.channel, ifActiveGeneration: generation)
    }

    // MARK: - Commands

    /// Starts a shell terminal filed under `space`. `keep` has the core put a fresh shell at
    /// the same address when the program is lost, so a pane comes back after the core restarts.
    private func run(in space: String, tab: String? = nil, cwd: String?, layoutStore mode: CoreLayoutStore) throws -> String {
        // The app takes a terminal a client starts as not seen yet.
        var labels = ["herdr.seen": "0"]
        if mode == .shared, space != CoreStructure.unfiledID {
            labels[HerdrAppStructure.spaceLabel] = space
            if let tab { labels[HerdrAppStructure.tabLabel] = tab }
        } else {
            // Unfiled is wooloo's alone: labelled for the app, it would make a Space of it.
            labels[CoreStructure.spaceLabel] = space
        }
        var params: [String: Any] = ["no_parent": true, "keep": true, "labels": labels]
        if let cwd { params["cwd"] = cwd }
        return try connection().call("terminal.run", params, as: CoreTerminal.self).address
    }

    /// What `terminal.kill` answers: the terminal's own record, of which only the labels and the directory it was started in are read, leniently.
    private struct KilledTerminal: Decodable {
        let labels: [String: String]
        let cwd: String?
        private enum CodingKeys: String, CodingKey { case labels, cwd }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            labels = (try? values.decodeIfPresent([String: String].self, forKey: .labels)) ?? [:]
            cwd = (try? values.decodeIfPresent(String.self, forKey: .cwd)) ?? nil
        }
    }

    /// Ends `terminals`. For the ones that may have been the hub of roles on machines the labels come from the answer: core 0.1.23's
    /// `terminal_kill` (`api.rs`) ends the terminal only if it is live and then answers with its record, labels included, whether it was
    /// live or had already finished; it fails with `not_found` only for a record that is gone. Not relied on alone: a reply without labels,
    /// or none, falls back to the labels of the last snapshot the backend read (`latestTerminals`, no extra call), and a terminal that
    /// had finished or was already removed is treated like one that was just killed.
    private func kill(_ terminals: [String]) throws {
        let connection = try connection()
        var firstRefusal: CoreProtocolError?
        var ended: [CrewPlanTerminal] = []
        let snapshot = lock.withLock { latestTerminals }
        func known(_ address: String) -> CoreTerminal? { snapshot.first { $0.address == address } }
        func finished(_ address: String, _ killed: KilledTerminal? = nil) -> CrewPlanTerminal {
            CrewPlanTerminal(address: address, state: "finished", labels: (known(address)?.labels ?? [:]).merging(killed?.labels ?? [:]) { $1 },
                             cwd: killed?.cwd ?? known(address)?.cwd)
        }
        for terminal in terminals {
            do {
                let killed = try connection.call("terminal.kill", ["terminal": terminal], as: KilledTerminal.self)
                ended.append(finished(terminal, killed))
            } catch CoreProtocolError.remote(kind: "not_found", _) {
                // Another client already removed this terminal: nothing to kill, but the sweep of the hub's records still applies.
                ended.append(finished(terminal))
                continue
            } catch let error as CoreProtocolError {
                guard case .remote = error else { throw error }
                if firstRefusal == nil { firstRefusal = error }
            }
        }
        // The tab is closed whatever follows: a record that may still hold a machine's access is removed, and a failure is said after.
        let unremoved = releaseAccess(of: ended, on: connection)
        if let firstRefusal { throw firstRefusal }
        if !unremoved.isEmpty {
            throw WorkspaceFileError.message("The tab was closed, but a machine may still read \(unremoved.joined(separator: ", ")) "
                                             + "until its record is removed.")
        }
    }

    /// A closed terminal that was the hub of roles on machines (it carries the mark, or, made before the mark, a terminal of the same
    /// crew on a machine names it, or it is of the role that the crew's hosts file makes the hub: whoever types in the hub can take its mark
    /// off, and a machine can be away or change what its terminal names) is removed from the core with the finished records of the hub, which
    /// are what a machine's access lives in. Any other terminal costs nothing here, and a crew's own terminal costs one list and, on this
    /// Mac, a look for the hosts file of each folder: no process. Returns what could not be removed.
    private func releaseAccess(of closed: [CrewPlanTerminal], on connection: CoreConnection) -> [String] {
        var unremoved: [String] = []
        var children: [CrewPlanTerminal]?
        var hubRoles: [String: String] = [:]
        func isOfTheHubRole(_ terminal: CrewPlanTerminal, crew: String) -> Bool {
            guard target.banner == nil, let role = terminal.labels["crew.tab"], let directory = terminal.cwd else { return false }
            let key = crew + "\0" + directory
            if hubRoles[key] == nil { hubRoles[key] = crewHubRole(crew, directory) ?? "" }
            return hubRoles[key] == role
        }
        for terminal in closed {
            guard let crew = CrewPlanner.crew(of: terminal), terminal.labels["crew.project"] != nil else { continue }
            if terminal.labels[CrewRemoteHub.markLabel] == nil {
                if children == nil { children = (try? CrewPlanTerminal.list(on: connection)) ?? [] }
                guard CrewRemoteHub.grantsAccess(terminal, children: children ?? []) || isOfTheHubRole(terminal, crew: crew) else { continue }
            }
            do { try CrewLauncher.endAndRemove(terminal.address, on: connection, kill: false) } catch { unremoved.append(terminal.address) }
            unremoved += CrewLauncher.sweepHubRecords(crew: crew, hubRole: terminal.labels["crew.tab"], on: connection)
        }
        return unremoved
    }

    private static var closedTabDestination: WorkspaceFileError {
        .message("The Space was closed before the tab could be opened.")
    }

    /// Where a new Space opened from `space` starts: the Space's folder, else its first terminal's.
    private func folder(of space: String) throws -> (folder: String?, fallback: FolderFallback?) {
        let current = try arrangement(on: connection())
        guard let found = current.structure.spaces.first(where: { $0.id == space }) else { return (nil, nil) }
        let first = found.tabs.first?.root.terminals.first
        return startingFolder([found.folder, current.terminals.first { $0.address == first }?.currentDirectory])
    }

    /// The first of `candidates` not known to be gone (a removed worktree, a cleaned-up temporary
    /// folder), as no shell can start there; with none left, the home folder. Skipping the first
    /// one is reported, so the user learns the folder changed.
    private func startingFolder(_ candidates: [String?]) -> (folder: String?, fallback: FolderFallback?) {
        let known = candidates.compactMap { $0 }.filter { !$0.isEmpty }
        guard let preferred = known.first else { return (nil, nil) }
        let chosen = known.first { folders.exists($0) != false } ?? folders.home()
        return (chosen, chosen == preferred ? nil : FolderFallback(missing: preferred, used: chosen))
    }

    /// Removes what `remove` takes out of the arrangement, then ends its terminals. In shared
    /// mode those include the ones in the app's tabs that wooloo does not show.
    private func close(_ hidden: (Any?) -> Set<String>,
                       remove: (inout CoreStructure) -> [String]?) throws {
        var doomed: [String] = []
        defer { release(doomed) }
        try mutateWithMode { structure, current in
            guard var ending = remove(&structure) else { return }
            if current.layoutStore == .shared {
                let live = Set(current.terminals.filter { $0.state == "live" }.map(\.address))
                ending += hidden(current.base).intersection(live).subtracting(ending).sorted()
            }
            let new = ending.filter { !doomed.contains($0) }
            hold(new)
            doomed += new
        }
        try kill(doomed)
    }

    func perform(_ command: SessionCommand) throws {
        switch command {
        case .closePane(let id):
            if currentLayoutStore == .shared {
                let (document, _) = try Self.document(HerdrAppStructure.documentName, on: connection())
                guard HerdrAppStructure.isClosable(id, in: document) else { throw CoreLayoutRefusal.notClosable }
            }
            hold([id])
            defer { release([id]) }
            try kill([id])
        case .closeTab(let id):
            try close({ HerdrAppStructure.addresses(ofTab: id, in: $0) }) { structure in
                guard let (s, t) = structure.tab(id) else { return nil }
                return structure.spaces[s].tabs.remove(at: t).root.terminals
            }
        case .closeSpace(let id):
            try close({ HerdrAppStructure.addresses(ofSpace: id, in: $0) }) { structure in
                guard let index = structure.spaces.firstIndex(where: { $0.id == id }) else { return nil }
                return structure.spaces.remove(at: index).tabs.flatMap(\.root.terminals)
            }
        case let .renameTab(id, label):
            try mutate { structure, _ in
                // An empty name leaves the tab unnamed.
                if let (s, t) = structure.tab(id) { structure.spaces[s].tabs[t].name = label.isEmpty ? nil : label }
            }
        case let .renameSpace(id, label):
            try mutate { structure, _ -> Void in
                guard let index = structure.spaces.firstIndex(where: { $0.id == id }) else { return }
                // An empty name goes back to the automatic one; Unfiled has none.
                if !label.isEmpty {
                    structure.spaces[index].name = label
                    structure.spaces[index].automaticName = false
                } else if id != CoreStructure.unfiledID {
                    structure.spaces[index].name = Self.fallbackName(for: structure.spaces[index].folder)
                    structure.spaces[index].automaticName = true
                }
            }
        case let .renameAgent(paneID, name):
            // The app's pane title where the shared layout holds the pane, else wooloo's label.
            var titled = false
            if currentLayoutStore == .shared {
                do {
                    try mutateWithMode(editingApp: { titled = HerdrAppStructure.setPaneTitle(name ?? "", of: paneID, in: &$0) }) { _, _ in () }
                } catch let refusal as CoreLayoutRefusal where refusal == .unreadable {
                    // The layout is not touched; the label still names the agent here.
                }
            }
            _ = try connection().call("terminal.label", ["terminal": paneID, "labels": ["wooloo.name": titled ? "" : name ?? ""]],
                                      as: TerminalCommandReply.self)
        case let .splitPane(spaceID, paneID, direction):
            let before = try arrangement(on: try connection())
            try Self.requireReadableLayout(before)
            let cwd = before.terminals.first { $0.address == paneID }?.currentDirectory
            let tabID = before.structure.tab(of: paneID).map { before.structure.spaces[$0.space].tabs[$0.tab].id }
            let new = try run(in: spaceID, tab: tabID, cwd: cwd, layoutStore: before.layoutStore)
            let placed = try placing(new) { try mutateWithMode { structure, _ -> String? in
                // Another client may have placed the new terminal already.
                structure.remove(new)
                guard let (s, t) = structure.tab(of: paneID) else { return nil }
                structure.spaces[s].tabs[t].root = structure.spaces[s].tabs[t].root
                    .splitting(paneID, with: new, direction: direction == "down" ? .down : .right)
                return structure.spaces[s].tabs[t].id
            } }
            if let tab = placed.result {
                lock.withLock { pendingFocus = (spaceID, placed.renamedTabs[tab] ?? tab, new) }
            }
        case let .moveTab(tabID, insertIndex):
            try mutate { structure, _ in
                guard let (s, from) = structure.tab(tabID), (0...structure.spaces[s].tabs.count).contains(insertIndex),
                      insertIndex != from, insertIndex != from + 1 else { return }
                let tab = structure.spaces[s].tabs.remove(at: from)
                structure.spaces[s].tabs.insert(tab, at: insertIndex > from ? insertIndex - 1 : insertIndex)
            }
        case .focusPane: return
        case .zoomPane(let paneID):
            let structure = try arrangement(on: try connection()).structure
            guard let (s, t) = structure.tab(of: paneID) else { return }
            let tab = structure.spaces[s].tabs[t]
            guard tab.root.terminals.count > 1 else { return }
            lock.withLock { zoomed[tab.id] = zoomed[tab.id] == paneID ? nil : paneID }
        case .reloadConfig: throw CoreProtocolError.unsupported("reload the configuration")
        }
    }

    func create(_ item: SessionCreation) throws -> String { try open(item).id }

    /// New Spaces and tabs start a shell terminal and record it in the arrangement.
    func open(_ item: SessionCreation) throws -> SessionOpened {
        switch item {
        case let .space(source, cwd, label):
            var start: (folder: String?, fallback: FolderFallback?) = (cwd, nil)
            if cwd == nil, let source { start = try folder(of: source) }
            return SessionOpened(id: try newSpace(folder: start.folder, name: label), fallback: start.fallback)
        case let .worktreeSpace(checkout, _):
            // Each checkout has one Space, as with Herdr's `worktree.open`: the checkout's Space,
            // even one another window opened since this window's last snapshot, or else a
            // Space of wooloo's already open on that folder, which becomes the checkout's.
            let structure = try arrangement(on: connection()).structure
            if let open = Self.worktreeSpace(of: checkout, in: structure) { return SessionOpened(id: open) }
            if structure.spaces.contains(where: { Self.adoptable($0, checkout: checkout, in: structure) }) {
                if let existing = try mutate({ structure, _ in Self.claimWorktree(checkout, in: &structure) }) {
                    return SessionOpened(id: existing)
                }
            }
            // In the shared layout it is unnamed, as the app leaves it.
            let name = currentLayoutStore == .shared ? nil : (checkout as NSString).lastPathComponent
            return SessionOpened(id: try newSpace(folder: checkout, name: name, worktree: true))
        case let .tab(spaceID, cwd):
            let before = try arrangement(on: connection())
            try Self.requireReadableLayout(before)
            let mode = before.layoutStore
            guard let destination = before.structure.spaces.first(where: { $0.id == spaceID }) else {
                throw Self.closedTabDestination
            }
            let first = destination.tabs.first?.root.terminals.first
            // A folder chosen for the tab is used as given; the defaults skip folders that are gone.
            let start: (folder: String?, fallback: FolderFallback?) = cwd.map { ($0, nil) } ?? startingFolder([
                before.structure.worktrees[spaceID],
                before.terminals.first { $0.address == first }?.currentDirectory,
                destination.folder
            ])
            // Unfiled has a reusable ID. A loose tab that Core reconciliation made for
            // another window's unplaced shell cannot establish continuity of this Space.
            var originalMembers = Set(destination.tabs.flatMap(\.root.terminals))
            if spaceID == CoreStructure.unfiledID {
                let looseIDs = Set(destination.tabs.map(\.id))
                for terminal in before.terminals where (terminal.labels[CoreStructure.spaceLabel] == spaceID
                    || terminal.labels[HerdrAppStructure.spaceLabel] == spaceID)
                    && looseIDs.contains(CoreStructure.Tab.looseID(terminal.address)) {
                    originalMembers.remove(terminal.address)
                }
                guard !originalMembers.isEmpty else { throw Self.closedTabDestination }
            }
            let tabID = mode == .shared ? HerdrAppStructure.newTabID() : CoreStructure.newID()
            let address = try run(in: spaceID, tab: tabID, cwd: start.folder, layoutStore: mode)
            try placing(address) { try mutate { structure, _ -> Void in
                // Recheck the original membership on every document-write retry.
                guard let index = structure.spaces.firstIndex(where: { $0.id == spaceID }),
                      spaceID != CoreStructure.unfiledID || structure.spaces[index].tabs.contains(where: {
                          !originalMembers.isDisjoint(with: $0.root.terminals)
                      }) else {
                    try kill([address])
                    throw Self.closedTabDestination
                }
                structure.remove(address)
                structure.spaces[index].tabs.append(.init(id: tabID, name: nil, root: .terminal(address)))
            } }
            return SessionOpened(id: tabID, fallback: start.fallback)
        }
    }

    /// The Space of a Git worktree checkout, if one is recorded.
    static func worktreeSpace(of checkout: String, in structure: CoreStructure) -> String? {
        structure.spaces.first { structure.worktrees[$0.id] == checkout }?.id
    }

    /// Whether `space` may become `checkout`'s Space: one of wooloo's own, open on that folder,
    /// with no checkout recorded. The app's Spaces stay the app's, and Unfiled is no folder's.
    static func adoptable(_ space: CoreStructure.Space, checkout: String, in structure: CoreStructure) -> Bool {
        space.folder == checkout && structure.worktrees[space.id] == nil
            && !structure.foreignWorktrees.contains(space.id) && space.id != CoreStructure.unfiledID && !space.id.hasPrefix(HerdrAppStructure.idPrefix)
    }

    /// Check again inside every document write. A different window can open a plain Space
    /// on the checkout while terminal.run is starting our shell or while doc.set is retrying.
    private static func claimWorktree(_ checkout: String, in structure: inout CoreStructure) -> String? {
        if let open = worktreeSpace(of: checkout, in: structure) { return open }
        guard let space = structure.spaces.first(where: { adoptable($0, checkout: checkout, in: structure) })
        else { return nil }
        structure.worktrees[space.id] = checkout
        return space.id
    }

    /// What an automatic Space is called where its terminals can't be read.
    private static func fallbackName(for folder: String?) -> String {
        folder.map { ($0 as NSString).lastPathComponent } ?? "Space"
    }

    /// Starts a Space with one shell. For a worktree, a Space another window recorded for the
    /// checkout while this shell started wins, also on a retried write, and the shell is closed.
    private func newSpace(folder: String?, name: String?, worktree: Bool = false) throws -> String {
        let mode = currentLayoutStore
        if mode == .shared { try Self.requireReadableLayout(arrangement(on: connection())) }
        let spaceID = mode == .shared ? HerdrAppStructure.newSpaceID() : CoreStructure.newID()
        let tabID = mode == .shared ? HerdrAppStructure.newTabID() : CoreStructure.newID()
        let address = try run(in: spaceID, tab: tabID, cwd: folder, layoutStore: mode)
        let fallback = Self.fallbackName(for: folder)
        return try placing(address) {
            let placed = try mutate { structure, _ -> String in
                structure.remove(address)
                structure.removeEmptySpaces()
                if worktree, let folder, let open = Self.claimWorktree(folder, in: &structure) { return open }
                structure.spaces.append(.init(id: spaceID, name: name ?? fallback, folder: folder,
                                              automaticName: name == nil,
                                              tabs: [.init(id: tabID, name: nil, root: .terminal(address))]))
                if worktree, let folder { structure.worktrees[spaceID] = folder }
                return spaceID
            }
            // The Space is open either way; a shell that failed to close shows in Unfiled.
            if placed != spaceID { _ = try? kill([address]) }
            return placed
        }
    }

    func moveSpace(_ spaceID: String, beside anchorID: String, after: Bool,
                   checkpoint: @Sendable () throws -> Void) throws {
        try checkpoint()
        try mutate { structure, _ in
            guard let from = structure.spaces.firstIndex(where: { $0.id == spaceID }),
                  let anchor = structure.spaces.firstIndex(where: { $0.id == anchorID }) else { return }
            let gap = anchor + (after ? 1 : 0)
            guard gap != from, gap != from + 1 else { return }
            let space = structure.spaces.remove(at: from)
            structure.spaces.insert(space, at: gap > from ? gap - 1 : gap)
        }
    }

    func moveTab(_ tabID: String, toSpace spaceID: String?, lastTabWasChecked: Bool,
                 checkpoint: @Sendable () throws -> Void) throws -> WoolooPane {
        try checkpoint()
        return try mutateWithMode { structure, current -> WoolooPane in
            let terminals = current.terminals, mode = current.layoutStore
            guard let (s, t) = structure.tab(tabID) else { throw SessionMoveError(message: "The source tab disappeared.") }
            if structure.spaces[s].tabs.count == 1, !lastTabWasChecked {
                throw SessionMoveError(message: "The source Space changed. Try the drag again.")
            }
            let source = structure.spaces[s]
            var tab = structure.spaces[s].tabs.remove(at: t)
            // Unfiled is not in the app's document: a tab going in leaves its id with whatever
            // stays behind there, and a loose one coming out takes an id like the app's.
            if mode == .shared, (source.id == CoreStructure.unfiledID) != (spaceID == CoreStructure.unfiledID),
               spaceID == CoreStructure.unfiledID
                || tab.root.terminals.contains(where: { tab.id == CoreStructure.Tab.looseID($0) }) {
                tab.id = HerdrAppStructure.newTabID()
            }
            tab.explicitlyFiled = true
            let destination: String
            if let spaceID {
                guard let index = structure.spaces.firstIndex(where: { $0.id == spaceID }) else {
                    throw SessionMoveError(message: "The destination Space disappeared.")
                }
                structure.spaces[index].tabs.append(tab)
                destination = spaceID
            } else {
                destination = mode == .shared ? HerdrAppStructure.newSpaceID() : CoreStructure.newID()
                if mode == .shared {
                    // Unnamed, as the app leaves a tab dragged out to a Space of its own.
                    structure.spaces.append(.init(id: destination, name: Self.fallbackName(for: source.folder),
                                                  folder: source.folder, automaticName: true, tabs: [tab]))
                } else {
                    let first = tab.root.terminals.first.flatMap { address in terminals.first { $0.address == address } }
                    let name = tab.name ?? first.map { Self.givenName(of: $0) ?? CoreProgram($0).name } ?? source.name
                    structure.spaces.append(.init(id: destination, name: name, folder: source.folder, tabs: [tab]))
                }
                // A worktree Space's only tab takes the checkout to its new Space.
                if source.tabs.count == 1, let checkout = structure.worktrees.removeValue(forKey: source.id) {
                    structure.worktrees[destination] = checkout
                }
            }
            structure.removeEmptySpaces()
            let pane = tab.root.terminals.first ?? ""
            return WoolooPane(id: pane, spaceID: destination, tabID: tab.id,
                              cwd: terminals.first { $0.address == pane }?.currentDirectory, state: nil)
        }.result
    }

    func movePane(_ paneID: String, to destination: PaneDestination,
                  checkpoint: @Sendable () throws -> Void) throws {
        try checkpoint()
        try mutateWithMode { structure, current in
            let mode = current.layoutStore
            guard let (s, t) = structure.tab(of: paneID) else { return }
            let remaining = structure.spaces[s].tabs[t].root.filtered { $0 != paneID }
            switch destination {
            case .newTab:
                guard let remaining else { return }
                structure.spaces[s].tabs[t].root = remaining
                let tabID = mode == .shared ? HerdrAppStructure.newTabID() : CoreStructure.newID()
                structure.spaces[s].tabs.insert(.init(id: tabID, name: nil, root: .terminal(paneID)), at: t + 1)
            case let .beside(target, _, split, swapAfter, _):
                if let remaining { structure.spaces[s].tabs[t].root = remaining } else { structure.spaces[s].tabs.remove(at: t) }
                guard let (ts, tt) = structure.tab(of: target) else { return }
                structure.spaces[ts].tabs[tt].root = structure.spaces[ts].tabs[tt].root
                    .splitting(target, with: paneID, direction: split == "down" ? .down : .right, newFirst: swapAfter)
                structure.removeEmptySpaces()
            }
        }
    }

    /// Records a split's new ratio, once a drag ends.
    func setSplitRatio(tabID: String, path: [Bool], ratio: Double) throws {
        try mutate { structure, _ in
            guard let (s, t) = structure.tab(tabID) else { return }
            structure.spaces[s].tabs[t].root = structure.spaces[s].tabs[t].root.settingRatio(ratio, at: path[...])
        }
    }

}

/// Follows a core on a connection of its own: an unfiltered `events.subscribe`, then a fresh
/// terminal list after each change. A heartbeat arrives every 15 s when nothing changes, so
/// 45 s of silence means the connection is gone even if the transport has not noticed.
final class CoreSessionWatcher: SessionWatcher, @unchecked Sendable {
    static let silenceLimit: TimeInterval = 45

    private let backend: CoreSessionBackend
    private let lock = NSLock()
    private var connection: CoreConnection?
    private var cancelled = false

    init(backend: CoreSessionBackend) { self.backend = backend }

    func run(onChange: @escaping @Sendable (HerdrSnapshot, UInt64) -> Void) throws {
        let connection = try backend.connect()
        let proceed = lock.withLock { () -> Bool in
            self.connection = connection
            return !cancelled
        }
        guard proceed else { connection.close(); return }
        defer { connection.close() }
        let changes = DispatchSemaphore(value: 0)
        let pending = PendingFlag()
        let subscriptionClosed = PendingFlag()
        let subscribed = try connection.call("events.subscribe", [:], as: CoreSubscribeResult.self)
        if let channel = subscribed.channel {
            var lines = CoreEventLines()
            connection.route(channel: channel, onData: { data in
                // Heartbeats need nothing; terminal and document events need a fresh arrangement.
                // A `size` alone changes nothing the snapshot shows.
                if lines.append(data).contains(where: { $0.type != nil && $0.type != "size" }) {
                    pending.set()
                }
                changes.signal()
            }, onClose: { subscriptionClosed.set(); changes.signal() })
        }
        _ = subscribed
        var drawnFolders = backend.folders.version()
        try autoreleasepool {
            let initialOrder = HerdrSnapshotOrder.next()
            let initial = try backend.snapshot(on: connection)
            backend.useObservedConnection(connection)
            onChange(initial, initialOrder)
        }
        while true {
            _ = changes.wait(timeout: .now() + 5)
            if lock.withLock({ cancelled }) { return }
            if subscriptionClosed.take() || connection.isClosed { throw CoreProtocolError.closed }
            if Date().timeIntervalSince(connection.lastActivity) > Self.silenceLimit {
                throw CoreProtocolError.timedOut("events.subscribe")
            }
            // A folder answered late changes a name without any event.
            let answeredFolders = backend.folders.version()
            if pending.take() || answeredFolders != drawnFolders {
                drawnFolders = answeredFolders
                try autoreleasepool {
                    let order = HerdrSnapshotOrder.next()
                    onChange(try backend.snapshot(on: connection), order)
                }
            }
        }
    }

    func cancel() {
        let connection = lock.withLock { () -> CoreConnection? in
            cancelled = true
            return self.connection
        }
        connection?.close()
    }
}

private final class PendingFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    func take() -> Bool { lock.withLock { defer { value = false }; return value } }
}
