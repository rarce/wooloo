import Foundation

// wooloo's Spaces, tabs and splits for a herdr-core session (docs/proposals/herdr-core-backend.md,
// §5 and decision D2). Core keeps terminals, not layout, so wooloo keeps its arrangement in a
// document of its own in the core, `wooloo`, written only with compare-and-set on its version.
// In shared mode the arrangement is the Herdr app's `herdr-app` document, and `wooloo-shared`
// keeps what is wooloo's alone, such as how it arranges Unfiled.
// The terminals Core reports are the truth for what exists; the document is the truth for how
// it is arranged; the `wooloo.space` label is a hint for terminals no tab holds.

enum CoreLayoutStore: String, CaseIterable, Identifiable, Sendable {
    /// Shares Spaces, tabs and splits with the official Herdr app via the `herdr-app` document.
    case shared = "herdr-app"
    /// Keeps wooloo's arrangement in a private `wooloo` document and reads `herdr-app` read-only.
    case wooloo = "wooloo"

    var id: Self { self }
}

struct CoreStructure: Equatable, Sendable {
    static let documentName = "wooloo"
    static let sharedMetadataDocumentName = "wooloo-shared"
    static let schema = 1
    static let spaceLabel = "wooloo.space"
    static let unfiledID = "unfiled"

    enum Direction: String, Codable, Sendable {
        /// Side by side: the second pane is right of the first.
        case right
        /// Stacked: the second pane is below the first.
        case down
    }

    indirect enum Node: Equatable, Sendable {
        case terminal(String)
        case split(Direction, ratio: Double, first: Node, second: Node)

        var terminals: [String] {
            switch self {
            case .terminal(let address): return [address]
            case let .split(_, _, first, second): return first.terminals + second.terminals
            }
        }

        /// This tree without terminals `keep` rejects; a split left with one side becomes that side.
        func filtered(_ keep: (String) -> Bool) -> Node? {
            switch self {
            case .terminal(let address): return keep(address) ? self : nil
            case let .split(direction, ratio, first, second):
                switch (first.filtered(keep), second.filtered(keep)) {
                case let (a?, b?): return .split(direction, ratio: ratio, first: a, second: b)
                case let (a?, nil): return a
                case let (nil, b?): return b
                case (nil, nil): return nil
                }
            }
        }

        /// Splits `target` in two, putting `new` on its `direction` side (right or below).
        func splitting(_ target: String, with new: String, direction: Direction, newFirst: Bool = false) -> Node {
            switch self {
            case .terminal(let address):
                guard address == target else { return self }
                return newFirst
                    ? .split(direction, ratio: 0.5, first: .terminal(new), second: self)
                    : .split(direction, ratio: 0.5, first: self, second: .terminal(new))
            case let .split(d, ratio, first, second):
                return .split(d, ratio: ratio, first: first.splitting(target, with: new, direction: direction, newFirst: newFirst),
                              second: second.splitting(target, with: new, direction: direction, newFirst: newFirst))
            }
        }

        /// This tree with the split at `path` (false: first side, true: second) set to `ratio`.
        func settingRatio(_ ratio: Double, at path: ArraySlice<Bool>) -> Node {
            guard case let .split(direction, current, first, second) = self else { return self }
            guard let step = path.first else {
                return .split(direction, ratio: min(max(ratio, 0.05), 0.95), first: first, second: second)
            }
            let rest = path.dropFirst()
            return step
                ? .split(direction, ratio: current, first: first, second: second.settingRatio(ratio, at: rest))
                : .split(direction, ratio: current, first: first.settingRatio(ratio, at: rest), second: second)
        }

        func swapping(_ a: String, _ b: String) -> Node {
            switch self {
            case .terminal(let address): return .terminal(address == a ? b : address == b ? a : address)
            case let .split(d, ratio, first, second):
                return .split(d, ratio: ratio, first: first.swapping(a, b), second: second.swapping(a, b))
            }
        }
    }

    struct Tab: Equatable, Sendable {
        var id: String
        var name: String?
        var root: Node
        var explicitlyFiled = false

        /// The id of the tab reconciliation makes for a terminal no tab holds.
        static func looseID(_ address: String) -> String { "tab-\(address)" }

        /// Whether this is such a tab, still as it was made.
        var isUntouchedLoose: Bool {
            guard case .terminal(let address) = root else { return false }
            return !explicitlyFiled && name == nil && id == Self.looseID(address)
        }
    }

    struct Space: Equatable, Sendable {
        var id: String
        var name: String
        var folder: String?
        var automaticName = false
        var tabs: [Tab]
    }

    var spaces: [Space] = []
    /// Persisted before the engine creates any terminals. Scoped by this core document.
    var crewSpaces: [String: String] = [:]
    /// The Git checkout of each worktree Space, by Space id. It is a top-level field of the
    /// document, not one of the Space's, because builds before it rewrite every Space from the
    /// fields they know but keep top-level fields; entries for Spaces that are gone are dropped.
    var worktrees: [String: String] = [:]
    /// Spaces whose `worktrees` entry this build cannot read, such as a later build's richer
    /// value. They count as having a checkout, and their entries are written back unchanged.
    var foreignWorktrees: Set<String> = []

    var terminals: Set<String> { Set(spaces.flatMap { $0.tabs.flatMap(\.root.terminals) }) }

    func space(of terminal: String) -> Int? { spaces.firstIndex { $0.tabs.contains { $0.root.terminals.contains(terminal) } } }
    func tab(of terminal: String) -> (space: Int, tab: Int)? {
        for (s, space) in spaces.enumerated() {
            if let t = space.tabs.firstIndex(where: { $0.root.terminals.contains(terminal) }) { return (s, t) }
        }
        return nil
    }
    func tab(_ id: String) -> (space: Int, tab: Int)? {
        for (s, space) in spaces.enumerated() {
            if let t = space.tabs.firstIndex(where: { $0.id == id }) { return (s, t) }
        }
        return nil
    }

    static func newID() -> String { UUID().uuidString.lowercased() }

    /// Takes `terminal` out of every tab, closing a tab left empty.
    mutating func remove(_ terminal: String) {
        for index in spaces.indices {
            spaces[index].tabs = spaces[index].tabs.compactMap { tab in
                guard tab.root.terminals.contains(terminal) else { return tab }
                guard let root = tab.root.filtered({ $0 != terminal }) else { return nil }
                var tab = tab
                tab.root = root
                return tab
            }
        }
    }

    // MARK: Reconciliation

    /// The arrangement of `terminals` (live, on this core): document entries whose terminal is
    /// gone are dropped. Live terminals no wooloo tab holds go, in this order, where the
    /// official app's `herdr-app` document places them, to the Space their `wooloo.space` or
    /// the app's `herdr.space` label names, or to an Unfiled Space at the end.
    func reconciled(with terminals: [CoreTerminal], app: Any? = nil) -> CoreStructure {
        let live = terminals.filter { $0.state == "live" && !$0.address.contains("/") }
        let alive = Set(live.map(\.address))
        let filedBefore = self.terminals
        var incomingCrew: [String: String] = [:]
        for terminal in live where !filedBefore.contains(terminal.address) {
            if terminal.labels["crew.core"] != nil, let crew = terminal.crewID,
               let owner = crewSpaces[crew] {
                incomingCrew[terminal.address] = owner
            }
        }
        let receivingSpaces = Set(incomingCrew.values)
        var result = CoreStructure()
        for space in spaces {
            var kept = space
            kept.tabs = space.tabs.compactMap { tab in
                tab.root.filtered(alive.contains).map { Tab(id: tab.id, name: tab.name, root: $0, explicitlyFiled: tab.explicitlyFiled) }
            }
            // Cleanup can save an empty Unfiled while the first Crew terminal is starting.
            let pendingUnfiled = space.id == Self.unfiledID && space.tabs.isEmpty && crewSpaces.values.contains(space.id)
            if !kept.tabs.isEmpty || receivingSpaces.contains(space.id) || pendingUnfiled {
                result.spaces.append(kept)
            }
        }
        let loose = alive.subtracting(result.terminals).subtracting(incomingCrew.keys)
        for space in HerdrAppStructure.spaces(in: app, live: loose, reveal: loose) {
            if let index = result.spaces.firstIndex(where: { $0.id == space.id }) {
                // A Space wooloo adopted earlier gets the app's newer tabs.
                let known = Set(result.spaces[index].tabs.map(\.id))
                result.spaces[index].tabs += space.tabs.filter { !known.contains($0.id) }
            } else {
                result.spaces.append(space)
            }
        }
        let filed = result.terminals
        for terminal in live where !filed.contains(terminal.address) {
            let wanted = incomingCrew[terminal.address] ?? terminal.labels[Self.spaceLabel]
                ?? terminal.labels[HerdrAppStructure.spaceLabel].map { HerdrAppStructure.idPrefix + $0 }
            let tab = Tab(id: Tab.looseID(terminal.address), name: nil, root: .terminal(terminal.address))
            if let wanted, let index = result.spaces.firstIndex(where: { $0.id == wanted }) {
                result.spaces[index].tabs.append(tab)
            } else if let index = result.spaces.firstIndex(where: { $0.id == Self.unfiledID }) {
                result.spaces[index].tabs.append(tab)
            } else {
                result.spaces.append(Space(id: Self.unfiledID, name: "Unfiled", folder: nil, tabs: [tab]))
            }
        }
        let survivingSpaces = Set(result.spaces.map(\.id))
        result.crewSpaces = crewSpaces.filter { survivingSpaces.contains($0.value) }
        result.worktrees = Self.pruned(worktrees, to: result.spaces)
        result.foreignWorktrees = foreignWorktrees.intersection(result.spaces.map(\.id))
        return result
    }

