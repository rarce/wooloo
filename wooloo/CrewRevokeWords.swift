import Foundation

/// What the Revoke sheet says, and when it is offered (design.md, phase 5).
enum CrewRevokeWords {
    static let title = "Revoke Machine Access"
    static let action = "Revoke Machine Access…"
    /// Nothing gives access: said in the place of the confirmation.
    static let nothing = "No terminal of this crew gives a machine access to this Mac."
    static let asking = "Asking the machines what happens to their roles…"
    /// Task 5.5: what a person could take for the same.
    static let removing = "Removing a machine from herdr-core is not the same: it only suspends its access, and adding the machine again gives it back, with no new start. "
        + "Restarting Claude in the lead's terminal takes nothing away either."

    /// Whether the crew may give a machine access: a role is placed on one (a hosts file that can't be read may do so), or a terminal carries the
    /// hub's mark. `marked` is what the app already knows. `listed` asks core for all of them, with the ended ones, and is nil when it can't be read:
    /// it is asked only for a crew that a start noted a hub of, so never for one that had no role on a machine.
    static func offers(hosts: CrewHostsFile.Loaded, marked: Bool, noted: Bool, listed: () -> Bool?) -> Bool {
        switch hosts {
        case .unreadable: return true
        case .hosts(let hosts) where !hosts.isEmpty: return true
        case .hosts, .missing: return marked || (noted && listed() ?? true)
        }
    }

    /// What ends, in the words the person confirms.
    static func ends(_ ends: CrewRevokeEnds) -> [String] {
        let who = ends.hubRole ?? "the lead"
        var lines: [String] = []
        if !ends.hubs.isEmpty {
            let hubs = ends.hubs.map(\.address).joined(separator: ", ")
            lines.append(ends.hubs.count == 1 ? "Ends \(who)’s terminal (\(hubs)). What Claude is doing in it stops."
                : "Ends \(ends.hubs.count) terminals of \(who) (\(hubs)). What Claude is doing in them stops.")
        }
        if !ends.records.isEmpty {
            let records = ends.records.map(\.address).joined(separator: ", ")
            lines.append(ends.records.count == 1 ? "Removes the record of an ended terminal that a machine may still read (\(records))."
                : "Removes the records of \(ends.records.count) ended terminals that a machine may still read (\(records)).")
        }
        return lines
    }

    /// What the crew does afterwards, from a plan that asked the machines. It is what is expected: nothing here stops the Revoke.
    static func after(_ revocation: CrewLauncher.Revocation, startsAgain: Bool) -> [String] {
        let who = revocation.ends.hubRole ?? "The lead"
        guard startsAgain else {
            return ["The crew is not started again. Start Crew… does it, and gives access to the machines that still have a role."]
                + revocation.strays.map(stray)
        }
        var lines: [String] = []
        if let lead = revocation.lead {
            lines.append(lead.hasPrefix("resume") ? "\(who) starts again in a new terminal and resumes its conversation."
                : lead == "create" || lead.hasPrefix("new") ? "\(who) starts again in a new terminal, with a new conversation." : "\(who): \(lead).")
        } else {
            lines.append("wooloo could not tell what happens to the crew afterwards.")
        }
        lines += revocation.replaceIfIdle.map {
            "\($0.role) on \($0.machine) is replaced if it is idle then, and \($0.session == nil ? "starts a new conversation" : "resumes its conversation"). "
                + "If it is busy it is left alone, with no access to the new terminal."
        }
        return lines + revocation.strays.map(stray)
    }

    private static func stray(_ machine: String) -> String { "\(machine) has no role in the crew any more and can still reach it: this ends that." }

    static func confirm(startsAgain: Bool) -> String { startsAgain ? "Revoke and Start Again" : "Revoke" }
}
