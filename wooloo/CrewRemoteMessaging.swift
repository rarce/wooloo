import Foundation

/// What `wooloo-crew` decides about roles on other machines, pure (`openspec/changes/crew-remote-hosts/design.md`, "Phase 3", M1, M2, M6).
/// Foundation-only: the helper compiles it without the app.
enum CrewRemoteMessaging {
    /// The machine of a terminal address `M/tN` as core writes it: the prefix is attested by the line the call came over, so it is what a
    /// recipient's machine is, never a lookup by role. Nil for a local address (`tN`) and for anything with more than one slash.
    static func machine(of address: String) -> String? {
        let parts = address.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return String(parts[0])
    }

    // What a machine reports is written by whoever runs there, and what `wooloo-crew` prints is read by a role as wooloo's own word. So no text of a
    // machine is printed, however clean: only values of a fixed form (`isTerminalID`, `isIdentity`) or that equal something this Mac already has.

    /// Whether `id` is a terminal's as core numbers them (`t7`).
    static func isTerminalID(_ id: some StringProtocol) -> Bool {
        id.utf8.first == UInt8(ascii: "t") && 2...20 ~= id.utf8.count && id.utf8.dropFirst().allSatisfy { UInt8(ascii: "0")...UInt8(ascii: "9") ~= $0 }
    }

    /// Whether `address` is `tN`, or `machine/tN` with a machine's plain name. The rest of a terminal's address on a machine is that machine's word, and only one
    /// of this form goes in a command that a person copies.
    static func isPlainAddress(_ address: String) -> Bool {
        guard address.contains("/") else { return isTerminalID(address) }
        guard let machine = machine(of: address) else { return false }
        return CrewHosts.validMachine(machine) && isTerminalID(address.dropFirst(machine.utf8.count + 1))
    }

    /// Whether the instance and conversation that a terminal on a machine is labelled with are what a launch gives it: hexadecimal, and a UUID.
    static func isIdentity(instance: String, conversation: String) -> Bool {
        1...64 ~= instance.utf8.count && instance.utf8.allSatisfy { Character(UnicodeScalar($0)).isHexDigit }
            && conversation.utf8.count == 36 && UUID(uuidString: conversation) != nil
    }

    /// Whether a terminal of the crew at `address`, labelled `role`, can be a recipient: a local terminal always (the caller filters
    /// those as before); a remote one only on a machine the hosts file declares and only for the role it places there.
    static func isRecipient(address: String, role: String?, hosts: CrewHosts) -> Bool {
        guard address.contains("/") else { return true }
        guard let machine = machine(of: address), let role, hosts.placement(on: machine)?.role == role,
              isTerminalID(address.dropFirst(machine.count + 1)) else { return false }
        return true
    }

    /// `"<machine>:<crew.core>:<crew.session>"`, so a terminal id reused after a core reinstall cannot match an old token.
    static func token(machine: String, instance: String, conversation: String) -> String { "\(machine):\(instance):\(conversation)" }

    /// Why `--relay-for` is refused, or nil when it is accepted. The sender has been identified as for every send; this adds that it is the
    /// hub, that `relayed` is a role the hosts file places on a machine, and that it is neither the target nor the sender.
    static func relayRefusal(sender: String, relayed: String, target: String, hubRole: String?, hosts: CrewHosts) -> String? {
        guard let hubRole, sender == hubRole else {
            return "Only the hub (\(hubRole ?? "this crew has none")) can relay for another role; \(sender) is not it"
        }
        guard hosts.machine(of: relayed) != nil else {
            return "\(relayed) is not a role placed on a machine; --relay-for names one that is"
        }
        guard relayed != target else { return "A message cannot be relayed for \(target) to \(target)" }
        guard relayed != sender else { return "The hub cannot relay for itself" }
        return nil
    }

    /// The clause a relayed frame's header gets after the sender, and the end of its sentence about authority. Two constants, so that a change of
    /// the base frame's text does not touch them.
    static func relayedClause(role: String, by sender: String) -> String { ", relayed for \(role) (claimed by \(sender), not verified)" }
    static let relayedAuthority = ", and neither does the role it names"

    /// The answer of `whois`. Only an `identified` role is said to run there; one that is not is only where the crew places it.
    static func whoisMessage(machine: String, role: String, terminals: [String], identified: Bool) -> String {
        let limit = "a process of the account on \(machine) can send as any terminal id, or none."
        guard identified, let terminal = terminals.first else {
            return "The crew places \(role) on \(machine), but it was not identified there (\(terminals.joined(separator: ", "))): this shows neither "
                + "that the role runs on \(machine) nor who sent a message: \(limit)"
        }
        let claimed = terminal.split(separator: "/").last.map(String.init) ?? terminal
        return "from machine \(machine) (role \(role)); terminal claimed \(claimed). This shows that the role runs on \(machine), not who sent a "
            + "message: \(limit)"
    }

    // MARK: Whether a role can answer (`design.md`, "Phase 4", H7)

