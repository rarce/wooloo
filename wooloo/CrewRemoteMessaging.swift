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

    /// Whether a terminal of the crew at `address`, labelled `role`, can be a recipient: a local terminal always (the caller filters
    /// those as before); a remote one only on a machine the hosts file declares and only for the role it places there.
    static func isRecipient(address: String, role: String?, hosts: CrewHosts) -> Bool {
        guard address.contains("/") else { return true }
        guard let machine = machine(of: address), let role, hosts.placement(on: machine)?.role == role else { return false }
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
}
