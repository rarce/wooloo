import Foundation

/// What the person must have accepted before a role runs on another machine, and when it is asked.
///
/// Launching a remote role with the hub as its `caller` makes core grant that **machine** access to the hub's
/// terminal (`docs/crew-remote-hosts.md` §6, "The grant"). The scope below is what the user accepted on
/// 2026-12-21 and is stated in full, because the person reading the confirmation is deciding something about
/// their own account. This is the model only: the text, when it is required and what a decision means. The
/// confirmation itself, and where the decision is kept, belong to the phase that has the editor and the launch.
enum CrewHostsConsent {
    /// What the access is, in the words of the confirmation, for a hub terminal and the machine the role
    /// runs on. The one sentence of the design's §4, so a change to the scope changes it here and in the test.
    static func text(machine: String, hub: String) -> String {
        "Any process of that account on \(machine) can type into \(hub)’s terminal as if it were you, read its screen "
            + "and scrollback, and read its record (the command line, with the conversation’s id). That access survives "
            + "restarts of the core and of \(hub)’s agent in the same terminal, and removing the machine only suspends it. "
            + "It ends only when \(hub)’s terminal is replaced by a new one: the Revoke button does that, and closing "
            + "\(hub)’s tab deletes its record, which ends it too."
    }

    /// What the confirmation asks for, apart from its words.
    struct Request: Equatable, Sendable, Codable {
        let machine: String
        let hub: String
        let text: String
        /// The permanent id of the machine's core: the access is for that machine, and its name may be another one's later.
        var core: String? = nil
    }

    static func request(machine: String, hub: String, core: String? = nil) -> Request {
        Request(machine: machine, hub: hub, text: text(machine: machine, hub: hub), core: core)
    }

    /// Where in the flow a confirmation may be needed.
    enum Moment: Equatable, Sendable {
        /// A machine is assigned to a role (the editor control).
        case assigning
        /// The plan is about to start a role that runs on a machine.
        case starting
    }

    /// The person's answer for one machine, as the state kept for it records it.
    struct Accepted: Equatable, Sendable {
        let machine: String
        let hub: String
        /// The text that was on the screen when they accepted: another scope needs another answer.
        let text: String
        /// Nil in an answer that was recorded before the id was: it counts for no machine, which is asked about once more.
        var core: String? = nil
    }

    /// Whether a start or an assignment must stop and ask. **Always** when assigning (a person is in front
    /// of the control); at the first start of a role that runs on a machine, unless they have accepted this
    /// exact scope for this machine and this hub: a change of the hub, of the machine (also when another has its name) or of what the text
    /// says asks again. Starting a role that runs locally never asks.
    static func required(at moment: Moment, machine: String?, hub: String, core: String?, accepted: [Accepted]) -> Request? {
        guard let machine else { return nil }
        let request = request(machine: machine, hub: hub, core: core)
        switch moment {
        case .assigning: return request
        case .starting:
            // A machine that can't be told from another one of its name was never accepted.
            guard core?.isEmpty == false else { return request }
            return accepted.contains(Accepted(machine: machine, hub: hub, text: request.text, core: core)) ? nil : request
        }
    }

    /// The answer to record once the person accepts `request`.
    static func accepting(_ request: Request) -> Accepted {
        Accepted(machine: request.machine, hub: request.hub, text: request.text, core: request.core)
    }
}
