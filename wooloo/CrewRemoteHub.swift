import Foundation

/// What a remote role says about its hub and what that makes of it (`openspec/changes/crew-remote-hosts/design.md`, "Phase 2b"): the
/// identity of a hub, the labels that carry it, when a role is replaced and when it is left alone, which machines can still reach a hub
/// that is no longer used, which records may hold a grant, and what a `parent` read on a machine may say. Pure.
enum CrewRemoteHub {
    /// On the hub's own terminal, on its own core, before the first remote launch that names it: wooloo's mark that a machine may
    /// have been given access (core does not show `afar`, and a machine cannot label the hub).
    static let markLabel = "crew.remote"
    /// On a remote role: the hub's address on the lead's core (`CrewRemoteLaunch.hubLabel`) and the hub's `crew.core` nonce.
    static let hubLabel = CrewRemoteLaunch.hubLabel
    static let coreLabel = "crew.hub.core"

    /// A hub: its address and, when it is known, the nonce its terminal was made with (`crew.core`). Compared as a whole.
    struct Identity: Equatable, Sendable {
        let address: String
        let core: String?

        init(address: String, core: String? = nil) {
            self.address = address
            self.core = core.flatMap { $0.isEmpty ? nil : $0 }
        }

        /// The same hub: the same address, and the same nonce when both sides know one.
        func matches(_ other: Identity) -> Bool {
            guard address == other.address else { return false }
            if let core, let theirs = other.core { return core == theirs }
            return true
        }
    }

    /// The hub a role's labels name, nil when they name none.
    static func claimed(by labels: [String: String]) -> Identity? {
        guard let address = labels[hubLabel], !address.isEmpty else { return nil }
        return Identity(address: address, core: labels[coreLabel])
    }

    /// What the hub's core says of an address a role claims as its hub.
    enum Status: Equatable, Sendable {
        case live(core: String?)
        case finished
        /// Core answered that there is no such terminal.
        case gone
        /// It could not be asked, or it did not answer.
        case unreadable
    }

    /// A role that is to be dropped and started again with its conversation.
    struct Replacement: Equatable, Sendable {
        let role: String
        let machine: String
        /// The role's terminal as the lead's core names it (`build-box/t2`).
        let address: String
        let hub: Identity
        let session: String
        let why: String

        /// What the plan says, and what its token and a Revoke's fingerprint cover.
        var text: String {
            "replace \(role) on \(machine) (\(address)): \(why); resume \(session)"
        }
    }

    enum Standing: Equatable, Sendable {
        /// Its hub is the one the crew uses: nothing to do.
        case current
        case replace(Replacement)
        /// Not touched, and why.
        case leaveAlone(String)
    }

