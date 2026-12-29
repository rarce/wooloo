import Foundation

/// What a plan must know before it starts a role on another machine (`docs/crew-remote-hosts.md` §4 and §8,
/// task 2.2): the machine is connected, `hc` and `claude` are there, the root is there and physical, the hub's
/// core and the machine's are new enough, the hub is alive, and the role does not use a worktree.
///
/// Pure: what was found is given in (`CrewMachines` asks), and the answer is a verdict for each placed role. A
/// fact that cannot be told is a reason not to start, never a reason to go on: the machine can reach the hub's
/// terminal, so a guess is not good enough. A crew whose hosts file places no role has no verdict, and its plan
/// is what it was.
enum CrewRemotePlan {
    /// The oldest herdr-core that keeps a remote role alive and the hub's paste bracketed (checks 5d and 5e of
    /// the design; `outlive_parent` is honoured from here).
    static let minimumCore = "0.1.23"

    /// The core and the session a plan is made from, which decide whether a role on a machine is theirs (`CrewStarHealth.origin`).
    struct Here: Equatable, Sendable {
        /// The core's permanent id, from its `hello`; empty when it gave none.
        let core: String
        let session: String
    }

    /// What a plan is given about the crew's remote roles: the hosts file, what was found out about the machines and the
    /// hub's core, and what the person already accepted. `facts.hub` is the plan's own to say (it knows what it starts).
    struct Input: Equatable, Sendable {
        let here: Here
        var hosts: CrewHosts
        var facts: Facts
        var accepted: [CrewHostsConsent.Accepted]
        /// The machines whose terminals of this crew could not be read: their roles are left as they are.
        var unreachable: Set<String>
        /// The terminals the hub's core listed (all of them: the crew's, those of its roles on a machine, and the ones on a machine the
        /// hosts file no longer names), read as `CrewPlanTerminal.read` reads them.
        var terminals: [CrewPlanTerminal]
        /// What the hub's core says of each hub address a remote role's terminal claims (`CrewRemoteHub.Status`).
        var hubStatuses: [String: CrewRemoteHub.Status]

        init(here: Here, hosts: CrewHosts, facts: Facts, accepted: [CrewHostsConsent.Accepted] = [], unreachable: Set<String> = [],
             terminals: [CrewPlanTerminal] = [], hubStatuses: [String: CrewRemoteHub.Status] = [:]) {
            self.here = here
            self.hosts = hosts
            self.facts = facts
            self.accepted = accepted
            self.unreachable = unreachable
            self.terminals = terminals
            self.hubStatuses = hubStatuses
        }
    }

    /// A role of the crew, as the plan reads it.
    struct Role: Equatable, Sendable {
        let name: String
        /// It runs in a git worktree of its own, which a role on another machine cannot (yet).
        let worktree: Bool

        init(name: String, worktree: Bool = false) {
            self.name = name
            self.worktree = worktree
        }
    }

    /// Whether the hub's terminal is there for a remote role to call back to.
    enum Hub: Equatable, Sendable {
        /// Its terminal is running.
        case live
        /// This plan starts it before the remote roles.
        case startsWithThePlan
        /// Not running, and the plan does not start it.
        case absent
        /// Its state could not be read.
        case unknown
        /// Its terminal runs, with this program in front instead of Claude.
        case busy(String)
    }

    /// What asking a machine came to.
    enum Probed: Equatable, Sendable {
        case answered(CrewMachines.Probe)
        /// It could not be asked or did not answer (a command that failed, a timeout, output that says nothing).
        case unanswered
    }

    /// What the plan was told about the world.
    struct Facts: Equatable, Sendable {
        /// `machine.list`; nil when it could not be read (`machinesUnread`), and when nothing in the plan needed it, so it was not asked for.
        var machines: [CrewMachines.Machine]?
        /// Whether it was asked for and failed: only then may the plan say that it could not be read.
        var machinesUnread: Bool
        /// `server.status` of the hub's core; nil when it could not be read.
        var hubVersion: String?
        var hub: Hub
        /// By machine name; a machine that was not asked has no entry.
        var probes: [String: Probed]
        /// By machine name, for a placed role that the core's list does not show there. One with no entry was not asked, which is no
        /// answer: the role is not started.
        var presence: [String: CrewMachines.Presence]

