import Foundation

/// Where the roles of a crew run, as the Crew tab says it (`openspec/changes/crew-remote-hosts/design.md`, phase 5, "The roster"): the machine of
/// each role that has one, why it may not reach the hub or be seen, and a copy of a role on a machine where the crew does not place it. It is made
/// of what core's list and the hosts file say: no machine is asked, and it changes nothing. Pure.
struct CrewRosterStar: Equatable, Sendable {
    /// A role that the crew places on a machine.
    struct Place: Equatable, Sendable {
        let machine: String
        /// Its live terminal there, as this core names it; nil when the list shows none.
        var address: String?
        /// The command of a terminal of this Mac that opens it: wooloo shows no terminal of another machine.
        var openCommand: String?
        /// What a person should know; nil when it runs and reaches the hub.
        var line: String?
        var isWarning = false
    }

    /// A live terminal that says it is the role, on a machine where the crew does not place it: the role was moved while its old machine did not
    /// answer, for one. Two agents may be working as the role until one is closed.
    struct Copy: Equatable, Sendable {
        let machine: String
        let address: String
        /// The command of a terminal of this Mac that ends it.
        let endCommand: String

        var line: String { "\(machine) has a terminal that says it is this role too (\(address)). If its agent still runs, two are working as one." }
    }

    var places: [String: Place] = [:]
    var copies: [String: Copy] = [:]
    /// The board's writer runs on a machine, so nobody writes the board.
    var writerProblem: String?
    /// Why it isn't known where the roles run.
    var problem: String?

    static let unreadableHosts = "\(CrewHosts.file) can’t be read, so wooloo doesn’t know which roles run on other machines. Fix that file."

    private static func writerProblem(_ writer: String, in hosts: CrewHosts) -> String? {
        CrewRemotePlan.writerProblem(writer, in: hosts).map { $0 + "." }
    }

