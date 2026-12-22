import Foundation

/// Revoke (`openspec/changes/crew-remote-hosts/design.md`, "Phase 2b", decisions 3 and 5): ends the hub's terminal and the finished records
/// that may hold a machine's access to it, then does what Bring Up does, so that the lead is resumed in a new terminal and every role on a
/// machine is replaced and gets a new grant (a machine the hosts file no longer names gets none).

extension CrewPlanner {
    /// A plan with what a Revoke needs of the world it was made from.
    struct Bundle {
        let manifest: CrewManifest
        let text: String
        let preview: Preview
        let crew: String
        let hubRole: String?
        /// The crew's live terminals on this core that are its hub (`liveHubs`, or `hubsWithoutTheFile`): none, one, or several.
        let hubs: [CrewPlanTerminal]
        /// Every terminal of the crew the plan saw, on this core and on machines, finished ones of the machines included.
        let seen: [CrewPlanTerminal]
        let hosts: CrewHosts
        /// What the plan knew of the roles on machines, nil when there was nothing to know.
        let remote: CrewRemotePlan.Input?
        /// The hosts file is there and cannot be read (only with `revoking`): `hosts` is empty, and what runs on machines is not known.
        let hostsUnreadable: Bool
        /// The conversation recorded for each role beyond its terminal, that the plan would resume.
        let recorded: [String: String]
    }