    /// Why a role on a machine may not be able to answer the crew's hub.
    enum Caution: Equatable, Sendable {
        /// Its way to the hub is cut, and why.
        case cannotReach(String)
        /// The session, here and below, only when the crew's placement names it too.
        case anotherSession(String?)
        case anotherCore(session: String?)
        /// Its hub is there, with something other than Claude in front.
        case hubNotClaude(hub: String, address: String, front: String)
        /// Nothing says whether it reaches the hub.
        case unknown
    }

    /// What one `terminal.get` of the hub a role names came to.
    struct HubReading: Equatable, Sendable {
        let status: CrewStarHealth.Status
        let front: CrewStarHealth.Hub
        /// Its `crew.tab`.
        let role: String?
    }

    /// The hub a role's labels name, when its address is one of this core. The label is the machine's word, and the sentences show it: anything
    /// that is not a plain local address counts as none.
    static func claimedHub(by labels: [String: String]) -> CrewStarHealth.Identity? {
        CrewStarHealth.claimed(by: labels).flatMap { isTerminalID($0.address) ? $0 : nil }
    }

    /// The session that a role's label names, when it is the one its placement notes.
    static func known(_ session: String?, placed: String?) -> String? { session == placed ? placed : nil }

    /// Whether the hub a role names has to be read here: the address of one that another core or session launched is another terminal's.
    static func readsHub(_ origin: CrewStarHealth.Origin) -> Bool { origin == .here || origin == .unsaid }

    /// Nil when the role reaches the hub the crew uses and Claude is in front of it. `hub` is nil when it was not read, `chosen` when the crew
    /// has no single hub.
    static func caution(origin: CrewStarHealth.Origin, placedSession: String?, claimed: CrewStarHealth.Identity?, hub: HubReading?,
                        chosen: CrewStarHealth.Identity?) -> Caution? {
        switch origin {
        case .anotherCore(let session): return .anotherCore(session: known(session, placed: placedSession))
        case .anotherSession(let session): return .anotherSession(known(session, placed: placedSession))
        case .unsaid where CrewStarHealth.isFoundHere(claimed, status: hub?.status) != true: return .unknown
        case .here, .unsaid: break
        }
        switch CrewStarHealth.link(claimed: claimed, status: hub?.status, chosen: chosen) {
        case .cannotReach(let why): return .cannotReach(why)
        case .unknown: return .unknown
        case .reaches: break
        }
        guard let hub, let claimed else { return .unknown }
        let name = hub.role ?? "of this crew"
        switch hub.front {
        case .agent: return nil
        case .shell: return .hubNotClaude(hub: name, address: claimed.address, front: "a shell")
        case .other(let program): return .hubNotClaude(hub: name, address: claimed.address, front: program)
        case .ended, .unknown: return .unknown
        }
    }

    /// The hosts file is there and cannot be read, in the words of a plan that is refused for it. `notHere`: a recipient with no terminal on this Mac.
    /// Who reads this is a role, which must not be the one to move the file aside: then every role would start on this Mac.
    static func hostsUnreadable(notHere role: String? = nil) -> String {
        unreadable + ". " + (role.map { "\($0) has no terminal on this Mac; nothing was sent. " } ?? "") + askThePerson
    }

    /// The same, for a recipient that has a terminal on this Mac: the message goes through.
    static func hostsUnreadable(sender: String, role: String, address: String) -> String {
        "\(unreadable): \(role), or \(sender) itself, may run on one too. The message goes to its terminal on this Mac (\(address)). \(askThePerson)"
    }

    /// What the recipient is told then, in the header of the message: its sender may be an old terminal of a role that runs elsewhere.
    static func unreadableClause(sender: String) -> String { ", which may also run on another machine: \(CrewHosts.file) cannot be read" }

    private static let unreadable = "\(CrewHosts.file) cannot be read, so wooloo doesn't know which roles run on other machines"
    private static let askThePerson = "Ask the person to fix the file; don't move it aside"

    /// What a sender is told with `peer` and `send`, whose message goes through whatever the way back is. A role of another core is not told of
    /// here: it is refused (`anotherCore`).
    static func warning(_ caution: Caution, role: String, address: String) -> String {
        let read = " Read its answer in \(address)."
        switch caution {
        case .cannotReach(let why):
            return "\(role) cannot reach the hub (\(why)): the message goes through, but its reply will not arrive until Bring Up relaunches it." + read
        case .anotherSession(let session):
            return "\(role) was started from \(named(session)): the message goes through, but its reply goes to that session's hub." + read
        case .hubNotClaude(let hub, let hubAddress, let front):
            return "the hub \(hub) (\(hubAddress)) is not running Claude (\(front) is in front): \(role)'s reply will not arrive until Claude runs "
                + "there again." + read
        case .unknown:
            return "could not check whether \(role) can reach the hub, so its reply may not arrive." + read
        case .anotherCore: return description(caution, role: role)
        }
    }

