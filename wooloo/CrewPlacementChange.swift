import Foundation

/// Places a role of the crew on a machine, moves it to another place or takes it off to run on this Mac: what the machine picker saves
/// (`openspec/changes/crew-remote-hosts/design.md`, T2, "Moving a role").
///
/// The place that the role leaves is asked first, since the plan starts the role in its new place: a role that still runs in the old one refuses. When
/// the machine there doesn't answer nothing is written, and the person may move it anyway once they accepted what that risks (`Unanswered`).
///
/// **Every change of place starts a new conversation**: the transcript stays in the old one. The recorded conversation is forgotten before the hosts
/// file is written, so that no start resumes it in the new place, also if wooloo ends right after the save.
enum CrewPlacementChange {
    /// A place on a machine; nil, where one is asked for, is this Mac.
    struct Place: Equatable, Sendable {
        let machine: String
        let root: String
    }

    /// The machine where this session started the role can't say whether it still runs there. It is what the person accepts to move the role anyway:
    /// an acceptance counts only while all of it is still so.
    struct Unanswered: Equatable, Sendable {
        enum Why: Equatable, Sendable {
            /// It is not connected, or it gave no answer that can be read.
            case silent
            /// The name leads to another machine now, and nothing that it says is about the old one.
            case anotherMachine
            /// Core has no machine of that name.
            case notListed
        }

        let role: String
        let machine: String
        let why: Why
        /// Whether core still lists the machine, so that the plan shows an old copy of the role once it is connected.
        let canBeSeen: Bool
        /// The role that the machine can type to until a Revoke.
        let hub: String

        var question: String {
            switch why {
            case .silent: "\(machine) doesn't answer, so wooloo can't tell whether \(role) still runs there."
            case .anotherMachine: "\(machine) is now another machine, so wooloo can't ask the one where \(role) was started."
            case .notListed: "\(machine) is no longer among herdr-core's machines, so wooloo can't tell whether \(role) still runs there."
            }
        }

        /// What the person reads before they accept.
        var risk: String {
            let old = why == .anotherMachine ? "the old machine" : machine
            return "If it does, two copies of \(role) may be working until you close one. "
                + (canBeSeen ? "The crew's plan says so when \(old) is connected again. " : "wooloo can't see \(old) from this Mac, so it can't tell you. ")
                + "\(role) starts a new conversation in its new place. "
                + "\(why == .anotherMachine ? "The old machine" : machine) keeps its access to \(hub) until you press Revoke."
        }
    }

    enum Outcome: Equatable, Sendable {
        /// The hosts file says it, or said it already. `warnings` is what the person should know.
        case saved(CrewHosts, warnings: [String])
        /// Nothing was written.
        case unanswered(Unanswered)
    }

    /// What is asked of core, over the connection of the save.
    struct Core {
        /// The permanent id of the core of the session.
        let id: String
        let terminals: () throws -> [CoreTerminal]
        /// `machine.list`, nil when it could not be read.
        let machines: () -> [CrewMachines.Machine]?
        let presence: (_ placement: CrewHosts.Placement, _ machine: String, _ crew: String, _ machines: [CrewMachines.Machine]?,
                       _ listed: [CrewMachines.Listed]) -> CrewMachines.Presence

        /// The machine has `limit` seconds to answer: the project's lock is held meanwhile, as for a save of the crew.
        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        static func asking(_ connection: CoreConnection, limit: TimeInterval = CrewManifestTransition.Remote.limit) -> Core {
            Core(id: connection.hello?.core.id ?? "",
                 terminals: { try connection.call("terminal.list", [:], as: CoreTerminalRows<CoreTerminal>.self).terminals },
                 machines: { try? CrewMachines.list(on: connection, timeout: limit) },
                 presence: { placement, machine, crew, machines, listed in
                     CrewMachines.presence(of: placement, crew: crew, on: machine, machines: machines, listed: listed, limit: limit, connection: connection)
                 })
        }
    }

