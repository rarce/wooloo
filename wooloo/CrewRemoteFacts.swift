import Foundation

/// What the plan of a crew with a role on another machine needs to know that only cores can say (`CrewRemotePlan`):
/// the machines and their cores, the hub's core, and what each machine answers about `hc`, `claude` and the root.
enum CrewRemoteFacts {
    /// The plan's input for the crew whose hosts file is `hosts`: nil when it places no role, which is every crew that has not
    /// chosen a machine, and then **nothing is asked of any core**.
    ///
    /// `terminals` are those the core lists. A role that they show on its machine is not started, so its machine is not asked, and
    /// neither is one that they show with another role of the crew, which leaves the placed one alone. "Not shown" is about a role, not
    /// about its machine, and it does not say that the role is not there: its machine is asked (`CrewMachines.presence`). Everything
    /// that cannot be read becomes "cannot tell", which the plan reads as a refusal.
    ///
    /// A role that another core or session launched (`CrewPlanner.launchedElsewhere`) asks nothing of its hub here, where that address is
    /// another terminal's, nor of its machine.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func input(hosts: CrewHosts, crew: String, here: CrewRemotePlan.Here, on connection: CoreConnection,
                      unreachable: Set<String> = [], terminals: [CrewPlanTerminal], revoking: [CrewRemoteHub.Identity] = [],
                      acceptance: CrewHostsAcceptance) -> CrewRemotePlan.Input? {
        guard !hosts.isEmpty else {
            // No role is placed, but a machine the file no longer names may still reach the hub: only the terminals say so, and nothing
            // is asked of any core.
            let stray = terminals.contains {
                $0.address.contains("/") && CrewPlanner.crew(of: $0).map { CrewBoardText.same($0, crew) } == true
                    && CrewRemoteHub.claimed(by: $0.labels) != nil
            }
            return stray ? CrewRemotePlan.Input(here: here, hosts: hosts, facts: .init(machines: nil, hubVersion: nil, hub: .absent),
                                                accepted: acceptance.accepted(crew), unreachable: unreachable, terminals: terminals) : nil
        }
        // What is known without asking any machine, which is all there is when nothing is started.
        var input = CrewRemotePlan.Input(here: here, hosts: hosts, facts: .init(machines: nil, hubVersion: nil, hub: .absent),
                                         accepted: acceptance.accepted(crew), unreachable: unreachable, terminals: terminals)
        // What the hub's core says of each hub a role on a machine claims: a role is replaced only on an answer.
        let ours = CrewPlanner.fromHere(terminals, hosts: hosts, here: here)
        var statuses = hubStatuses(of: ours.filter { CrewPlanner.placedRole(of: $0, hosts: hosts) != nil }, crew: crew,
                                   machines: Set(hosts.machines.keys), on: connection)
        // A revocation asks what the plan would be with the hub gone, which is what every role that names it would then see. The nonce it was
        // made with stays: it tells a role that names no session from one of another core.
        for hub in revoking where statuses[hub.address] != nil { statuses[hub.address] = .finished(core: hub.core) }
        input.hubStatuses = statuses
        // The machines to ask: those whose role would be started. A role whose hub is gone is made again, so its machine is asked as one
        // that starts a role, except whether the role is there.
        var absent: Set<String> = [], replaced: Set<String> = []
        for (machine, placement) in hosts.machines where CrewPlanner.otherRole(than: placement.role, on: machine, crew: crew, in: terminals) == nil {
            let own = CrewPlanner.terminals(of: placement.role, on: machine, crew: crew, in: terminals)
            // The machine of one that another session launched is asked only when its answer can release it.
            if own.isEmpty, placement.session.map({ $0 == here.session }) ?? true || placement.core != nil { absent.insert(machine) }
            guard CrewPlanner.launchedElsewhere(placement.role, crew: crew, in: input) == nil else { continue }
            let isOrphan = own.contains { terminal in
                guard let claimed = CrewRemoteHub.claimed(by: terminal.labels) else { return false }
                if case .live(let core)? = statuses[claimed.address], claimed.matches(.init(address: claimed.address, core: core)) { return false }
                return true
            }
            if isOrphan { replaced.insert(machine) }
        }
        // A terminal elsewhere that says it is a placed role is a copy, or the role itself on its machine under another name: only the list tells.
        let hasCopy = hosts.machines.values.contains { $0.core != nil && CrewPlanner.claim(of: $0.role, resuming: nil, crew: crew, in: input)?.origin == .here }
        // Nothing is started and nothing is in doubt: no core is asked.
        if absent.isEmpty, replaced.isEmpty, !hasCopy { return input }
        let machines = try? CrewMachines.list(on: connection)
        if absent.isEmpty, replaced.isEmpty {
            (input.facts.machines, input.facts.machinesUnread) = (machines, machines == nil)
            return input
        }
        var probes: [String: CrewRemotePlan.Probed] = [:], presence: [String: CrewMachines.Presence] = [:]
        let listed = terminals.map { CrewMachines.Listed(address: $0.address, isLive: $0.state == "live", tab: $0.label("crew.tab")) }
        for (machine, placement) in hosts.sorted where absent.contains(machine) || replaced.contains(machine) {
            guard machines?.first(where: { $0.name == machine })?.isConnected == true else { continue }
            guard CrewHostsPath.shellSafe(placement.root) else { continue }
            if absent.contains(machine) {
                let found = CrewMachines.presence(of: placement, crew: crew, on: machine, machines: machines, listed: listed, connection: connection)
                presence[machine] = found
                // A machine that answered something unusable is asked for its prerequisites too: `hc` may be what is missing. One that did
                // not answer is not asked twice.
                guard found == .absent || found == .unknown(.unusable) else { continue }
            }
            if let probe = (try? CrewMachines.probe(on: connection, machine: machine, root: placement.root)) ?? nil {
                probes[machine] = .answered(probe)
            } else {
                probes[machine] = .unanswered
            }
        }
        input.facts = CrewRemotePlan.Facts(machines: machines, hubVersion: try? CrewMachines.hubVersion(on: connection), hub: .absent,
                                           probes: probes, presence: presence, machinesUnread: machines == nil)
        return input
    }

    /// For each hub address that a live role of the crew on a declared machine names: `terminal.get` of it on the hub's core. A terminal
    /// that is gone is `gone`, one that ended `finished`, a live one `live` with its nonce; any other answer, or none, is `unreadable`.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func hubStatuses(of terminals: [CrewPlanTerminal], crew: String, machines: Set<String>,
                            on connection: CoreConnection) -> [String: CrewRemoteHub.Status] {
        var statuses: [String: CrewRemoteHub.Status] = [:]
        for terminal in terminals where terminal.state == "live" {
            guard let machine = CrewPlanner.machine(of: terminal.address), machines.contains(machine),
                  CrewPlanner.crew(of: terminal).map({ CrewBoardText.same($0, crew) }) == true,
                  let claimed = CrewRemoteHub.claimed(by: terminal.labels), statuses[claimed.address] == nil else { continue }
            do {
                let hub = try connection.call("terminal.get", ["terminal": claimed.address], as: CrewPlanTerminal.self)
                let core = hub.labels["crew.core"]
                statuses[claimed.address] = hub.state == "live" ? .live(core: core) : .finished(core: core)
            } catch CoreProtocolError.remote(kind: "not_found", _) {
                statuses[claimed.address] = .gone
            } catch {
                statuses[claimed.address] = .unreadable
            }
        }
        return statuses
    }
}