    /// The plan of the crew at `root` as `planReply` shows it. With `revoking`, the plan of the world in which the hub's terminal is gone:
    /// the lead is created or resumed and every role on a machine that names the hub is replaced. `confirmed` is the fingerprint of what the
    /// person confirmed, which says what the hub is when the hosts file cannot (`hubsWithoutTheFile`).
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func planBundle(root: String, appSpace: String?, fresh: Bool = false, freshRoles: Set<String> = [], revoking: Bool = false, confirmed: String? = nil,
                           session: String, on connection: CoreConnection, host: CrewBoardHost, hostsAcceptance: CrewHostsAcceptance = .none) throws -> Bundle {
        let (manifest, text) = try load(root: root)
        guard manifest.isEditable else { throw Failure(unsupported) }
        let crew = crewID(root: root)
        // A crew whose hosts file places no role reads, asks and plans exactly as it did.
        // One that cannot be read refuses the plan, except a Revoke's, which only tells the hubs from it.
        var hosts = CrewHosts(), unreadable = false
        do { hosts = try CrewHostsStore.readable(root: root, host: host) } catch let error as CrewHostsStore.Unreadable {
            guard revoking else { throw error }
            unreadable = true
        }
        let machines = Set(hosts.machines.keys)
        var terminals = try CrewPlanTerminal.read(on: connection, crew: crew, machines: machines)
        var hubRole = CrewRemotePlan.hubRole(hosts: hosts, writer: manifest.board.writer,
                                             roles: manifest.roles.map { CrewRemotePlan.Role(name: $0.name, worktree: $0.worktree) })
        var hubs = liveHubs(in: terminals, crew: crew, hubRole: hubRole)
        if unreadable {
            (hubs, hubRole) = hubsWithoutTheFile(in: terminals, crew: crew, writer: hubRole, roles: manifest.roles.map(\.name), confirmed: confirmed)
        }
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
                      remote: remote, hostsUnreadable: unreadable, recorded: recorded)
    }

    /// The hub's terminals, and its role, when the hosts file that names the hub's role cannot be read. The board's writer is then only a guess, and
    /// its terminal may be an ordinary one, so it is taken only when no terminal has the mark (a hub made before the mark has none). What the
    /// person confirmed while the file could be read comes first: a hub without the mark that is not the writer's is known only by it.
    static func hubsWithoutTheFile(in terminals: [CrewPlanTerminal], crew: String, writer: String?, roles: [String],
                                   confirmed: String?) -> (hubs: [CrewPlanTerminal], role: String?) {
        let marked = liveHubs(in: terminals, crew: crew, hubRole: nil)
        let known = marked.isEmpty ? (liveHubs(in: terminals, crew: crew, hubRole: writer), writer)
            : (marked, marked.lazy.compactMap { $0.label("crew.tab") }.first ?? writer)
        func isConfirmed(_ hubs: [CrewPlanTerminal]) -> Bool { CrewLauncher.Revocation.ends(hubs.map(\.address), confirmed) }
        if !isConfirmed(known.0) {
            for role in roles {
                let hubs = liveHubs(in: terminals, crew: crew, hubRole: role)
                if !hubs.isEmpty, isConfirmed(hubs) { return (hubs, role) }
            }
        }
        return known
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
    /// What a Revoke would do, and the fingerprint of it: what the person confirms is what runs. It covers what cannot be undone and what is
    /// resumed: every live terminal that is a hub, the records that go with them, the machines that can still reach the hub, the lead's
    /// conversation, and each role on a machine with the conversation it would resume **if it is idle when the Revoke runs**. What a role is
    /// doing now, and the warnings of the plan, change between the preview and the call, so they are not in it.
    struct Revocation: Equatable, Sendable {
        struct Role: Equatable, Sendable {
            let role: String
            let machine: String
            let address: String
            /// The conversation it resumes, nil when it starts a new one: no agent was launched in its terminal, and none is recorded.
            let session: String?
        }

        /// Every live terminal of the crew that is its hub (the hub role's, or marked): all of them are ended.
        let hubs: [String]
        /// The finished records that go with them.
        let remove: [String]
        /// What the plan makes of the hub's role once they are gone: `resume (session …)` or `create`.
        let lead: String
        let replaceIfIdle: [Role]
        let strays: [String]

        var lines: [String] {
            hubs.map { "hub \($0)" } + remove.map { "remove \($0)" } + ["lead: \(lead)"]
                + replaceIfIdle.map { "replace if idle \($0.role) on \($0.machine) (\($0.address)): \(CrewRemoteHub.conversation($0.session))" }
                + strays.map { "stray \($0)" }
        }
        /// Of what ends, then of everything: with a hosts file that broke since, only the first can still be compared.
        var fingerprint: String { endsFingerprint + "." + CrewManifestStore.revision(of: lines.joined(separator: "\n")) }
        private var endsFingerprint: String { Self.endsFingerprint(hubs) }
        private static func endsFingerprint(_ hubs: [String]) -> String { CrewManifestStore.revision(of: hubs.sorted().joined(separator: "\n")) }

        /// Whether `confirmed` is a fingerprint of a Revocation that ends the terminals `hubs`, and no other.
        static func ends(_ hubs: [String], _ confirmed: String?) -> Bool { confirmed?.hasPrefix(endsFingerprint(hubs) + ".") == true }
        func endsWhat(_ confirmed: String?) -> Bool { Self.ends(hubs, confirmed) }
    }

    /// The Revocation of the crew, nil when it has no hub terminal. The plan it reads is that of the world without the hubs.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func revocation(root: String, appSpace: String?, confirmed: String? = nil, session: String, on connection: CoreConnection,
                           host: CrewBoardHost, hostsAcceptance: CrewHostsAcceptance) throws -> (revocation: Revocation, bundle: CrewPlanner.Bundle)? {
        let dry = try CrewPlanner.planBundle(root: root, appSpace: appSpace, revoking: true, confirmed: confirmed, session: session, on: connection, host: host,
                                             hostsAcceptance: hostsAcceptance)
        guard !dry.hubs.isEmpty else { return nil }
        let records = (try? CrewPlanTerminal.listAll(on: connection)) ?? []
        let lead = dry.preview.plan.verdicts.first { $0.role == dry.hubRole }?.verdict.text ?? "create"
        let placed = dry.manifest.roles.compactMap { role -> Revocation.Role? in
            // One that another core or session launched stays, so what is confirmed does not name it.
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
            let identity = CrewRemoteHub.Identity(address: hub.address, core: hub.labels["crew.core"])
            strays.formUnion(CrewRemoteHub.strays(in: dry.seen, crew: dry.crew, declared: Set(dry.hosts.machines.keys), hub: identity))
        }
        let revocation = Revocation(hubs: dry.hubs.map(\.address).sorted(), remove: CrewRemoteHub.sweep(in: records, crew: dry.crew, hubRole: dry.hubRole),
                                    lead: lead, replaceIfIdle: placed, strays: strays.sorted())
        return (revocation, dry)
    }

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

    /// A role that no session is named for is this one's because its hub's record is here (H5), and a Revoke removes that record: the session is
    /// noted first, under the lock the caller holds, or the plan after it would leave alone a role the person confirmed. Nothing has ended yet.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    private static func noteOrigins(of revocation: Revocation, in dry: CrewPlanner.Bundle, commonDirectory: String, session: String) throws {
        guard let remote = dry.remote else { return }
        let unsaid = revocation.replaceIfIdle.filter { role in
            dry.seen.contains { $0.address == role.address && CrewPlanner.origin(of: $0, hosts: dry.hosts, here: remote.here) == .unsaid }
        }
        guard !unsaid.isEmpty else { return }
        do {
            try CrewHostsStore.update(commonDirectory: commonDirectory, holdingTheLock: true) { held in
                try unsaid.reduce(held) { hosts, role in
                    guard let placement = hosts.placement(on: role.machine), placement.role == role.role, placement.session == nil else { return hosts }
                    return try hosts.launched(placement, on: role.machine, by: session, core: placement.core)
                }
            }
        } catch {
            throw Failure("could not note that \(unsaid.map(\.role).joined(separator: ", ")) belongs to this session "
                + "(\(Run.describe(error))): nothing was changed.")
        }
    }

    /// The roles that no Bring Up would take over once `dry`'s hubs are gone, for a Revoke with a hosts file that could not be read: nothing on
    /// their terminals says which session launched them, and `noteOrigins` had no placement to note it in.
    private static func unclaimable(in dry: CrewPlanner.Bundle, session: String, core: String) -> String {
        guard dry.hostsUnreadable else { return "" }
        let hubs = dry.hubs.map { CrewRemoteHub.Identity(address: $0.address, core: $0.labels["crew.core"]) }
        let left = dry.manifest.roles.compactMap { role -> String? in
            dry.seen.first { terminal in
                terminal.state == "live" && terminal.address.contains("/") && terminal.label("crew.tab") == role.name
                    && CrewRemoteHub.claimed(by: terminal.labels).map { claimed in hubs.contains { claimed.matches($0) } } == true
                    && CrewPlanner.origin(of: terminal, hosts: dry.hosts, here: .init(core: core, session: session)) == .unsaid
            }.map { "\(role.name) (\($0.address))" }
        }
        guard !left.isEmpty else { return "" }
        return " Nothing on the terminal of \(left.joined(separator: ", ")) says which session started it. Unless \(CrewHosts.file) does, Bring Up will "
            + "leave it alone: close it on its machine first."
    }

    /// Revokes what the hub's terminal gave the machines: nothing is touched without the hub's terminal, every machine's access
    /// accepted and `confirmed` equal to the fingerprint of what will happen (`Revocation`); then the hub and its records go, and
    /// the crew starts as Bring Up starts it. Once confirmed it always ends the hub: a role that is working stays on the dead hub with
    /// its reason, and a later Bring Up replaces it. A failure after the hub is gone says so; Bring Up finishes the job.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func revoke(root: String, space: String, appSpace: String?, confirmed: String?, acceptedOptions: String? = nil,
                       on connection: CoreConnection, hc: String, session: String, crewCLI: URL, runtimeRoot: URL,
                       cancellation: ProcessCancellation?, tools: Tools, acceptance: CrewClaudeAcceptance? = nil,
                       hostsAcceptance: CrewHostsAcceptance? = nil) throws -> CrewReply {
        let remoteAcceptance = hostsAcceptance ?? .files(in: CrewHostsAcceptance.directory(in: runtimeRoot))
        guard let (revocation, dry) = try words({
            try revocation(root: root, appSpace: appSpace, confirmed: confirmed, session: session, on: connection, host: tools.host, hostsAcceptance: remoteAcceptance)
        }) else {
            throw Failure("There is no hub terminal to revoke: nothing was changed. Bring Up starts the crew.")
        }
        if !dry.preview.consents.isEmpty {
            let names = dry.preview.consents.map(\.machine).joined(separator: ", ")
            throw Failure("Running a role on \(names) needs your confirmation first: nothing was changed. Bring Up asks for it.")
        }
        // With a hosts file that cannot be read the crew does not start again, so only what ends has to be what was confirmed.
        if dry.hostsUnreadable, !revocation.endsWhat(confirmed) {
            throw Failure("\(CrewHosts.file) cannot be read, and the hub is not the one you confirmed. Nothing was ended, so the machines can still reach the hub. "
                + "\(CrewHostsStore.Unreadable.advice) Then preview the Revoke again and confirm it.")
        }
        guard dry.hostsUnreadable || confirmed == revocation.fingerprint else {
            throw Failure("Revoking \(revocation.hubs.joined(separator: ", ")) needs your confirmation of what it will do: nothing was changed. Preview it again and confirm it.")
        }
        if let claude = dry.preview.claude, acceptedOptions != claude.fingerprint {
            throw Failure("The crew's Claude options need your confirmation before it starts again: nothing was changed. Bring Up asks for it.")
        }
        if cancellation?.isCancelled == true { throw CancellationError() }

        // Ended under the crew's lock; the start takes it again, so the window between is only what Bring Up closes.
        let commonDirectory = try words { try CrewRoot.commonDirectory(of: root, git: tools.host.git) }
        var unremoved: [String] = []
        do {
            let lock = try CrewProjectLock(commonDirectory: commonDirectory, wait: tools.timing.lockWait,
                                           isCancelled: { cancellation?.isCancelled == true })
            defer { lock.release() }
            // The confirmation was read before the lock, which another command may have held for long.
            // One that cannot be read stops nothing: the access is cut, and the plan after it refuses, so that no role of a machine starts here.
            let held = CrewHostsStore.load(path: CrewBoardPath.join(commonDirectory, CrewHosts.file))
            if held != .unreadable {
                var now = CrewHosts()
                if case .hosts(let hosts) = held { now = hosts }
                if let changed = dry.hosts.firstChange(in: now, of: dry.manifest.roles.map(\.name)) {
                    // The person wanted to cut access: it is still open.
                    throw Failure("\(changed) was changed since you confirmed the Revoke. Nothing was ended, so the machines can still reach the hub. "
                        + "Preview it again and confirm it.")
                }
                try noteOrigins(of: revocation, in: dry, commonDirectory: commonDirectory, session: session)
            }
            // Every terminal that is a hub, not the first: the purpose is to cut access, so none is left.
            for hub in revocation.hubs {
                do { try endAndRemove(hub, on: connection, kill: true, sleep: tools.sleep, poll: tools.timing.poll) } catch {
                    throw Failure("could not end \(hub): \(error.localizedDescription)")
                }
            }
            unremoved = sweepHubRecords(crew: dry.crew, hubRole: dry.hubRole, on: connection, sleep: tools.sleep, poll: tools.timing.poll)
        }
        let removed = "Revoked \(revocation.hubs.joined(separator: ", ")): the hub and \(revocation.remove.count) kept record(s) were removed"
        do {
            let after = try CrewPlanner.planBundle(root: root, appSpace: appSpace, session: session, on: connection, host: tools.host,
                                                   hostsAcceptance: remoteAcceptance)
            // What the person confirmed is what is accepted: a machine the hosts file gained in the meantime asks again (the start refuses).
            var reply = try start(root: root, space: space, appSpace: appSpace, preview: after.preview.token, revision: nil,
                                  acceptedOptions: acceptedOptions, acceptedRemote: CrewPlanner.consentDigest(dry.preview.consents), on: connection, hc: hc,
                                  session: session, crewCLI: crewCLI, runtimeRoot: runtimeRoot, cancellation: cancellation, tools: tools,
                                  acceptance: acceptance, hostsAcceptance: remoteAcceptance)
            reply.warnings.insert(removed + ".", at: 0)
            // What the plan after the revoke replaces is what the person confirmed: a difference is said.
            for step in after.preview.plan.steps {
                guard case .dropRemoteTab(let replacement) = step else { continue }
                let confirmed = revocation.replaceIfIdle.first { $0.role == replacement.role }
                if confirmed?.session != replacement.session || confirmed?.address != replacement.address {
                    reply.warnings.append("\(replacement.role) on \(replacement.machine) is replaced (\(replacement.address), \(CrewRemoteHub.conversation(replacement.session))) "
                        + "although that is not what was confirmed")
                }
            }
            if !unremoved.isEmpty {
                reply.warnings.append("could not remove \(unremoved.joined(separator: ", ")): the machines may still read them until they are removed")
            }
            return reply
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let left = unremoved.isEmpty ? "" : " Could not remove \(unremoved.joined(separator: ", ")): the machines may still read them until they are removed."
            throw Failure("\(removed), but the crew did not start again: \(error.localizedDescription) Press Bring Up to finish.\(left)"
                + unclaimable(in: dry, session: session, core: connection.hello?.core.id ?? ""))
        }
    }
}