        init(machines: [CrewMachines.Machine]?, hubVersion: String?, hub: Hub, probes: [String: Probed] = [:],
             presence: [String: CrewMachines.Presence] = [:], machinesUnread: Bool = false) {
            self.machines = machines
            self.machinesUnread = machinesUnread
            self.hubVersion = hubVersion
            self.hub = hub
            self.probes = probes
            self.presence = presence
        }
    }

    enum Problem: Equatable, Sendable {
        case worktreeRole
        /// The hosts file names a role the crew does not have.
        case unknownRole
        /// The role placed on a machine is the crew's hub.
        case isTheHub
        /// The hosts file places every role of the crew, so none is the hub.
        case noRoleHere
        case machinesUnreadable
        case unknownMachine
        case machineNotConnected(state: String, why: String?)
        /// The machine that has the name now is not the one the role was launched on.
        case anotherMachine
        /// The machine the role was launched on has this name now.
        case renamed(String)
        /// What a launch notes before it runs (H6) cannot be: this core or the machine's gave no id, or the session's name is not one it can hold.
        case hubCoreUnnamed
        case machineCoreUnnamed
        case sessionUnnamable
        case hubCoreUnknown
        case hubCoreOld(String)
        case machineCoreUnknown
        case machineCoreOld(String)
        case hubNotRunning(String)
        case hubUnknown(String)
        /// Another program than Claude is in front of the hub's terminal.
        case hubBusy(String, program: String)
        /// The core's list does not show the role on the machine, and the machine did not say whether it runs there.
        case terminalsUnreadable
        /// The machine has a live terminal of the crew that the core's list does not show.
        case terminalUnlisted
        /// It was not asked, or it did not answer.
        case machineUnanswered
        case hcMissing
        case claudeMissing
        case rootMissing(String)
        /// The root has a `'` or a `\` (`CrewHostsPath.shellSafe`): nothing is run on the machine for it.
        case unsafeRoot

        /// One plain sentence, for a plan's warning; `role` and `machine` name who it is about, and `session` this core's.
        func message(role: String, machine: String, session: String) -> String {
            switch self {
            case .worktreeRole:
                "\(role) uses a worktree; roles on another machine can't use one yet: set worktree = false or keep it on this Mac"
            case .unknownRole:
                "the hosts file places \(role) on \(machine), but the crew has no such role"
            case .isTheHub:
                "\(role) is the crew's hub, the lead the remote roles call back to; it runs on this Mac, not on \(machine)"
            case .noRoleHere:
                "\(CrewHosts.file) places every role of the crew on a machine, and the lead that they call back to has to run on this Mac: take the lead off its machine"
            case .machinesUnreadable:
                "could not read the machines of this core, so \(machine) cannot be checked"
            case .unknownMachine:
                "\(machine) is not among the machines of this core: add it with \(CrewMachines.advised("machine add", session: session))"
            case .machineNotConnected(let state, let why):
                "\(machine) is not connected (\(state)\(why.map { ": \($0)" } ?? ""))"
            case .anotherMachine:
                "\(role) was started on another machine that was called \(machine); its role is left as it is. If it no longer runs there, "
                    + "place \(role) again, there or elsewhere"
            case .renamed(let now):
                "\(machine) is now called \(now), so \(role) is left as it is: \(CrewMachines.renamedAdvice(role, now: now))"
            case .hubCoreUnnamed:
                "the hub's herdr-core gave no id, so nothing would say that \(role) is its role on \(machine)"
            case .machineCoreUnnamed:
                "herdr-core on \(machine) gave no id, so nothing would tell it from another machine of that name"
            case .sessionUnnamable:
                "the name of this session has characters other than letters, digits, - and _ (or more than 64), so it can't start roles on another machine"
            case .hubCoreUnknown:
                "could not tell which version of herdr-core runs the hub; remote roles need \(CrewRemotePlan.minimumCore) or newer"
            case .hubCoreOld(let version):
                "the hub's herdr-core is \(version); remote roles need \(CrewRemotePlan.minimumCore) or newer. Update it with \(CrewMachines.advised("update", session: session))"
            case .machineCoreUnknown:
                "could not tell which version of herdr-core runs on \(machine); remote roles need \(CrewRemotePlan.minimumCore) or newer"
            case .machineCoreOld(let version):
                "herdr-core on \(machine) is \(version); remote roles need \(CrewRemotePlan.minimumCore) or newer. Update it there with `hc update`"
            case .hubNotRunning(let hub):
                "the hub \(hub) is not running, and nothing in this plan starts it, so \(role) would have nothing to call back to"
            case .hubUnknown(let hub):
                "could not tell whether the hub \(hub) is running"
            case .hubBusy(let hub, let program):
                "the hub \(hub) has \(program) in front, not Claude, so \(role) would have no one to call back to"
            case .terminalsUnreadable:
                "\(role): the terminals of \(machine) could not be read, so nothing says whether it runs there; its role is left as it is"
            case .terminalUnlisted:
                "\(role): \(machine) has a terminal of this crew that this core did not list; its role is left as it is. Preview again"
            case .machineUnanswered:
                "\(machine) did not answer the check of its `hc`, `claude` and checkout, so \(role) cannot be started there"
            case .hcMissing:
                "`hc` is not on the PATH of \(machine)"
            case .claudeMissing:
                "`claude` is not on the PATH of \(machine)"
            case .rootMissing(let root):
                "the checkout \(root) does not exist on \(machine), or cannot be entered"
            case .unsafeRoot:
                "the folder on \(machine) has a ' or \\ in its path; wooloo can't run commands there safely"
            }
        }
    }