    /// Reconciles the shared `herdr-app` document and `wooloo-shared` metadata with `terminals`.
    /// Live terminals no tab holds are placed as the app places them: those its labels name are
    /// adopted (`HerdrAppStructure.adopting`), and `document` is the result, over which a write
    /// is made. The rest go to their claimed or `wooloo.space` Space, or to Unfiled. Terminals
    /// in `excluding` are being opened or closed by this client, so they are not placed; those
    /// in `notAdopting` are not adopted.
    static func reconciledShared(app: Any?, metadata: Any?, terminals: [CoreTerminal], excluding: Set<String> = [],
                                 notAdopting: Set<String> = [])
        -> (structure: CoreStructure, visibleAppSpaces: [Space], document: Any?, adopted: [String]) {
        let live = terminals.filter { $0.state == "live" && !$0.address.contains("/") }
        let alive = Set(live.map(\.address))
        var held = HerdrAppStructure.addresses(in: app)
        // An Unfiled an earlier wooloo wrote to the app's document is a Space there now.
        let own: (name: String?, tabs: [Tab]) = HerdrAppStructure.hasSpace(Self.unfiledID, in: app) ? (name: nil, tabs: []) : decodeUnfiled(metadata)
        let ownTabs = own.tabs.compactMap { tab -> Tab? in
            guard let root = tab.root.filtered({ alive.contains($0) && !held.contains($0) }) else { return nil }
            var tab = tab
            tab.root = root
            return tab
        }
        held.formUnion(ownTabs.flatMap(\.root.terminals))
        // A crew's claim follows it to the Space its oldest terminal says it is in, which is
        // where the helper puts new roles. `herdr.space` decides; the stored claim is what
        // holds while it names no Space of the app.
        var claims = decodeSharedMetadata(metadata, validSpaceIDs: nil).crewSpaces
        for crew in claims.keys {
            let oldest = live.filter {
                $0.labels["crew.core"] != nil && $0.crewID == crew && $0.labels["herdr.space"]?.isEmpty == false
            }.min { ($0.createdMs ?? .max) < ($1.createdMs ?? .max) }
            if let space = oldest?.labels["herdr.space"], space != crew, HerdrAppStructure.hasSpace(space, in: app) {
                claims[crew] = space
            }
        }
        var incomingCrew: [String: String] = [:]
        for terminal in live where !held.contains(terminal.address) {
            if terminal.labels["crew.core"] != nil, let crew = terminal.crewID,
               let owner = claims[crew] {
                incomingCrew[terminal.address] = owner
            }
        }
        let adoption = HerdrAppStructure.adopting(
            app, terminals: terminals, excluding: excluding.union(held).union(incomingCrew.keys).union(notAdopting))
        held.formUnion(adoption.adopted)
        let agents = Set(live.filter { CoreSessionBackend.effectiveStatus(of: $0) != nil }.map(\.address))
        let appSpaces = HerdrAppStructure.spaces(in: adoption.document, live: alive, idPrefix: "", reveal: agents)

        var result = CoreStructure()
        result.spaces = appSpaces
        let rawAppSpaces = (adoption.document as? [String: Any])?["spaces"] as? [Any] ?? []
        for owner in Set(incomingCrew.values) where !result.spaces.contains(where: { $0.id == owner }) {
            guard owner != Self.unfiledID,
                  let spaceObj = rawAppSpaces.lazy.compactMap({ $0 as? [String: Any] })
                      .first(where: { ($0["id"] as? String) == owner }) else { continue }
            let info = HerdrAppStructure.spaceMetadata(in: spaceObj)
            result.spaces.append(Space(id: owner, name: info.name, folder: info.folder,
                                       automaticName: info.automaticName, tabs: []))
        }
        func unfiled() -> Int {
            if let index = result.spaces.firstIndex(where: { $0.id == Self.unfiledID }) { return index }
            result.spaces.append(Space(id: Self.unfiledID, name: own.name ?? "Unfiled", folder: nil, tabs: []))
            return result.spaces.count - 1
        }
        if !ownTabs.isEmpty {
            let index = unfiled()
            result.spaces[index].tabs += ownTabs
        }
        if claims.values.contains(Self.unfiledID) { _ = unfiled() }

        for terminal in live where !held.contains(terminal.address) && !excluding.contains(terminal.address) {
            let wanted = incomingCrew[terminal.address] ?? terminal.labels[Self.spaceLabel]
            let tab = Tab(id: Tab.looseID(terminal.address), name: nil, root: .terminal(terminal.address))
            let index = wanted.flatMap { id in result.spaces.firstIndex { $0.id == id } } ?? unfiled()
            result.spaces[index].tabs.append(tab)
        }

        let survivingSpaces = Set(result.spaces.map(\.id))
        let decodedMeta = decodeSharedMetadata(metadata, validSpaceIDs: survivingSpaces)
        result.crewSpaces = claims.filter { survivingSpaces.contains($0.value) }
        result.worktrees = decodedMeta.worktrees
        result.foreignWorktrees = decodedMeta.foreignWorktrees
        return (result, appSpaces, adoption.document, adoption.adopted)
    }

    /// The worktree entries whose Space is in `spaces`.
    static func pruned(_ worktrees: [String: String], to spaces: [Space]) -> [String: String] {
        let ids = Set(spaces.map(\.id))
        return worktrees.filter { ids.contains($0.key) }
    }

    /// What a message calls a Space: its stored name, else its folder's name, else "another Space".
    func label(ofSpace id: String) -> String {
        guard let space = spaces.first(where: { $0.id == id }) else { return "another Space" }
        if !space.name.isEmpty { return space.name }
        if let folder = space.folder, !folder.isEmpty { return (folder as NSString).lastPathComponent }
        return "another Space"
    }

    /// Claim once under document CAS. Only untouched, automatically generated tabs, in Unfiled
    /// or in the Space adopted under the crew's own id, are candidates for transfer. Existing splits, renamed tabs and user moves win.
    mutating func claimCrew(_ crew: String, in space: String, terminals: [CoreTerminal]) throws {
        guard spaces.contains(where: { $0.id == space }) else {
            throw WorkspaceFileError.message("The selected Space has closed.")
        }
        if let owner = crewSpaces[crew] {
            guard owner == space else {
                throw WorkspaceFileError.message("This crew runs in Space “\(label(ofSpace: owner))”. Start it from there.")
            }
            return
        }
        crewSpaces[crew] = space
        let members = Set(terminals.filter {
            $0.crewID == crew && $0.labels["crew.core"] != nil
        }.map(\.address))
        var moved = false
        for sourceID in [Self.unfiledID, crew] where sourceID != space {
            guard let source = spaces.firstIndex(where: { $0.id == sourceID }) else { continue }
            let transfer = spaces[source].tabs.filter { tab in
                guard case .terminal(let address) = tab.root else { return false }
                return !tab.explicitlyFiled && members.contains(address) && tab.name == nil
                    && (sourceID == crew || tab.id == Tab.looseID(address))
            }
            let ids = Set(transfer.map(\.id))
            spaces[source].tabs.removeAll { ids.contains($0.id) }
            if let destination = spaces.firstIndex(where: { $0.id == space }) {
                spaces[destination].tabs.append(contentsOf: transfer)
            }
            moved = moved || !transfer.isEmpty
        }
        if moved { removeEmptySpaces() }
    }

    mutating func removeEmptySpaces() {
        let keepUnfiled = crewSpaces.values.contains(Self.unfiledID)
        spaces.removeAll { $0.tabs.isEmpty && !($0.id == Self.unfiledID && keepUnfiled) }
    }

    // MARK: Document