    /// Puts `role` in `place`, nil for this Mac, under the project's lock. `from` is the machine where the person saw it, nil for this Mac: a role that is
    /// somewhere else by now is refused. `accepted` is the `Unanswered` that they accepted to move it anyway; the machine is asked again.
    ///
    /// Throws `CrewSaveError`, `CrewHosts.Failure` and `CrewPlanSessions.WriteFailure`; nothing was changed then.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func save(_ role: String, from: String?, to place: Place?, accepted: Unanswered? = nil, root: String, session: String, core: Core,
                     stateDirectory: URL = CrewManifestTransition.stateDirectory(), lockWait: TimeInterval = CrewProjectLock.wait,
                     isCancelled: () -> Bool = { false }, afterForgetting: () throws -> Void = {}) throws -> Outcome {
        let commonDirectory = try CrewRoot.commonDirectory(of: root, git: CrewManifest.workspaceGit)
        let lock = try CrewProjectLock(commonDirectory: commonDirectory, wait: lockWait, isCancelled: isCancelled)
        defer { lock.release() }
        let (manifest, _) = try CrewPlanner.load(root: root)
        let hosts: CrewHosts
        switch CrewHostsStore.load(path: CrewBoardPath.join(commonDirectory, CrewHosts.file)) {
        case .missing: hosts = CrewHosts()
        case .hosts(let held): hosts = held
        case .unreadable: throw CrewHostsStore.Unreadable()
        }
        let known = manifest.roles.first { $0.name == role }
        // One that the crew no longer has can still be taken off its machine.
        guard known != nil || (place == nil && from != nil) else { throw CrewSaveError.refused("The crew has no role \(role).") }
        guard hosts.machine(of: role) == from else {
            throw CrewSaveError.refused("\(role) was moved meanwhile: it is \(hosts.machine(of: role).map { "on \($0)" } ?? "on this Mac") now. Nothing was changed.")
        }
        let names = manifest.roles.map(\.name), hub = hosts.hubRole(writer: manifest.board.writer, roles: names)
        if let place {
            if known?.worktree == true { throw refused(.worktreeRole, role, place.machine, session) }
            if role == hub { throw refused(.isTheHub, role, place.machine, session) }
        }
        let next = try placing(role, in: place, over: hosts, hub: hub, writer: manifest.board.writer, names: names)

        var warnings: [String] = []
        let crew = CrewRoot.crewID(root: root), old = from.flatMap { machine in hosts.placement(on: machine).map { (machine: machine, placement: $0) } }
        let isSame = place.map { $0.machine == from && next.placement(on: $0.machine)?.root == old?.placement.root } ?? (from == nil)
        // What is already so needs nothing, unless its machine is another one now: then the role is placed again there.
        if isSame, old?.placement.core == nil { return .saved(hosts, warnings: []) }
        let machines = from == nil ? nil : core.machines()
        if isSame, let old, !CrewMachines.isAnother(old.machine, than: old.placement, in: machines) { return .saved(hosts, warnings: []) }

        let live = try core.terminals().filter { $0.state == "live" && $0.crewID == crew }
        // Here first: a tab that is left would be a second place for the role, and the plan would resume its conversation.
        if let here = live.first(where: { !$0.address.contains("/") && $0.labels["crew.tab"].map { CrewBoardText.same($0, role) } == true }) {
            throw CrewSaveError.refused("\(role) has a terminal on this Mac (\(here.address)). Close its tab before you move it.")
        }
        try CrewManifestTransition.checkOtherSessions(crew: crew, selected: session, in: stateDirectory) { label, other in
            guard CrewBoardText.same(label, role) else { return }
            throw CrewSaveError.refused("\(role) has a terminal on this Mac in session \(other). Close its tab there before you move it.")
        }
        if let old {
            let listed = live.map { CrewMachines.Listed(address: $0.address, isLive: true, tab: $0.labels["crew.tab"]) }
            let presence = core.presence(old.placement, old.machine, crew, machines, listed)
            let shown = live.first { CrewRemoteMessaging.isRecipient(address: $0.address, role: $0.labels["crew.tab"] ?? "", hosts: hosts) && machine(of: $0) == old.machine }
            switch judge(old.placement, on: old.machine, session: session, core: core.id, presence: presence, shown: shown?.labels) {
            case .free: break
            case .warned(let why): warnings.append(why)
            case .refused(let why): throw CrewSaveError.refused(why)
            case .unanswered(let why):
                let unanswered = Unanswered(role: role, machine: old.machine, why: why, canBeSeen: isListed(old, in: machines), hub: hub ?? manifest.board.writer)
                // On the machine that does not answer the role could not be started anyway.
                if place?.machine == old.machine, why != .anotherMachine {
                    throw CrewSaveError.refused("\(unanswered.question) Its folder can't be changed until \(old.machine) answers.")
                }
                guard accepted == unanswered else { return .unanswered(unanswered) }
            }
            if old.placement.session != nil {
                warnings.append("\(CrewMachines.isAnother(old.machine, than: old.placement, in: machines) ? "The old \(old.machine)" : old.machine) keeps its access to \(hub ?? manifest.board.writer) until you press Revoke")
            }
        }
        if let place, let there = live.first(where: { machine(of: $0) == place.machine && $0.labels["crew.tab"].map { CrewBoardText.same($0, role) } == true }) {
            throw CrewSaveError.refused("\(place.machine) has a terminal that says it is \(role) (\(there.address)). Close it there before you place \(role) on \(place.machine).")
        }
        if isCancelled() { throw CancellationError() }

        // First the conversation: stopping between the two leaves the role where it was, with a new conversation, and never the old one in the new place.
        let record = CrewPlanSessions.read(path: CrewBoardPath.join(commonDirectory, CrewPlanSessions.file))[role]
        try CrewPlanSessions.forget(commonDirectory: commonDirectory, name: role, isCancelled: isCancelled)
        do {
            try afterForgetting()
            return .saved(try CrewHostsStore.update(commonDirectory: commonDirectory, holdingTheLock: true) { _ in next }, warnings: warnings)
        } catch {
            if let record { try? CrewPlanSessions.record(commonDirectory: commonDirectory, name: role, agent: record.agent, session: record.session) }
            throw error
        }
    }

    // MARK: The rules

    enum Verdict: Equatable {
        case free
        case warned(String)
        case refused(String)
        case unanswered(Unanswered.Why)
    }

    /// What the machine that the role leaves does to the move. `shown` are the labels of the role's live terminal there, when core lists one: they are
    /// read only of the machine that the role was placed on, not of another that has its name now.
    static func judge(_ placement: CrewHosts.Placement, on machine: String, session: String, core: String, presence: CrewMachines.Presence,
                      shown: [String: String]?) -> Verdict {
        let role = placement.role, isHere = placement.session.map { $0 == session } ?? true
        let elsewhere = "\(role) was started from session \(placement.session ?? ""); move it from there or stop it first"
        if presence == .unknown(.anotherMachine) { return isHere ? .unanswered(.anotherMachine) : .refused(elsewhere) }
        if let shown {
            if case .anotherCore(let theirs) = CrewStarHealth.origin(labels: shown, core: core, placedSession: placement.session,
                                                                     labelsExpected: placement.core != nil, session: session) {
                return .refused("Another herdr-core started \(role) on \(machine) (\(theirs.map { "its session is called \($0); " } ?? "")it may be on another Mac). "
                    + "Stop it on \(machine) before you move it.")
            }
            return .refused(isHere ? "\(role) has a terminal on \(machine). Close it there before you move it." : elsewhere)
        }
        // A session whose launch noted no core's id says nothing of which machine this one is.
        if !isHere { return presence == .absent && placement.core != nil ? .free : .refused(elsewhere) }
        switch presence {
        case .absent: return .free
        case .unlisted:
            return .refused("\(machine) has a terminal of this crew that this core did not list. Close it on \(machine) before you move \(role).")
        case .unknown(.machinesUnreadable):
            return .refused("wooloo could not read the machines of herdr-core, so \(machine) can't be asked whether \(role) runs there. Try again.")
        case .unknown where placement.session == nil:
            // It was not launched from this checkout since it was placed.
            return .warned("\(machine) could not be checked: if \(role) runs there, it goes on until you close it")
        case .unknown(.unknownMachine): return .unanswered(.notListed)
        case .unknown: return .unanswered(.silent)
        }
    }

    /// `hosts` with the role in `place` and without what its last launch noted. The hub stays the one it was: whose place changes may be the one that the
    /// file's silence would choose, and the machines have access to the terminal of the hub that is.
    static func placing(_ role: String, in place: Place?, over hosts: CrewHosts, hub: String?, writer: String, names: [String]) throws -> CrewHosts {
        var next = hosts.removing(role: role)
        if let place { next = try next.placing(role: role, on: place.machine, root: place.root) }
        if !next.isEmpty, let hub, next.hubRole(writer: writer, roles: names) != hub { next.hub = hub }
        return next
    }

    /// Whether core lists the machine where the role was started, so that its terminals can be seen: by its core's id, whatever its name is now.
    private static func isListed(_ old: (machine: String, placement: CrewHosts.Placement), in machines: [CrewMachines.Machine]?) -> Bool {
        (machines ?? []).contains { machine in old.placement.core.map { machine.id == $0 } ?? (machine.name == old.machine) }
    }

    private static func machine(of terminal: CoreTerminal) -> String? {
        terminal.address.firstIndex(of: "/").map { String(terminal.address[..<$0]) }
    }

    private static func refused(_ problem: CrewRemotePlan.Problem, _ role: String, _ machine: String, _ session: String) -> CrewSaveError {
        .refused(problem.message(role: role, machine: machine, session: session) + ".")
    }
}
