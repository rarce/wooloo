import Foundation

/// Revoke (`openspec/changes/crew-remote-hosts/design.md`, "Phase 2b", decisions 3 and 5, and "Phase 4", H9): ends the hub's terminal and the
/// finished records that may hold a machine's access to it, from what this Mac knows and before anything is asked of a machine, then does what
/// Bring Up does, so that the lead is resumed in a new terminal and every role on a machine is replaced and gets a new grant (a machine the hosts
/// file no longer names gets none).

extension CrewPlanner {
    /// A plan with what a Revoke needs of the world it was made from.
    struct Bundle {
        let manifest: CrewManifest
        let text: String
        let preview: Preview
        let crew: String
        let hubRole: String?
        /// The crew's live terminals on this core that are its hub (`liveHubs`): none, one, or several.
        let hubs: [CrewPlanTerminal]
        /// Every terminal of the crew the plan saw, on this core and on machines, finished ones of the machines included.
        let seen: [CrewPlanTerminal]
        let hosts: CrewHosts
        /// What the plan knew of the roles on machines, nil when there was nothing to know.
        let remote: CrewRemotePlan.Input?
        /// The conversation recorded for each role beyond its terminal, that the plan would resume.
        let recorded: [String: String]
    }

    /// The plan of the crew at `root` as `planReply` shows it. With `revoking`, the plan of the world in which the hub's terminal is gone:
    /// the lead is created or resumed and every role on a machine that names the hub is replaced.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func planBundle(root: String, appSpace: String?, fresh: Bool = false, freshRoles: Set<String> = [], revoking: Bool = false,
                           session: String, on connection: CoreConnection, host: CrewBoardHost, hostsAcceptance: CrewHostsAcceptance = .none) throws -> Bundle {
        let (manifest, text) = try load(root: root)
        guard manifest.isEditable else { throw Failure(unsupported) }
        let crew = crewID(root: root)
        // A crew whose hosts file places no role reads, asks and plans exactly as it did. One that cannot be read refuses the plan.
        let hosts = try CrewHostsStore.readable(root: root, host: host)
        let machines = Set(hosts.machines.keys)
        var terminals = try CrewPlanTerminal.read(on: connection, crew: crew, machines: machines)
        let hubRole = CrewRemotePlan.hubRole(hosts: hosts, writer: manifest.board.writer,
                                             roles: manifest.roles.map { CrewRemotePlan.Role(name: $0.name, worktree: $0.worktree) })
        let hubs = liveHubs(in: terminals, crew: crew, hubRole: hubRole)
        if revoking { terminals.removeAll { terminal in hubs.contains { $0.address == terminal.address } } }
        let seen = withFinished(terminals, hosts: hosts, crew: crew, on: connection)
        let unreached = Set(terminals.filter(\.unread).compactMap { machine(of: $0.address) })
        let here = CrewRemotePlan.Here(core: connection.hello?.core.id ?? "", session: session)
        var remote: CrewRemotePlan.Input?
        var recorded: [String: String] = [:]
        let preview = try preview(manifest, manifestText: text, terminals: fromHere(terminals, hosts: hosts, here: here), appSpace: appSpace, hosts: hosts) {
            var environment = try CrewPlanInputs.environment(for: manifest, host: host, fresh: fresh, freshRoles: freshRoles)
            environment.remote = CrewRemoteFacts.input(
                hosts: hosts, crew: crew, here: here, on: connection, unreachable: unreached, terminals: seen,
                revoking: revoking ? hubs.map { .init(address: $0.address, core: $0.labels["crew.core"]) } : [], acceptance: hostsAcceptance)
            remote = environment.remote
            for role in manifest.roles { recorded[role.name] = environment.recordedSession(of: role) }
            return environment
        }
        return Bundle(manifest: manifest, text: text, preview: preview, crew: crew, hubRole: hubRole, hubs: hubs, seen: seen, hosts: hosts,
                      remote: remote, recorded: recorded)
    }

    /// `terminals` with the finished ones on machines, which show that a machine had access to the hub: a plan and its start both read them, or
    /// their plans would differ. Read only when the crew has a machine in play, so that a crew without one asks nothing more than it did.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func withFinished(_ terminals: [CrewPlanTerminal], hosts: CrewHosts, crew: String, on connection: CoreConnection) -> [CrewPlanTerminal] {
        guard !hosts.isEmpty || terminals.contains(where: {
            $0.address.contains("/") && crewOf($0, is: crew) && CrewRemoteHub.claimed(by: $0.labels) != nil
        }) else { return terminals }
        return terminals + CrewPlanTerminal.finishedOnMachines(on: connection, crew: crew)
    }

    static func crewOf(_ terminal: CrewPlanTerminal, is id: String) -> Bool {
        crew(of: terminal).map { CrewBoardText.same($0, id) } == true
    }
}

