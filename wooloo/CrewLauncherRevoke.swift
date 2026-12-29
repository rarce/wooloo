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
        init(root: String, host: CrewBoardHost) { self.init(root: root, hosts: try? CrewHostsStore.readable(root: root, host: host)) }

        /// Without asking Git, which what is typed in the hub can make wait: `commonDirectory` is nil when it did not say.
        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        init(root: String, commonDirectory: String?) {
            var hosts: CrewHosts?
            if let commonDirectory {
                switch CrewHostsStore.load(path: CrewBoardPath.join(commonDirectory, CrewHosts.file)) {
                case .missing: hosts = CrewHosts()
                case .hosts(let read): hosts = read
                case .unreadable: break
                }
            }
            self.init(root: root, hosts: hosts)
        }

        private init(root: String, hosts: CrewHosts?) {
            self.hosts = hosts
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
        /// How a person is told of the hub: by its role, which is what they know it by.
        var lead: String { hubRole ?? "the lead" }
        var unreadable: [String] { (hosts == nil ? [CrewHosts.file] : []) + (manifest == nil ? [CrewManifest.file] : []) }
    }

    /// What a Revoke would end now, for the person to confirm, and what to say with it. Read on this Mac: no machine is asked, so it is there at once.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func revokeEnds(root: String, session: String, on connection: CoreConnection, host: CrewBoardHost,
                           notes: CrewHubNotes = .none) throws -> (ends: CrewRevokeEnds, says: [String]) {
        let files = RevokeFiles(root: root, host: host), crew = CrewPlanner.crewID(root: root)
        let terminals: [CrewPlanTerminal]
        do { terminals = try CrewPlanTerminal.known(on: connection) } catch {
            // The list is lost, and with it what else gives access: the hub that the last start noted can still be ended, and then the list may be read.
            let core = connection.hello?.core.id ?? ""
            if let note = notes.read(crew, core) {
                let ends = CrewRevokeEnds(noted: note, crew: crew, hubRole: files.hubRole, core: core, root: root, hosts: files.hosts,
                                          manifest: files.text.map(CrewManifestStore.revision(of:)))
                return (ends, ["wooloo could not read the terminals of herdr-core (\(CrewLauncher.reason(error))). This is \(files.lead)'s terminal as wooloo noted it when it last "
                    + "started a role on a machine; whether another terminal gives access too is only known after this one is ended."] + stillPlaced(files))
            }
            throw Failure("Nothing was ended: the machines can still reach \(files.lead)'s terminal. wooloo could not read the terminals of herdr-core "
                + "(\(CrewLauncher.reason(error))), so it doesn't know what to revoke.\n\(cutByHand(files, session: session))")
        }
        let ends = CrewRevokeEnds(terminals: terminals, crew: crew, hubRole: files.hubRole, core: connection.hello?.core.id ?? "", root: root, hosts: files.hosts,
                                  manifest: files.text.map(CrewManifestStore.revision(of:)))
        var says: [String] = []
        if ends.hubs.isEmpty, files.hubRole == nil, !files.unreadable.isEmpty {
            // The writer's terminal is a hint and is not offered: it may be an ordinary one, and only the mark tells the hub now.
            let writer = files.manifest?.board.writer
            let usual = terminals.first { CrewStarHealth.isLiveHub($0.star, crew: crew, hubRole: writer) }
            says.append("\(files.unreadable.joined(separator: " and ")) cannot be read and no terminal of this crew is marked as one that a machine can reach, so wooloo "
                + "doesn't know of one to end." + (usual.map { " It is usually \(writer ?? "")'s (\($0.address))." } ?? "")
                + " Fix the file and revoke again: then wooloo knows whose terminal it is. If you know which terminal it is, close its tab: no machine can type in it "
                + "then, but one may still read what was on its screen until you do that.")
        }
        return (ends, ends.isEmpty ? says : says + stillPlaced(files))
    }

    /// The machines that get access again when the crew starts after a Revoke.
    private static func stillPlaced(_ files: RevokeFiles) -> [String] {
        (files.hosts?.sorted ?? []).map { machine, placement in
            "\(placement.role) is still placed on \(machine), so it gets access to \(files.lead)'s new terminal. "
                + "To keep \(machine) out, take \(placement.role) off it first."
        }
    }

    /// An error inside a sentence.
    private static func reason(_ error: Error) -> String {
        let text = Run.describe(error)
        return text.hasSuffix(".") ? String(text.dropLast()) : text
    }

    /// What ends an access when core's list cannot be read, as with labels that make it larger than a connection takes: `hc` reads less of each terminal.
    /// With a machine's own terminals that large `hc ls` may fail too. Removing the machine takes its terminals off the list, and it reaches nothing until
    /// it is added again.
    /// Lines of their own: what a person does, and each command alone between backticks (`CrewRevokeWords.parts`).
    private static func cutByHand(_ files: RevokeFiles, session: String) -> String {
        func hc(_ words: String) -> String { CrewMachines.advised(words, session: session) }
        let machines = files.hosts?.machines.keys.sorted() ?? []
        return ([
            "To end the access by hand, use a terminal of this Mac:",
            "1. Find the address of \(files.lead)'s terminal in the list:", hc("ls"),
            "2. End that terminal, with its address after the command:", hc("kill"),
            "3. Remove its record, with the same address:", hc("rm"),
            "If the list fails too, this keeps \(machines.isEmpty ? "a machine out, with its name after the command" : machines.count == 1 ? "\(machines[0]) out" : "each machine out") "
                + "until it is added again. Revoke before you add it:",
        ] + (machines.isEmpty ? [hc("machine rm")] : machines.map { hc("machine rm \($0)") })
            + ["A terminal with very large labels may be why the list can't be read. Once it is removed, Revoke works again."]).joined(separator: "\n")
    }

    /// The same with what the crew would do afterwards, which asks the machines. The plan it reads is that of the world without the hubs; when there
    /// is none, that part is left out.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func revocation(root: String, appSpace: String?, session: String, on connection: CoreConnection, host: CrewBoardHost,
                           hostsAcceptance: CrewHostsAcceptance, notes: CrewHubNotes = .none) throws -> Revocation {
        let (ends, says) = try revokeEnds(root: root, session: session, on: connection, host: host, notes: notes)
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
    /// Whoever can type in the hub can change this Mac's files and terminals and make Git or core's list wait or fail, so none of them comes before the
    /// end: the confirmed hubs end first, by their addresses (`CrewRevokeEnds`). A start or a send that was running may give access again meanwhile,
    /// so it then looks at what core has, with the project's lock in hand, and only then is it "Revoked".
    ///
    /// `reconnect` opens another connection to the same core: a reply too large to be read ends the one it came on.
    ///
    /// From the first end on nothing is a refusal: a failure says what was done and what is left. The consents, the Claude options, and files that
    /// changed since or cannot be read stop only the start. `expected` is what the person was shown of it (`Revocation.replaceIfIdle`): a difference is
    /// said. With `startsAgain` false the crew is left as it is after the end.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func revoke(root: String, space: String, appSpace: String?, confirmed: String?, expected: [Revocation.Role]? = nil, startsAgain: Bool = true,
                       acceptedOptions: String? = nil, on connection: CoreConnection, hc: String, session: String, crewCLI: URL, runtimeRoot: URL,
                       cancellation: ProcessCancellation?, tools: Tools, acceptance: CrewClaudeAcceptance? = nil,
                       hostsAcceptance: CrewHostsAcceptance? = nil, running: CrewRevokesRunning = .shared,
                       reconnect: @escaping () throws -> CoreConnection, progress: (String) -> Void = { _ in }) throws -> CrewReply {
        let core = connection.hello?.core.id ?? ""
        guard let ends = CrewRevokeEnds(confirmation: confirmed), ends.core == core, ends.root == root || ends.crew == CrewPlanner.crewID(root: root) else {
            throw Failure("A Revoke needs your confirmation of what it will do: nothing was changed. Preview it again and confirm it.")
        }
        let crew = ends.crew
        guard running.begin(core: core, crew: crew) else { throw Failure("A Revoke of this crew is already running.") }
        defer { running.end(core: core, crew: crew) }
        guard !ends.isEmpty else { throw Failure("No terminal of this crew gives a machine access: nothing was changed. Bring Up starts the crew.") }
        if cancellation?.isCancelled == true { throw CancellationError() }

        let line = CoreLine(connection, core: core, reconnect: reconnect)
        defer { line.close() }
        let work = Revoking(ends: ends, root: root, crew: crew, here: .init(core: core, session: session), line: line, tools: tools)
        try work.run(cancellation: cancellation, progress: progress)
        // Before the start, which notes the new one.
        CrewHubNotes.files(in: CrewHubNotes.directory(in: runtimeRoot)).forget(ends.hubs.map(\.address), crew, core)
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
            var reply = try start(root: root, space: space, appSpace: appSpace, preview: nil, revision: nil, acceptedOptions: acceptedOptions, on: try line.current(),
                                  hc: hc, session: session, crewCLI: crewCLI, runtimeRoot: runtimeRoot, cancellation: cancellation, tools: tools,
                                  acceptance: acceptance, hostsAcceptance: hostsAcceptance, afterRevoke: { text, hosts, plan in
                                      try checkFiles(text, hosts, against: ends)
                                      placed = hosts
                                      replaced = plan.steps.compactMap { if case .dropRemoteTab(let replacement) = $0 { replacement } else { nil } }
                                  })
            reply.warnings.insert(contentsOf: [said + work.unclaimable] + work.openMessages, at: 0)
            // One that was left alone after all, as for a message on its way, still has its terminal, and its own line.
            for replacement in replaced where !reply.instances.contains(where: { $0.address == replacement.address }) {
                guard let expected, !expected.contains(where: {
                    $0.role == replacement.role && $0.address == replacement.address && $0.session == replacement.session
                }) else { continue }
                reply.warnings.append("\(replacement.role) on \(replacement.machine) is replaced (\(replacement.address), \(CrewRemoteHub.conversation(replacement.session))) "
                    + "although that is not what was confirmed")
            }
            // Who has access now, in so many words: a machine that is still placed gets it again.
            let lead = work.hubRole ?? "the lead"
            for instance in reply.instances {
                guard let machine = CrewPlanner.machine(of: instance.address), placed.machine(of: instance.role) == machine else { continue }
                if !work.seen.contains(where: { $0.address == instance.address }) {
                    reply.warnings.append("\(instance.role) was started again on \(machine), which has access to \(lead)'s new terminal.")
                } else if work.namesAnEndedHub(instance.address) {
                    reply.warnings.append("\(instance.role) was left alone on \(machine): it still calls \(lead)'s terminal that was ended, and has no access to the new one.")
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
        guard let read = ends.manifest else {
            throw Failure("\(CrewManifest.file) could not be read when you confirmed the Revoke, so what it says now was not confirmed.")
        }
        guard read == CrewManifestStore.revision(of: manifest) else {
            throw Failure("\(CrewManifest.file) was changed since you confirmed the Revoke.")
        }
    }

    /// Core for a Revoke. A call whose answer could not be read leaves its connection for good: the rest of a reply that is too large ends it later.
    private final class CoreLine {
        private var connection: CoreConnection
        private let core: String
        private let reconnect: () throws -> CoreConnection
        private var own: CoreConnection?
        private var isLost = false

        init(_ connection: CoreConnection, core: String, reconnect: @escaping () throws -> CoreConnection) {
            self.connection = connection
            self.core = core
            self.reconnect = reconnect
        }

        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        func current() throws -> CoreConnection {
            guard isLost || connection.isClosed else { return connection }
            let fresh = try reconnect()
            guard fresh.hello?.core.id == core else {
                fresh.close()
                throw Failure("Another herdr-core answers now.")
            }
            own?.close()
            (own, connection, isLost) = (fresh, fresh, false)
            return fresh
        }

        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        func ask<Answer>(_ body: (CoreConnection) throws -> Answer) throws -> Answer {
            let connection = try current()
            do { return try body(connection) } catch {
                if case CoreProtocolError.remote = error {} else { isLost = true }
                throw error
            }
        }

        /// The connection it was given is its owner's to close.
        func close() { own?.close() }
    }

    /// What a Revoke has done so far, for its two looks at what core has and for what it says.
    private final class Revoking {
        let ends: CrewRevokeEnds
        let root: String
        let crew: String
        let here: CrewRemotePlan.Here
        let line: CoreLine
        let tools: Tools

        /// What core had at each look, the later record of an address last.
        private(set) var seen: [CrewPlanTerminal] = []
        private(set) var hubRole: String?
        private var ended: [String] = [], new: [String] = [], gone: [String] = [], markedSince: [String] = []
        /// The confirmed addresses that are other terminals now.
        private var others: [String] = []
        private var removed: [String] = []
        /// The hubs that live on and why, and the records that stay, by address.
        private var alive: [String: String] = [:]
        /// The hubs that were told to end while nothing readable said whether they did, and why.
        private var unsure: [String: String] = [:]
        private var kept: Set<String> = []
        private var unclaimed: [String] = []
        /// The messages to roles on machines that may still be typed there.
        private(set) var openMessages: [String] = []
        /// Nil when Git did not say where it is.
        private var commonDirectory: String?

        init(ends: CrewRevokeEnds, root: String, crew: String, here: CrewRemotePlan.Here, line: CoreLine, tools: Tools) {
            self.ends = ends
            self.root = root
            self.crew = crew
            self.here = here
            self.line = line
            self.tools = tools
            hubRole = ends.hubRole
        }

        @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
        func run(cancellation: ProcessCancellation?, progress: (String) -> Void) throws {
            func isCancelled() -> Bool { cancellation?.isCancelled == true }
            // Before anything that what is typed in the hub can hold: Git's configuration, a file, or a list that the labels make too large.
            endConfirmed(ends.hubs)

            let common = Result { try CrewLauncher.words { try CrewRoot.commonDirectory(of: root, git: tools.host.git) } }
            commonDirectory = try? common.get()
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
                    let hosts = RevokeFiles(root: root, commonDirectory: commonDirectory).hosts ?? CrewHosts()
                    sends = CrewSendLocks(commonDirectory: commonDirectory, hosts: hosts, wait: tools.timing.revokeWait, isCancelled: isCancelled, progress: progress)
                    openMessages = sends?.warnings ?? []
                    if isCancelled(), hasDoneNothing { throw CancellationError() }
                    lock = try CrewProjectLock(commonDirectory: commonDirectory, wait: max(0, tools.timing.revokeWait - (tools.clock() - since)), isCancelled: isCancelled)
                } catch is CancellationError {
                    // Once something was ended, a cancel is no silence: what follows says what was done.
                    if hasDoneNothing { throw CancellationError() }
                } catch {}
            }

            // The first look. What was confirmed ends also when the list cannot be read.
            let looked = Result { try look() }
            if case .failure = looked { endConfirmed(ends.records) }
            if let commonDirectory { rememberLead(commonDirectory) }

            // The second, once no other command can give access. With the lock in hand from the beginning, the first was enough.
            var again = looked
            if lock == nil || (try? looked.get()) == nil {
                var isListed = true
                again = Result {
                    if lock == nil {
                        let commonDirectory = try common.get()
                        if !isCancelled() { progress("\(hasEnded) Waiting for another Crew command to finish.") }
                        lock = try CrewProjectLock(commonDirectory: commonDirectory, wait: tools.timing.lockWait, isCancelled: isCancelled)
                    }
                    do { try look() } catch {
                        isListed = false
                        throw error
                    }
                }
                if case .failure(let error) = again {
                    noteOrigins(holdingTheLock: false)
                    var why = "another command was still changing this crew and may have given access again", advice = ""
                    if !isListed {
                        why = "wooloo could not read what else herdr-core has (\(CrewLauncher.reason(error))), so another terminal may still give access"
                        advice = "\n" + CrewLauncher.cutByHand(RevokeFiles(root: root, commonDirectory: commonDirectory), session: here.session)
                    } else if !(error is CancellationError), error as? CrewSaveError != .busy {
                        why = "wooloo could not look again for what else gives access (\(CrewLauncher.reason(error)))"
                    }
                    throw Failure("\(hasEnded.dropLast()), but \(why). Revoke again.\(notEnded)\(unclaimable)\(openMessagesNow)\(advice)")
                }
            }
            noteOrigins(holdingTheLock: true)
            guard alive.isEmpty, unsure.isEmpty else {
                throw Failure((ended.isEmpty ? "" : "\(ended.joined(separator: ", ")) was ended. ") + notEnded.dropFirst() + " Revoke again.\(unclaimable)\(openMessagesNow)")
            }
            guard !ended.isEmpty || !removed.isEmpty || !kept.isEmpty else {
                throw Failure("Nothing was left to end\(gone.isEmpty ? "" : ": \(gone.joined(separator: ", ")) is already gone"). Bring Up starts the crew.\(othersNow)\(markedNow)\(openMessagesNow)")
            }
            // "Revoked": what the messages' notes say is told now, and once.
            sends?.settle(hosts: RevokeFiles(root: root, commonDirectory: commonDirectory).hosts)
        }

        /// Ends `items` one by one, by their addresses, from what core says of each. An answer that cannot be read keeps none of them: its labels can be
        /// made too large, or it late, by typing there, and core, whose id is the confirmed one, gives no address twice.
        private func endConfirmed(_ items: [CrewRevokeEnds.Item]) {
            for item in items where !ended.contains(item.address) && !removed.contains(item.address) {
                var terminal: CrewPlanTerminal?
                do {
                    terminal = try line.ask { try $0.call("terminal.get", ["terminal": item.address], as: CrewPlanTerminal.self, timeout: tools.timing.revokeLook) }
                } catch CoreProtocolError.remote(kind: "not_found", _) {
                    if !gone.contains(item.address) { gone.append(item.address) }
                    continue
                } catch {}
                if let terminal {
                    if let then = item.createdMs, let made = terminal.createdMs, then != made {
                        others.append(item.address)
                        continue
                    }
                    see([terminal])
                    if terminal.state != "live" {
                        if remove(item.address) { removed.append(item.address) }
                        continue
                    }
                }
                kill(item.address)
            }
        }

        /// Ends the terminal at `address` and removes its record, which is what a machine reads from.
        private func kill(_ address: String) {
            func isEnded() {
                (alive[address], unsure[address]) = (nil, nil)
                if !ended.contains(address) { ended.append(address) }
            }
            var why = ""
            for _ in 0..<2 {
                do { _ = try line.current() } catch {
                    // Nothing was sent.
                    (alive[address], unsure[address]) = (CrewLauncher.reason(error), nil)
                    return
                }
                do {
                    _ = try line.ask { try $0.call("terminal.kill", ["terminal": address], as: Accepted.self, timeout: tools.timing.revokeKill) }
                } catch CoreProtocolError.remote(kind: "not_found", _) {} catch let error as CoreProtocolError {
                    if case .remote = error {
                        (alive[address], unsure[address]) = (CrewLauncher.reason(error), nil)
                        return
                    }
                    why = CrewLauncher.reason(error)
                } catch { why = CrewLauncher.reason(error) }
                guard !why.isEmpty else {
                    isEnded()
                    remove(address)
                    return
                }
                // The answer carries the terminal's labels, so one that cannot be read may be of an end that worked. Removing the record tells: core
                // refuses it for a live terminal, and its answer is short.
                switch removal(of: address) {
                case .removed:
                    isEnded()
                    return
                case .live: break
                case .failed:
                    (alive[address], unsure[address]) = (nil, why)
                    return
                }
            }
            (alive[address], unsure[address]) = (why, nil)
        }

        private enum Removal { case removed, live, failed }

        private func removal(of address: String) -> Removal {
            var lost = 0
            for attempt in 0..<5 {
                do {
                    _ = try line.ask { try $0.call("terminal.rm", ["terminal": address], as: Accepted.self, timeout: tools.timing.revokeKill) }
                    return .removed
                } catch CoreProtocolError.remote(kind: "not_found", _) { return .removed } catch CoreProtocolError.remote(kind: "live", _) {
                    if attempt < 4 { tools.sleep(tools.timing.poll) }
                } catch CoreProtocolError.remote { return .failed } catch {
                    lost += 1
                    if lost == 2 { return .failed }
                }
            }
            return .live
        }

        @discardableResult private func remove(_ address: String) -> Bool {
            guard case .removed = removal(of: address) else {
                kept.insert(address)
                return false
            }
            kept.remove(address)
            return true
        }

        private func see(_ terminals: [CrewPlanTerminal]) {
            seen.removeAll { old in terminals.contains { $0.address == old.address } }
            seen += terminals
        }

        /// Ends what core has to end.
        private func look() throws {
            let terminals = try line.ask(CrewPlanTerminal.known(on:))
            let files = RevokeFiles(root: root, commonDirectory: commonDirectory)
            let found = ends.found(in: terminals, roleNow: files.hubRole)
            see(terminals)
            hubRole = hubRole ?? files.hubRole
            markedSince = found.markedSince
            gone += found.gone.filter { address in ![ended, removed, others, gone].contains { $0.contains(address) } }
            // One that nothing said the end of is not live here.
            for address in Set(alive.keys).union(unsure.keys) where !terminals.contains(where: { $0.address == address && $0.state == "live" }) {
                (alive[address], unsure[address]) = (nil, nil)
                if !ended.contains(address) { ended.append(address) }
            }
            // One that fails stops none of the others.
            for address in found.confirmed + found.new {
                kill(address)
                if found.new.contains(address), ended.contains(address), !new.contains(address) { new.append(address) }
            }
            for address in found.records where !removed.contains(address) && (!ended.contains(address) || kept.contains(address)) {
                if remove(address), !ended.contains(address) { removed.append(address) }
            }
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
        /// where the hosts file places it, or no Bring Up would take the role over. Those that could not be noted are named (`unclaimable`):
        /// without the project's lock nothing is written.
        private func noteOrigins(holdingTheLock: Bool) {
            let files = RevokeFiles(root: root, commonDirectory: commonDirectory)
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
            if holdingTheLock, let commonDirectory, (try? CrewHostsStore.update(commonDirectory: commonDirectory, holdingTheLock: true, note)) != nil { return }
            unclaimed = roles.map { "\($0.role) (\($0.address))" }
        }

        // MARK: What it says

        /// What was done, once it is "Revoked".
        var revoked: String {
            let hub = ended.isEmpty ? nil : ended.count == 1 ? "\(lead)'s terminal was ended" : "\(ended.count) terminals of \(lead) were ended"
            let did = [hub, removed.isEmpty ? nil : removedRecords].compactMap { $0 }
            // One is known by its role; several need their addresses.
            var text = "Revoked\(ended.count > 1 ? " " + ended.joined(separator: ", ") : ""): \(did.isEmpty ? "\(lead) had no live terminal" : did.joined(separator: ", and "))."
            text += new.map { " \($0) was made after the preview and gave access too. It was ended." }.joined()
            let hubsGone = gone.filter { address in ends.hubs.contains { $0.address == address } }
            if !hubsGone.isEmpty { text += " \(hubsGone.joined(separator: ", ")) was already gone." }
            return text + othersNow + markedNow + keptNow
        }

        private var lead: String { ends.hubRole ?? "the lead" }
        private var markedNow: String {
            markedSince.map { " \($0) gives access now too. It was not ended. Revoke again to end it." }.joined()
        }
        private var othersNow: String {
            others.filter { !markedSince.contains($0) }.map { " \($0) is another terminal than the one you confirmed. It was not ended." }.joined()
        }
        private var keptNow: String {
            kept.isEmpty ? "" : " Could not remove \(kept.sorted().joined(separator: ", ")): the machines may still read them until they are removed."
        }
        private var hasEnded: String {
            if !ended.isEmpty { return alive.isEmpty && unsure.isEmpty ? "\(ends.hubRole ?? "The lead")'s terminal was ended." : "\(ended.joined(separator: ", ")) was ended." }
            return !removed.isEmpty ? "\(removedRecords)." : "Nothing was ended yet."
        }
        private var removedRecords: String {
            removed.count == 1 ? "1 record of an ended terminal was removed" : "\(removed.count) records of ended terminals were removed"
        }
        private var notEnded: String {
            alive.sorted { $0.key < $1.key }.map { " \($0.key) could not be ended (\($0.value)), so the machines may still reach it." }.joined()
                + unsure.sorted { $0.key < $1.key }.map { notTold($0.key, $0.value) }.joined() + othersNow + markedNow + keptNow
        }
        private func notTold(_ address: String, _ why: String) -> String {
            let said = " \(address) was told to end, but wooloo could not read whether it did (\(why)): the machines may still reach it."
            guard let kill = CrewMachines.advised("kill", terminal: address, session: here.session),
                  let remove = CrewMachines.advised("rm", terminal: address, session: here.session) else { return said }
            return said + " \(kill) and \(remove) in a terminal of this Mac end it."
        }
        private var hasDoneNothing: Bool { ended.isEmpty && removed.isEmpty && alive.isEmpty && unsure.isEmpty }
        var openMessagesNow: String { openMessages.map { " \($0)." }.joined() }
        var unclaimable: String {
            guard !unclaimed.isEmpty else { return "" }
            return " Nothing on the terminal of \(unclaimed.joined(separator: ", ")) says which session started it. Unless \(CrewHosts.file) does, Bring Up will "
                + "leave it alone: close it on its machine first."
        }
    }
}