    /// What the plan found about one placed role.
    struct Verdict: Equatable, Sendable {
        let role: String
        let machine: String
        let problems: [Problem]
        /// What the machine says the root is (`pwd -P`): a root written through a link is accepted when the role's
        /// process is found there (`CrewHostsPath.compare`). Nil when it was not asked or cannot be entered.
        let resolvedRoot: String?
        /// The role may be started on its machine.
        var ready: Bool { problems.isEmpty }
    }

    /// The crew's hub: the role that remote roles call back to. What the hosts file says, else the board writer when it
    /// runs here, else the first role that does (`docs/crew-remote-hosts.md` §4).
    static func hubRole(hosts: CrewHosts, writer: String, roles: [Role]) -> String? {
        hosts.hubRole(writer: writer, roles: roles.map(\.name))
    }

    /// Why no role may be started on a machine for the state of the hub it would call back to.
    static func hubProblem(_ state: Hub, hub: String) -> Problem? {
        switch state {
        case .live, .startsWithThePlan: nil
        case .absent: .hubNotRunning(hub)
        case .unknown: .hubUnknown(hub)
        case .busy(let program): .hubBusy(hub, program: program)
        }
    }

    /// Why the role placed on `machine`, which the core's list does not show there, may not be started: nil only when the machine
    /// answered that it does not run there (`CrewMachines.Presence.absent`). A machine without `hc` cannot say it, and that is the reason then.
    static func presenceProblem(on machine: String, facts: Facts) -> Problem? {
        switch facts.presence[machine] ?? .unknown(CrewMachines.doubt(about: machine, in: facts.machines) ?? .unanswered) {
        case .absent: nil
        case .unlisted: .terminalUnlisted
        case .unknown(.machinesUnreadable): .machinesUnreadable
        case .unknown(.unknownMachine): .unknownMachine
        case .unknown(.notConnected(let state, let why)): .machineNotConnected(state: state, why: why)
        case .unknown(.anotherMachine): .anotherMachine
        case .unknown(.renamed(let now)): .renamed(now)
        case .unknown(.unanswered): .terminalsUnreadable
        case .unknown(.unusable):
            if case .answered(let probe)? = facts.probes[machine], !probe.hc { .hcMissing } else { .terminalsUnreadable }
        }
    }