    /// Decodes the `wooloo` document; nil for a missing document, another schema or a broken
    /// one. Every field is checked, since any program in the core may write documents.
    static func decode(_ value: Any?) -> CoreStructure? {
        guard let object = value as? [String: Any], object["schema"] as? Int == schema,
              let spaces = object["spaces"] as? [[String: Any]] else { return nil }
        var result = CoreStructure()
        for space in spaces.prefix(500) {
            guard let id = space["id"] as? String, !id.isEmpty, id.count <= 128,
                  let name = (space["name"] as? String).map({ String($0.prefix(512)) }),
                  let tabs = space["tabs"] as? [[String: Any]] else { continue }
            let folder = (space["folder"] as? String).flatMap { $0.hasPrefix("/") && $0.count <= 4096 ? $0 : nil }
            let decodedTabs = tabs.prefix(500).compactMap(decodeTab)
            // Older documents stored generated names and user labels in the same field.
            let automatic = space["automaticName"] as? Bool ?? false
            result.spaces.append(Space(id: id, name: name, folder: folder, automaticName: automatic, tabs: decodedTabs))
        }
        // Only entries of decoded Spaces count, so there are at most as many as Spaces.
        let metadata = decodeSharedMetadata(object, validSpaceIDs: Set(result.spaces.map(\.id)))
        result.crewSpaces = metadata.crewSpaces
        result.worktrees = metadata.worktrees
        result.foreignWorktrees = metadata.foreignWorktrees
        return result
    }

    static func decodeSharedMetadata(_ value: Any?, validSpaceIDs: Set<String>?)
        -> (worktrees: [String: String], foreignWorktrees: Set<String>, crewSpaces: [String: String]) {
        guard let object = value as? [String: Any], object["schema"] as? Int == schema else {
            return ([:], [], [:])
        }
        var crewSpaces: [String: String] = [:]
        for (crew, owner) in object["crewSpaces"] as? [String: String] ?? [:] {
            guard !crew.isEmpty, crew.count <= 128, !owner.isEmpty, owner.count <= 128,
                  validSpaceIDs?.contains(owner) ?? true else { continue }
            crewSpaces[crew] = owner
        }
        var worktrees: [String: String] = [:]
        var foreignWorktrees: Set<String> = []
        for (id, raw) in object["worktrees"] as? [String: Any] ?? [:] where validSpaceIDs?.contains(id) ?? true {
            guard let path = raw as? String else { foreignWorktrees.insert(id); continue }
            guard path.hasPrefix("/"), path.count <= 4096 else { continue }
            worktrees[id] = path
        }
        return (worktrees, foreignWorktrees, crewSpaces)
    }

    private static func decodeTab(_ tab: [String: Any]) -> Tab? {
        guard let id = tab["id"] as? String, !id.isEmpty, id.count <= 128,
              let root = node(tab["root"], depth: 0) else { return nil }
        return Tab(id: id, name: (tab["name"] as? String).flatMap { $0.count <= 512 ? $0 : nil }, root: root,
                   explicitlyFiled: tab["explicitlyFiled"] as? Bool ?? false)
    }

    private static func encode(_ tab: Tab) -> [String: Any] {
        var value: [String: Any] = ["id": tab.id, "root": encode(tab.root)]
        if tab.explicitlyFiled { value["explicitlyFiled"] = true }
        if let name = tab.name { value["name"] = name }
        return value
    }

    /// How wooloo arranges Unfiled in shared mode, kept in `wooloo-shared`.
    static func decodeUnfiled(_ metadata: Any?) -> (name: String?, tabs: [Tab]) {
        guard let object = metadata as? [String: Any], object["schema"] as? Int == schema,
              let unfiled = object["unfiled"] as? [String: Any] else { return (nil, []) }
        let name = (unfiled["name"] as? String).flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 }
        return (name, (unfiled["tabs"] as? [[String: Any]] ?? []).prefix(500).compactMap(decodeTab))
    }

    /// What `wooloo-shared` keeps of Unfiled; nil while nobody has named or arranged it.
    var storedUnfiled: [String: Any]? {
        guard let space = spaces.first(where: { $0.id == Self.unfiledID }) else { return nil }
        let renamed = space.name != "Unfiled"
        guard renamed || space.tabs.contains(where: { !$0.isUntouchedLoose }) else { return nil }
        var value: [String: Any] = ["tabs": space.tabs.map { Self.encode($0) }]
        if renamed { value["name"] = space.name }
        return value
    }

    private static func node(_ value: Any?, depth: Int) -> Node? {
        guard depth < 32, let object = value as? [String: Any] else { return nil }
        if let terminal = object["terminal"] as? String, !terminal.isEmpty, terminal.count <= 64 { return .terminal(terminal) }
        guard let raw = object["split"] as? String, let direction = Direction(rawValue: raw),
              let first = node(object["first"], depth: depth + 1),
              let second = node(object["second"], depth: depth + 1) else { return nil }
        let ratio = (object["ratio"] as? Double).map { min(max($0, 0.05), 0.95) } ?? 0.5
        return .split(direction, ratio: ratio, first: first, second: second)
    }

    /// Encodes `crewSpaces` and `worktrees`, keeping unknown fields of `previous` and richer
    /// `worktrees` entries of surviving Spaces.
    func encodedSharedMetadata(over previous: Any?) -> [String: Any] {
        var object = (previous as? [String: Any]) ?? [:]
        object["schema"] = Self.schema
        let ids = Set(spaces.map(\.id))
        let crew = crewSpaces.filter { ids.contains($0.value) }
        object["crewSpaces"] = crew.isEmpty ? nil : crew
        // Written every time, since `previous` may hold entries this arrangement dropped.
        // Entries of remaining Spaces that this build cannot read, such as a later build's
        // richer values, are kept as they are.
        var kept: [String: Any] = [:]
        let previousEntries = (previous as? [String: Any])?["worktrees"] as? [String: Any] ?? [:]
        for (id, value) in previousEntries where ids.contains(id) && !(value is String) { kept[id] = value }
        for (id, path) in Self.pruned(self.worktrees, to: spaces) { kept[id] = path }
        object["worktrees"] = kept.isEmpty ? nil : kept
        return object
    }

    /// The document to write, keeping top-level fields of `previous` this build does not know.
    func encoded(over previous: Any?) -> [String: Any] {
        var object = encodedSharedMetadata(over: previous)
        object["spaces"] = spaces.map { space -> [String: Any] in
            var value: [String: Any] = ["id": space.id, "name": space.name,
                                        "tabs": space.tabs.map { Self.encode($0) }]
            value["automaticName"] = space.automaticName
            if let folder = space.folder { value["folder"] = folder }
            return value
        }
        return object
    }

    private static func encode(_ node: Node) -> [String: Any] {
        switch node {
        case .terminal(let address): return ["terminal": address]
        case let .split(direction, ratio, first, second):
            return ["split": direction.rawValue, "ratio": ratio, "first": encode(first), "second": encode(second)]
        }
    }
}

/// Lays out a pane tree in a grid of cells, with a one-cell border between the two sides of
/// each split, as Herdr draws its panes.
enum CoreLayout {
    struct Split: Equatable, Sendable {
        let direction: CoreStructure.Direction
        /// The border's column (right) or row (down).
        let position: Int
        let area: HerdrRect
        let path: [Bool]
    }

    /// The tree a window shows: the zoomed pane alone, when it is in the tree.
    static func visible(_ root: CoreStructure.Node, zoomed: String?) -> CoreStructure.Node {
        guard let zoomed, root.terminals.contains(zoomed) else { return root }
        return .terminal(zoomed)
    }

    static func panes(_ node: CoreStructure.Node, in area: HerdrRect) -> [(terminal: String, rect: HerdrRect)] {
        layout(node, in: area, path: []).panes
    }

    static func splits(_ node: CoreStructure.Node, in area: HerdrRect) -> [Split] {
        layout(node, in: area, path: []).splits
    }

    private static func layout(_ node: CoreStructure.Node, in area: HerdrRect, path: [Bool])
        -> (panes: [(terminal: String, rect: HerdrRect)], splits: [Split]) {
        switch node {
        case .terminal(let address): return ([(address, area)], [])
        case let .split(direction, ratio, first, second):
            let along = direction == .right ? area.width : area.height
            guard along >= 3 else { return layout(first, in: area, path: path + [false]) }
            let firstSize = min(max(Int((Double(along - 1) * ratio).rounded()), 1), along - 2)
            let a: HerdrRect, b: HerdrRect, position: Int
            if direction == .right {
                a = HerdrRect(x: area.x, y: area.y, width: firstSize, height: area.height)
                position = area.x + firstSize
                b = HerdrRect(x: position + 1, y: area.y, width: area.width - firstSize - 1, height: area.height)
            } else {
                a = HerdrRect(x: area.x, y: area.y, width: area.width, height: firstSize)
                position = area.y + firstSize
                b = HerdrRect(x: area.x, y: position + 1, width: area.width, height: area.height - firstSize - 1)
            }
            let left = layout(first, in: a, path: path + [false])
            let right = layout(second, in: b, path: path + [true])
            return (left.panes + right.panes,
                    [Split(direction: direction, position: position, area: area, path: path)] + left.splits + right.splits)
        }
    }
}

/// A change wooloo will not make, because the `herdr-app` document could not take it without
/// losing something of the app's.
struct CoreLayoutRefusal: LocalizedError, Equatable {
    let errorDescription: String?