    /// Why the `writer` of the crew of `directory` can't write its board. A hosts file that can't be read is said by the roster and the plan.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func writerProblem(_ writer: String, root directory: String) -> String? {
        guard let checkout = CrewPlanner.mainCheckout(of: directory),
              case .hosts(let hosts) = CrewHostsStore.load(path: checkout + "/.git/" + CrewHosts.file) else { return nil }
        return writerProblem(writer, in: hosts)
    }

    /// `terminals` is core's whole list, `machines` is asked only when a role is placed, so never for a crew of this Mac.
    static func read(roles: [String], writer: String?, crew: String, hosts loaded: CrewHostsFile.Loaded, terminals: [CrewPlanTerminal],
                     here: CrewRemotePlan.Here, machines: () -> [CrewMachines.Machine]?) -> CrewRosterStar {
        var star = CrewRosterStar(), hosts = CrewHosts()
        switch loaded {
        case .missing: break
        // Any terminal of a machine could be the role that is placed there.
        case .unreadable: return CrewRosterStar(problem: unreadableHosts)
        case .hosts(let read): hosts = read
        }
        let input = CrewRemotePlan.Input(here: here, hosts: hosts, facts: .init(machines: nil, hubVersion: nil, hub: .absent), terminals: terminals)
        for role in roles {
            guard let claim = CrewPlanner.claim(of: role, resuming: nil, crew: crew, in: input) else { continue }
            star.copies[role] = Copy(machine: claim.machine, address: claim.address,
                                     endCommand: CrewMachines.command("kill \(claim.address)", session: here.session))
        }
        star.writerProblem = writer.flatMap { writerProblem($0, in: hosts) }
        guard !hosts.isEmpty else { return star }
        let known = machines(), hubRole = hosts.hubRole(writer: writer ?? "", roles: roles)
        for role in roles {
            guard let machine = hosts.machine(of: role), let placement = hosts.placement(on: machine) else { continue }
            var place = Place(machine: machine)
            let own = terminals.filter { $0.state == "live" && CrewPlanner.crewOf($0, is: crew) }
            if let there = own.first(where: { CrewPlanner.placedRole(of: $0, hosts: hosts) == role }) {
                place.address = there.address
                place.openCommand = CrewMachines.command("attach \(there.address)", session: here.session)
                place.line = caution(about: there, placement: placement, hosts: hosts, crew: crew, hubRole: hubRole, terminals: terminals, here: here)
                    .map { words($0, hub: hubRole ?? "the lead") }
                place.isWarning = place.line != nil
            } else {
                (place.line, place.isWarning) = unseen(on: machine, placement: placement, in: known)
            }
            if let local = own.first(where: { !$0.address.contains("/") && $0.label("crew.tab").map { CrewBoardText.same($0, role) } == true }) {
                place.line = "It has a terminal on this Mac too (\(local.address)), and the crew places it on \(machine): close one"
                place.isWarning = true
            }
            star.places[role] = place
        }
        return star
    }

    /// What is known when core's list could not be read: where the roles are, and nothing of whether they run.
    var unread: CrewRosterStar {
        var star = CrewRosterStar(writerProblem: writerProblem, problem: problem)
        star.places = places.mapValues { Place(machine: $0.machine, line: "Could not be checked") }
        return star
    }

    // MARK: The words

    /// A role with no terminal in the list. The list leaves out a machine that does not answer, so this is never "not running".
    private static func unseen(on machine: String, placement: CrewHosts.Placement, in machines: [CrewMachines.Machine]?) -> (String, Bool) {
        let mayRun = placement.session == nil ? "" : ": it may still run there"
        guard let machines else { return ("Could not read herdr-core’s machines", true) }
        guard let found = machines.first(where: { $0.name == machine }) else { return ("\(machine) is not among herdr-core’s machines\(mayRun)", true) }
        if CrewMachines.isAnother(machine, than: placement, in: machines) { return ("\(machine) is now another machine, not the one where it was started", true) }
        return found.isConnected ? ("No terminal seen on \(machine)", false) : ("\(machine) is not connected\(mayRun)", true)
    }

    /// The rule of `wooloo-crew` (`CrewRemoteMessaging.caution`), with what the list says of the hub.
    private static func caution(about terminal: CrewPlanTerminal, placement: CrewHosts.Placement, hosts: CrewHosts, crew: String, hubRole: String?,
                                terminals: [CrewPlanTerminal], here: CrewRemotePlan.Here) -> CrewRemoteMessaging.Caution? {
        let origin = CrewPlanner.origin(of: terminal, hosts: hosts, here: here), claimed = CrewRemoteMessaging.claimedHub(by: terminal.labels)
        let hub = claimed.map { claimed -> CrewRemoteMessaging.HubReading in
            guard let found = terminals.first(where: { $0.address == claimed.address }) else { return .init(status: .gone, front: .ended, role: nil) }
            let core = found.label("crew.core"), front = CrewStarHealth.hub(found.hubRead)
            // A list may say nothing of what is in front: then nothing is said of it here either.
            return .init(status: found.state == "live" ? .live(core: core) : .finished(core: core), front: front == .unknown ? .agent : front,
                         role: found.label("crew.tab"))
        }
        return CrewRemoteMessaging.caution(origin: origin, placedSession: placement.session, claimed: claimed, hub: hub,
                                           chosen: CrewStarHealth.chosenHub(in: terminals.map(\.star), crew: crew, hubRole: hubRole))
    }

    private static func words(_ caution: CrewRemoteMessaging.Caution, hub: String) -> String {
        switch caution {
        case .cannotReach(let why): "Can’t reach \(hub) until you start the crew again: \(why)"
        case .anotherSession(let session): "Started from \(session.map { "session \($0)" } ?? "another session"), so it answers to that session’s hub"
        case .anotherCore: "Started by another herdr-core, which may be on another Mac"
        case .hubNotClaude(_, _, let front): "\(hub) isn’t running Claude (\(front) is in front), so it gets no answer"
        case .unknown: "Could not check whether it reaches \(hub)"
        }
    }
}

extension CrewPlanTerminal {
    /// What a plan reads of a terminal that the app has listed.
    init(_ terminal: CoreTerminal) {
        self.init(address: terminal.address, state: terminal.state, labels: terminal.labels, pid: terminal.pid.flatMap(UInt64.init(exactly:)),
                  createdMs: terminal.createdMs, cwd: terminal.cwd,
                  foreground: terminal.foreground.map { .init(pid: $0.pid.flatMap(UInt64.init(exactly:)), argv: $0.argv, cwd: $0.cwd) },
                  statusApp: terminal.status?.app, statusState: terminal.status?.state)
    }
}
