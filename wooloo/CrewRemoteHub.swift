import Foundation

/// What a remote role says about its hub and what that makes of it (`openspec/changes/crew-remote-hosts/design.md`, "Phase 2b"): the
/// identity of a hub, the labels that carry it, when a role is replaced and when it is left alone, which machines can still reach a hub
/// that is no longer used, which records may hold a grant, and what a `parent` read on a machine may say. Pure.
enum CrewRemoteHub {
    /// On the hub's own terminal, on its own core, before the first remote launch that names it: wooloo's mark that a machine may
    /// have been given access (core does not show `afar`, and a machine cannot label the hub).
    static let markLabel = CrewStarHealth.markLabel
    /// On a remote role: the hub's address on the lead's core and the hub's `crew.core` nonce.
    static let hubLabel = CrewStarHealth.hubLabel
    static let coreLabel = CrewStarHealth.coreLabel

    typealias Identity = CrewStarHealth.Identity
    typealias Status = CrewStarHealth.Status

    /// The hub a role's labels name, nil when they name none.
    static func claimed(by labels: [String: String]) -> Identity? { CrewStarHealth.claimed(by: labels) }

    /// A role that is to be dropped and started again, with its conversation if it has one.
    struct Replacement: Equatable, Sendable {
        let role: String
        let machine: String
        /// The role's terminal as the lead's core names it (`build-box/t2`).
        let address: String
        let hub: Identity
        /// The conversation it resumes. For a terminal where no agent was launched, the one that is recorded for the role, and nil for a new one:
        /// the id that such a terminal was made with names none.
        let session: String?
        /// Whether an agent was launched in the terminal (`isUnlaunched`).
        var launched = true
        /// Whether the person chose a new conversation over `session`.
        var startsAnew = false
        let why: String

        /// The conversation that the role's new terminal resumes.
        var resumes: String? { startsAnew ? nil : session }

        /// What the plan says, and what its token and a Revoke's fingerprint cover.
        var text: String {
            "replace \(role) on \(machine) (\(address)): \(why); \(CrewRemoteHub.conversation(resumes))"
        }
    }

    /// What a replaced role does, as the plan and a Revoke's confirmation say it.
    static func conversation(_ session: String?) -> String { session.map { "resume \($0)" } ?? "start a new conversation" }

    /// A terminal that wooloo made for a Claude role and launched no agent in: a start that stopped after making it leaves it so.
    static func isUnlaunched(_ labels: [String: String]) -> Bool {
        func has(_ label: String) -> Bool { labels[label]?.isEmpty == false }
        return labels["crew.kind"] == "claude" && has("crew.core") && has("crew.session") && !has("crew.agent")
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
    /// `resolvedRoot` what the machine said it is (`pwd -P`). `recorded` is the conversation recorded for the role beyond its terminal.
    ///
    /// A terminal where no agent was launched has no conversation to keep, so neither its id nor its directory counts. Whether its shell is in
    /// use beyond what is in front of it is asked on the machine when it is dropped (`CrewMachines.inUse`).
    static func judge(role: String, machine: String, terminal: CrewPlanTerminal, status: Status?, chosen: Identity?,
                      root: String, resolvedRoot: String?, recorded: String? = nil) -> Standing {
        if terminal.unread { return .leaveAlone("\(machine) could not be reached; its role is left as it is") }
        let claimed = claimed(by: terminal.labels)
        let why: String
        switch CrewStarHealth.link(claimed: claimed, status: status, chosen: chosen) {
        case .reaches: return .current
        case .unknown(let doubt): return .leaveAlone(doubt)
        case .cannotReach(let reason): why = reason
        }
        guard let hub = claimed else { return .leaveAlone("its hub is not known") }
        // A replacement kills what runs there, so everything it needs is checked first.
        if isUnlaunched(terminal.labels) {
            if let used = inFront(of: terminal) { return .leaveAlone("\(used); Bring Up replaces it when its shell is free") }
            return .replace(Replacement(role: role, machine: machine, address: terminal.address, hub: hub, session: recorded, launched: false, why: why))
        }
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
        return .replace(Replacement(role: role, machine: machine, address: terminal.address, hub: hub, session: session, why: why))
    }

    /// What is in front of the shell of a terminal where wooloo launched nothing, as a sentence says it: nil for the shell itself.
    static func inFront(of terminal: CrewPlanTerminal) -> String? {
        switch CrewStarHealth.hub(terminal.hubRead) {
        case .shell, .ended: nil
        case .agent: "a Claude that wooloo did not start runs in its terminal"
        case .other(let program): "\(program) runs in its terminal"
        case .unknown: "what runs in its terminal could not be read"
        }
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