    static let unreadable = CoreLayoutRefusal(
        errorDescription: "This machine’s Space layout can’t be read, so wooloo won’t change it.")
    static let floating = CoreLayoutRefusal(
        errorDescription: "This pane floats over its tab in the Herdr app, so wooloo can’t split or resize it.")
    static let fixedSize = CoreLayoutRefusal(
        errorDescription: "The Herdr app gave this pane a fixed size, so wooloo can’t resize it.")
    static let keptSizes = CoreLayoutRefusal(
        errorDescription: "The Herdr app keeps this split’s sizes fixed.")
    static let unsupported = CoreLayoutRefusal(
        errorDescription: "wooloo can’t make this change without losing part of the Herdr app’s layout.")
    static let crewRole = CoreLayoutRefusal(
        errorDescription: "This Crew role keeps its Space, so it can’t go to Unfiled.")
    /// The same refusal, said before the drop, with the reason and what to do instead.
    static let codexRole = CoreLayoutRefusal(
        errorDescription: "A Codex role keeps its Space, because its hooks depend on it, so it can’t go to Unfiled. Drop it on another Space.")
    static let olderCrewRole = CoreLayoutRefusal(
        errorDescription: "This crew started before wooloo labelled its roles by crew, so it can’t go to Unfiled. Drop it on another Space, or close the crew’s terminals and start it again.")
    static let notClosable = CoreLayoutRefusal(
        errorDescription: "The Herdr app marks this pane as one that can’t be closed.")
}

extension CoreTerminal {
    /// The crew a role terminal belongs to: `crew.project`, or for one made before that label,
    /// the `herdr.space` named after the crew.
    var crewID: String? {
        labels["crew.project"].flatMap { $0.isEmpty ? nil : $0 } ?? labels["herdr.space"]
    }
}

/// The official app's Spaces and tabs, read from (and in shared mode written to) its `herdr-app`
/// document in the core (docs/proposals/herdr-core-backend.md, Phase 6). Unknown node kinds and
/// fields are skipped when reading and preserved on write, and only live terminals of this core
/// count when building wooloo's Spaces.
enum HerdrAppStructure {
    static let documentName = "herdr-app"
    /// Prefix of the ids of Spaces and tabs read from the app in wooloo-document mode.
    static let idPrefix = "app:"
    /// The app's terminal labels naming its Space and tab.
    static let spaceLabel = "herdr.space"
    static let tabLabel = "herdr.tab"