extension CrewPlanTerminal {
    /// The finished terminals of `crew` on machines, which `terminal.list` hides: none when the list cannot be read.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func finishedOnMachines(on connection: CoreConnection, crew: String) -> [CrewPlanTerminal] {
        ((try? listAll(on: connection)) ?? []).filter {
            $0.state != "live" && $0.address.contains("/") && CrewPlanner.crewOf($0, is: crew)
        }
    }

    /// Every terminal `connection`'s core keeps, finished ones too.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func listAll(on connection: CoreConnection) throws -> [CrewPlanTerminal] {
        try connection.call("terminal.list", ["all": true], as: CrewPlanTerminal.List.self).terminals
    }
}

extension CrewLauncher {
    // MARK: Before it

    /// What a Revoke would do. `ends` is what the person confirms. The rest is what the crew would do after it, from a plan that asks the machines:
    /// it is shown, and what comes of it is said, but it stops nothing, since a machine could change its part.
    struct Revocation: Equatable, Sendable {
        struct Role: Equatable, Sendable {
            let role: String
            let machine: String
            let address: String
            /// The conversation it resumes, nil when it starts a new one: no agent was launched in its terminal, and none is recorded.
            let session: String?
        }

        let ends: CrewRevokeEnds
        let says: [String]
        /// What the plan makes of the hub's role once it is gone: `resume (session …)` or `create`. Nil when there is no plan.
        var lead: String?
        /// Each role on a machine that is replaced **if it is idle when the Revoke runs**.
        var replaceIfIdle: [Role] = []
        var strays: [String] = []

        var hubs: [String] { ends.hubs.map(\.address) }
        var lines: [String] {
            hubs.map { "hub \($0)" } + ends.records.map { "remove \($0.address)" } + (lead.map { ["lead: \($0)"] } ?? [])
                + replaceIfIdle.map { "replace if idle \($0.role) on \($0.machine) (\($0.address)): \(CrewRemoteHub.conversation($0.session))" }
                + strays.map { "stray \($0)" }
        }
    }

    /// The project's files, as far as they can be read, and the hub's role by them.
    private struct RevokeFiles {
        let hosts: CrewHosts?
        let manifest: CrewManifest?
        let text: String?

        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        init(root: String, host: CrewBoardHost) {
            hosts = try? CrewHostsStore.readable(root: root, host: host)
            let loaded = try? CrewPlanner.load(root: root)
            manifest = loaded?.manifest
            text = loaded?.text
        }

        var hubRole: String? {
            guard let hosts else { return nil }
            if let hub = hosts.hub { return hub }
            return manifest.flatMap { manifest in
                CrewRemotePlan.hubRole(hosts: hosts, writer: manifest.board.writer, roles: manifest.roles.map { .init(name: $0.name, worktree: $0.worktree) })
            }
        }
        var unreadable: [String] { (hosts == nil ? [CrewHosts.file] : []) + (manifest == nil ? [CrewManifest.file] : []) }
    }