    /// A verdict for each role the hosts file places, in the crew's order of roles (roles it names that the crew
    /// does not have come last, in machine order). Nothing for a crew with no placed role. `listed` are the roles whose terminal the
    /// core's list shows on their machine (one that is replaced): any other is ready only if its machine says that it is absent.
    static func verdicts(here: Here, hosts: CrewHosts, writer: String, roles: [Role], facts: Facts, listed: Set<String> = []) -> [Verdict] {
        guard !hosts.isEmpty else { return [] }
        let hub = hubRole(hosts: hosts, writer: writer, roles: roles)
        let placed = hosts.machines.sorted { $0.key < $1.key }
        var ordered: [(machine: String, placement: CrewHosts.Placement)] = []
        for role in roles {
            if let entry = placed.first(where: { $0.value.role == role.name }) { ordered.append((entry.key, entry.value)) }
        }
        for entry in placed where !roles.contains(where: { $0.name == entry.value.role }) { ordered.append((entry.key, entry.value)) }

        return ordered.map { machine, placement in
            var problems: [Problem] = []
            var resolvedRoot: String?
            let role = roles.first { $0.name == placement.role }
            if role == nil { problems.append(.unknownRole) }
            if role?.worktree == true { problems.append(.worktreeRole) }
            if hub == nil { problems.append(.noRoleHere) } else if placement.role == hub { problems.append(.isTheHub) }

            // The machine itself: nothing else is wrong with one that only has another name now.
            if placement.session == here.session, let now = CrewMachines.newName(of: placement, placedOn: machine, in: facts.machines) {
                return Verdict(role: placement.role, machine: machine, problems: problems + [.renamed(now)], resolvedRoot: nil)
            }
            let known = facts.machines?.first { $0.name == machine }
            if facts.machines == nil {
                problems.append(.machinesUnreadable)
            } else if let known {
                if !known.isConnected { problems.append(.machineNotConnected(state: known.state, why: known.why)) }
                switch known.knownVersion {
                case nil: problems.append(.machineCoreUnknown)
                case let version?: if !CoreProtocol.version(version, isAtLeast: minimumCore) { problems.append(.machineCoreOld(version)) }
                }
                if known.isConnected, known.id.map(CrewHosts.validCore) != true { problems.append(.machineCoreUnnamed) }
            } else {
                problems.append(.unknownMachine)
            }

            // The hub's core and terminal.
            if here.core.isEmpty { problems.append(.hubCoreUnnamed) }
            if !CrewNames.validName(here.session) { problems.append(.sessionUnnamable) }
            switch facts.hubVersion {
            case nil: problems.append(.hubCoreUnknown)
            case let version?: if !CoreProtocol.version(version, isAtLeast: minimumCore) { problems.append(.hubCoreOld(version)) }
            }
            if let hub, placement.role != hub, let problem = hubProblem(facts.hub, hub: hub) { problems.append(problem) }

            // A root wooloo cannot put in a command is not probed (see `CrewRemoteFacts`) and has nothing to check.
            if !CrewHostsPath.shellSafe(placement.root) { problems.append(.unsafeRoot) }

            // What the machine said about the role, and then about `hc`, `claude` and the checkout; only a machine that is there can
            // be asked. When it did not say that the role is absent, that is the reason, unless it has no `hc`: then what it lacks is said.
            if known?.isConnected == true, CrewHostsPath.shellSafe(placement.root) {
                if !listed.contains(placement.role), let problem = presenceProblem(on: machine, facts: facts), problem != .hcMissing {
                    return Verdict(role: placement.role, machine: machine, problems: problems + [problem], resolvedRoot: nil)
                }
                switch facts.probes[machine] ?? .unanswered {
                case .unanswered: problems.append(.machineUnanswered)
                case .answered(let probe):
                    if !probe.hc { problems.append(.hcMissing) }
                    if !probe.claude { problems.append(.claudeMissing) }
                    if let physical = probe.physicalRoot {
                        if case .success(let normalized) = CrewHostsPath.normalize(physical) { resolvedRoot = normalized }
                    } else {
                        problems.append(.rootMissing(placement.root))
                    }
                }
            }
            return Verdict(role: placement.role, machine: machine, problems: problems, resolvedRoot: resolvedRoot)
        }
    }

    /// The plan's warnings: each problem of each role as its sentence, once (the hub's problems are the same for every role).
    /// A board writer that the crew places on a machine: it is told not to write the board, which stays on this Mac, so nobody does. Nil when the
    /// writer runs here.
    static func writerProblem(_ writer: String, in hosts: CrewHosts) -> String? {
        hosts.machine(of: writer).map { "\(writer) is the board's writer, but it runs on \($0) and can't write it, so nobody does: choose a writer that runs on this Mac" }
    }

    static func warnings(_ verdicts: [Verdict], session: String) -> [String] {
        var seen: Set<String> = []
        return verdicts.flatMap { verdict in verdict.problems.map { $0.message(role: verdict.role, machine: verdict.machine, session: session) } }
            .filter { seen.insert($0).inserted }
    }
}
