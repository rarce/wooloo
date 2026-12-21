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
                      unreachable: Set<String> = [], acceptance: CrewHostsAcceptance) -> CrewRemotePlan.Input? {
        guard !hosts.isEmpty else { return nil }
        // Every placed role already has its terminal: nothing is started, so no core is asked.
        if hosts.machines.keys.allSatisfy(running.contains) {
            return CrewRemotePlan.Input(hosts: hosts, facts: .init(machines: nil, hubVersion: nil, hub: .absent),
                                        accepted: acceptance.accepted(crew), unreachable: unreachable)
        }
        let machines = try? CrewMachines.list(on: connection)
        var probes: [String: CrewRemotePlan.Probed] = [:]
        for (machine, placement) in hosts.sorted where !running.contains(machine) {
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
        return CrewRemotePlan.Input(hosts: hosts, facts: facts, accepted: acceptance.accepted(crew), unreachable: unreachable)
    }
}