    /// What a Revoke would end now, for the person to confirm, and what to say with it. Read on this Mac: no machine is asked, so it is there at once.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func revokeEnds(root: String, on connection: CoreConnection, host: CrewBoardHost) throws -> (ends: CrewRevokeEnds, says: [String]) {
        let files = RevokeFiles(root: root, host: host), crew = CrewPlanner.crewID(root: root)
        let terminals = try CrewPlanTerminal.known(on: connection)
        let ends = CrewRevokeEnds(terminals: terminals, crew: crew, hubRole: files.hubRole, core: connection.hello?.core.id ?? "", hosts: files.hosts,
                                  manifest: files.text.map(CrewManifestStore.revision(of:)))
        var says: [String] = []
        if ends.hubs.isEmpty, files.hubRole == nil, !files.unreadable.isEmpty {
            // The writer's terminal is a hint and is not offered: it may be an ordinary one, and only the mark tells the hub now.
            let writer = files.manifest?.board.writer
            let usual = terminals.first { CrewStarHealth.isLiveHub($0.star, crew: crew, hubRole: writer) }
            says.append("\(files.unreadable.joined(separator: " and ")) cannot be read and no terminal of this crew is marked as the hub, so wooloo doesn't know "
                + "of one to end." + (usual.map { " It is usually \(writer ?? "")'s (\($0.address))." } ?? "")
                + " Fix the file and revoke again: then the hub's role is known. If you know which terminal it is, close its tab: no machine can type in it "
                + "then, but one may still read what was on its screen until you do that.")
        }
        if !ends.isEmpty, let hosts = files.hosts {
            says += hosts.sorted.map { machine, placement in
                "\(placement.role) is still placed on \(machine), so it gets access to the new \(files.hubRole ?? "hub"). "
                    + "To keep \(machine) out, take \(placement.role) off it first."
            }
        }
        return (ends, says)
    }

    /// The same with what the crew would do afterwards, which asks the machines. The plan it reads is that of the world without the hubs; when there
    /// is none, that part is left out.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func revocation(root: String, appSpace: String?, session: String, on connection: CoreConnection, host: CrewBoardHost,
                           hostsAcceptance: CrewHostsAcceptance) throws -> Revocation {
        let (ends, says) = try revokeEnds(root: root, on: connection, host: host)
        var revocation = Revocation(ends: ends, says: says)
        guard !ends.isEmpty, let dry = try? CrewPlanner.planBundle(root: root, appSpace: appSpace, revoking: true, session: session, on: connection, host: host,
                                                                   hostsAcceptance: hostsAcceptance) else { return revocation }
        revocation.lead = dry.preview.plan.verdicts.first { $0.role == dry.hubRole }?.verdict.text ?? "create"
        revocation.replaceIfIdle = dry.manifest.roles.compactMap { role in
            // One that another core or session launched stays, so it is not named.
            guard let machine = dry.hosts.machine(of: role.name), let remote = dry.remote,
                  CrewPlanner.launchedElsewhere(role.name, crew: dry.crew, in: remote) == nil,
                  let terminal = dry.seen.first(where: {
                      $0.state == "live" && CrewPlanner.machine(of: $0.address) == machine && $0.labels["crew.tab"] == role.name
                  }) else { return nil }
            return Revocation.Role(role: role.name, machine: machine, address: terminal.address,
                                   session: CrewRemoteHub.isUnlaunched(terminal.labels) ? dry.recorded[role.name] : terminal.labels["crew.session"] ?? "unknown")
        }
        // The machines that can still reach any of the hubs (each hub's own strays), said once.
        var strays: Set<String> = []
        for hub in dry.hubs {
            strays.formUnion(CrewRemoteHub.strays(in: dry.seen, crew: dry.crew, declared: Set(dry.hosts.machines.keys), hub: identity(of: hub)))
        }
        revocation.strays = strays.sorted()
        return revocation
    }

    private static func identity(of hub: CrewPlanTerminal) -> CrewRemoteHub.Identity { .init(address: hub.address, core: hub.labels["crew.core"]) }

    // MARK: Ending a terminal

    /// Ends `address` and removes its record: a terminal that is not there is done, a live one is killed first.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func endAndRemove(_ address: String, on connection: CoreConnection, kill: Bool,
                             sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }, poll: TimeInterval = 0.2) throws {
        func absent(_ error: Error) -> Bool {
            if case CoreProtocolError.remote(let kind, _) = error, kind == "not_found" { return true }
            return false
        }
        if kill {
            do { _ = try connection.call("terminal.kill", ["terminal": address], as: Accepted.self) } catch where absent(error) {}
        }
        for attempt in 0..<5 {
            do {
                _ = try connection.call("terminal.rm", ["terminal": address], as: Accepted.self)
                return
            } catch where absent(error) {
                return
            } catch CoreProtocolError.remote(let kind, _) where kind == "live" && attempt < 4 {
                sleep(poll)
            }
        }
    }

    /// Removes the finished records of the hub that may hold a machine's access (`CrewRemoteHub.sweep`). Returns what could not be removed.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func sweepHubRecords(crew: String, hubRole: String?, on connection: CoreConnection,
                                sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }, poll: TimeInterval = 0.2) -> [String] {
        guard let records = try? CrewPlanTerminal.listAll(on: connection) else { return [] }
        var failed: [String] = []
        for address in CrewRemoteHub.sweep(in: records, crew: crew, hubRole: hubRole) {
            do { try endAndRemove(address, on: connection, kill: false, sleep: sleep, poll: poll) } catch { failed.append(address) }
        }
        return failed
    }

    // MARK: The Revoke

    /// Ends what the person confirmed, looks for what else gives access, and starts the crew as Bring Up does.
    ///
    /// Whoever can type in the hub can change this Mac's files and terminals, so none of them refuses it: what was confirmed ends by its addresses
    /// (`CrewRevokeEnds`), without waiting for a machine nor, beyond `Timing.revokeWait`, for another command. A start or a send that was running
    /// may give access again meanwhile, so it looks once more with the project's lock in hand, and only then is it "Revoked".
    ///
    /// From the first end on nothing is a refusal: a failure says what was done and what is left. The consents, the Claude options, and files that
    /// changed since or cannot be read stop only the start. `expected` is what the person was shown of it (`Revocation.replaceIfIdle`): a difference is
    /// said. With `startsAgain` false the crew is left as it is after the end.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func revoke(root: String, space: String, appSpace: String?, confirmed: String?, expected: [Revocation.Role]? = nil, startsAgain: Bool = true,
                       acceptedOptions: String? = nil, on connection: CoreConnection, hc: String, session: String, crewCLI: URL, runtimeRoot: URL,
                       cancellation: ProcessCancellation?, tools: Tools, acceptance: CrewClaudeAcceptance? = nil,
                       hostsAcceptance: CrewHostsAcceptance? = nil, running: CrewRevokesRunning = .shared,
                       progress: (String) -> Void = { _ in }) throws -> CrewReply {
        let core = connection.hello?.core.id ?? "", crew = CrewPlanner.crewID(root: root)
        guard running.begin(core: core, crew: crew) else { throw Failure("A Revoke of this crew is already running.") }
        defer { running.end(core: core, crew: crew) }
        guard let ends = CrewRevokeEnds(confirmation: confirmed), ends.core == core, ends.crew == crew else {
            throw Failure("A Revoke needs your confirmation of what it will do: nothing was changed. Preview it again and confirm it.")
        }
        guard !ends.isEmpty else { throw Failure("There is no hub terminal to revoke: nothing was changed. Bring Up starts the crew.") }
        if cancellation?.isCancelled == true { throw CancellationError() }

        let work = Revoking(ends: ends, root: root, crew: crew, here: .init(core: core, session: session), connection: connection, tools: tools)
        try work.run(cancellation: cancellation, progress: progress)
        let said = work.revoked
        func stopped(_ error: String) -> Failure {
            Failure("\(said) The crew did not start again: \(error)\(error.hasSuffix(".") ? "" : ".") Press Bring Up to finish.\(work.unclaimable)\(work.openMessagesNow)")
        }

        guard startsAgain else {
            guard let (manifest, text) = try? CrewPlanner.load(root: root) else {
                throw Failure("\(said) The crew was not started again, and \(CrewManifest.file) cannot be read.\(work.unclaimable)\(work.openMessagesNow)")
            }
            return try CrewPlanner.reply(manifest, revision: CrewManifestStore.revision(of: text, root: root), actions: [], steps: [], warnings: [
                "\(said) The crew was not started again; Bring Up starts it, and gives access to the machines that still have a role.\(work.unclaimable)"] + work.openMessages,
                                         instances: [], preview: nil)
        }
        var placed = CrewHosts(), replaced: [CrewRemoteHub.Replacement] = []
        do {
            // One plan, the start's own. A consent or an option that is not accepted stops it there.
            var reply = try start(root: root, space: space, appSpace: appSpace, preview: nil, revision: nil, acceptedOptions: acceptedOptions, on: connection,
                                  hc: hc, session: session, crewCLI: crewCLI, runtimeRoot: runtimeRoot, cancellation: cancellation, tools: tools,
                                  acceptance: acceptance, hostsAcceptance: hostsAcceptance, afterRevoke: { text, hosts, plan in
                                      try checkFiles(text, hosts, against: ends)
                                      placed = hosts
                                      replaced = plan.steps.compactMap { if case .dropRemoteTab(let replacement) = $0 { replacement } else { nil } }
                                  })
            reply.warnings.insert(contentsOf: [said + work.unclaimable] + work.openMessages, at: 0)
            for replacement in replaced {
                guard let expected, !expected.contains(where: {
                    $0.role == replacement.role && $0.address == replacement.address && $0.session == replacement.session
                }) else { continue }
                reply.warnings.append("\(replacement.role) on \(replacement.machine) is replaced (\(replacement.address), \(CrewRemoteHub.conversation(replacement.session))) "
                    + "although that is not what was confirmed")
            }
            // Who has access now, in so many words: a machine that is still placed gets it again.
            let hub = work.hubRole ?? "hub"
            for instance in reply.instances {
                guard let machine = CrewPlanner.machine(of: instance.address), placed.machine(of: instance.role) == machine else { continue }
                if !work.seen.contains(where: { $0.address == instance.address }) {
                    reply.warnings.append("\(instance.role) was started again on \(machine), which has access to the new \(hub).")
                } else if work.namesAnEndedHub(instance.address) {
                    reply.warnings.append("\(instance.role) was left alone on \(machine): it still names the \(hub) that was ended, and has no access to the new one.")
                }
            }
            return reply
        } catch is CancellationError {
            throw stopped("it was cancelled.")
        } catch {
            throw stopped(error.localizedDescription)
        }
    }

    /// A start after a Revoke is of the crew that the person saw: someone who can type in the hub could have changed its files meanwhile.
    private static func checkFiles(_ manifest: String, _ hosts: CrewHosts, against ends: CrewRevokeEnds) throws {
        guard let then = ends.hosts else {
            throw Failure("\(CrewHosts.file) could not be read when you confirmed the Revoke, so what it says now was not confirmed.")
        }
        guard then == CrewRevokeEnds.Hosts(hosts) else { throw Failure("\(CrewHosts.file) was changed since you confirmed the Revoke.") }
        guard ends.manifest == CrewManifestStore.revision(of: manifest) else {
            throw Failure("\(CrewManifest.file) was changed since you confirmed the Revoke.")
        }
    }

    /// What a Revoke has done so far, for its two looks at what core has and for what it says.
    private final class Revoking {
        let ends: CrewRevokeEnds
        let root: String
        let crew: String
        let here: CrewRemotePlan.Here
        let connection: CoreConnection
        let tools: Tools

        /// What core had at each look, the later record of an address last.
        private(set) var seen: [CrewPlanTerminal] = []
        private(set) var hubRole: String?
        private var ended: [String] = [], new: [String] = [], gone: [String] = [], markedSince: [String] = []
        private var removed: [String] = []
        /// The hubs that live on and why, and the records that stay, by address.
        private var alive: [String: String] = [:]
        private var kept: Set<String> = []
        private var unclaimed: [String] = []
        /// The messages to roles on machines that may still be typed there.
        private(set) var openMessages: [String] = []

        init(ends: CrewRevokeEnds, root: String, crew: String, here: CrewRemotePlan.Here, connection: CoreConnection, tools: Tools) {
            self.ends = ends
            self.root = root
            self.crew = crew
            self.here = here
            self.connection = connection
            self.tools = tools
            hubRole = ends.hubRole
        }

        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        func run(cancellation: ProcessCancellation?, progress: (String) -> Void) throws {
            func isCancelled() -> Bool { cancellation?.isCancelled == true }
            let common = Result { try CrewLauncher.words { try CrewRoot.commonDirectory(of: root, git: tools.host.git) } }
            let commonDirectory = try? common.get()
            // It only tells a start to stop: without it the second look does the same later.
            let revokeLock = commonDirectory.flatMap(CrewRevokeLock.take(in:))
            defer { revokeLock?.release() }
            // The roles' locks come before the project's, and all of them wait `revokeWait` at most (`CrewSendLocks`).
            var sends: CrewSendLocks?, lock: CrewProjectLock?
            defer {
                lock?.release()
                sends?.release()
            }
            if let commonDirectory {
                do {
                    let since = tools.clock()
                    let hosts = RevokeFiles(root: root, host: tools.host).hosts ?? CrewHosts()
                    sends = try CrewSendLocks(commonDirectory: commonDirectory, hosts: hosts, wait: tools.timing.revokeWait, isCancelled: isCancelled, progress: progress)
                    openMessages = sends?.warnings ?? []
                    lock = try CrewProjectLock(commonDirectory: commonDirectory, wait: max(0, tools.timing.revokeWait - (tools.clock() - since)), isCancelled: isCancelled)
                } catch is CancellationError { throw CancellationError() } catch {}
            }

            // The first look. What was confirmed ends also when the list cannot be read (a machine's rows count towards its size).
            let known = try? CrewPlanTerminal.known(on: connection)
            gone = try end(known ?? confirmedOnes()).gone
            if let commonDirectory { rememberLead(commonDirectory) }

            // The second, once no other command can give access. With the lock in hand from the beginning, the first was enough.
            if lock == nil || known == nil {
                var looked = false, why = "another command was still changing this crew and may have given access again"
                do {
                    if lock == nil {
                        let commonDirectory = try common.get()
                        if !isCancelled() { progress("\(hasEnded) Waiting for another Crew command to finish.") }
                        lock = try CrewProjectLock(commonDirectory: commonDirectory, wait: tools.timing.lockWait, isCancelled: isCancelled)
                    }
                    _ = end(try CrewPlanTerminal.known(on: connection))
                    looked = true
                } catch CrewSaveError.busy {} catch is CancellationError {} catch {
                    why = "wooloo could not look again for what else gives access (\(CrewLauncher.Run.describe(error)))"
                }
                guard looked else {
                    noteOrigins(nil)
                    throw Failure("\(hasEnded.dropLast()), but \(why). Revoke again.\(notEnded)\(unclaimable)\(openMessagesNow)")
                }
            }
            noteOrigins(commonDirectory)
            guard alive.isEmpty else {
                throw Failure((ended.isEmpty ? "" : "\(ended.joined(separator: ", ")) was ended. ") + notEnded.dropFirst() + " Revoke again.\(unclaimable)\(openMessagesNow)")
            }
            // "Revoked": what the messages' notes say is told now, and once.
            sends?.settle(hosts: RevokeFiles(root: root, host: tools.host).hosts)
            guard !ended.isEmpty || !removed.isEmpty || !kept.isEmpty else {
                throw Failure("Nothing was left to end: \(gone.joined(separator: ", ")) is already gone. Bring Up starts the crew.\(markedNow)")
            }
        }

        /// The confirmed terminals, asked for one by one.
        private func confirmedOnes() throws -> [CrewPlanTerminal] {
            try (ends.hubs + ends.records).compactMap { item in
                do { return try connection.call("terminal.get", ["terminal": item.address], as: CrewPlanTerminal.self) } catch CoreProtocolError.remote(kind: "not_found", _) {
                    return nil
                } catch {
                    throw Failure("Nothing was ended, so the machines can still reach the hub: \(CrewLauncher.Run.describe(error)) Revoke again.")
                }
            }
        }

        /// Ends what `terminals` have to end.
        private func end(_ terminals: [CrewPlanTerminal]) -> CrewRevokeEnds.Found {
            let files = RevokeFiles(root: root, host: tools.host)
            let found = ends.found(in: terminals, roleNow: files.hubRole)
            seen.removeAll { old in terminals.contains { $0.address == old.address } }
            seen += terminals
            hubRole = hubRole ?? files.hubRole
            markedSince = found.markedSince
            // One that fails stops none of the others.
            for address in found.confirmed + found.new {
                do { _ = try connection.call("terminal.kill", ["terminal": address], as: Accepted.self) } catch CoreProtocolError.remote(kind: "not_found", _) {} catch {
                    alive[address] = CrewLauncher.Run.describe(error)
                    continue
                }
                alive[address] = nil
                if !ended.contains(address) { ended.append(address) }
                if found.new.contains(address), !new.contains(address) { new.append(address) }
                remove(address)
            }
            for address in found.records where !ended.contains(address) && !removed.contains(address) && remove(address) { removed.append(address) }
            return found
        }

        /// The record is what a machine reads from, so ending a hub is both: the kill and this.
        @discardableResult private func remove(_ address: String) -> Bool {
            do { try endAndRemove(address, on: connection, kill: false, sleep: tools.sleep, poll: tools.timing.poll) } catch {
                kept.insert(address)
                return false
            }
            kept.remove(address)
            return true
        }

        /// The lead's conversation is told by its terminal, which is gone now. One that no agent was launched in names none, and one whose
        /// Claude runs another than its label says is not believed: the label can be written by typing in it.
        private func rememberLead(_ commonDirectory: String) {
            for address in ended {
                guard let hub = seen.first(where: { $0.address == address }), let role = hub.label("crew.tab"), role == ends.hubRole ?? role,
                      hub.label("crew.agent") == role, hub.label("crew.kind") == "claude", let session = hub.label("crew.session"),
                      CrewPlanSessions.validSession(session), CrewPlanner.claudeConversation(of: hub) ?? session == session else { continue }
                try? CrewPlanSessions.record(commonDirectory: commonDirectory, name: role, agent: "claude", session: session)
            }
        }

        /// Whether the live terminal at `address`, on a machine, names a hub that this Revoke ended, with the nonce that hub was made with.
        func namesAnEndedHub(_ address: String) -> Bool {
            guard let terminal = seen.first(where: { $0.address == address }), terminal.state == "live", address.contains("/"),
                  CrewPlanner.crewOf(terminal, is: crew), let claimed = CrewRemoteHub.claimed(by: terminal.labels), claimed.core != nil else { return false }
            return (ended + removed).contains(claimed.address) && seen.contains { $0.address == claimed.address && $0.labels["crew.core"] == claimed.core }
        }

        /// A role that no session is named for is this one's because its hub's record is here (H5), and that record is gone now: the session is noted
        /// where the hosts file places it, or no Bring Up would take the role over. Those that could not be noted are named (`unclaimable`). With
        /// a directory the caller holds the project's lock.
        private func noteOrigins(_ commonDirectory: String?) {
            let files = RevokeFiles(root: root, host: tools.host)
            let unsaid = seen.filter { namesAnEndedHub($0.address) && CrewPlanner.origin(of: $0, hosts: files.hosts ?? CrewHosts(), here: here) == .unsaid }
            guard !unsaid.isEmpty else { return }
            guard let hosts = files.hosts else {
                // Only a role of the manifest is named: the rest of what the terminal says is its machine's.
                unclaimed = files.manifest?.roles.compactMap { role in
                    unsaid.first { $0.label("crew.tab") == role.name }.map { "\(role.name) (\($0.address))" }
                } ?? []
                return
            }
            let roles = unsaid.compactMap { terminal in CrewPlanner.placedRole(of: terminal, hosts: hosts).map { (role: $0, address: terminal.address) } }
            func note(_ held: CrewHosts) throws -> CrewHosts {
                try roles.reduce(held) { hosts, role in
                    guard let machine = CrewPlanner.machine(of: role.address), let placement = hosts.placement(on: machine), placement.role == role.role,
                          placement.session == nil else { return hosts }
                    return try hosts.launched(placement, on: machine, by: here.session, core: placement.core)
                }
            }
            if let commonDirectory, (try? CrewHostsStore.update(commonDirectory: commonDirectory, holdingTheLock: true, note)) != nil { return }
            unclaimed = roles.map { "\($0.role) (\($0.address))" }
        }

        // MARK: What it says

        /// What was done, once it is "Revoked".
        var revoked: String {
            let records = "\(removed.count) kept record(s) were removed."
            var text = ended.isEmpty ? "Revoked: \(records)" : "Revoked \(ended.joined(separator: ", ")): the hub and \(records)"
            text += new.map { " \($0) was also a hub, made after the preview. It was ended too." }.joined()
            let hubsGone = gone.filter { address in ends.hubs.contains { $0.address == address } }
            if !hubsGone.isEmpty { text += " \(hubsGone.joined(separator: ", ")) was already gone." }
            return text + markedNow + keptNow
        }

        private var markedNow: String {
            markedSince.map { " \($0) is now marked as a hub too. It was not ended. Revoke again to end it." }.joined()
        }
        private var keptNow: String {
            kept.isEmpty ? "" : " Could not remove \(kept.sorted().joined(separator: ", ")): the machines may still read them until they are removed."
        }
        private var hasEnded: String {
            if !ended.isEmpty { return "The hub was ended." }
            return !removed.isEmpty ? "\(removed.count) kept record(s) were removed." : "Nothing was ended yet."
        }
        private var notEnded: String {
            alive.sorted { $0.key < $1.key }.map { " \($0.key) could not be ended (\($0.value)), so the machines may still reach it." }.joined() + markedNow + keptNow
        }
        var openMessagesNow: String { openMessages.map { " \($0)." }.joined() }
        var unclaimable: String {
            guard !unclaimed.isEmpty else { return "" }
            return " Nothing on the terminal of \(unclaimed.joined(separator: ", ")) says which session started it. Unless \(CrewHosts.file) does, Bring Up will "
                + "leave it alone: close it on its machine first."
        }
    }
}
