import Foundation
import WoolooTerminalEngine

extension CrewLauncher {
    /// Restarting roles' Claude to apply an update (#504).
    enum Restart {
        /// `claude --resume` could not resume `session` (or it is not a usable id): the role stays stopped, and no new
        /// conversation is started in its place.
        struct CouldNotResume: Error, Equatable { let session: String }

        struct Entry: Equatable, Sendable {
            let role: String
            let outcome: CrewRestart.Outcome
            /// The machine that the role runs on, nil for this Mac.
            var machine: String?
        }

        struct Report: Equatable, Sendable {
            var entries: [Entry] = []
            /// What the launches said on the way (a role that waits for an answer, a prompt that changed).
            var warnings: [String] = []

            var lines: [String] { entries.map { $0.outcome.line(role: $0.role, on: $0.machine) } }
            var failed: Bool { entries.contains { $0.outcome.isFailure } }
        }
    }

    /// Restarts `roles` one at a time, in the order given: each is checked again when its turn comes, exits (`/exit`), and
    /// resumes the conversation it was launched with by the plan Bring Up makes, kept to that role. Each role takes the
    /// project's lock for its own exit and resume only, so a message between roles never waits for the whole crew. A role
    /// that may not restart is left as it is, and the report says why; none of them can start a new conversation.
    ///
    /// A role on a machine is restarted in its own terminal there, so nothing gets a new access and nothing is asked of the person (`Far`).
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func restart(roles: [String], root: String, space: String, appSpace: String?, on connection: CoreConnection,
                        hc: String, session: String, crewCLI: URL, runtimeRoot: URL = HerdrRuntimePaths.supportRoot,
                        cancellation: ProcessCancellation?, tools: Tools = .live,
                        acceptance: CrewClaudeAcceptance? = nil) throws -> Restart.Report {
        let commonDirectory = try words { try CrewRoot.commonDirectory(of: root, git: tools.host.git) }
        var report = Restart.Report()
        var cancelled = false
        for role in roles {
            if cancellation?.isCancelled == true { cancelled = true }
            if cancelled {
                report.entries.append(.init(role: role, outcome: .leftAlone("cancelled")))
                continue
            }
            var machine: String?
            do {
                let (outcome, warnings) = try restartOne(role, on: &machine, root: root, space: space, appSpace: appSpace, on: connection, hc: hc,
                                                         session: session, crewCLI: crewCLI, runtimeRoot: runtimeRoot,
                                                         commonDirectory: commonDirectory, cancellation: cancellation, tools: tools,
                                                         acceptance: acceptance ?? CrewClaudeAcceptance.files(in: CrewClaudeAcceptance.directory(in: runtimeRoot)))
                report.entries.append(.init(role: role, outcome: outcome, machine: machine))
                report.warnings += warnings
            } catch is CancellationError {
                cancelled = true
                report.entries.append(.init(role: role, outcome: .leftAlone("cancelled")))
            } catch {
                var message = Run.describe(error)
                while message.hasSuffix(".") { message.removeLast() }
                report.entries.append(.init(role: role, outcome: .failed(message), machine: machine))
            }
        }
        return report
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    private static func restartOne(_ role: String, on machine: inout String?, root: String, space: String, appSpace: String?, on connection: CoreConnection,
                                   hc: String, session: String, crewCLI: URL, runtimeRoot: URL, commonDirectory: String,
                                   cancellation: ProcessCancellation?, tools: Tools,
                                   acceptance: CrewClaudeAcceptance) throws -> (CrewRestart.Outcome, [String]) {
        func checkCancelled() throws { if cancellation?.isCancelled == true { throw CancellationError() } }
        try checkCancelled()
        // Held for this role's exit and resume: one command at a time changes a project.
        let lock = try CrewProjectLock(commonDirectory: commonDirectory, wait: tools.timing.lockWait,
                                       isCancelled: { cancellation?.isCancelled == true })
        defer { lock.release() }

        let (manifest, text) = try CrewPlanner.load(root: root)
        guard manifest.isEditable else { throw Failure(CrewPlanner.unsupported) }
        guard let definition = manifest.sessionRole(role), definition.kind == .claude else {
            return (.leftAlone("it is not a Claude role"), [])
        }
        let crew = CrewPlanner.crewID(root: root)
        let hostsPath = CrewBoardPath.join(commonDirectory, CrewHosts.file)
        let loaded = CrewHostsStore.load(path: hostsPath)
        var far: Far?
        defer { far?.lock.release() }
        let terminals = try CrewPlanTerminal.read(on: connection, crew: crew)
        let here = CrewPlanner.crewTerminals(terminals, crew: crew).filter { $0.labels["crew.tab"] == role && $0.state == "live" }
        let placedOn: String? = if case .hosts(let hosts) = loaded { hosts.machine(of: role) } else { nil }
        // The hub that a hand placed on a machine and that runs here is restarted here (below).
        if let placedOn, case .hosts(let hosts) = loaded, here.isEmpty || !CrewPlanner.terminals(of: role, on: placedOn, crew: crew, in: terminals).isEmpty {
            machine = placedOn
            guard here.isEmpty else { return (.leftAlone("it has a terminal on this Mac too (\(here[0].address)); close one"), []) }
            switch try Far.read(role, on: placedOn, hosts: hosts, manifest: manifest, crew: crew, session: session, commonDirectory: commonDirectory, connection: connection) {
            case .success(let read): far = read
            case .failure(let why): return (.leftAlone(why.message), [])
            }
        } else if here.isEmpty, case .unreadable = loaded {
            return (.leftAlone(Run.describe(CrewHostsStore.Unreadable())), [])
        }
        guard let terminal = far?.terminal ?? here.first else { return (.leftAlone("not running"), []) }
        // The id the resume will type, and the options it relaunches with, are checked before `/exit`: a refusal after it
        // would leave the role stopped for nothing.
        guard let conversation = terminal.labels["crew.session"], CrewPlanSessions.validSession(conversation) else {
            return (.leftAlone("its conversation id is not usable; \(CrewRestart.manualWay)"), [])
        }
        // The hub's prompt says which roles run on machines, and no other prompt depends on the hosts file. One that cannot be read leaves the hub as it
        // is, before `/exit`: the hub is the role the manifest names, or the one a machine was given access to (the file may name another).
        let roles = manifest.roles.map { CrewRemotePlan.Role(name: $0.name, worktree: $0.worktree) }
        func remote(_ hosts: CrewHosts) -> Run.Remote? {
            let hub = CrewRemotePlan.hubRole(hosts: hosts, writer: manifest.board.writer, roles: roles)
            guard hub == role else { return nil }
            // A file edited by hand may place the hub itself. A plan warns of it, and starts no closed hub there or here; one that runs here is running all
            // the same. So its restart is a local one, and its prompt names the others.
            let others = hosts.removing(role: role)
            return others.isEmpty ? nil : Run.Remote(hosts: others, hub: hub)
        }
        var hubRemote: Run.Remote?
        switch loaded {
        case _ where far != nil: break
        case .missing: break
        case .hosts(let hosts): hubRemote = remote(hosts)
        case .unreadable:
            if terminal.labels[CrewRemoteHub.markLabel] != nil || CrewRemotePlan.hubRole(hosts: CrewHosts(), writer: manifest.board.writer, roles: roles) == role {
                return (.leftAlone(Run.describe(CrewHostsStore.Unreadable())), [])
            }
        }
        let environment = try words { try CrewPlanInputs.environment(for: manifest, host: tools.host, freshRoles: []) }
        do { try acceptance.authorizeRestart(environment.claude, crew: crew) } catch {
            return (.leftAlone(Run.describe(error)), [])
        }

        let placedHosts = far?.remote.hosts ?? CrewHosts(), listed = far?.terminals ?? terminals
        let own = CrewPlanner.crewTerminals(listed, crew: crew, hosts: placedHosts)
        let before = CrewPlanner.state(space: CrewPlanner.placement(own, wanted: appSpace, project: crew), terminals: own)
        let place = before.workspace?.id ?? CrewPlanner.placement([], wanted: appSpace, project: crew)
        let run = Run(manifest: manifest, root: root, crew: crew, place: place,
                      space: CrewPlanner.woolooSpace(own, wanted: space), connection: connection, hc: hc, session: session,
                      tools: tools, commonDirectory: commonDirectory, cancellation: cancellation)
        run.restarting = true
        run.restartsStar = hubRemote != nil || far != nil
        if let far { run.remote = far.remote }
        run.launcher = try installCLI(crewCLI, runtimeRoot: runtimeRoot).path
        run.skillInstalled = CrewPlanInputs.skillInstalled(root: root, host: tools.host)
        run.claude = environment.claude

        // Asked while its claude still runs: only then can it be told where the role keeps its conversations. This Mac's folders and processes say
        // nothing of a role on a machine, whose pid may be another program's here: it is never started anew.
        run.readsItsConversations = far == nil && tools.conversationRuns(conversation, terminal.foreground?.pid)
        if let stopped = try run.exitClaude(name: role, pane: terminal.address) { return (stopped, run.warnings) }
        // A role left stopped here may be the lead: a machine that has access to its terminal types to a shell then.
        func left(_ outcome: CrewRestart.Outcome) -> (CrewRestart.Outcome, [String]) {
            let exposed = far == nil ? run.exposedHub(role, in: try? CrewPlanTerminal.read(on: connection, crew: crew)) : nil
            return (outcome, run.warnings + (exposed.map { [$0] } ?? []))
        }

        // The shell is back: the role is stopped, and whatever happens now ends with it stopped. Anything that goes
        // wrong, a cancel included, says so and points to Bring Up, which resumes it.
        do {
            try checkCancelled()
            // The plan Bring Up makes now resumes this role, and nothing else of it is run.
            let read = try CrewPlanTerminal.read(on: connection, crew: crew, machines: Set(placedHosts.machines.keys))
            let observed = far.map { CrewPlanner.fromHere(read, hosts: placedHosts, here: $0.here) } ?? read
            // Core leaves out of its list, with no error, the terminals of a machine that doesn't answer.
            if let machine, !observed.contains(where: { $0.address == terminal.address && !$0.unread }) {
                return left(.stopped("\(machine) stopped answering"))
            }
            var claude = CrewClaudeOptions.none
            let preview = try words {
                try CrewPlanner.preview(manifest, manifestText: text, terminals: observed, appSpace: appSpace, hosts: placedHosts) {
                    var environment = try CrewPlanInputs.environment(for: manifest, host: tools.host, freshRoles: [])
                    environment.remote = far?.input(observed)
                    claude = environment.claude
                    return environment
                }
            }
            // The options file may have changed during the wait (a pull, an edit, a branch switch): what relaunches must
            // be what was accepted, which the plan was not made from before the exit.
            guard claude.fingerprint == environment.claude.fingerprint else {
                return left(.stopped("its Claude options changed during the restart; press Bring Up to confirm them"))
            }
            do { try acceptance.authorizeRestart(claude, crew: crew) } catch {
                return left(.stopped(Run.describe(error)))
            }
            run.claude = claude
            // As the file is now; one that broke during the wait does not leave the role stopped: what it said before the exit is used.
            switch CrewHostsStore.load(path: hostsPath) {
            // Where a role on a machine runs must be what it was (`checkPlacements`).
            case _ where far != nil: break
            case .missing: hubRemote = nil
            case .hosts(let hosts): hubRemote = remote(hosts)
            case .unreadable: break
            }
            if let hubRemote { run.remote = hubRemote }
            let plan = preview.plan.restricted(to: [role])
            guard CrewRestart.firstNotResumed(plan, roles: [role: conversation]) == nil else { return left(.notAResume) }
            do {
                try run.preflight(plan)
                try run.execute(plan)
            } catch let failure as Restart.CouldNotResume {
                return left(.couldNotResume(failure.session))
            }
        } catch is CancellationError {
            return left(.stopped("cancelled"))
        } catch {
            return left(.stopped(Run.describe(error)))
        }
        // Resumed: what is read after it only tells the version it runs on.
        let after = (try? CrewPlanTerminal.read(on: connection, crew: crew, machines: Set(placedHosts.machines.keys))) ?? []
        run.rememberRunning(CrewPlanner.crewTerminals(after, crew: crew))
        // With the pid it was noted for: when no version could be read, the label is still that of the Claude that ended.
        let version = after.first { $0.address == terminal.address }
            .flatMap { now in now.labels[CrewRestart.pidLabel] == now.foreground?.pid.map(String.init) ? now.labels[CrewRestart.versionLabel] : nil }
            .flatMap(CrewClaudeAvailability.Version.init(parsing:))
        return (.restarted(version), run.warnings)
    }
}

extension CrewLauncher {
    /// What the restart of a role on a machine needs to know, **all of it read before `/exit`**: a problem found after it would leave the role stopped for
    /// nothing. Its messages are held back from here on, until the role is resumed.
    fileprivate struct Far {
        let here: CrewRemotePlan.Here
        let terminal: CrewPlanTerminal
        /// The crew's terminals that this core and session launched, those on machines included.
        let terminals: [CrewPlanTerminal]
        let machines: [CrewMachines.Machine]
        let statuses: [String: CrewRemoteHub.Status]
        let remote: Run.Remote
        let lock: CrewSendLock

        /// What the plan is told of machines, without asking them again: only this role is resumed.
        func input(_ observed: [CrewPlanTerminal]) -> CrewRemotePlan.Input {
            .init(here: here, hosts: remote.hosts, facts: .init(machines: machines, hubVersion: nil, hub: .absent), terminals: observed, hubStatuses: statuses)
        }

        /// The failure is why the role is left alone.
        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        static func read(_ role: String, on machine: String, hosts: CrewHosts, manifest: CrewManifest, crew: String, session: String, commonDirectory: String,
                         connection: CoreConnection) throws -> Result<Far, Failure> {
            func no(_ why: String) -> Result<Far, Failure> { .failure(Failure(why)) }
            guard let placement = hosts.placement(on: machine) else { return no("not running") }
            guard let machines = try? CrewMachines.list(on: connection) else { return no("could not read herdr-core's machines") }
            if let now = CrewMachines.newName(of: placement, placedOn: machine, in: machines) {
                return no("\(machine) is now called \(now): \(CrewMachines.renamedAdvice(role, now: now))")
            }
            if CrewMachines.isAnother(machine, than: placement, in: machines) { return no("\(machine) is now another machine, not the one where it was started") }
            if CrewMachines.doubt(about: machine, in: machines) != nil { return no("\(machine) is not connected") }

            let here = CrewRemotePlan.Here(core: connection.hello?.core.id ?? "", session: session)
            let all = try CrewPlanTerminal.read(on: connection, crew: crew, machines: Set(hosts.machines.keys))
            let there = CrewPlanner.terminals(of: role, on: machine, crew: crew, in: all)
            guard let terminal = there.first, !terminal.unread else { return no("no terminal of it was seen on \(machine)") }
            guard there.count == 1 else { return no("\(there.count) live terminals on \(machine) say they are \(role); close all but one") }

            // Only a start of the crew gives a role a new way to a lead that has another terminal now, and only the session that launched it may stop it.
            let roles = manifest.roles.map { CrewRemotePlan.Role(name: $0.name, worktree: $0.worktree) }
            let hub = CrewRemotePlan.hubRole(hosts: hosts, writer: manifest.board.writer, roles: roles)
            let chosen = CrewStarHealth.chosenHub(in: all.map(\.star), crew: crew, hubRole: hub)
            let caution = CrewRosterStar.caution(about: terminal, placement: placement, hosts: hosts, chosen: chosen, terminals: all, here: here)
            let ours = CrewPlanner.fromHere(all, hosts: hosts, here: here)
            let front = CrewPlanner.hubFront(crew: crew, hubRole: hub, in: .init(here: here, hosts: hosts, facts: .init(machines: machines, hubVersion: nil, hub: .absent),
                                                                                 terminals: ours))
            if !CrewRosterStar.allowsRestart(caution, front: front) {
                guard let caution else { return no("what runs in \(hub ?? "the lead")’s terminal is not known; ask again") }
                let words = CrewRosterStar.words(caution, role: role, hub: hub ?? "the lead", hasHub: chosen != nil)
                // It follows a colon here, and only a role's name keeps its first letter.
                return no(hub.map { words.hasPrefix($0) } == true ? words : words.prefix(1).lowercased() + words.dropFirst())
            }

            let lock: CrewSendLock
            do { lock = try CrewSendLock(commonDirectory: commonDirectory, role: role, wait: 0) } catch CrewSaveError.busy {
                return no("a message to it is still being sent; ask again")
            } catch { return no("whether a message to it is being sent is not known (\(Run.describe(error)))") }
            var keepsLock = false
            defer { if !keepsLock { lock.release() } }

            guard let probe = (try? CrewMachines.probe(on: connection, machine: machine, root: placement.root)) ?? nil else { return no("\(machine) did not answer") }
            guard probe.claude else { return no("`claude` is not on the PATH of \(machine)") }
            guard probe.physicalRoot != nil else { return no("\(placement.root) is not there on \(machine)") }
            let place = CrewHostsPath.compare(root: placement.root, resolvedRoot: probe.physicalRoot, reported: terminal.foreground?.cwd)
            if place != .same { return no(CrewHostsPath.explain(place, machine: machine) ?? "its checkout cannot be checked") }
            let name: String
            switch hubName(of: terminal.address, on: machine, connection: connection) {
            case .success(let read): name = read
            case .failure(let why): return no("could not tell how \(machine) names \(hub ?? "the lead") (\(why.message))")
            }

            var remote = Run.Remote(hosts: hosts, server: here.core, resolved: probe.physicalRoot.map { [machine: $0] } ?? [:], hub: hub, hubAddress: chosen?.address)
            remote.hubNames[role] = name
            remote.known = [terminal.address]
            keepsLock = true
            return .success(Far(here: here, terminal: terminal, terminals: ours, machines: machines,
                                statuses: CrewRemoteFacts.hubStatuses(of: [terminal], crew: crew, machines: [machine], on: connection), remote: remote, lock: lock))
        }
    }

    /// `PromptDraft.holdsOnlySuggestion` of what an attach painted on a terminal of `cols` by `rows`.
    static func paintHoldsOnlySuggestion(_ paint: Data, cols: Int, rows: Int) -> Bool {
        guard cols > 0, rows > 0, let terminal = try? VTTerminal(cols: cols, rows: rows, scrollbackBytes: 0) else { return false }
        terminal.write(paint)
        guard let frame = terminal.frame(), let cursor = frame.cursor else { return false }
        let cells = (0..<frame.rowCount).map { row in
            (frame.rows[row] ?? []).map { PromptDraft.Cell(text: $0.text, faint: $0.style.contains(.faint)) }
        }
        return PromptDraft.holdsOnlySuggestion(cells, cursorColumn: cursor.x, cursorRow: cursor.y)
    }
}
