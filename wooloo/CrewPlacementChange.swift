import Foundation

/// Places a role of the crew on a machine, moves it to another place or takes it off to run on this Mac: what the machine picker saves
/// (`openspec/changes/crew-remote-hosts/design.md`, T2, "Moving a role").
///
/// The place that the role leaves is asked first, since the plan starts the role in its new place: a role that still runs in the old one refuses. When
/// the machine there doesn't answer nothing is written, and the person may move it anyway once they accepted what that risks (`Unanswered`).
///
/// **Every change of place starts a new conversation**: the transcript stays in the old one. The recorded conversation is forgotten before the hosts
/// file is written, so that no start resumes it in the new place, also if wooloo ends right after the save.
///
/// **A machine is the id of its core, and its name is only a label** (`CrewMachines.name`): one that was renamed since the launch is asked under its
/// present name, and to place the role there under that name, in the same folder, only corrects the name.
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
        /// As the hosts file names it.
        let machine: String
        /// What core calls it now: the same, unless it was renamed.
        let now: String
        let why: Why
        /// The role that the machine can type to until a Revoke.
        let hub: String

        /// Whether core still lists the machine, so that the plan shows an old copy of the role once it is connected.
        var canBeSeen: Bool { why == .silent }

        var question: String {
            switch why {
            case .silent: "\(CrewPlacementChange.called(machine, now)) doesn't answer, so wooloo can't tell whether \(role) still runs there."
            case .anotherMachine: "\(machine) is now another machine, so wooloo can't ask the one where \(role) was started."
            case .notListed: "\(machine) is no longer among herdr-core's machines, so wooloo can't tell whether \(role) still runs there."
            }
        }

        /// What the person reads before they accept.
        var risk: String {
            let old = why == .anotherMachine ? "the old machine" : now
            return "If it does, two copies of \(role) may be working until you close one. "
                + (canBeSeen ? "The crew's plan says so when \(old) is connected again. " : "wooloo can't see \(old) from this Mac, so it can't tell you. ")
                + "\(role) starts a new conversation in its new place. "
                + "\(why == .anotherMachine ? "The old machine" : now) keeps its access to \(hub) until you press Revoke."
        }
    }

    enum Outcome: Equatable, Sendable {
        /// The hosts file says it, or said it already. `warnings` is what the person should know.
        case saved(CrewHosts, warnings: [String])
        /// Nothing moved: only the name of the role's machine was corrected, and the role goes on as it was.
        case renamed(CrewHosts)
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
        /// What each machine says of the crew's terminals, by its name: the one that the role leaves and the one it goes to are asked at once.
        let presences: (_ placed: [(machine: String, placement: CrewHosts.Placement)], _ crew: String, _ machines: [CrewMachines.Machine]?,
                        _ listed: [CrewMachines.Listed]) -> [String: CrewMachines.Presence]

        /// Core and the machines have `limit` seconds in all, from the first question: the project's lock is held meanwhile, as for a save of the crew.
        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        static func asking(_ connection: CoreConnection, limit: TimeInterval = CrewManifestTransition.Remote.limit) -> Core {
            var began: TimeInterval?
            func deadline() -> TimeInterval {
                let start = began ?? ProcessInfo.processInfo.systemUptime
                began = start
                return start + limit
            }
            return Core(id: connection.hello?.core.id ?? "",
                 terminals: { try connection.call("terminal.list", [:], as: CoreTerminalRows<CoreTerminal>.self).terminals },
                 machines: { try? CrewMachines.list(on: connection, timeout: max(0.1, deadline() - ProcessInfo.processInfo.systemUptime)) },
                 presences: { placed, crew, machines, listed in
                     CrewMachines.presences(of: placed, crew: crew, machines: machines, listed: listed, deadline: deadline(), connection: connection)
                 })
        }
    }

    /// `save` for the project of `directory`, which may be a worktree of it, over the app's connection to `session`: all that the app decides.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func save(_ role: String, from: String?, to place: Place?, accepted: Unanswered?, in directory: String, session: String,
                     connection: CoreConnection, runtimeRoot: URL, stateDirectory: URL = CrewManifestTransition.stateDirectory(),
                     isCancelled: () -> Bool) throws -> Outcome {
        let root = try CrewManifest.mainRootBlocking(of: directory)
        let allowed = CrewHostsAcceptance.files(in: CrewHostsAcceptance.directory(in: runtimeRoot)).accepted(CrewRoot.crewID(root: root))
        return try save(role, from: from, to: place, accepted: accepted, root: root, session: session, core: .asking(connection),
                        wasAllowed: { machine, id in allowed.contains { $0.isFor(machine, core: id) } }, stateDirectory: stateDirectory, isCancelled: isCancelled)
    }

    /// Puts `role` in `place`, nil for this Mac, under the project's lock. `from` is the machine where the person saw it, nil for this Mac: a role that is
    /// somewhere else by now is refused. `accepted` is the `Unanswered` that they accepted to move it anyway; the machine is asked again.
    /// `wasAllowed` is whether the person ever let a role of the crew run on a machine, told by its core's id when it is known: only there can an old copy be, so only that one is asked
    /// before the role goes to it.
    ///
    /// Throws `CrewSaveError`, `CrewHosts.Failure` and `CrewPlanSessions.WriteFailure`; nothing was changed then.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func save(_ role: String, from: String?, to place: Place?, accepted: Unanswered? = nil, root: String, session: String, core: Core,
                     wasAllowed: (_ machine: String, _ core: String?) -> Bool = { _, _ in false }, stateDirectory: URL = CrewManifestTransition.stateDirectory(), lockWait: TimeInterval = CrewProjectLock.wait,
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
        var next = try placing(role, in: place, over: hosts, hub: hub, writer: manifest.board.writer, names: names)

        var warnings: [String] = []
        let crew = CrewRoot.crewID(root: root), old = from.flatMap { machine in hosts.placement(on: machine).map { (machine: machine, placement: $0) } }
        let isSame = place.map { $0.machine == from && next.placement(on: $0.machine)?.root == old?.placement.root } ?? (from == nil)
        // What is already so needs nothing, unless its machine is another one now: then the role is placed again there.
        if isSame, old?.placement.core == nil { return .saved(hosts, warnings: []) }
        let machines = from == nil && place == nil ? nil : core.machines()
        if isSame, let old, !CrewMachines.isAnother(old.machine, than: old.placement, in: machines) {
            // Whether it is the same machine is all that was asked.
            guard machines != nil else { throw CrewSaveError.refused("wooloo could not read the machines of herdr-core, so nothing was changed. Try again.") }
            return .saved(hosts, warnings: [])
        }
        /// What the machine that the role leaves is called now, and whether it was found.
        let found = old.flatMap { CrewMachines.name(of: $0.placement, placedOn: $0.machine, in: machines) }
        if let place, let id = machines?.first(where: { $0.name == place.machine })?.id {
            // One role on a machine, whatever the machine was called when the other one was placed.
            if let other = hosts.sorted.first(where: { $0.placement.role != role && $0.placement.core == id }) {
                throw CrewHosts.Failure.machineTaken(machine: place.machine, role: other.placement.role)
            }
            // The machine where this session launched the role, under its present name: nothing moves.
            if let old, old.placement.core == id, old.placement.session == session, next.placement(on: place.machine)?.root == old.placement.root {
                next = try placing(role, in: place, over: hosts, hub: hub, writer: manifest.board.writer, names: names, keeping: old.placement)
                return .renamed(try CrewHostsStore.update(commonDirectory: commonDirectory, holdingTheLock: true) { _ in next })
            }
        }

        let live = try core.terminals().filter { $0.state == "live" && $0.crewID == crew }
        // Here first: a tab that is left would be a second place for the role, and the plan would resume its conversation.
        if let here = live.first(where: { !$0.address.contains("/") && $0.labels["crew.tab"].map { CrewBoardText.same($0, role) } == true }) {
            throw CrewSaveError.refused("\(role) has a terminal on this Mac (\(here.address)). Close its tab before you move it.")
        }
        try CrewManifestTransition.checkOtherSessions(crew: crew, selected: session, in: stateDirectory) { label, other in
            guard CrewBoardText.same(label, role) else { return }
            throw CrewSaveError.refused("\(role) has a terminal on this Mac in session \(other). Close its tab there before you move it.")
        }
        func shown(on machine: String) -> CoreTerminal? {
            live.first { Self.machine(of: $0) == machine && $0.labels["crew.tab"].map { CrewBoardText.same($0, role) } == true }
        }
        let listed = live.map { CrewMachines.Listed(address: $0.address, isLive: true, tab: $0.labels["crew.tab"]) }
        let now = found ?? old?.machine
        var asked = old.map { [(machine: now ?? $0.machine, placement: $0.placement)] } ?? []
        // The launch's notes are gone when the role left it before, so nothing in the hosts file tells of an old copy there.
        if let place, place.machine != now, wasAllowed(place.machine, machines?.first(where: { $0.name == place.machine })?.id) { asked.append((place.machine, .init(role: role, root: place.root, session: nil))) }
        let presences = asked.isEmpty ? [:] : core.presences(asked, crew, machines, listed)
        if let old, let now {
            switch judge(old.placement, on: old.machine, now: now, session: session, core: core.id, presence: presences[now] ?? .unknown(.machinesUnreadable),
                         shown: shown(on: now)?.labels) {
            case .free: break
            case .warned(let why): warnings.append(why)
            case .refused(let why): throw CrewSaveError.refused(why)
            case .unanswered(let why):
                let unanswered = Unanswered(role: role, machine: old.machine, now: now, why: why, hub: hub ?? manifest.board.writer)
                // On the machine that does not answer the role could not be started anyway.
                if place?.machine == now, why != .anotherMachine {
                    throw CrewSaveError.refused("\(unanswered.question) Its folder can't be changed until \(now) answers.")
                }
                guard accepted == unanswered else { return .unanswered(unanswered) }
            }
            if old.placement.session != nil {
                warnings.append("\(CrewMachines.isAnother(old.machine, than: old.placement, in: machines) && found == nil ? "The old \(old.machine)" : now) keeps its access to \(hub ?? manifest.board.writer) until you press Revoke")
            }
        }
        if let place, let there = shown(on: place.machine) {
            if case .anotherCore(let theirs) = CrewStarHealth.origin(labels: there.labels, core: core.id, placedSession: nil, labelsExpected: true, session: session) {
                throw CrewSaveError.refused(startedByAnother(role, on: place.machine, now: place.machine, session: theirs) + " before you place \(role) there.")
            }
            throw CrewSaveError.refused("\(place.machine) has a terminal that says it is \(role) (\(there.address)). Close it there before you place \(role) on \(place.machine).")
        }
        if let place, place.machine != now, let presence = presences[place.machine] {
            switch presence {
            case .absent: break
            case .unlisted:
                throw CrewSaveError.refused("\(place.machine) has a terminal of this crew that this core did not list. "
                    + "Close it on \(place.machine) before you place \(role) there.")
            case .unknown:
                warnings.append("\(place.machine) could not be checked, and a role of this crew was allowed to run there before: if an old copy of \(role) "
                    + "still runs there, it is \(role) again, with its old conversation, once \(place.machine) answers")
            }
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

    /// How a sentence names a machine for the first time, at its end.
    private static func named(_ machine: String, _ now: String) -> String { machine == now ? machine : "\(machine), now called \(now)" }
    /// The same, before its verb.
    private static func called(_ machine: String, _ now: String) -> String { named(machine, now) + (machine == now ? "" : ",") }

    private static func startedByAnother(_ role: String, on machine: String, now: String, session: String?) -> String {
        "Another herdr-core started \(role) on \(named(machine, now)) (\(session.map { "its session is called \($0); " } ?? "")it may be on another Mac). Stop it on \(now)"
    }

    /// What the machine that the role leaves, which core calls `now`, does to the move. `shown` are the labels of the role's live terminal there, when core lists one: they are
    /// read only of the machine that the role was placed on, not of another that has its name now.
    static func judge(_ placement: CrewHosts.Placement, on machine: String, now: String, session: String, core: String, presence: CrewMachines.Presence,
                      shown: [String: String]?) -> Verdict {
        let role = placement.role, isHere = placement.session.map { $0 == session } ?? true
        let elsewhere = "\(role) was started from session \(placement.session ?? ""); move it from there or stop it first"
        if presence == .unknown(.anotherMachine) { return isHere ? .unanswered(.anotherMachine) : .refused(elsewhere) }
        if let shown {
            if case .anotherCore(let theirs) = CrewStarHealth.origin(labels: shown, core: core, placedSession: placement.session,
                                                                     labelsExpected: placement.core != nil, session: session) {
                return .refused(startedByAnother(role, on: machine, now: now, session: theirs) + " before you move it.")
            }
            return .refused(isHere ? "\(role) has a terminal on \(named(machine, now)). Close it there before you move it." : elsewhere)
        }
        // A session whose launch noted no core's id says nothing of which machine this one is.
        if !isHere { return presence == .absent && placement.core != nil ? .free : .refused(elsewhere) }
        switch presence {
        case .absent: return .free
        case .unlisted:
            return .refused("\(called(machine, now)) has a terminal of this crew that this core did not list. Close it on \(now) before you move \(role).")
        case .unknown(.machinesUnreadable):
            return .refused("wooloo could not read the machines of herdr-core, so \(machine) can't be asked whether \(role) runs there. Try again.")
        case .unknown where placement.session == nil:
            // It was not launched from this checkout since it was placed.
            return .warned("\(called(machine, now)) could not be checked: if \(role) runs there, it goes on until you close it")
        case .unknown(.unknownMachine): return .unanswered(.notListed)
        case .unknown: return .unanswered(.silent)
        }
    }

    /// `hosts` with the role in `place` and without what its last launch noted, unless `kept` is that launch. The hub stays the one it was: whose place changes may be the one that the
    /// file's silence would choose, and the machines have access to the terminal of the hub that is.
    static func placing(_ role: String, in place: Place?, over hosts: CrewHosts, hub: String?, writer: String, names: [String],
                        keeping kept: CrewHosts.Placement? = nil) throws -> CrewHosts {
        var next = hosts.removing(role: role)
        if let place { next = try next.placing(role: role, on: place.machine, root: place.root, session: kept?.session, core: kept?.core) }
        if !next.isEmpty, let hub, next.hubRole(writer: writer, roles: names) != hub { next.hub = hub }
        return next
    }

    private static func machine(of terminal: CoreTerminal) -> String? {
        terminal.address.firstIndex(of: "/").map { String(terminal.address[..<$0]) }
    }

    private static func refused(_ problem: CrewRemotePlan.Problem, _ role: String, _ machine: String, _ session: String) -> CrewSaveError {
        .refused(problem.message(role: role, machine: machine, session: session) + ".")
    }
}
