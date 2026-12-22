import Foundation

/// Where the roles of a crew run when some of them run on another machine: `wooloo-crew-hosts.json`
/// in the repository's common Git directory (`docs/crew-remote-hosts.md` §4).
///
/// It is **personal, per-checkout state**, never a versioned file: the machines are the person's own, so
/// another clone, or another person, has other ones, and `.herdr/crew.toml` (herdr-crew's, which rejects
/// unknown keys) is not touched. Someone who runs herdr-crew on the same repository sees nothing of it.
///
/// ```json
/// { "format": 1, "hub": "lead",
///   "machines": { "build-box": { "role": "dev-2", "root": "/home/ci/wooloo", "session": "wooloo", "core": "46d0…" } } }
/// ```
///
/// **A file that cannot be read counts as absent**: a crew with no remote roles, so every role runs where
/// it ran before. That is also what a file in a newer format, a half-written one or one with a rule broken
/// is: it is never half believed. A machine holds **one** role, and a role runs on **one** machine: the
/// machine is the only principal core attests (§6), so two roles on one machine could not be told apart.
struct CrewHosts: Equatable, Sendable {
    static let file = "wooloo-crew-hosts.json"
    static let format: UInt64 = 1
    /// A larger file is not ours (or is broken): it is ignored.
    static let maxFile = 64 * 1024

    /// One role on one machine.
    struct Placement: Equatable, Sendable {
        let role: String
        /// Absolute, as the machine sees it, with no `..` (see `CrewHostsPath`). Stored normalized.
        let root: String
        /// The Crew session that launched the role, noted before the launch (the transition check, §9).
        let session: String?
        /// The permanent id of the core of the machine it was launched on, noted with the session: a machine's name is only what one core
        /// calls it, so another one may answer to it later, or in another session.
        var core: String? = nil
    }

    /// The lead's role that the remote roles call back to; `nil` means the default of §4.
    var hub: String?
    /// By machine name (the name `hc machine ls` shows).
    private(set) var machines: [String: Placement] = [:]

    init(hub: String? = nil, machines: [String: Placement] = [:]) {
        self.hub = hub
        self.machines = machines
    }

    /// No placed role: the crew runs as before.
    var isEmpty: Bool { machines.isEmpty }

    /// Why a placement or a file was refused.
    enum Failure: Error, Equatable, Sendable {
        case machineName(String)
        case roleName(String)
        case sessionName(String)
        case coreID(String)
        case root(String, CrewHostsPath.Refusal)
        /// The root has a `'` or a `\`: wooloo cannot run commands in it on a machine safely (`CrewHostsPath.shellSafe`).
        case unsafeRoot(machine: String, root: String)
        /// `machine` already holds `role`, so a second one cannot be placed there.
        case machineTaken(machine: String, role: String)
        /// `role` already runs on `machine`.
        case roleElsewhere(role: String, machine: String)
        /// `machine` no longer holds the role, or its root, that a plan was made with.
        case placementChanged(machine: String)
    }

    /// The machine a role runs on, if any.
    func machine(of role: String) -> String? { machines.first { $0.value.role == role }?.key }

    func placement(on machine: String) -> Placement? { machines[machine] }

    /// The crew's hub: the role that remote roles call back to. What the file says, else the board writer when it runs here, else the first
    /// role that does (`docs/crew-remote-hosts.md` §4). `roles` are the crew's, in order.
    func hubRole(writer: String, roles: [String]) -> String? {
        if let hub { return hub }
        let local = roles.filter { machine(of: $0) == nil }
        return local.first { $0 == writer } ?? local.first
    }

