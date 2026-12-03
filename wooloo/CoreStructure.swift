import Foundation

// wooloo's Spaces, tabs and splits for a herdr-core session (docs/proposals/herdr-core-backend.md,
// §5 and decision D2). Core keeps terminals, not layout, so wooloo keeps its arrangement in a
// document of its own in the core, `wooloo`, written only with compare-and-set on its version.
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
            if terminal.labels["crew.core"] != nil, let crew = terminal.labels["herdr.space"],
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
        for space in HerdrAppStructure.spaces(in: app, live: loose) {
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
            let tab = Tab(id: "tab-\(terminal.address)", name: nil, root: .terminal(terminal.address))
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
    static func reconciledShared(app: Any?, metadata: Any?, terminals: [CoreTerminal])
        -> (structure: CoreStructure, visibleAppSpaces: [Space]) {
        let live = terminals.filter { $0.state == "live" && !$0.address.contains("/") }
        let alive = Set(live.map(\.address))
        let appSpaces = HerdrAppStructure.spaces(in: app, live: alive, idPrefix: "")
        let rawCrewSpaces = decodeSharedMetadata(metadata, validSpaceIDs: nil).crewSpaces
        let filedInApp = Set(appSpaces.flatMap { $0.tabs.flatMap(\.root.terminals) })
        var incomingCrew: [String: String] = [:]
        for terminal in live where !filedInApp.contains(terminal.address) {
            if terminal.labels["crew.core"] != nil, let crew = terminal.labels["herdr.space"],
               let owner = rawCrewSpaces[crew] {
                incomingCrew[terminal.address] = owner
            }
        }

        var result = CoreStructure()
        result.spaces = appSpaces
        let rawAppSpaces = (app as? [String: Any])?["spaces"] as? [Any] ?? []
        for owner in Set(incomingCrew.values) where !result.spaces.contains(where: { $0.id == owner }) {
            guard owner != Self.unfiledID,
                  let spaceObj = rawAppSpaces.lazy.compactMap({ $0 as? [String: Any] })
                      .first(where: { ($0["id"] as? String) == owner }) else { continue }
            let info = HerdrAppStructure.spaceMetadata(in: spaceObj)
            result.spaces.append(Space(id: owner, name: info.name, folder: info.folder,
                                       automaticName: info.automaticName, tabs: []))
        }
        if rawCrewSpaces.values.contains(Self.unfiledID),
           !result.spaces.contains(where: { $0.id == Self.unfiledID }) {
            result.spaces.append(Space(id: Self.unfiledID, name: "Unfiled", folder: nil, tabs: []))
        }

        let filed = result.terminals
        for terminal in live where !filed.contains(terminal.address) {
            let wanted = incomingCrew[terminal.address]
                ?? terminal.labels[HerdrAppStructure.spaceLabel]
                ?? terminal.labels[Self.spaceLabel]
            let tab = Tab(id: "tab-\(terminal.address)", name: nil, root: .terminal(terminal.address))
            if let wanted, let index = result.spaces.firstIndex(where: { $0.id == wanted }) {
                result.spaces[index].tabs.append(tab)
            } else if let index = result.spaces.firstIndex(where: { $0.id == Self.unfiledID }) {
                result.spaces[index].tabs.append(tab)
            } else {
                result.spaces.append(Space(id: Self.unfiledID, name: "Unfiled", folder: nil, tabs: [tab]))
            }
        }

        let survivingSpaces = Set(result.spaces.map(\.id))
        let decodedMeta = decodeSharedMetadata(metadata, validSpaceIDs: survivingSpaces)
        result.crewSpaces = decodedMeta.crewSpaces
        result.worktrees = decodedMeta.worktrees
        result.foreignWorktrees = decodedMeta.foreignWorktrees
        return (result, appSpaces)
    }

    /// The worktree entries whose Space is in `spaces`.
    static func pruned(_ worktrees: [String: String], to spaces: [Space]) -> [String: String] {
        let ids = Set(spaces.map(\.id))
        return worktrees.filter { ids.contains($0.key) }
    }

    /// Claim once under document CAS. Only untouched, automatically generated Unfiled tabs
    /// are candidates for transfer. Existing splits, renamed tabs and user moves win.
    mutating func claimCrew(_ crew: String, in space: String, terminals: [CoreTerminal]) throws {
        guard let destination = spaces.firstIndex(where: { $0.id == space }) else {
            throw WorkspaceFileError.message("The selected Space has closed.")
        }
        if let owner = crewSpaces[crew] {
            guard owner == space else { throw WorkspaceFileError.message("This crew belongs to Space " + owner + ".") }
            return
        }
        crewSpaces[crew] = space
        guard let source = spaces.firstIndex(where: { $0.id == Self.unfiledID }), source != destination else { return }
        let members = Set(terminals.filter {
            $0.labels["herdr.space"] == crew && $0.labels["crew.core"] != nil
        }.map(\.address))
        let transfer = spaces[source].tabs.filter { tab in
            guard case .terminal(let address) = tab.root else { return false }
            return !tab.explicitlyFiled && members.contains(address) && tab.id == "tab-\(address)" && tab.name == nil
        }
        let ids = Set(transfer.map(\.id))
        spaces[source].tabs.removeAll { ids.contains($0.id) }
        spaces[destination].tabs.append(contentsOf: transfer)
        removeEmptySpaces()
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
                  let name = space["name"] as? String, name.count <= 512,
                  let tabs = space["tabs"] as? [[String: Any]] else { continue }
            let folder = (space["folder"] as? String).flatMap { $0.hasPrefix("/") && $0.count <= 4096 ? $0 : nil }
            let decodedTabs = tabs.prefix(500).compactMap { tab -> Tab? in
                guard let id = tab["id"] as? String, !id.isEmpty, id.count <= 128,
                      let root = node(tab["root"], depth: 0) else { return nil }
                return Tab(id: id, name: (tab["name"] as? String).flatMap { $0.count <= 512 ? $0 : nil }, root: root,
                           explicitlyFiled: tab["explicitlyFiled"] as? Bool ?? false)
            }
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
                                        "tabs": space.tabs.map { tab -> [String: Any] in
                                            var value: [String: Any] = ["id": tab.id, "root": Self.encode(tab.root)]
                                            if tab.explicitlyFiled { value["explicitlyFiled"] = true }
                                            if let name = tab.name { value["name"] = name }
                                            return value
                                        }]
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
    static func newNodeID() -> String { "n" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }

    static func spaceMetadata(in space: [String: Any]) -> (name: String, folder: String?, automaticName: Bool) {
        let folder = (space["folder"] as? String).flatMap { $0.hasPrefix("/") && $0.count <= 4096 ? $0 : nil }
        let name = (space["name"] as? String).flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 }
        let fallback = folder.map { ($0 as NSString).lastPathComponent } ?? "Herdr"
        return (name ?? fallback, folder, name == nil)
    }

    static func spaces(in document: Any?, live: Set<String>, idPrefix: String = HerdrAppStructure.idPrefix) -> [CoreStructure.Space] {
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
                      let root = node(tab["root"], live: live, used: &used, depth: 0) else { return nil }
                let name = (tab["name"] as? String).flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 }
                return CoreStructure.Tab(id: fullTabID, name: name, root: root)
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
                  let crew = terminal.labels[spaceLabel],
                  let owner = structure.crewSpaces[crew],
                  survivingSpaces.contains(owner) else { return nil }
            return terminal.address
        })
        for index in structure.spaces.indices where structure.spaces[index].id != CoreStructure.unfiledID {
            structure.spaces[index].tabs.removeAll { tab in
                guard case .terminal(let address) = tab.root else { return false }
                return !persistedTabs.contains(tab.id)
                    && !tab.explicitlyFiled
                    && tab.id == "tab-\(address)"
                    && tab.name == nil
                    && !claimedCrewTerminals.contains(address)
            }
        }
        let crewOwners = Set(structure.crewSpaces.values)
        structure.spaces.removeAll { $0.tabs.isEmpty && $0.id != CoreStructure.unfiledID && !crewOwners.contains($0.id) }
    }

    /// Drops an untouched `Unfiled` Space before writing `herdr-app` so loose terminals not yet
    /// filed by wooloo do not create an unwanted `Unfiled` Space in the official app.
    static func leaveOutUntouchedUnfiled(_ structure: inout CoreStructure, previousDocument: Any?) {
        guard let unfiledIndex = structure.spaces.firstIndex(where: { $0.id == CoreStructure.unfiledID }) else { return }
        let prevSpaces = (previousDocument as? [String: Any])?["spaces"] as? [Any] ?? []
        if prevSpaces.contains(where: { ($0 as? [String: Any])?["id"] as? String == CoreStructure.unfiledID }) {
            return
        }
        let unfiled = structure.spaces[unfiledIndex]
        guard unfiled.name == "Unfiled",
              unfiled.folder == nil,
              !unfiled.automaticName,
              structure.worktrees[unfiled.id] == nil,
              !structure.foreignWorktrees.contains(unfiled.id),
              !structure.crewSpaces.values.contains(unfiled.id),
              unfiled.tabs.allSatisfy({ tab in
                  guard case .terminal(let address) = tab.root else { return false }
                  return !tab.explicitlyFiled && tab.id == "tab-\(address)" && tab.name == nil
              }) else { return }
        structure.spaces.remove(at: unfiledIndex)
    }

    /// Encodes `structure` into `herdr-app` format over `previous`, preserving unknown fields,
    /// untouched tab roots, and non-local/non-terminal entries from `previous`.
    static func encode(_ structure: CoreStructure, over previous: Any?, visibleBefore: [CoreStructure.Space]) -> [String: Any] {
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

        var encodedSpaces: [[String: Any]] = []
        for space in structure.spaces {
            var spaceObj = previousSpacesByID[space.id] ?? [:]
            spaceObj["id"] = space.id
            spaceObj["name"] = space.automaticName ? "" : space.name
            if let folder = space.folder {
                spaceObj["folder"] = folder
            }

            let prevTabs = (previousSpacesByID[space.id]?["tabs"] as? [Any]) ?? []
            let encodedTabs: [[String: Any]] = space.tabs.map { tab in
                var tabObj = previousTabsByID[tab.id] ?? [:]
                tabObj["id"] = tab.id
                tabObj["name"] = tab.name ?? ""
                if let prevTab = previousTabsByID[tab.id],
                   let prevRoot = prevTab["root"],
                   let beforeTab = visibleBeforeTabsByID[tab.id],
                   beforeTab.root == tab.root {
                    tabObj["root"] = prevRoot
                } else {
                    tabObj["root"] = encodeRoot(tab.root, tabID: tab.id,
                                                previousRoot: previousTabsByID[tab.id]?["root"],
                                                paneBlocks: paneBlocksByTerminal)
                }
                return tabObj
            }
            let beforeTabs = visibleBeforeByID[space.id]?.tabs ?? []
            let managedTabIDs = Set(beforeTabs.map(\.id)).union(space.tabs.map(\.id))
            let mergedTabs = mergePreservedSlots(previous: prevTabs, encoded: encodedTabs, managedIDs: managedTabIDs)
            if mergedTabs.isEmpty && !structure.crewSpaces.values.contains(space.id) {
                continue
            }
            spaceObj["tabs"] = mergedTabs
            encodedSpaces.append(spaceObj)
        }

        let managedSpaceIDs = Set(visibleBefore.map(\.id)).union(structure.spaces.map(\.id))
        object["spaces"] = mergePreservedSlots(previous: previousSpaces, encoded: encodedSpaces, managedIDs: managedSpaceIDs)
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

    private static func collectPaneBlocks(in root: Any?, into result: inout [String: [String: Any]]) {
        guard let object = root as? [String: Any] else { return }
        if object["type"] as? String == "block",
           let terminal = (object["content"] as? [String: Any])?["terminal"] as? String {
            result[terminal] = object
        }
        if let children = object["children"] as? [Any] {
            for child in children { collectPaneBlocks(in: child, into: &result) }
        }
    }

    private static func encodeRoot(_ node: CoreStructure.Node, tabID: String, previousRoot: Any?,
                                   paneBlocks: [String: [String: Any]]) -> [String: Any] {
        var root: [String: Any]
        switch node {
        case .terminal(let address):
            root = [
                "id": tabID,
                "type": "row",
                "children": [encodeBlock(address, weight: nil, paneBlocks: paneBlocks)],
            ]
        case let .split(direction, ratio, first, second):
            root = [
                "id": tabID,
                "type": direction == .right ? "row" : "column",
                "children": [
                    encodeChild(first, weight: ratio, paneBlocks: paneBlocks),
                    encodeChild(second, weight: 1.0 - ratio, paneBlocks: paneBlocks),
                ],
            ]
        }
        if let existing = previousRoot as? [String: Any], let floating = existing["floating"] as? [Any] {
            let keptFloating = floating.filter { entry in
                guard let dict = entry as? [String: Any] else { return false }
                return (dict["content"] as? [String: Any])?["terminal"] == nil
            }
            if !keptFloating.isEmpty { root["floating"] = keptFloating }
        }
        return root
    }

    private static func encodeChild(_ node: CoreStructure.Node, weight: Double,
                                    paneBlocks: [String: [String: Any]]) -> [String: Any] {
        switch node {
        case .terminal(let address):
            return encodeBlock(address, weight: weight, paneBlocks: paneBlocks)
        case let .split(direction, ratio, first, second):
            return [
                "id": newNodeID(),
                "type": direction == .right ? "row" : "column",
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
            var size = (block["size"] as? [String: Any]) ?? [:]
            size["weight"] = weight
            block["size"] = size
        } else if var size = block["size"] as? [String: Any] {
            size.removeValue(forKey: "weight")
            block["size"] = size.isEmpty ? nil : size
        }
        return block
    }

    /// A node of the app's tree: a `block` holding a terminal, or a `row` (side by side) or
    /// `column` (stacked) of weighted children; floating terminals join their node's tab.
    private static func node(_ value: Any?, live: Set<String>, used: inout Set<String>, depth: Int) -> CoreStructure.Node? {
        guard depth < 32, used.count < 4096, let object = value as? [String: Any] else { return nil }
        var parts: [CoreStructure.Node] = []
        if object["type"] as? String == "block" {
            if let terminal = (object["content"] as? [String: Any])?["terminal"] as? String,
               live.contains(terminal), used.insert(terminal).inserted {
                parts.append(.terminal(terminal))
            }
        } else if let children = object["children"] as? [Any] {
            var weighted: [(CoreStructure.Node, Double)] = []
            for case let child as [String: Any] in children.prefix(256) {
                guard let tree = node(child, live: live, used: &used, depth: depth + 1) else { continue }
                let weight = ((child["size"] as? [String: Any])?["weight"] as? Double).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1
                weighted.append((tree, weight))
            }
            if let combined = combine(weighted[...], direction: object["type"] as? String == "column" ? .down : .right) {
                parts.append(combined)
            }
        }
        for case let float as [String: Any] in (object["floating"] as? [Any] ?? []).prefix(256) {
            if let terminal = (float["content"] as? [String: Any])?["terminal"] as? String,
               live.contains(terminal), used.insert(terminal).inserted {
                parts.append(.terminal(terminal))
            }
        }
        guard var root = parts.first else { return nil }
        for next in parts.dropFirst() { root = .split(.right, ratio: 0.5, first: root, second: next) }
        return root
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