    /// A Claude conversation id as Claude makes one: 8-4-4-4-12 hexadecimal digits.
    static func isUUID(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [8, 4, 4, 4, 12] else { return false }
        return parts.allSatisfy { $0.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) || ($0 >= 0x41 && $0 <= 0x46) } }
    }

    /// Whether the role's remote terminal is replaced, left alone or fine, from what its own record says (`terminal`), what the hub's
    /// core says of the hub it claims (`status`) and the hub the crew uses now (`chosen`, nil when it has no live terminal).
    ///
    /// A doubt is never a replacement: a record that could not be read, a missing `crew.hub`, a hub that could not be asked, a conversation
    /// that is not a UUID, a role that is working or has a question, a root that is not where it ran. `root` is the hosts file's, and
    /// `resolvedRoot` what the machine said it is (`pwd -P`).
    static func judge(role: String, machine: String, terminal: CrewPlanTerminal, status: Status?, chosen: Identity?,
                      root: String, resolvedRoot: String?) -> Standing {
        if terminal.unread { return .leaveAlone("\(machine) could not be reached; its role is left as it is") }
        guard let claimed = claimed(by: terminal.labels) else { return .leaveAlone("its hub is not known") }
        guard let status else { return .leaveAlone("its hub \(claimed.address) could not be read") }
        let why: String
        switch status {
        case .unreadable:
            return .leaveAlone("its hub \(claimed.address) could not be read")
        case .finished, .gone:
            why = "its hub \(claimed.address) is gone"
        case .live(let core):
            let have = Identity(address: claimed.address, core: core)
            if !claimed.matches(have) {
                why = "its hub's address \(claimed.address) now belongs to another terminal"
            } else if let chosen {
                if claimed.matches(chosen) { return .current }
                why = "the hub is now \(chosen.address), not \(claimed.address)"
            } else {
                return .leaveAlone("its hub is not known")
            }
        }
        // A replacement kills what runs there, so everything it needs is checked first.
        guard terminal.labels["crew.kind"] == "claude", terminal.labels["crew.agent"] == role else {
            return .leaveAlone("it is not a Claude role that wooloo started")
        }
        guard let session = terminal.labels["crew.session"], isUUID(session) else {
            return .leaveAlone("its conversation id is not usable")
        }
        switch terminal.statusState {
        case "working": return .leaveAlone("working; Bring Up replaces it when idle")
        case "blocked": return .leaveAlone("it asks a question; Bring Up replaces it when it is answered")
        default: break
        }
        let reported = terminal.foreground?.cwd ?? terminal.cwd
        let comparison = CrewHostsPath.compare(root: root, resolvedRoot: resolvedRoot, reported: reported)
        guard comparison == .same else {
            if case .different(let expected, let reported) = comparison {
                return .leaveAlone("it ran in \(reported), the root is now \(expected): set it back or stop it")
            }
            return .leaveAlone(CrewHostsPath.explain(comparison, machine: machine) ?? "its directory cannot be compared")
        }
        let hub = claimed
        return .replace(Replacement(role: role, machine: machine, address: terminal.address, hub: hub, session: session, why: why))
    }

    /// The machines that can still reach `hub` though the hosts file no longer names them: a terminal of this crew on a machine that
    /// is not in `declared`, in any state, that names the hub. Offline or suspended machines, and terminals removed with `hc rm`, are
    /// not seen, which the consent text says.
    static func strays(in terminals: [CrewPlanTerminal], crew: String, declared: Set<String>, hub: Identity?) -> [String] {
        guard let hub else { return [] }
        var machines: Set<String> = []
        for terminal in terminals {
            guard let machine = CrewPlanner.machine(of: terminal.address), !declared.contains(machine),
                  CrewPlanner.crew(of: terminal).map({ CrewBoardText.same($0, crew) }) == true,
                  let claim = claimed(by: terminal.labels), claim.matches(hub) else { continue }
            machines.insert(machine)
        }
        return machines.sorted()
    }

    // MARK: Records that may hold a grant

    /// The records on the hub's core that may hold a machine's access, besides the hub itself: finished ones of this crew that carry the
    /// mark or, with no mark (2a's), are records of the hub's role. Never a live terminal, never one of another crew. Sorted by address.
    static func sweep(in terminals: [CrewPlanTerminal], crew: String, hubRole: String?) -> [String] {
        terminals.filter { terminal in
            guard terminal.state == "finished", !terminal.address.contains("/"),
                  CrewPlanner.crew(of: terminal).map({ CrewBoardText.same($0, crew) }) == true else { return false }
            if terminal.labels[markLabel] != nil { return true }
            if let hubRole, terminal.labels["crew.tab"] == hubRole { return true }
            return false
        }.map(\.address).sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
    }

    /// Whether closing `closed` may end a grant: it carries the mark, or (a hub made by 2a) a terminal on a machine of the same crew
    /// names it as its hub.
    static func grantsAccess(_ closed: CrewPlanTerminal, children: [CrewPlanTerminal]) -> Bool {
        if closed.labels[markLabel] != nil { return true }
        guard let crew = CrewPlanner.crew(of: closed), closed.labels["crew.core"] != nil else { return false }
        let hub = Identity(address: closed.address, core: closed.labels["crew.core"])
        return children.contains { child in
            child.address.contains("/") && CrewPlanner.crew(of: child).map { CrewBoardText.same($0, crew) } == true
                && claimed(by: child.labels).map { $0.matches(hub) } == true
        }
    }

    // MARK: What a machine says

    /// The `parent` of the record `hc --json get` printed: nil for text that is not a JSON object or has none.
    static func parent(inGetJSON text: String) -> String? {
        guard let data = text.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return object["parent"] as? String
    }

    /// The hub as the machine's own core names it, from the `parent` of the role's terminal read on the machine (`hc get tN`): a
    /// machine name of the hosts file's charset, `/t`, digits. Nothing else reaches a prompt.
    static func hubAddress(fromParent parent: String) -> String? {
        guard let slash = parent.firstIndex(of: "/") else { return nil }
        let name = String(parent[..<slash]), rest = parent[parent.index(after: slash)...]
        guard CrewHosts.validMachine(name), rest.first == "t", rest.count > 1, rest.dropFirst().allSatisfy({ $0 >= "0" && $0 <= "9" }),
              rest.count <= 11 else { return nil }
        return parent
    }
}
