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
        /// The hub's live terminal on this core, nil when it has none.
        let hub: CrewPlanTerminal?
    }

    /// The plan of the crew at `root` as `planReply` shows it. With `revoking`, the plan of the world in which the hub's terminal is gone:
    /// the lead is created or resumed and every role on a machine that names the hub is replaced.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func planBundle(root: String, appSpace: String?, fresh: Bool = false, freshRoles: Set<String> = [], revoking: Bool = false,
                           on connection: CoreConnection, host: CrewBoardHost, hostsAcceptance: CrewHostsAcceptance = .none) throws -> Bundle {
        let (manifest, text) = try load(root: root)
        guard manifest.isEditable else { throw Failure(unsupported) }
        let crew = crewID(root: root)
        // A crew whose hosts file places no role reads, asks and plans exactly as it did.
        let hosts = CrewHostsStore.read(root: root, host: host)
        let machines = Set(hosts.machines.keys)
        var terminals = try CrewPlanTerminal.read(on: connection, crew: crew, machines: machines)
        let hubRole = CrewRemotePlan.hubRole(hosts: hosts, writer: manifest.board.writer,
                                             roles: manifest.roles.map { CrewRemotePlan.Role(name: $0.name, worktree: $0.worktree) })
        let hub = terminals.first {
            $0.state == "live" && !$0.address.contains("/") && $0.labels["crew.tab"] == hubRole
                && crewOf($0, is: crew)
        }
        if revoking, let hub { terminals.removeAll { $0.address == hub.address } }
        // What a machine's terminal says of the hub, finished ones too (they show that a machine had access), is read only when the crew
        // has a machine in play, so that a crew without one asks nothing more than it did.
        var seen = terminals
        if !hosts.isEmpty || terminals.contains(where: { $0.address.contains("/") && crewOf($0, is: crew) && CrewRemoteHub.claimed(by: $0.labels) != nil }) {
            seen += CrewPlanTerminal.finishedOnMachines(on: connection, crew: crew)
        }
        let running = Set(crewTerminals(terminals, crew: crew, machines: machines).compactMap { machine(of: $0.address) })
        let unreached = Set(terminals.filter(\.unread).compactMap { machine(of: $0.address) })
        let preview = try preview(manifest, manifestText: text, terminals: terminals, appSpace: appSpace, machines: machines) {
            var environment = try CrewPlanInputs.environment(for: manifest, host: host, fresh: fresh, freshRoles: freshRoles)
            environment.remote = CrewRemoteFacts.input(hosts: hosts, crew: crew, on: connection, running: running, unreachable: unreached,
                                                       terminals: seen, revoking: revoking ? hub?.address : nil, acceptance: hostsAcceptance)
            return environment
        }
        return Bundle(manifest: manifest, text: text, preview: preview, crew: crew, hubRole: hubRole, hub: hub)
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
    /// What a Revoke would do, and the fingerprint of it: what the person confirms is what runs.
    struct Revocation: Equatable, Sendable {
        let hub: String
        /// The finished records that go with it.
        let remove: [String]
        /// What the plan does once the hub is gone: each role's verdict (with the conversation it resumes), each replacement, each warning
        /// (the roles left alone and why).
        let after: [String]
        let strays: [String]

        var lines: [String] {
            ["hub \(hub)"] + remove.map { "remove \($0)" } + after + strays.map { "stray \($0)" }
        }
        var fingerprint: String { CrewManifestStore.revision(of: lines.joined(separator: "\n")) }
    }

    /// The Revocation of the crew, nil when it has no hub terminal.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func revocation(of real: CrewPlanner.Bundle, root: String, appSpace: String?, on connection: CoreConnection, host: CrewBoardHost,
                           hostsAcceptance: CrewHostsAcceptance) throws -> Revocation? {
        guard let hub = real.hub else { return nil }
        let dry = try CrewPlanner.planBundle(root: root, appSpace: appSpace, revoking: true, on: connection, host: host,
                                             hostsAcceptance: hostsAcceptance)
        let records = (try? CrewPlanTerminal.listAll(on: connection)) ?? []
        let after = dry.preview.plan.verdicts.map { "\($0.role): \($0.verdict.text)" }
            + dry.preview.plan.steps.compactMap { if case .dropRemoteTab = $0 { $0.text } else { nil } }
            + dry.preview.warnings.map { "warning: \($0)" }
        return Revocation(hub: hub.address,
                          remove: CrewRemoteHub.sweep(in: records, crew: real.crew, hubRole: real.hubRole),
                          after: after, strays: real.preview.plan.strays)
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
        let real = try words {
            try CrewPlanner.planBundle(root: root, appSpace: appSpace, on: connection, host: tools.host, hostsAcceptance: remoteAcceptance)
        }
        guard let revocation = try words({
            try revocation(of: real, root: root, appSpace: appSpace, on: connection, host: tools.host, hostsAcceptance: remoteAcceptance)
        }) else {
            throw Failure("There is no hub terminal to revoke: nothing was changed. Bring Up starts the crew.")
        }
        if !real.preview.consents.isEmpty {
            let names = real.preview.consents.map(\.machine).joined(separator: ", ")
            throw Failure("Running a role on \(names) needs your confirmation first: nothing was changed. Bring Up asks for it.")
        }
        guard let confirmed, confirmed == revocation.fingerprint else {
            throw Failure("Revoking \(revocation.hub) needs your confirmation of what it will do: nothing was changed. Preview it again and confirm it.")
        }
        if let claude = real.preview.claude, acceptedOptions != claude.fingerprint {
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
            do { try endAndRemove(revocation.hub, on: connection, kill: true, sleep: tools.sleep, poll: tools.timing.poll) } catch {
                throw Failure("could not end \(revocation.hub): \(error.localizedDescription)")
            }
            unremoved = sweepHubRecords(crew: real.crew, hubRole: real.hubRole, on: connection, sleep: tools.sleep, poll: tools.timing.poll)
        }
        let removed = "Revoked \(revocation.hub): the hub and \(revocation.remove.count) kept record(s) were removed"
        do {
            let after = try CrewPlanner.planReply(root: root, appSpace: appSpace, fresh: false, on: connection, host: tools.host,
                                                  hostsAcceptance: remoteAcceptance)
            var reply = try start(root: root, space: space, appSpace: appSpace, preview: after.preview, revision: nil,
                                  acceptedOptions: acceptedOptions, acceptedRemote: after.consentsFingerprint, on: connection, hc: hc,
                                  session: session, crewCLI: crewCLI, runtimeRoot: runtimeRoot, cancellation: cancellation, tools: tools,
                                  acceptance: acceptance, hostsAcceptance: remoteAcceptance)
            reply.warnings.insert(removed + ".", at: 0)
            if !unremoved.isEmpty {
                reply.warnings.append("could not remove \(unremoved.joined(separator: ", ")): the machines may still read them until they are removed")
            }
            return reply
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure("\(removed), but the crew did not start again: \(error.localizedDescription) Press Bring Up to finish.")
        }
    }
}
