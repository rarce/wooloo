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
        }

        struct Report: Equatable, Sendable {
            var entries: [Entry] = []
            /// What the launches said on the way (a role that waits for an answer, a prompt that changed).
            var warnings: [String] = []

            var lines: [String] { entries.map { $0.outcome.line(role: $0.role) } }
            var failed: Bool { entries.contains { $0.outcome.isFailure } }
        }
    }

    /// Restarts `roles` one at a time, in the order given: each is checked again when its turn comes, exits (`/exit`), and
    /// resumes the conversation it was launched with by the plan Bring Up makes, kept to that role. Each role takes the
    /// project's lock for its own exit and resume only, so a message between roles never waits for the whole crew. A role
    /// that may not restart is left as it is, and the report says why; none of them can start a new conversation.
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
            do {
                let (outcome, warnings) = try restartOne(role, root: root, space: space, appSpace: appSpace, on: connection, hc: hc,
                                                         session: session, crewCLI: crewCLI, runtimeRoot: runtimeRoot,
                                                         commonDirectory: commonDirectory, cancellation: cancellation, tools: tools,
                                                         acceptance: acceptance ?? CrewClaudeAcceptance.files(in: CrewClaudeAcceptance.directory(in: runtimeRoot)))
                report.entries.append(.init(role: role, outcome: outcome))
                report.warnings += warnings
            } catch is CancellationError {
                cancelled = true
                report.entries.append(.init(role: role, outcome: .leftAlone("cancelled")))
            } catch {
                var message = Run.describe(error)
                while message.hasSuffix(".") { message.removeLast() }
                report.entries.append(.init(role: role, outcome: .failed(message)))
            }
        }
        return report
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    private static func restartOne(_ role: String, root: String, space: String, appSpace: String?, on connection: CoreConnection,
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
        let terminals = try CrewPlanTerminal.read(on: connection, crew: crew)
        let own = CrewPlanner.crewTerminals(terminals, crew: crew)
        guard let terminal = own.first(where: { $0.labels["crew.tab"] == role && $0.state == "live" }) else {
            return (.leftAlone("not running"), [])
        }
        // The id the resume will type, and the options it relaunches with, are checked before `/exit`: a refusal after it
        // would leave the role stopped for nothing.
        guard let conversation = terminal.labels["crew.session"], CrewPlanSessions.validSession(conversation) else {
            return (.leftAlone("its conversation id is not usable; \(CrewRestart.manualWay)"), [])
        }
        // The hub's prompt says which roles run on machines, and no other prompt depends on the hosts file. One that cannot be read leaves the hub as it
        // is, before `/exit`: the hub is the role the manifest names, or the one a machine was given access to (the file may name another).
        let hostsPath = CrewBoardPath.join(commonDirectory, CrewHosts.file)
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
        switch CrewHostsStore.load(path: hostsPath) {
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

        let before = CrewPlanner.state(space: CrewPlanner.placement(own, wanted: appSpace, project: crew), terminals: own)
        let place = before.workspace?.id ?? CrewPlanner.placement([], wanted: appSpace, project: crew)
        let run = Run(manifest: manifest, root: root, crew: crew, place: place,
                      space: CrewPlanner.woolooSpace(own, wanted: space), connection: connection, hc: hc, session: session,
                      tools: tools, commonDirectory: commonDirectory, cancellation: cancellation)
        run.restarting = true
        run.restartsHub = hubRemote != nil
        run.launcher = try installCLI(crewCLI, runtimeRoot: runtimeRoot).path
        run.skillInstalled = CrewPlanInputs.skillInstalled(root: root, host: tools.host)
        run.claude = environment.claude

        // Asked while its claude still runs: only then can it be told where the role keeps its conversations.
        run.readsItsConversations = tools.conversationRuns(conversation)
        if let stopped = try run.exitClaude(name: role, pane: terminal.address) { return (stopped, run.warnings) }

        // The shell is back: the role is stopped, and whatever happens now ends with it stopped. Anything that goes
        // wrong, a cancel included, says so and points to Bring Up, which resumes it.
        do {
            try checkCancelled()
            // The plan Bring Up makes now resumes this role, and nothing else of it is run.
            let observed = try CrewPlanTerminal.read(on: connection, crew: crew)
            var claude = CrewClaudeOptions.none
            let preview = try words {
                try CrewPlanner.preview(manifest, manifestText: text, terminals: observed, appSpace: appSpace) {
                    let environment = try CrewPlanInputs.environment(for: manifest, host: tools.host, freshRoles: [])
                    claude = environment.claude
                    return environment
                }
            }
            // The options file may have changed during the wait (a pull, an edit, a branch switch): what relaunches must
            // be what was accepted, which the plan was not made from before the exit.
            guard claude.fingerprint == environment.claude.fingerprint else {
                return (.stopped("its Claude options changed during the restart; press Bring Up to confirm them"), run.warnings)
            }
            do { try acceptance.authorizeRestart(claude, crew: crew) } catch {
                return (.stopped(Run.describe(error)), run.warnings)
            }
            run.claude = claude
            // As the file is now; one that broke during the wait does not leave the role stopped: what it said before the exit is used.
            switch CrewHostsStore.load(path: hostsPath) {
            case .missing: hubRemote = nil
            case .hosts(let hosts): hubRemote = remote(hosts)
            case .unreadable: break
            }
            if let hubRemote { run.remote = hubRemote }
            let plan = preview.plan.restricted(to: [role])
            guard CrewRestart.firstNotResumed(plan, roles: [role: conversation]) == nil else { return (.notAResume, run.warnings) }
            do {
                try run.preflight(plan)
                try run.execute(plan)
            } catch let failure as Restart.CouldNotResume {
                return (.couldNotResume(failure.session), run.warnings)
            }
        } catch is CancellationError {
            return (.stopped("cancelled"), run.warnings)
        } catch {
            return (.stopped(Run.describe(error)), run.warnings)
        }
        // Resumed: what is read after it only tells the version it runs on.
        let after = (try? CrewPlanTerminal.read(on: connection, crew: crew)).map { CrewPlanner.crewTerminals($0, crew: crew) } ?? []
        run.rememberRunning(after)
        let version = after.first { $0.labels["crew.tab"] == role }
            .flatMap { $0.labels[CrewRestart.versionLabel] }.flatMap(CrewClaudeAvailability.Version.init(parsing:))
        return (.restarted(version), run.warnings)
    }
}

extension CrewLauncher {
    /// `PromptDraft.holdsOnlySuggestion` of what an attach painted on a terminal of `cols` by `rows`.
    static func paintHoldsOnlySuggestion(_ paint: Data, cols: Int, rows: Int) -> Bool {
        guard cols > 0, rows > 0, let terminal = try? VTTerminal(cols: cols, rows: rows, scrollbackBytes: 0) else { return false }
        terminal.write(paint)
        guard let frame = terminal.frame(), let cursor = frame.cursor else { return false }
        let cells = (0..<frame.rowCount).map { row in
            (frame.rows[row] ?? []).map { PromptDraft.Cell(text: $0.text, faint: $0.style.contains(.faint), inverse: $0.style.contains(.inverse)) }
        }
        return PromptDraft.holdsOnlySuggestion(cells, cursorColumn: cursor.x, cursorRow: cursor.y)
    }
}
