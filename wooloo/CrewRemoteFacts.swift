import Foundation

/// What the plan of a crew with a role on another machine needs to know that only cores can say (`CrewRemotePlan`):
/// the machines and their cores, the hub's core, and what each machine answers about `hc`, `claude` and the root.
enum CrewRemoteFacts {
    /// The plan's input for the crew whose hosts file is `hosts`: nil when it places no role, which is every crew that has not
    /// chosen a machine, and then **nothing is asked of any core**.
    ///
    /// `running` are the machines that already hold a terminal of the crew: their role is not started, so they are not
    /// asked. Everything that cannot be read becomes "cannot tell", which the plan reads as a refusal.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func input(hosts: CrewHosts, crew: String, on connection: CoreConnection, running: Set<String>,
                      unreachable: Set<String> = [], terminals: [CrewPlanTerminal] = [], revoking: Set<String> = [],
                      acceptance: CrewHostsAcceptance) -> CrewRemotePlan.Input? {
        guard !hosts.isEmpty else {
            // No role is placed, but a machine the file no longer names may still reach the hub: only the terminals say so, and nothing
            // is asked of any core.
            let stray = terminals.contains {
                $0.address.contains("/") && CrewPlanner.crew(of: $0).map { CrewBoardText.same($0, crew) } == true
                    && CrewRemoteHub.claimed(by: $0.labels) != nil
            }
            return stray ? CrewRemotePlan.Input(hosts: hosts, facts: .init(machines: nil, hubVersion: nil, hub: .absent),
                                                accepted: acceptance.accepted(crew), unreachable: unreachable, terminals: terminals) : nil
        }
        // What the hub's core says of each hub a role on a machine claims: a role is replaced only on an answer.
        var statuses = hubStatuses(of: terminals, crew: crew, machines: Set(hosts.machines.keys), on: connection)
        // A revocation asks what the plan would be with the hub gone, which is what every role that names it would then see.
        for hub in revoking where statuses[hub] != nil { statuses[hub] = .finished }
        // A role whose hub is gone is made again, so its machine is asked as one that starts a role.
        let replaced = Set(terminals.compactMap { terminal -> String? in
            guard terminal.state == "live", let machine = CrewPlanner.machine(of: terminal.address), running.contains(machine),
                  CrewPlanner.crew(of: terminal).map({ CrewBoardText.same($0, crew) }) == true,
                  let claimed = CrewRemoteHub.claimed(by: terminal.labels) else { return nil }
            if case .live(let core)? = statuses[claimed.address], claimed.matches(.init(address: claimed.address, core: core)) { return nil }
            return machine
        })
        // Every placed role already has its terminal and its hub: nothing is started, so no core is asked.
        if hosts.machines.keys.allSatisfy(running.contains), replaced.isEmpty {
            return CrewRemotePlan.Input(hosts: hosts, facts: .init(machines: nil, hubVersion: nil, hub: .absent),
                                        accepted: acceptance.accepted(crew), unreachable: unreachable, terminals: terminals,
                                        hubStatuses: statuses)
        }
        let machines = try? CrewMachines.list(on: connection)
        var probes: [String: CrewRemotePlan.Probed] = [:]
        for (machine, placement) in hosts.sorted where !running.contains(machine) || replaced.contains(machine) {
            guard machines?.first(where: { $0.name == machine })?.isConnected == true else { continue }
            guard CrewHostsPath.shellSafe(placement.root) else { continue }
            if let probe = (try? CrewMachines.probe(on: connection, machine: machine, root: placement.root)) ?? nil {
                probes[machine] = .answered(probe)
            } else {
                probes[machine] = .unanswered
            }
        }
        let facts = CrewRemotePlan.Facts(machines: machines, hubVersion: try? CrewMachines.hubVersion(on: connection), hub: .absent,
                                         probes: probes)
        return CrewRemotePlan.Input(hosts: hosts, facts: facts, accepted: acceptance.accepted(crew), unreachable: unreachable,
                                    terminals: terminals, hubStatuses: statuses)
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
                statuses[claimed.address] = hub.state == "live" ? .live(core: hub.labels["crew.core"]) : .finished
            } catch CoreProtocolError.remote(kind: "not_found", _) {
                statuses[claimed.address] = .gone
            } catch {
                statuses[claimed.address] = .unreadable
            }
        }
        return statuses
    }
}