    /// The machines in name order, so what is shown and what is written never depend on a dictionary.
    var sorted: [(machine: String, placement: Placement)] {
        machines.keys.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }.map { ($0, machines[$0]!) }
    }

    // MARK: Changing

    /// A machine name as `hc machine ls` can show one and as it can sit in an address (`name/t1`): ASCII
    /// letters, digits, `.`, `_`, `-` and `~`, starting with a letter or digit, up to 64 bytes. It is looser than
    /// core's rule on purpose (a-z 0-9 `-_.`, up to 32 bytes: `addr.rs` `check_name`), because a machine that core
    /// already shows must not be refused, and core names one found on the network `<name>~<4 hex>` (`network.rs`).
    /// It refuses what cannot be an address or a JSON key: `/`, spaces, control characters, non-ASCII.
    static func validMachine(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard let first = bytes.first, bytes.count <= 64, isAlphanumeric(first) else { return false }
        return bytes.allSatisfy { isAlphanumeric($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "~") }
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
    }

    /// `role` placed on `machine`, in `root`. Placing the role again on the machine it already has changes
    /// its root and keeps what the launch recorded; the same role on another machine, or another role on a
    /// machine that holds one, is refused. Taking the role off and placing it again forgets the launch.
    /// `unchecked` is for a file that already holds the root, read as it is so that the plan can say what is wrong with it.
    func placing(role: String, on machine: String, root: String, session: String? = nil, core: String? = nil,
                 unchecked: Bool = false) throws -> CrewHosts {
        guard Self.validMachine(machine) else { throw Failure.machineName(machine) }
        guard CrewNames.validName(role) else { throw Failure.roleName(role) }
        if let session, !CrewNames.validName(session) { throw Failure.sessionName(session) }
        if let core, !Self.validCore(core) { throw Failure.coreID(core) }
        let normalized: String
        switch CrewHostsPath.normalize(root) {
        case .success(let text): normalized = text
        case .failure(let why): throw Failure.root(root, why)
        }
        if !unchecked, !CrewHostsPath.shellSafe(normalized) { throw Failure.unsafeRoot(machine: machine, root: normalized) }
        if let held = machines[machine], held.role != role { throw Failure.machineTaken(machine: machine, role: held.role) }
        if let elsewhere = self.machine(of: role), elsewhere != machine { throw Failure.roleElsewhere(role: role, machine: elsewhere) }
        var next = self
        let kept = machines[machine]
        next.machines[machine] = Placement(role: role, root: normalized, session: session ?? kept?.session, core: core ?? kept?.core)
        return next
    }

    /// Whether an id of a core can be noted: herdr-core's are 32 hexadecimal digits, which is not required here.
    static func validCore(_ id: String) -> Bool { CrewNames.validName(id) }

    /// The session that launches `planned` on `machine`, and the id of that machine's core, noted before the launch. Refused when the file
    /// has another role or root there by now: the note would tell of a launch that is not what it says.
    func launched(_ planned: Placement, on machine: String, by session: String, core: String?) throws -> CrewHosts {
        guard CrewNames.validName(session) else { throw Failure.sessionName(session) }
        if let core, !Self.validCore(core) { throw Failure.coreID(core) }
        guard let held = machines[machine], held.role == planned.role, held.root == planned.root else {
            throw Failure.placementChanged(machine: machine)
        }
        var next = self
        next.machines[machine] = Placement(role: held.role, root: held.root, session: session, core: core)
        return next
    }

    /// Nothing runs on `machine` any more (the role was moved or the machine taken out of the crew).
    func removing(machine: String) -> CrewHosts {
        var next = self
        next.machines[machine] = nil
        return next
    }

    func removing(role: String) -> CrewHosts {
        var next = self
        for (machine, placement) in machines where placement.role == role { next.machines[machine] = nil }
        return next
    }

    // MARK: The file

    /// `nil` for a file that is not exactly the format (an unknown key, another format, a bad name or root,
    /// two roles on a machine, a role on two machines), so that half of one is never believed.
    static func decode(_ bytes: [UInt8]) -> CrewHosts? {
        guard bytes.count <= maxFile, let value = try? CrewJSON.parse(bytes), case .object(let object) = value,
              case .number(.unsigned(format))? = object["format"],
              object.entries.allSatisfy({ ["format", "hub", "machines"].contains($0.key) }),
              case .object(let machines)? = object["machines"] else { return nil }
        var result = CrewHosts()
        if let hub = object["hub"] {
            guard case .string(let name) = hub, CrewNames.validName(name) else { return nil }
            result.hub = name
        }
        for entry in machines.entries {
            guard case .object(let item) = entry.value,
                  item.entries.allSatisfy({ ["role", "root", "session", "core"].contains($0.key) }),
                  case .string(let role)? = item["role"], case .string(let root)? = item["root"] else { return nil }
            var session: String?, core: String?
            if let value = item["session"] {
                guard case .string(let name) = value else { return nil }
                session = name
            }
            if let value = item["core"] {
                guard case .string(let id) = value else { return nil }
                core = id
            }
            // Stored normalized: a file that holds something else was not written by `encode`.
            guard case .success(let normalized) = CrewHostsPath.normalize(root), normalized == root,
                  let next = try? result.placing(role: role, on: entry.key, root: root, session: session, core: core,
                                                 unchecked: true) else { return nil }
            result = next
        }
        return result
    }

    /// The text of the file; the machines in name order, one per line.
    func encode() -> String {
        var text = "{\n  \"format\": \(Self.format)"
        if let hub { text += ",\n  \"hub\": \(CrewJSON.string(hub).compact)" }
        let items = sorted.map { machine, placement -> String in
            var line = "    \(CrewJSON.string(machine).compact): {\"role\": \(CrewJSON.string(placement.role).compact), "
                + "\"root\": \(CrewJSON.string(placement.root).compact)"
            if let session = placement.session { line += ", \"session\": \(CrewJSON.string(session).compact)" }
            if let core = placement.core { line += ", \"core\": \(CrewJSON.string(core).compact)" }
            return line + "}"
        }.joined(separator: ",\n")
        text += ",\n  \"machines\": " + (items.isEmpty ? "{}" : "{\n\(items)\n  }")
        return text + "\n}\n"
    }
}