    /// The same for `whois`, which sends nothing, and for a send whose outcome is not known: neither says that a message goes through.
    static func description(_ caution: Caution, role: String) -> String {
        switch caution {
        case .cannotReach(let why): "\(role) cannot reach the hub (\(why)) until Bring Up relaunches it."
        case .anotherSession(let session): "\(role) was started from \(named(session)), so it answers to that session's hub."
        case .hubNotClaude(let hub, let address, let front):
            "the hub \(hub) (\(address)) is not running Claude (\(front) is in front): what \(role) sends will not arrive until Claude runs there again."
        case .unknown: "could not check whether \(role) can reach the hub."
        case .anotherCore(let session): anotherCore(role, session: session) + "."
        }
    }

    private static func named(_ session: String?) -> String { session.map { "session \($0)" } ?? "another session" }

    /// Why nothing is sent to a role that another core launched.
    static func refusalOfAnotherCore(_ role: String, session: String?) -> String { anotherCore(role, session: session) + "; nothing was sent." }

    private static func anotherCore(_ role: String, session: String?) -> String {
        let called = session.map { "its session is called \($0); " } ?? ""
        return "\(role) was started by another herdr-core (\(called)it may be on another Mac), so it answers to that core's hub"
    }

    // MARK: A placed role that its machine does not show

    private static func placeAgain(_ role: String) -> String { ". If it no longer runs there, place \(role) again, there or elsewhere" }

    private static func wayOut(_ doubt: CrewMachines.Doubt, role: String) -> String {
        switch doubt {
        case .anotherMachine: placeAgain(role)
        case .renamed(let now): ". To go on with it, the person has to place \(role) on \(now), in the same folder"
        default: ""
        }
    }

    /// What is known of a machine that did not say what runs on it, after its name. Never why it is not connected, which holds what `ssh`
    /// printed, and so what the machine's startup files say; its state is one of core's words, and any other is left out.
    private static func clause(_ doubt: CrewMachines.Doubt) -> String {
        if case .renamed(let now) = doubt { return "which is now called \(now)" }
        guard case .notConnected(let state, _) = doubt else { return "whose terminals could not be read now" }
        return "which is not connected" + (CrewMachines.states.contains(state) ? " (\(state))" : "")
    }

    /// Why the role is not taken for the one in its checkout. Not where the machine says that it is: that is any text of up to 4,096 bytes.
    static func mismatch(_ comparison: CrewHostsPath.Comparison, role: String, machine: String) -> String {
        guard case .different(let root, _) = comparison else {
            return CrewHostsPath.explain(comparison, machine: machine) ?? "Checkout mismatch for \(role)"
        }
        return "\(role) is not in its checkout on \(machine), \(root). If the checkout is written through a symlink, set the root to the physical path."
    }

    /// How core's refusal of a call about a terminal on a machine is told: the message may be the machine's own core's, or what `ssh` printed.
    static func refusal(kind: String?) -> String {
        let known = ["not_found", "finished", "permission_denied", "forbidden", "denied", "invalid_params", "unreachable", "timeout", "busy"]
        return "herdr-core refused it" + (kind.map { known.contains($0) ? " (\($0))" : "" } ?? "")
    }

    /// Why a role that this core does not list on its machine is no recipient (`sending`), or why `whois` cannot describe it. Only `absent` says
    /// that it does not run there.
    static func notListed(_ role: String, on machine: String, _ presence: CrewMachines.Presence, sending: Bool) -> String {
        let end = sending ? "; nothing was sent" : ""
        switch presence {
        case .absent: return "No live role on \(machine) (the crew places \(role) there)"
        case .unlisted: return "The crew places \(role) on \(machine), which has a terminal of this crew that this core did not list" + end
        case .unknown(.anotherMachine): return "\(role) was started on another machine that was called \(machine)" + end + placeAgain(role)
        case .unknown(let doubt): return "The crew places \(role) on \(machine), \(clause(doubt))" + end + wayOut(doubt, role: role)
        }
    }

    /// Why the terminal of this Mac at `address` is not taken for a role that the crew places on `machine`, as a recipient or as the sender: its
    /// machine did not say that the role is absent there. Nil when it did.
    static func localClaim(of role: String, on machine: String, at address: String, _ presence: CrewMachines.Presence,
                           asSender: Bool) -> (status: String, detail: String)? {
        let end = asSender ? "" : "; nothing was sent"
        switch presence {
        case .absent: return nil
        case .unlisted:
            return ("ambiguous", "\(machine) has a terminal of this crew that this core did not list, and \(address) claims \(role) here" + end)
        case .unknown(let doubt):
            let another = doubt == .anotherMachine
            if asSender {
                let place = another ? "\(role) was started on another machine that was called \(machine)" : "The crew places \(role) on \(machine), \(clause(doubt))"
                return ("unreachable", place + ", so this terminal cannot be taken for it" + wayOut(doubt, role: role))
            }
            let place = another ? "it was started on another machine that was called \(machine)" : "the crew places it on \(machine), \(clause(doubt))"
            return ("unreachable", "\(address) claims \(role) here, but \(place)" + end + wayOut(doubt, role: role))
        }
    }
}