    static func newSpaceID() -> String { "sp" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
    static func newTabID() -> String { "tb" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
    static func newPaneID() -> String { "p" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
    static func newNodeID() -> String { "s" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    static func spaceMetadata(in space: [String: Any]) -> (name: String, folder: String?, automaticName: Bool) {
        let folder = (space["folder"] as? String).flatMap { $0.hasPrefix("/") && $0.count <= 4096 ? $0 : nil }
        let name = (space["name"] as? String).flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 }
        let fallback = folder.map { ($0 as NSString).lastPathComponent } ?? "Herdr"
        return (name ?? fallback, folder, name == nil)
    }

    /// Whether the document may be changed: none yet, or an object whose `spaces`, if it has
    /// them, are a list. The app does not write over what it cannot read, and neither does wooloo.
    static func isReadable(_ document: Any?) -> Bool {
        guard let document, !(document is NSNull) else { return true }
        guard let object = document as? [String: Any] else { return false }
        return object["spaces"].map { $0 is [Any] } ?? true
    }

    /// A tab's stored name as wooloo shows it; nil for an automatic one.
    private static func tabName(in tab: [String: Any]) -> String? {
        (tab["name"] as? String).flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 }
    }

    /// The document's Spaces with the `live` terminals in them. A pane the app hides is left
    /// out unless it holds one of `reveal`.
    static func spaces(in document: Any?, live: Set<String>, idPrefix: String = HerdrAppStructure.idPrefix,
                       reveal: Set<String> = []) -> [CoreStructure.Space] {
        guard let object = document as? [String: Any], let entries = object["spaces"] as? [Any] else { return [] }
        var used = Set<String>(), ids = Set<String>(), seenTabIDs = Set<String>(), result: [CoreStructure.Space] = []
        for case let space as [String: Any] in entries.prefix(500) {
            guard let rawID = space["id"] as? String, !rawID.isEmpty, rawID.count <= 128,
                  ids.insert(rawID).inserted, let rawTabs = space["tabs"] as? [Any] else { continue }
            let tabs = rawTabs.compactMap { $0 as? [String: Any] }
            let id = idPrefix + rawID
            let mapped = tabs.prefix(500).compactMap { tab -> CoreStructure.Tab? in
                guard let tabID = tab["id"] as? String, !tabID.isEmpty, tabID.count <= 128 else { return nil }
                let fullTabID = idPrefix.isEmpty ? tabID : (id + ":" + tabID)
                guard seenTabIDs.insert(fullTabID).inserted,
                      let root = node(tab["root"], live: live, reveal: reveal, used: &used, depth: 0) else { return nil }
                return CoreStructure.Tab(id: fullTabID, name: tabName(in: tab), root: root)
            }
            guard !mapped.isEmpty else { continue }
            let info = spaceMetadata(in: space)
            result.append(CoreStructure.Space(id: id, name: info.name, folder: info.folder,
                                              automaticName: info.automaticName, tabs: mapped))
        }
        return result
    }

    /// Drops untouched, unpersisted loose tabs (`tab-<addr>`) from non-`Unfiled` Spaces before
    /// writing `herdr-app`, so in-flight terminals started by another client or window are not
    /// written prematurely as standalone tabs. Claimed crew terminals are kept.
    static func leaveOutTransientLooseTabs(_ structure: inout CoreStructure,
                                           visibleBefore: [CoreStructure.Space],
                                           terminals: [CoreTerminal]) {
        let persistedTabs = Set(visibleBefore.flatMap { $0.tabs.map(\.id) })
        let survivingSpaces = Set(structure.spaces.map(\.id))
        let claimedCrewTerminals = Set(terminals.compactMap { terminal -> String? in
            guard terminal.labels["crew.core"] != nil,
                  let crew = terminal.crewID,
                  let owner = structure.crewSpaces[crew],
                  survivingSpaces.contains(owner) else { return nil }
            return terminal.address
        })
        for index in structure.spaces.indices where structure.spaces[index].id != CoreStructure.unfiledID {
            structure.spaces[index].tabs.removeAll { tab in
                guard case .terminal(let address) = tab.root else { return false }
                return !persistedTabs.contains(tab.id)
                    && !tab.explicitlyFiled
                    && tab.id == CoreStructure.Tab.looseID(address)
                    && tab.name == nil
                    && !claimedCrewTerminals.contains(address)
            }
        }
        // A Space the app already had and this change emptied stays: `encode` removes it unless
        // it holds tabs wooloo does not show.
        let crewOwners = Set(structure.crewSpaces.values)
        let shown = Set(visibleBefore.map(\.id))
        structure.spaces.removeAll {
            $0.tabs.isEmpty && $0.id != CoreStructure.unfiledID && !crewOwners.contains($0.id) && !shown.contains($0.id)
        }
    }

    /// Gives the loose tabs about to be written to the app's document ids like the app's own.
    /// Returns the new id of each.
    static func giveAppTabIDs(_ structure: inout CoreStructure,
                              visibleBefore: [CoreStructure.Space]) -> [String: String] {
        let stored = Set(visibleBefore.flatMap { $0.tabs.map(\.id) })
        var renamed: [String: String] = [:]
        for s in structure.spaces.indices where structure.spaces[s].id != CoreStructure.unfiledID {
            for t in structure.spaces[s].tabs.indices {
                let tab = structure.spaces[s].tabs[t]
                guard !stored.contains(tab.id),
                      tab.root.terminals.contains(where: { tab.id == CoreStructure.Tab.looseID($0) }) else { continue }
                let id = newTabID()
                renamed[tab.id] = id
                structure.spaces[s].tabs[t].id = id
            }
        }
        return renamed
    }

    /// The two documents a shared-mode write makes of `structure`: the app's, which never gets
    /// wooloo's Unfiled, and `wooloo-shared`, which keeps how Unfiled is arranged.
    static func documents(for structure: CoreStructure, over previous: Any?, visibleBefore: [CoreStructure.Space],
                          metadata: Any?, open: Set<String> = []) throws
        -> (app: [String: Any], metadata: [String: Any]) {
        var shared = structure
        var sharedMetadata = structure.encodedSharedMetadata(over: metadata)
        var elsewhere = Set<String>()
        if let index = shared.spaces.firstIndex(where: { $0.id == CoreStructure.unfiledID }) {
            if hasSpace(CoreStructure.unfiledID, in: previous) {
                // The app's already: what is there stays, and nothing loose is added.
                let stored = Set(visibleBefore.flatMap { $0.tabs.map(\.id) })
                shared.spaces[index].tabs.removeAll { $0.isUntouchedLoose && !stored.contains($0.id) }
                sharedMetadata["unfiled"] = nil
            } else {
                elsewhere = Set(shared.spaces.remove(at: index).tabs.flatMap(\.root.terminals))
                sharedMetadata["unfiled"] = structure.storedUnfiled.map { $0 as Any }
            }
        } else {
            sharedMetadata["unfiled"] = nil
        }
        let app = try encode(shared, over: previous, visibleBefore: visibleBefore, open: open, elsewhere: elsewhere)
        return (app, sharedMetadata)
    }

    /// Encodes `structure` into `herdr-app` format over `previous`, preserving unknown fields,
    /// untouched tab roots, stored names that did not change, and non-local/non-terminal entries
    /// from `previous`. Throws `CoreLayoutRefusal` rather than write over or drop what it cannot
    /// keep. `open` are the terminals that have not ended, whose panes stay even while wooloo
    /// does not show them; `elsewhere`, those wooloo has now put outside this document.
    static func encode(_ structure: CoreStructure, over previous: Any?, visibleBefore: [CoreStructure.Space],
                       open: Set<String> = [], elsewhere: Set<String> = []) throws -> [String: Any] {
        guard isReadable(previous) else { throw CoreLayoutRefusal.unreadable }
        var object = (previous as? [String: Any]) ?? [:]
        let previousSpaces = (object["spaces"] as? [Any]) ?? []
        var previousSpacesByID: [String: [String: Any]] = [:]
        var previousTabsByID: [String: [String: Any]] = [:]
        var paneBlocksByTerminal: [String: [String: Any]] = [:]

        for case let spaceObj as [String: Any] in previousSpaces {
            if let id = spaceObj["id"] as? String {
                previousSpacesByID[id] = spaceObj
            }
            for case let tabObj as [String: Any] in (spaceObj["tabs"] as? [Any] ?? []) {
                if let tabID = tabObj["id"] as? String {
                    previousTabsByID[tabID] = tabObj
                }
                collectPaneBlocks(in: tabObj["root"], into: &paneBlocksByTerminal)
            }
        }

        var visibleBeforeByID: [String: CoreStructure.Space] = [:]
        var visibleBeforeTabsByID: [String: CoreStructure.Tab] = [:]
        for space in visibleBefore {
            visibleBeforeByID[space.id] = space
            for tab in space.tabs {
                visibleBeforeTabsByID[tab.id] = tab
            }
        }

        let placed = structure.terminals.union(elsewhere)
        let placedTabs = Set(structure.spaces.flatMap { $0.tabs.map(\.id) })
        // A tab wooloo showed that is gone because its panes moved elsewhere keeps what wooloo
        // does not show, such as a mod pane. A closed tab goes whole, as in the app.
        func keepingLeftovers(_ tabs: [Any]) -> (tabs: [Any], kept: Set<String>) {
            var kept = Set<String>()
            let result = tabs.map { entry -> Any in
                guard var tab = entry as? [String: Any], let id = tab["id"] as? String, !placedTabs.contains(id),
                      let shown = visibleBeforeTabsByID[id], !placed.isDisjoint(with: shown.root.terminals),
                      let root = tab["root"] as? [String: Any] else { return entry }
                let gone = Set(terminals(in: root).filter {
                    shown.root.terminals.contains($0) || (!placed.contains($0) && !$0.contains("/") && !open.contains($0))
                })
                let rest = removing(gone, fromRoot: root, tabID: id)
                guard holdsContent(rest) else { return entry }
                tab["root"] = rest
                kept.insert(id)
                return tab
            }
            return (result, kept)
        }

        var encodedSpaces: [[String: Any]] = []
        for space in structure.spaces {
            var spaceObj = previousSpacesByID[space.id] ?? [:]
            spaceObj["id"] = space.id
            // Written only when it changed: a stored name wooloo reads as automatic, such as an
            // overlong one, stays as it is.
            let stored = previousSpacesByID[space.id].map { spaceMetadata(in: $0) }
            if stored.map({ $0.automaticName != space.automaticName || (!space.automaticName && $0.name != space.name) }) ?? true {
                spaceObj["name"] = space.automaticName ? "" : space.name
            }
            if let folder = space.folder {
                spaceObj["folder"] = folder
            }

            let prevTabs = (previousSpacesByID[space.id]?["tabs"] as? [Any]) ?? []
            let encodedTabs: [[String: Any]] = try space.tabs.map { tab in
                var tabObj = previousTabsByID[tab.id] ?? [:]
                tabObj["id"] = tab.id
                if previousTabsByID[tab.id].map({ tabName(in: $0) != tab.name }) ?? true {
                    tabObj["name"] = tab.name ?? ""
                }
                if let prevTab = previousTabsByID[tab.id],
                   let prevRoot = prevTab["root"],
                   let beforeTab = visibleBeforeTabsByID[tab.id],
                   beforeTab.root == tab.root {
                    tabObj["root"] = prevRoot
                } else if let prevRoot = previousTabsByID[tab.id]?["root"] as? [String: Any] {
                    if let beforeTab = visibleBeforeTabsByID[tab.id] {
                        tabObj["root"] = try editing(prevRoot, tabID: tab.id, from: beforeTab.root, to: tab.root,
                                                     placed: placed, open: open, paneBlocks: paneBlocksByTerminal)
                    } else {
                        guard !holdsContent(prevRoot) else { throw CoreLayoutRefusal.unsupported }
                        tabObj["root"] = encodeRoot(tab.root, tabID: tab.id, paneBlocks: paneBlocksByTerminal)
                    }
                } else {
                    tabObj["root"] = encodeRoot(tab.root, tabID: tab.id, paneBlocks: paneBlocksByTerminal)
                }
                return tabObj
            }
            let beforeTabs = visibleBeforeByID[space.id]?.tabs ?? []
            let leftovers = keepingLeftovers(prevTabs)
            let managedTabIDs = Set(beforeTabs.map(\.id)).union(space.tabs.map(\.id)).subtracting(leftovers.kept)
            let mergedTabs = mergePreservedSlots(previous: leftovers.tabs, encoded: encodedTabs, managedIDs: managedTabIDs)
            if mergedTabs.isEmpty && !structure.crewSpaces.values.contains(space.id) {
                continue
            }
            spaceObj["tabs"] = mergedTabs
            encodedSpaces.append(spaceObj)
        }

        // The same for a Space gone from the arrangement because its last panes moved elsewhere.
        var managedSpaceIDs = Set(visibleBefore.map(\.id)).union(structure.spaces.map(\.id))
        let remaining = Set(structure.spaces.map(\.id))
        let previousEntries = previousSpaces.map { entry -> Any in
            guard var space = entry as? [String: Any], let id = space["id"] as? String, !remaining.contains(id),
                  let shown = visibleBeforeByID[id],
                  !placed.isDisjoint(with: shown.tabs.flatMap(\.root.terminals)) else { return entry }
            let leftovers = keepingLeftovers(space["tabs"] as? [Any] ?? [])
            let gone = Set(shown.tabs.map(\.id)).subtracting(leftovers.kept)
            let tabs = leftovers.tabs.filter { (($0 as? [String: Any])?["id"] as? String).map { !gone.contains($0) } ?? true }
            guard !tabs.isEmpty else { return entry }
            space["tabs"] = tabs
            managedSpaceIDs.remove(id)
            return space
        }
        object["spaces"] = mergePreservedSlots(previous: previousEntries, encoded: encodedSpaces, managedIDs: managedSpaceIDs)
        return object
    }

    private static func mergePreservedSlots(previous: [Any], encoded: [[String: Any]], managedIDs: Set<String>) -> [Any] {
        var result: [Any] = []
        var next = 0
        for entry in previous {
            let entryID = (entry as? [String: Any])?["id"] as? String
            if let entryID, managedIDs.contains(entryID) {
                if next < encoded.count {
                    result.append(encoded[next])
                    next += 1
                }
            } else {
                result.append(entry)
            }
        }
        for item in encoded[next...] {
            result.append(item)
        }
        return result
    }

    /// The block of each terminal's pane, to put a moved pane back with everything it had. What
    /// floats over a block stays where it was.
    private static func collectPaneBlocks(in root: Any?, into result: inout [String: [String: Any]]) {
        guard let object = root as? [String: Any] else { return }
        if object["type"] as? String == "block", let terminal = address(of: object) {
            var block = object
            block["floating"] = nil
            result[terminal] = block
        }
        if let children = object["children"] as? [Any] {
            for child in children { collectPaneBlocks(in: child, into: &result) }
        }
        for case let float as [String: Any] in object["floating"] as? [Any] ?? [] {
            guard let terminal = address(of: float), result[terminal] == nil, let content = float["content"] else { continue }
            var block: [String: Any] = ["type": "block", "content": content]
            block["id"] = float["id"]
            result[terminal] = block
        }
    }

    /// A tab's root with no earlier one to keep.
    private static func encodeRoot(_ node: CoreStructure.Node, tabID: String,
                                   paneBlocks: [String: [String: Any]]) -> [String: Any] {
        switch node {
        case .terminal(let address):
            return ["id": tabID, "type": "row", "children": [encodeBlock(address, weight: nil, paneBlocks: paneBlocks)]]
        case let .split(direction, ratio, first, second):
            return ["id": tabID, "type": containerType(direction), "children": [
                encodeChild(first, weight: ratio, paneBlocks: paneBlocks),
                encodeChild(second, weight: 1.0 - ratio, paneBlocks: paneBlocks),
            ]]
        }
    }

    private static func encodeChild(_ node: CoreStructure.Node, weight: Double,
                                    paneBlocks: [String: [String: Any]]) -> [String: Any] {
        switch node {
        case .terminal(let address):
            return encodeBlock(address, weight: weight, paneBlocks: paneBlocks)
        case let .split(direction, ratio, first, second):
            return [
                "id": newNodeID(),
                "type": containerType(direction),
                "size": ["weight": weight],
                "children": [
                    encodeChild(first, weight: ratio, paneBlocks: paneBlocks),
                    encodeChild(second, weight: 1.0 - ratio, paneBlocks: paneBlocks),
                ],
            ]
        }
    }

    private static func encodeBlock(_ address: String, weight: Double?,
                                    paneBlocks: [String: [String: Any]]) -> [String: Any] {
        var block = paneBlocks[address] ?? [:]
        if (block["id"] as? String)?.isEmpty != false {
            block["id"] = newPaneID()
        }
        block["type"] = "block"
        var content = (block["content"] as? [String: Any]) ?? [:]
        content["terminal"] = address
        block["content"] = content
        if let weight {
            // A pane put in a new place takes its share there, as in the app.
            var size = (block["size"] as? [String: Any]) ?? [:]
            size["px"] = nil
            size["weight"] = weight
            block["size"] = size
        } else if var size = block["size"] as? [String: Any] {
            size.removeValue(forKey: "weight")
            block["size"] = size.isEmpty ? nil : size
        }
        return block
    }

    // MARK: Editing a tab's tree

    /// The app's tree for a tab wooloo showed as `before` and now arranges as `after`, made by
    /// editing `root` rather than rebuilding it, so that what wooloo does not model stays: mod
    /// panes, stacks, floating blocks, fixed sizes and unknown fields.
    private static func editing(_ root: [String: Any], tabID: String, from before: CoreStructure.Node,
                                to after: CoreStructure.Node, placed: Set<String>, open: Set<String>,
                                paneBlocks: [String: [String: Any]]) throws -> [String: Any] {
        let old = Set(before.terminals), new = Set(after.terminals)
        // At most one pane moves within its tab in one change: it ends up beside a single pane,
        // and without it both arrangements of the panes that stayed are the same.
        func rest(_ tree: CoreStructure.Node, without moved: String?) -> CoreStructure.Node? {
            tree.filtered { old.contains($0) && new.contains($0) && $0 != moved }
        }
        var moved: String?
        if !sameShape(rest(before, without: nil), rest(after, without: nil)) {
            moved = after.terminals.first {
                old.contains($0) && placement(of: $0, in: after) != nil
                    && sameShape(rest(before, without: $0), rest(after, without: $0))
            }
            guard moved != nil else { throw CoreLayoutRefusal.unsupported }
        }

        // Panes that left this tab, and panes of this core's terminals that have ended.
        let gone = Set(terminals(in: root).filter {
            $0 == moved || (!new.contains($0)
                && (old.contains($0) || (!placed.contains($0) && !$0.contains("/") && !open.contains($0))))
        })
        var result = removing(gone, fromRoot: root, tabID: tabID)

        var waiting: [String] = []
        for terminal in after.terminals where (!old.contains(terminal) || terminal == moved) && !waiting.contains(terminal) {
            waiting.append(terminal)
        }
        while !waiting.isEmpty {
            // A pane goes in beside one that is already there.
            guard let index = waiting.firstIndex(where: {
                placement(of: $0, in: after).map { !waiting.contains($0.sibling) } == true
            }), let place = placement(of: waiting[index], in: after) else { throw CoreLayoutRefusal.unsupported }
            let block = encodeBlock(waiting.remove(at: index), weight: place.newFirst ? place.ratio : 1 - place.ratio,
                                    paneBlocks: paneBlocks)
            result = try inserting(block, at: place, into: result, tabID: tabID)
        }

        if sameShape(before, after) {
            for change in ratioChanges(from: before, to: after) {
                result = try resizing(result, change)
            }
        }
        return result
    }

    private static func containerType(_ direction: CoreStructure.Direction) -> String {
        direction == .right ? "row" : "column"
    }

    private static func address(of node: Any) -> String? {
        ((node as? [String: Any])?["content"] as? [String: Any])?["terminal"] as? String
    }

    /// Every terminal with a pane in `node`, floating ones too.
    private static func terminals(in node: Any) -> [String] {
        guard let object = node as? [String: Any] else { return [] }
        var result: [String] = []
        if let own = address(of: object) { result.append(own) }
        for child in object["children"] as? [Any] ?? [] { result += terminals(in: child) }
        result += (object["floating"] as? [Any] ?? []).compactMap { address(of: $0) }
        return result
    }

    private static func hasFixedSize(_ node: [String: Any]) -> Bool {
        (node["size"] as? [String: Any])?["px"] != nil
    }

    /// A row or column with nothing of its own: only what places its children.
    private static func isPlain(_ node: [String: Any]) -> Bool {
        ["row", "column"].contains(node["type"] as? String ?? "")
            && Set(node.keys).isSubset(of: ["id", "type", "children", "size"])
    }

    /// Whether anything is left to show: a block, a floating one, or a node wooloo does not know.
    private static func holdsContent(_ node: [String: Any]) -> Bool {
        let type = node["type"] as? String
        if type == "block" || (node["floating"] as? [Any])?.isEmpty == false { return true }
        if let children = node["children"] as? [Any] {
            return children.contains { ($0 as? [String: Any]).map(holdsContent) ?? true }
        }
        return !["row", "column", "stack"].contains(type ?? "")
    }

    private static func removing(_ gone: Set<String>, fromRoot root: [String: Any], tabID: String) -> [String: Any] {
        guard root["type"] as? String == "block", address(of: root).map(gone.contains) == true else {
            return removing(gone, from: root)
        }
        var empty: [String: Any] = ["id": tabID, "type": "row", "children": [Any]()]
        empty["floating"] = removing(gone, from: root)["floating"]
        return empty
    }

    /// `value` with a removed pane's share added to its own; one of a fixed size takes none.
    private static func adding(_ share: Double, to value: Any) -> Any {
        guard share > 0, var node = value as? [String: Any], !hasFixedSize(node) else { return value }
        var size = node["size"] as? [String: Any] ?? [:]
        size["weight"] = weight(of: node) + share
        node["size"] = size
        return node
    }

    /// `node` without the panes of `gone`, and without the rows and columns that then hold
    /// nothing, or one child, unless they have something of their own. As in the app, a pane's
    /// share of a row or column goes to the child before it, or to the next one if it was first.
    private static func removing(_ gone: Set<String>, from node: [String: Any]) -> [String: Any] {
        var node = node
        var floating = node["floating"] as? [Any] ?? []
        let floats = floating.count
        floating.removeAll { address(of: $0).map(gone.contains) == true }
        var floatingChanged = floating.count != floats
        if let children = node["children"] as? [Any] {
            // A stack's children are its tabs: they stay what they are.
            let isStack = node["type"] as? String == "stack"
            let sharesSpace = ["row", "column"].contains(node["type"] as? String ?? "")
            var result: [Any] = []
            // The share of the first panes removed, until a child that stays takes it.
            var carried = 0.0
            for child in children {
                guard let object = child as? [String: Any] else {
                    result.append(child)
                    continue
                }
                let pruned = removing(gone, from: object)
                if object["type"] as? String == "block", address(of: object).map(gone.contains) == true {
                    // What floated over the pane now floats over its container.
                    let over = pruned["floating"] as? [Any] ?? []
                    floating += over
                    floatingChanged = floatingChanged || !over.isEmpty
                    if !sharesSpace || hasFixedSize(object) {
                        carried = 0
                    } else if let previous = result.indices.last {
                        result[previous] = adding(weight(of: object), to: result[previous])
                    } else {
                        carried += weight(of: object)
                    }
                    continue
                }
                if !isStack, isPlain(pruned), !(pruned as NSDictionary).isEqual(to: object),
                   let kids = pruned["children"] as? [Any] {
                    if kids.isEmpty { continue }
                    if kids.count == 1, var only = kids[0] as? [String: Any], !hasFixedSize(only) {
                        only["size"] = pruned["size"]
                        result.append(adding(carried, to: only))
                        carried = 0
                        continue
                    }
                }
                result.append(adding(carried, to: pruned))
                carried = 0
            }
            node["children"] = result
            let ids = result.map { ($0 as? [String: Any])?["id"] as? String }
            if isStack, let active = node["active"] as? String, !ids.contains(active),
               let index = children.firstIndex(where: { ($0 as? [String: Any])?["id"] as? String == active }),
               !ids.isEmpty {
                node["active"] = ids[min(index, ids.count - 1)]
            }
        }
        if floatingChanged { node["floating"] = floating.isEmpty ? nil : floating }
        return node
    }

    private struct Placement {
        let sibling: String
        let direction: CoreStructure.Direction
        /// The first side's share.
        let ratio: Double
        let newFirst: Bool
    }

    /// The split of `tree` that puts `terminal` beside a single other pane.
    private static func placement(of terminal: String, in tree: CoreStructure.Node) -> Placement? {
        guard case let .split(direction, ratio, first, second) = tree else { return nil }
        if first == .terminal(terminal), case .terminal(let sibling) = second {
            return Placement(sibling: sibling, direction: direction, ratio: ratio, newFirst: true)
        }
        if second == .terminal(terminal), case .terminal(let sibling) = first {
            return Placement(sibling: sibling, direction: direction, ratio: ratio, newFirst: false)
        }
        return placement(of: terminal, in: first) ?? placement(of: terminal, in: second)
    }

    /// Splits the sibling's pane: a row or column takes its place, and its size there.
    private static func inserting(_ block: [String: Any], at place: Placement, into root: [String: Any],
                                  tabID: String) throws -> [String: Any] {
        func pair(_ pane: [String: Any]) -> [Any] {
            var pane = pane
            pane["size"] = ["weight": place.newFirst ? 1 - place.ratio : place.ratio]
            return place.newFirst ? [block, pane] : [pane, block]
        }
        func split(_ node: [String: Any]) -> [String: Any]? {
            guard var children = node["children"] as? [Any] else { return nil }
            var node = node
            for (index, child) in children.enumerated() {
                guard let object = child as? [String: Any] else { continue }
                if object["type"] as? String == "block", address(of: object) == place.sibling {
                    // A row or column holding only this pane turns the new way itself.
                    if children.count == 1, ["row", "column"].contains(node["type"] as? String ?? ""),
                       !hasFixedSize(object) {
                        node["type"] = containerType(place.direction)
                        node["children"] = pair(object)
                    } else {
                        var container: [String: Any] = ["id": newNodeID(), "type": containerType(place.direction),
                                                        "children": pair(object)]
                        container["size"] = object["size"]
                        children[index] = container
                        node["children"] = children
                    }
                    return node
                }
                if let found = split(object) {
                    children[index] = found
                    node["children"] = children
                    return node
                }
            }
            return nil
        }
        if root["type"] as? String == "block", address(of: root) == place.sibling {
            var pane = root
            // The tab's id goes to the new root, so a root that was the pane itself takes another.
            if (pane["id"] as? String).map({ $0.isEmpty || $0 == tabID }) ?? true { pane["id"] = newPaneID() }
            return ["id": tabID, "type": containerType(place.direction), "children": pair(pane)]
        }
        if let result = split(root) { return result }
        throw terminals(in: root).contains(place.sibling) ? CoreLayoutRefusal.floating : CoreLayoutRefusal.unsupported
    }

    private struct RatioChange {
        let first: Set<String>
        let second: Set<String>
        let ratio: Double
    }

    private static func sameShape(_ a: CoreStructure.Node?, _ b: CoreStructure.Node?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (.terminal(x)?, .terminal(y)?): return x == y
        case let (.split(d, _, a1, a2)?, .split(e, _, b1, b2)?):
            return d == e && sameShape(a1, b1) && sameShape(a2, b2)
        default: return false
        }
    }

    private static func ratioChanges(from before: CoreStructure.Node, to after: CoreStructure.Node) -> [RatioChange] {
        guard case let .split(_, old, a1, a2) = before, case let .split(_, new, b1, b2) = after else { return [] }
        let own = old == new ? [] : [RatioChange(first: Set(b1.terminals), second: Set(b2.terminals), ratio: new)]
        return own + ratioChanges(from: a1, to: b1) + ratioChanges(from: a2, to: b2)
    }

    /// Shares the weight of the children on both sides of a divider in the new proportion. Other
    /// children, such as mod panes, keep theirs.
    private static func resizing(_ node: [String: Any], _ change: RatioChange) throws -> [String: Any] {
        var node = node
        var children = node["children"] as? [Any] ?? []
        let held = children.map { Set(terminals(in: $0)) }
        let all = change.first.union(change.second)
        if let index = held.firstIndex(where: { all.isSubset(of: $0) }), let child = children[index] as? [String: Any],
           child["type"] as? String != "block" {
            children[index] = try resizing(child, change)
            node["children"] = children
            return node
        }
        guard node["resizable"] as? Bool != false else { throw CoreLayoutRefusal.keptSizes }
        // A pane of either side that no child holds floats over this node.
        guard all.isSubset(of: held.reduce(into: Set<String>()) { $0.formUnion($1) }) else { throw CoreLayoutRefusal.floating }
        let sides = [change.first, change.second].map { side in held.indices.filter { !held[$0].isDisjoint(with: side) } }
        // A child holding some of each side has a pane floating over it.
        guard Set(sides[0]).isDisjoint(with: sides[1]) else { throw CoreLayoutRefusal.floating }
        let sized = (sides[0] + sides[1]).compactMap { children[$0] as? [String: Any] }
        guard !sized.contains(where: hasFixedSize) else { throw CoreLayoutRefusal.fixedSize }
        let total = sized.reduce(0) { $0 + weight(of: $1) }
        for (side, share) in zip(sides, [change.ratio, 1 - change.ratio]) {
            let sum = side.reduce(0) { $0 + weight(of: children[$1] as? [String: Any] ?? [:]) }
            for index in side {
                guard var child = children[index] as? [String: Any] else { continue }
                var size = child["size"] as? [String: Any] ?? [:]
                size["weight"] = total * share * (weight(of: child) / sum)
                child["size"] = size
                children[index] = child
            }
        }
        node["children"] = children
        return node
    }

    private static func weight(of node: [String: Any]) -> Double {
        ((node["size"] as? [String: Any])?["weight"] as? Double).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1
    }

    /// A node of the app's tree: a `block` holding a terminal, or a `row` (side by side) or
    /// `column` (stacked) of weighted children; floating terminals join their node's tab.
    private static func node(_ value: Any?, live: Set<String>, reveal: Set<String>, used: inout Set<String>,
                             depth: Int) -> CoreStructure.Node? {
        guard depth < 32, used.count < 4096, let object = value as? [String: Any], !isHidden(object, reveal: reveal)
        else { return nil }
        var parts: [CoreStructure.Node] = []
        if object["type"] as? String == "block" {
            if let terminal = (object["content"] as? [String: Any])?["terminal"] as? String,
               live.contains(terminal), used.insert(terminal).inserted {
                parts.append(.terminal(terminal))
            }
        } else if let children = object["children"] as? [Any] {
            var weighted: [(CoreStructure.Node, Double)] = []
            for case let child as [String: Any] in children.prefix(256) {
                guard let tree = node(child, live: live, reveal: reveal, used: &used, depth: depth + 1) else { continue }
                weighted.append((tree, weight(of: child)))
            }
            if let combined = combine(weighted[...], direction: object["type"] as? String == "column" ? .down : .right) {
                parts.append(combined)
            }
        }
        for case let float as [String: Any] in (object["floating"] as? [Any] ?? []).prefix(256)
        where !isHidden(float, reveal: reveal) {
            if let terminal = (float["content"] as? [String: Any])?["terminal"] as? String,
               live.contains(terminal), used.insert(terminal).inserted {
                parts.append(.terminal(terminal))
            }
        }
        guard var root = parts.first else { return nil }
        for next in parts.dropFirst() { root = .split(.right, ratio: 0.5, first: root, second: next) }
        return root
    }

    private static func isHidden(_ node: [String: Any], reveal: Set<String>) -> Bool {
        node["hidden"] as? Bool == true && reveal.isDisjoint(with: terminals(in: node))
    }

    // MARK: Pane titles

    /// The names people gave panes, by terminal: the block's `title`, set by the app's
    /// `pane.rename`.
    static func paneTitles(in document: Any?) -> [String: String] {
        var result: [String: String] = [:]
        func visit(_ value: Any) {
            guard let node = value as? [String: Any] else { return }
            if let terminal = address(of: node), let title = node["title"] as? String, !title.isEmpty, title.count <= 512 {
                result[terminal] = title
            }
            // Not `floating`: a float holds content, not a pane, and the app gives it no title.
            (node["children"] as? [Any])?.forEach(visit)
        }
        for tab in spaceEntries(in: document).flatMap({ tabEntries(of: $0) }) {
            if let root = tab["root"] { visit(root) }
        }
        return result
    }

    /// Names the pane holding `terminal` as the app does; an empty name removes the title.
    /// False when no pane of the document holds it; a float is not one.
    static func setPaneTitle(_ title: String, of terminal: String, in document: inout [String: Any]) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var found = false
        func titled(_ value: Any) -> Any {
            guard var node = value as? [String: Any] else { return value }
            if address(of: node) == terminal {
                node["title"] = title.isEmpty ? nil : title
                found = true
            }
            if let children = node["children"] as? [Any] { node["children"] = children.map(titled) }
            return node
        }
        guard let spaces = document["spaces"] as? [Any] else { return false }
        document["spaces"] = spaces.map { entry -> Any in
            guard var space = entry as? [String: Any], let tabs = space["tabs"] as? [Any] else { return entry }
            space["tabs"] = tabs.map { entry -> Any in
                guard var tab = entry as? [String: Any], let root = tab["root"] else { return entry }
                tab["root"] = titled(root)
                return tab
            }
            return space
        }
        return found
    }

