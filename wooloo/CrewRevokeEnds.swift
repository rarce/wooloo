import Foundation

/// What a Revoke ends (`openspec/changes/crew-remote-hosts/design.md`, "Phase 4", H9): the crew's hubs and the finished records that may still
/// hold a machine's access, from what this Mac's core has, without asking a machine. It is also what the person confirms: `confirmation` carries
/// it, so that what was confirmed can always be ended, whatever the hosts file, the manifest or the terminals' labels say by then. Whoever can type
/// in the hub can change all of those.
struct CrewRevokeEnds: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        let address: String
        /// Core never gives an address again, unless it lost its `terminals.json`: this tells such a terminal from the one that was confirmed.
        let createdMs: UInt64?
    }

    /// What the hosts file says of the crew's roles and its hub. A launch notes more in it, which is no change of what the person confirmed.
    struct Hosts: Codable, Equatable, Sendable {
        struct Placed: Codable, Equatable, Sendable {
            let role: String
            let machine: String
            let root: String
        }
        let hub: String?
        let placed: [Placed]

        init(_ hosts: CrewHosts) {
            hub = hosts.hub
            placed = hosts.sorted.map { Placed(role: $0.placement.role, machine: $0.machine, root: $0.placement.root) }
        }
    }

    /// The project as it was named when this was made. The crew's id follows the links of that path, which can be changed by typing in the hub.
    let root: String?
    /// The id of the core whose addresses these are, and the crew's: a confirmation is good for no other.
    let core: String
    let crew: String
    let hubs: [Item]
    /// The finished records that go with them.
    let records: [Item]
    /// The hub's role, nil when the hosts file that names it cannot be read.
    let hubRole: String?
    /// The highest number of an address that core had: a terminal with a higher one was made later. Core only counts up, and neither a label
    /// nor a clock changes that. After a lost `terminals.json` it counts from the start again, and a new hub without the mark is not known as one.
    let highest: Int
    /// The hosts file and the manifest as they were, nil for one that could not be read. A change of theirs stops no end, only the start after it.
    let hosts: Hosts?
    let manifest: String?

    /// `terminals` are all that core has, finished ones too. With no `hubRole` a hub is only known by its mark.
    init(terminals: [CrewPlanTerminal], crew: String, hubRole: String?, core: String, root: String? = nil, hosts: CrewHosts? = nil, manifest: String? = nil) {
        self.root = root
        self.hosts = hosts.map(Hosts.init)
        self.manifest = manifest
        self.core = core
        self.crew = crew
        self.hubRole = hubRole
        hubs = CrewPlanner.liveHubs(in: terminals, crew: crew, hubRole: hubRole).map { Item(address: $0.address, createdMs: $0.createdMs) }
        let made = Dictionary(terminals.map { ($0.address, $0.createdMs) }) { first, _ in first }
        records = CrewRemoteHub.sweep(in: terminals, crew: crew, hubRole: hubRole).map { Item(address: $0, createdMs: made[$0] ?? nil) }
        highest = terminals.compactMap { Self.number(of: $0.address) }.max() ?? 0
    }

    /// The hub that a start noted, for when core's list can't be read. Which terminals came later is not known then, so none counts as a hub made since:
    /// one that carries the mark is said and left alone (`Found.markedSince`), as any that the person did not confirm.
    init(noted hub: CrewHubNotes.Note, crew: String, hubRole: String?, core: String, root: String?, hosts: CrewHosts?, manifest: String?) {
        self.root = root
        self.hosts = hosts.map(Hosts.init)
        self.manifest = manifest
        self.core = core
        self.crew = crew
        self.hubRole = hubRole ?? hub.role
        hubs = [Item(address: hub.address, createdMs: hub.createdMs)]
        records = []
        highest = .max
    }

    var isEmpty: Bool { hubs.isEmpty && records.isEmpty }

    // MARK: What the person confirms

    var confirmation: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Nil for text that is no confirmation.
    init?(confirmation: String?) {
        guard let confirmation, let read = try? JSONDecoder().decode(Self.self, from: Data(confirmation.utf8)) else { return nil }
        self = read
    }

    // MARK: What is ended

    /// What to do with the terminals that core has now.
    struct Found: Equatable, Sendable {
        /// Terminals to kill and remove: the confirmed ones that live, whatever their labels say now.
        var confirmed: [String] = []
        /// Hubs made since, by a start that was running or came after: they are ended too, and said.
        var new: [String] = []
        /// Terminals that were there and carry the mark now, which the person did not confirm. They are left alone and said: a label is no
        /// reason to end a terminal, since a machine could put the mark on the person's own shell by typing in the hub.
        var markedSince: [String] = []
        /// Finished records to remove: the confirmed ones, whatever their labels say now, and those that the labels tell.
        var records: [String] = []
        /// What was confirmed and is no longer there.
        var gone: [String] = []

        var isDone: Bool { confirmed.isEmpty && new.isEmpty && records.isEmpty }
    }

    /// `roleNow` is the hub's role by the files as they are now, nil when they cannot be read. A save that changed it makes an ordinary terminal
    /// the hub's, so a live one of a new role counts only with the mark, which every start puts on a hub before it gives access.
    func found(in terminals: [CrewPlanTerminal], roleNow: String?) -> Found {
        var found = Found()
        let here = terminals.filter { !$0.address.contains("/") }
        func isThatOne(_ terminal: CrewPlanTerminal, _ item: Item) -> Bool {
            guard terminal.address == item.address else { return false }
            guard let then = item.createdMs, let now = terminal.createdMs else { return true }
            return then == now
        }
        // A finished terminal keeps its labels open to change too, and core may start a kept one again.
        for item in hubs + records {
            guard let terminal = here.first(where: { isThatOne($0, item) }) else {
                found.gone.append(item.address)
                continue
            }
            if terminal.state == "live" { found.confirmed.append(item.address) } else { found.records.append(item.address) }
        }
        for terminal in here where terminal.state == "live" && !found.confirmed.contains(terminal.address) {
            // Only what a start of this crew makes: it always labels the project, so the Space's label is not enough.
            guard terminal.labels["crew.project"].map({ CrewBoardText.same($0, crew) }) == true else { continue }
            let marked = terminal.labels[CrewRemoteHub.markLabel] != nil
            if let number = Self.number(of: terminal.address), number > highest {
                if marked || hubRole != nil && terminal.labels["crew.tab"] == hubRole { found.new.append(terminal.address) }
            } else if marked {
                found.markedSince.append(terminal.address)
            }
        }
        for role in Set([hubRole, roleNow]) {
            found.records += CrewRemoteHub.sweep(in: here, crew: crew, hubRole: role)
        }
        found.records = Self.inOrder(found.records)
        return found
    }

    /// The number of an address of this core (`t12`), nil for any other text.
    static func number(of address: String) -> Int? {
        guard address.first == "t", address.count > 1, address.dropFirst().utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
        return Int(address.dropFirst())
    }

    private static func inOrder(_ addresses: [String]) -> [String] {
        Set(addresses).sorted { (number(of: $0) ?? 0, $0) < (number(of: $1) ?? 0, $1) }
    }
}

extension CrewPlanTerminal {
    /// Every terminal `connection`'s core has, finished ones too, as it knows them: `terminal.list` waits 3 s for a machine that hangs, and the
    /// reply of a subscription waits for none. The subscription's events are not read, and its channel is closed here.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func known(on connection: CoreConnection) throws -> [CrewPlanTerminal] {
        let reply = try connection.callRaw("events.subscribe")
        if let channel = CoreConnection.channel(in: reply) { connection.discard(channel: channel) }
        return try CoreConnection.result(CrewPlanTerminal.List.self, from: reply).terminals
    }
}

/// The crews that are being revoked, for every window: a second Revoke would find the confirmed hub gone and end the one that the first has just
/// brought back. Kept in memory, so that nothing on disk can hold it.
final class CrewRevokesRunning: @unchecked Sendable {
    static let shared = CrewRevokesRunning()
    private let lock = NSLock()
    private var running: Set<String> = []

    /// False when one of that crew on that core runs.
    func begin(core: String, crew: String) -> Bool { lock.withLock { running.insert(core + "\0" + crew).inserted } }
    func end(core: String, crew: String) { lock.withLock { _ = running.remove(core + "\0" + crew) } }
}
