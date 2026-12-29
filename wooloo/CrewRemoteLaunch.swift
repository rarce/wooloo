import Foundation

/// How a role that runs on another machine is launched (`docs/crew-remote-hosts.md` §3, §5 and §8, task 2.1): the
/// parameters of its `terminal.run`, its labels and its token, and the consents a start must have. Pure: the launch
/// itself (`CrewLauncherRun`) sends what this builds.
enum CrewRemoteLaunch {
    /// The label that records the address, on the lead's core, of the hub a remote role calls back.
    static let hubLabel = CrewStarHealth.hubLabel

    /// What a role's terminal is given, the same for every role of the crew: its labels, as a local launch gives them.
    struct Terminal: Equatable, Sendable {
        let machine: String
        /// The hub's address on this core, `caller` of the run and `crew.hub` of the terminal.
        let hub: String
        /// The role's root on the machine, where its shell starts.
        let root: String
        /// `crew.core`, the per-launch nonce the terminal's environment also has.
        let instance: String
        /// The nonce (`crew.core`) the hub's terminal was made with, so that the hub is its address and that together
        /// (`CrewRemoteHub.Identity`); nil when it has none.
        var hubCore: String? = nil
        /// The permanent id of this core and its session (`CrewStarHealth.origin`): from another core the hub's address means nothing.
        let server: String
        let session: String
        /// The labels a local launch gives (`herdr.space`, `crew.project`, `crew.kind`, `crew.session`, `crew.tab`, …).
        let labels: [String: String]
    }

    /// The command line of the role's terminal: a login shell of the machine's own, with the nonce a local launch
    /// gives and **without** `CREW_HC_BIN` and `HC_SESSION`, which are paths of the lead's Mac. The shell is the one the
    /// account has there (`$SHELL`), since the lead does not know where it lives.
    static func argv(instance: String) -> [String] {
        ["/usr/bin/env", "-u", "HC_SOCKET", "WOOLOO_CREW_INSTANCE=\(instance)", "CREW_HOST=herdr-core",
         "/bin/sh", "-c", "exec \"${SHELL:-/bin/sh}\" -l"]
    }

    /// The parameters of the `terminal.run` that starts the role's shell on its machine.
    ///
    /// `caller` is the hub, which is what makes core grant the machine access to the hub's terminal (the consent
    /// says so), and with it `outlive_parent`, so that closing the hub's tab does not end the remote roles. **Neither
    /// `parent` nor `no_parent`**: with `no_parent` core would not record the caller, and with `parent` it would
    /// not be the one the machine calls back. `keep` leaves the shell when `claude` exits; `no_notify` is as local.
    static func runParameters(_ terminal: Terminal) -> [String: Any] {
        var labels = terminal.labels
        labels[hubLabel] = terminal.hub
        labels["crew.core"] = terminal.instance
        labels[CrewStarHealth.serverLabel] = terminal.server
        labels[CrewStarHealth.sessionLabel] = terminal.session
        if let core = terminal.hubCore, !core.isEmpty { labels[CrewRemoteHub.coreLabel] = core }
        return ["on": terminal.machine, "argv": argv(instance: terminal.instance), "cwd": terminal.root, "labels": labels,
                "caller": terminal.hub, "outlive_parent": true, "no_notify": true, "keep": true]
    }

    /// The token that identifies a remote role's launch: a terminal id reused after a core reinstall cannot match an
    /// old record (§5).
    static func token(machine: String, instance: String, session: String) -> String {
        "\(machine):\(instance):\(session)"
    }

    /// What the person has still to accept before this start: the confirmation of each machine the start will run a role
    /// on, in machine order. Nothing for roles that run here, and nothing when they accepted the exact scope.
    static func consents(starting machines: [String], hub: String, cores: [String: String], accepted: [CrewHostsConsent.Accepted]) -> [CrewHostsConsent.Request] {
        Set(machines).sorted().compactMap { CrewHostsConsent.required(at: .starting, machine: $0, hub: hub, core: cores[$0], accepted: accepted) }
    }
}