    // MARK: Looking up the document

    private static func spaceEntries(in document: Any?) -> [[String: Any]] {
        ((document as? [String: Any])?["spaces"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    }

    private static func tabEntries(of space: [String: Any]) -> [[String: Any]] {
        (space["tabs"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
    }

    private static func terminals(ofTabs tabs: [[String: Any]]) -> Set<String> {
        Set(tabs.flatMap { tab in tab["root"].map { terminals(in: $0) } ?? [] })
    }

    /// Every terminal with a pane anywhere in the document, shown by wooloo or not.
    static func addresses(in document: Any?) -> Set<String> {
        terminals(ofTabs: spaceEntries(in: document).flatMap { tabEntries(of: $0) })
    }

    static func addresses(ofTab id: String, in document: Any?) -> Set<String> {
        terminals(ofTabs: spaceEntries(in: document).flatMap { tabEntries(of: $0) }.filter { $0["id"] as? String == id })
    }

    static func addresses(ofSpace id: String, in document: Any?) -> Set<String> {
        terminals(ofTabs: spaceEntries(in: document).filter { $0["id"] as? String == id }.flatMap { tabEntries(of: $0) })
    }

    static func hasSpace(_ id: String, in document: Any?) -> Bool {
        spaceEntries(in: document).contains { $0["id"] as? String == id }
    }

    /// Whether the app lets a person close the terminal's pane.
    static func isClosable(_ terminal: String, in document: Any?) -> Bool {
        func refuses(_ node: [String: Any]) -> Bool {
            if address(of: node) == terminal, node["closable"] as? Bool == false { return true }
            let below = (node["children"] as? [Any] ?? []) + (node["floating"] as? [Any] ?? [])
            return below.contains { ($0 as? [String: Any]).map(refuses) ?? false }
        }
        return !spaceEntries(in: document).flatMap { tabEntries(of: $0) }
            .contains { ($0["root"] as? [String: Any]).map(refuses) ?? false }
    }

    // MARK: Adopting labelled terminals

    /// `document` with the live terminals the app's labels place put where the app would put
    /// them (its `adopt_layout`): in the labelled Space, made if need be, and in the labelled
    /// tab, beside its last pane, or else in a new tab. Ids come from the terminal's address
    /// and terminals are taken in address order, so clients write the same document. The
    /// exception is a labelled tab id that is taken but cannot be split here, such as one with
    /// no pane: the new tab gets an `adopt:tb:` id, where the app would repeat the taken one.
    static func adopting(_ document: Any?, terminals records: [CoreTerminal],
                         excluding: Set<String> = []) -> (document: Any?, adopted: [String]) {
        guard isReadable(document) else { return (document, []) }
        func label(_ key: String, of terminal: CoreTerminal) -> String? {
            terminal.labels[key].flatMap { $0.isEmpty || $0.count > 128 ? nil : $0 }
        }
        var held = addresses(in: document)
        let loose = records.filter {
            $0.state == "live" && !$0.address.contains("/") && !excluding.contains($0.address)
        }.sorted { $0.address < $1.address }
        var object = document as? [String: Any] ?? [:]
        var spaces = object["spaces"] as? [Any] ?? []
        var adopted: [String] = []
        for terminal in loose {
            guard let spaceID = label(spaceLabel, of: terminal), spaceID != CoreStructure.unfiledID,
                  held.insert(terminal.address).inserted else { continue }
            let taken = ids(in: spaces)
            func adoptionID(_ prefix: String) -> String {
                let base = "adopt:\(prefix):\(terminal.address)"
                var id = base, suffix = 1
                while taken.contains(id) {
                    id = "\(base):\(suffix)"
                    suffix += 1
                }
                return id
            }
            let block: [String: Any] = ["id": adoptionID("p"), "type": "block",
                                        "content": ["terminal": terminal.address]]
            var tabID = label(tabLabel, of: terminal) ?? adoptionID("tb")
            func newTab() -> [String: Any] {
                ["id": tabID, "name": "", "root": ["id": tabID, "type": "row", "children": [block]]]
            }
            let target = spaces.firstIndex { ($0 as? [String: Any])?["id"] as? String == spaceID }
            let labelled = spaces.indices.lazy.compactMap { s -> (space: Int, tab: Int)? in
                guard let tabs = (spaces[s] as? [String: Any])?["tabs"] as? [Any],
                      let t = tabs.firstIndex(where: { ($0 as? [String: Any])?["id"] as? String == tabID })
                else { return nil }
                return (s, t)
            }.first
            if target != nil, let labelled, var space = spaces[labelled.space] as? [String: Any],
               var tabs = space["tabs"] as? [Any], var tab = tabs[labelled.tab] as? [String: Any],
               let root = tab["root"] as? [String: Any],
               let split = splittingLastPane(of: root, with: block, containerID: adoptionID("s"), depth: 0) {
                tab["root"] = split
                tabs[labelled.tab] = tab
                space["tabs"] = tabs
                spaces[labelled.space] = space
            } else {
                // A tab id that is taken, by a tab with no pane to split or one of another
                // Space's, would hide the new tab.
                if labelled != nil { tabID = adoptionID("tb") }
                if let target, var space = spaces[target] as? [String: Any] {
                    space["tabs"] = (space["tabs"] as? [Any] ?? []) + [newTab()]
                    spaces[target] = space
                } else {
                    let folder = terminal.currentDirectory
                    spaces.append(["id": spaceID, "name": "", "folder": folder.hasPrefix("/") ? folder : "",
                                   "tabs": [newTab()]] as [String: Any])
                }
            }
            adopted.append(terminal.address)
        }
        guard !adopted.isEmpty else { return (document, []) }
        object["spaces"] = spaces
        return (object, adopted)
    }

    /// The ids of every Space, tab and node.
    private static func ids(in spaces: [Any]) -> Set<String> {
        var result = Set<String>()
        func walk(_ node: [String: Any]) {
            if let id = node["id"] as? String { result.insert(id) }
            for case let child as [String: Any] in (node["children"] as? [Any] ?? []) + (node["floating"] as? [Any] ?? []) {
                walk(child)
            }
        }
        for case let space as [String: Any] in spaces {
            if let id = space["id"] as? String { result.insert(id) }
            for tab in tabEntries(of: space) {
                if let id = tab["id"] as? String { result.insert(id) }
                if let root = tab["root"] as? [String: Any] { walk(root) }
            }
        }
        return result
    }

    private static func isPane(_ node: [String: Any]) -> Bool {
        let content = node["content"] as? [String: Any]
        return node["type"] as? String == "block" && (content?["terminal"] != nil || content?["mod"] != nil)
    }

    /// `node` with `block` beside its last pane, as the app's `Node::split` along a row does:
    /// in the pane's own row, taking half its share, or in a new row in its place. Nil when
    /// `node` holds no pane.
    private static func splittingLastPane(of node: [String: Any], with block: [String: Any],
                                          containerID: String, depth: Int) -> [String: Any]? {
        guard depth < 32 else { return nil }
        if isPane(node) {
            var old = node
            old["size"] = nil
            var row: [String: Any] = ["id": containerID, "type": "row", "children": [old, block]]
            row["size"] = node["size"]
            return row
        }
        guard var children = node["children"] as? [Any] else { return nil }
        var node = node
        for index in children.indices.reversed() {
            guard var child = children[index] as? [String: Any] else { continue }
            if isPane(child), node["type"] as? String == "row" {
                let half = weight(of: child) / 2
                if !hasFixedSize(child) { child["size"] = ["weight": half] }
                var added = block
                added["size"] = ["weight": half]
                children[index] = child
                children.insert(added, at: index + 1)
            } else if let split = splittingLastPane(of: child, with: block, containerID: containerID, depth: depth + 1) {
                children[index] = split
            } else {
                continue
            }
            node["children"] = children
            return node
        }
        return nil
    }

    /// Several weighted siblings as nested two-sided splits with the same proportions.
    private static func combine(_ nodes: ArraySlice<(CoreStructure.Node, Double)>,
                                direction: CoreStructure.Direction) -> CoreStructure.Node? {
        guard let first = nodes.first else { return nil }
        if nodes.count == 1 { return first.0 }
        let middle = nodes.startIndex + nodes.count / 2
        let left = nodes[..<middle], right = nodes[middle...]
        guard let a = combine(left, direction: direction), let b = combine(right, direction: direction) else { return nil }
        let leftWeight = left.reduce(0) { $0 + $1.1 }, rightWeight = right.reduce(0) { $0 + $1.1 }
        return .split(direction, ratio: min(max(leftWeight / (leftWeight + rightWeight), 0.05), 0.95), first: a, second: b)
    }
}
