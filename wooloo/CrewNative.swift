import Foundation

/// The native plan and start. Both need a core with agents, so tests replace them.
struct CrewNativeRuns: Sendable {
    struct Start: Sendable {
        let root, space: String
        let appSpace, preview, revision: String?
        /// The fingerprint of the Claude options the person confirmed, if they did.
        var acceptedOptions: String?
        /// The fingerprint of what the person accepted about roles that run on another machine (`CrewReply.consentsFingerprint`).
        var acceptedRemote: String?
        /// The roles the person chose to start a new conversation for, over resuming their recorded one.
        var freshRoles: Set<String> = []
        /// The `hc` executable and its session, which each role's terminal is given.
        let hc, session: String
        /// The bundled `wooloo-crew`, installed by digest under `runtimeRoot` for the roles to run.
        let crewCLI, runtimeRoot: URL
    }

    var plan: @Sendable (_ root: String, _ space: String, _ appSpace: String?, _ freshRoles: Set<String>,
                         _ session: String, _ connection: CoreConnection) throws -> CrewReply
    var start: @Sendable (Start, _ connection: CoreConnection, _ cancellation: ProcessCancellation?) throws -> CrewReply
    /// Restarts `roles` of the crew to apply a Claude update (#504).
    var restart: @Sendable (_ roles: [String], Start, _ connection: CoreConnection, _ cancellation: ProcessCancellation?) throws
        -> CrewLauncher.Restart.Report = { _, _, _, _ in
        throw CrewLauncher.Failure("Restarting roles is not available here.")
    }
    /// What is known of `claude` for a plan, judged against the flags the crew's lines use. It never waits for
    /// the login check, and tests replace it.
    var availability: @Sendable (_ required: Set<String>) -> CrewClaudeAvailability.Report = {
        CrewClaudeAvailability.forPreview(required: $0)
    }

    static let live = CrewNativeRuns(
        plan: { root, space, appSpace, freshRoles, session, connection in
            try CrewPlanner.planReply(root: root, space: space, appSpace: appSpace, freshRoles: freshRoles, session: session, on: connection)
        },
        start: { run, connection, cancellation in
            try CrewLauncher.start(root: run.root, space: run.space, appSpace: run.appSpace, preview: run.preview,
                                   revision: run.revision, acceptedOptions: run.acceptedOptions, acceptedRemote: run.acceptedRemote,
                                   freshRoles: run.freshRoles, on: connection, hc: run.hc, session: run.session, crewCLI: run.crewCLI, runtimeRoot: run.runtimeRoot,
                                   cancellation: cancellation)
        },
        restart: { roles, run, connection, cancellation in
            try CrewLauncher.restart(roles: roles, root: run.root, space: run.space, appSpace: run.appSpace, on: connection,
                                     hc: run.hc, session: run.session, crewCLI: run.crewCLI, runtimeRoot: run.runtimeRoot,
                                     cancellation: cancellation)
        })
}

extension CrewReply {
    /// A reply about the checkout `root`, shaped as the helper shapes it: what an operation does
    /// not say is left out.
    static func native(root: String, manifest: CrewManifest? = nil, exists: Bool? = nil, revision: String? = nil,
                       board: CrewBoard? = nil, skill: Skill? = nil, sibling: CrewManifestStore.Sibling? = nil,
                       unfinished: Bool = false) -> CrewReply {
        let roles = manifest.map { manifest in
            manifest.roles.map { role in
                let options = role.modelAndEffort
                return Role(name: role.name, agent: role.kind.rawValue, prompt: role.prompt,
                            checkout: role.worktree ? manifest.worktreePath(role.name) : manifest.root,
                            model: options.model, effort: options.effort)
            }
        }
        var reply = CrewReply(skill: skill, board: board,
                         topology: manifest.map { $0.isTree ? "Tree" : "Tabs" },
                         memory: manifest.map { $0.usesWikiMemory ? "Wiki" : "JSON" },
                         workers: manifest.map { $0.codexWorkers.map(\.name) },
                         instances: [], exists: exists, revision: revision, preview: nil,
                         writer: manifest?.board.writer, version: 1, root: root,
                         crew: CrewRoot.crewID(root: root), supported: manifest?.isEditable ?? true,
                         roles: roles ?? [], steps: nil, actions: [], warnings: [])
        if let sibling {
            if let manifest {
                reply.editable = Editable(manifest: manifest, sibling: sibling)
            } else if exists == false {
                // A new crew starts from the options file the project already has.
                reply.editable = Editable(sibling: sibling)
            }
            reply.editable?.unfinished = unfinished
        }
        return reply
    }
}

/// The operations on a project's files, which need no core.
enum CrewNative {
    /// The crew of the project holding `directory`: `exists` is false when it has no manifest.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func inspect(_ directory: String) throws -> CrewReply {
        let root = try CrewManifest.mainRootBlocking(of: directory)
        let snapshot = try CrewManifestStore.read(root: root)
        guard let text = snapshot.text else {
            return .native(root: root, exists: false, revision: snapshot.revision, sibling: snapshot.sibling,
                           unfinished: snapshot.unfinished)
        }
        let manifest: CrewManifest
        switch CrewManifest.parse(text: text, root: root) {
        case .success(let parsed): manifest = parsed
        case .failure(let errors):
            let file = (root as NSString).appendingPathComponent(CrewManifest.file)
            throw WorkspaceFileError.message(errors.errors.map { error in
                let place = error.line.flatMap { line in error.column.map { ":\(line):\($0)" } } ?? ""
                // As the helper and the native plan word it.
                return "herdr-crew: \(file)\(place): \(error.message)"
            }.joined(separator: "\n"))
        }
        if let problem = manifest.generatedPathProblem() { throw WorkspaceFileError.message(problem.message) }
        return .native(root: root, manifest: manifest, exists: true, revision: snapshot.revision,
                       sibling: snapshot.sibling, unfinished: snapshot.unfinished)
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func board(_ directory: String) throws -> CrewReply {
        let root = try CrewManifest.mainRootBlocking(of: directory)
        let json = CrewBoardReader.read(root: root, host: .live)
        return .native(root: root, board: try JSONDecoder().decode(CrewBoard.self, from: Data(json.compact.utf8)))
    }

    /// Why the current board would not be valid under a manifest about to be saved.
    static let boardCheck: CrewManifestTransition.BoardCheck = { data, manifest in
        do {
            _ = try CrewBoardStatus.load(Array(data), policy: manifest)
            return nil
        } catch let reason as CrewBoardStatus.Unavailable {
            return reason.message
        } catch {
            return "\(error)"
        }
    }
}

extension CoreSessionBackend {
    /// Restarts `roles` of the crew of `directory` in the Space `space`: each exits and resumes its conversation.
    func restartCrewRoles(_ roles: [String], root directory: String, space: String, crewCLI: URL = CrewRuntime.bundledCLI,
                          runtimeRoot: URL = HerdrRuntimePaths.supportRoot, cancellation: ProcessCancellation?,
                          runs: CrewNativeRuns = .live) async throws -> CrewLauncher.Restart.Report {
        try checkLocalCrewTarget()
        let session = target.arguments[2]
        // Unlimited: a restart waits for the project's lock and for each role to exit.
        return try await BlockingWork.run(limited: false) {
            let connection = try self.connectedCrewSession()
            let manifest = try CrewNative.inspect(directory)
            guard manifest.supported else { throw WorkspaceFileError.message("Crew requires Claude roles and JSON memory.") }
            let run = CrewNativeRuns.Start(root: manifest.root, space: space, appSpace: self.appSpaceID(of: space), preview: nil,
                                           revision: nil, hc: self.target.executable, session: session,
                                           crewCLI: crewCLI, runtimeRoot: runtimeRoot)
            return try runs.restart(roles, run, connection, cancellation)
        }
    }

    /// The connection for a Revoke. Unlike a plan it opens one when the shared one is gone: a list of terminals that is too large ends the
    /// connection that asked for it, and the machines' access would then be the one thing that can't be ended.
    private func revokeConnection() throws -> (connection: CoreConnection, isOwn: Bool) {
        if let open = try? connectedCrewSession() { return (open, false) }
        return (try connect(), true)
    }

    /// The live terminals of `crew` in the project of `directory`: those of this Mac, and on a machine only that of the role that the crew places
    /// there. `star` is where its `roles` run, with nothing in it for a crew of this Mac. **For such a crew nothing is asked of core but its list**,
    /// and the hosts file is looked for; one with a role on a machine asks core for its machines too, never a machine.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    func crewRosterNow(root directory: String, crew: String, roles: [String] = [], writer: String? = nil) throws
        -> (terminals: [CoreTerminal], star: CrewRosterStar) {
        let connection = try connectedCrewSession()
        // A row of a machine that can't be read is left out; the crew's own terminals do not depend on it.
        let records = try connection.call("terminal.list", [:], as: CoreTerminalRows<CoreTerminal>.self).terminals
        let loaded = CrewPlanner.mainCheckout(of: directory).map { CrewHostsStore.load(path: $0 + "/.git/" + CrewHosts.file) } ?? .missing
        var hosts = CrewHosts()
        if case .hosts(let read) = loaded { hosts = read }
        let all = records.map(CrewPlanTerminal.init)
        let terminals = zip(records, all).filter { record, terminal in
            record.crewID == crew && record.state == "live" && record.labels["crew.tab"] != nil
                && (!record.address.contains("/") || CrewPlanner.placedRole(of: terminal, hosts: hosts) != nil)
        }.map(\.0)
        let here = CrewRemotePlan.Here(core: connection.hello?.core.id ?? "", session: target.arguments[2])
        return (terminals, .read(roles: roles, writer: writer, crew: crew, hosts: loaded, terminals: all, here: here,
                                 machines: { try? CrewMachines.list(on: connection, timeout: 3) }))
    }

    /// Where the crew of `directory` places its `roles`, from the hosts file alone: what the roster knows before core's first list, or without one.
    func crewRosterPlaces(root directory: String, roles: [String]) async throws -> CrewRosterStar {
        try checkLocalCrewTarget()
        return try await BlockingWork.run {
            .placed(roles: roles, hosts: CrewPlanner.mainCheckout(of: directory).map { CrewHostsStore.load(path: $0 + "/.git/" + CrewHosts.file) } ?? .missing)
        }
    }

    /// Whether the crew of `directory` may give a machine access. The roster asks it for every crew, most of which have no role on a machine: for
    /// those it looks for two files of this Mac and at the terminals the app already knows, starts no process and makes no call to core. `crew` is
    /// what the roster knows it by, for a repository whose folder these files don't tell.
    func crewGivesAccess(root directory: String, crew known: String? = nil, runtimeRoot: URL = HerdrRuntimePaths.supportRoot) async throws -> Bool {
        try checkLocalCrewTarget()
        return try await BlockingWork.run { self.crewGivesAccessNow(root: directory, crew: known, runtimeRoot: runtimeRoot) }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    func crewGivesAccessNow(root directory: String, crew known: String?, runtimeRoot: URL) -> Bool {
        let checkout = CrewPlanner.mainCheckout(of: directory)
        guard let crew = checkout.map({ CrewRoot.crewID(root: $0) }) ?? known else { return false }
        return CrewRevokeWords.offers(
            hosts: checkout.map { CrewHostsStore.load(path: $0 + "/.git/" + CrewHosts.file) } ?? .missing,
            marked: cachedLiveCrewTerminals(crew: crew).contains { $0.labels[CrewRemoteHub.markLabel] != nil },
            noted: CrewHubNotes.files(in: CrewHubNotes.directory(in: runtimeRoot)).isNoted(crew),
            // Ended ones too: a machine reads a hub's record until it is removed.
            listed: {
                try? CrewPlanTerminal.known(on: self.connectedCrewSession()).contains {
                    !$0.address.contains("/") && $0.labels["crew.project"] == crew && $0.labels[CrewRemoteHub.markLabel] != nil
                }
            })
    }

    /// What a Revoke would do. `asksMachines` false says only what it ends, which this Mac's core tells at once; true adds what the crew does
    /// afterwards, and waits for the machines.
    func crewRevocation(root directory: String, space: String, asksMachines: Bool,
                        runtimeRoot: URL = HerdrRuntimePaths.supportRoot) async throws -> CrewLauncher.Revocation {
        try checkLocalCrewTarget()
        let session = target.arguments[2], notes = CrewHubNotes.files(in: CrewHubNotes.directory(in: runtimeRoot))
        // Unlimited: a machine that hangs would hold one of this Mac's places.
        return try await BlockingWork.run(limited: false) {
            let root = try CrewManifest.mainRootBlocking(of: directory)
            let (connection, isOwn) = try self.revokeConnection()
            defer { if isOwn { connection.close() } }
            guard asksMachines else {
                let (ends, says) = try CrewLauncher.revokeEnds(root: root, session: session, on: connection, host: .live, notes: notes)
                return .init(ends: ends, says: says)
            }
            return try CrewLauncher.revocation(root: root, appSpace: self.appSpaceID(of: space), session: session, on: connection, host: .live,
                                               hostsAcceptance: .files(in: CrewHostsAcceptance.directory(in: runtimeRoot)), notes: notes)
        }
    }

    /// Ends what the person confirmed (`CrewLauncher.revoke`), and starts the crew again unless they chose not to. Nothing of the layout is read
    /// before the end: it needs core's list.
    func revokeCrewAccess(root directory: String, space: String, confirmed: String, expected: [CrewLauncher.Revocation.Role]?, startsAgain: Bool,
                          crewCLI: URL = CrewRuntime.bundledCLI, runtimeRoot: URL = HerdrRuntimePaths.supportRoot, cancellation: ProcessCancellation?,
                          tools: CrewLauncher.Tools = .live, progress: @escaping @Sendable (String) -> Void) async throws -> CrewReply {
        try checkLocalCrewTarget()
        let session = target.arguments[2]
        return try await BlockingWork.run(limited: false) {
            let root = try CrewManifest.mainRootBlocking(of: directory)
            let (connection, isOwn) = try self.revokeConnection()
            defer { if isOwn { connection.close() } }
            let reply = try CrewLauncher.revoke(root: root, space: space, appSpace: self.appSpaceID(of: space), confirmed: confirmed, expected: expected,
                                                startsAgain: startsAgain, on: connection, hc: self.target.executable, session: session, crewCLI: crewCLI,
                                                runtimeRoot: runtimeRoot, cancellation: cancellation, tools: tools, reconnect: { try self.connect() },
                                                progress: progress)
            // Files the terminals it made; reconciliation does it too, when the app connects again.
            try? self.mutate { _, _ in () }
            return reply
        }
    }

    /// What the machine picker of the crew of `directory` offers. Core is asked for its machines, and no machine for anything.
    func crewPlacements(root directory: String) async throws -> CrewPlacementFacts {
        try checkLocalCrewTarget()
        return try await BlockingWork.run { try self.crewPlacementsNow(root: directory) }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    func crewPlacementsNow(root directory: String) throws -> CrewPlacementFacts {
        let connection = try connectedCrewSession()
        let root = try CrewManifest.mainRootBlocking(of: directory)
        let (manifest, _) = try CrewPlanner.load(root: root)
        let common = try CrewRoot.commonDirectory(of: root, git: CrewManifest.workspaceGit)
        return CrewPlacementFacts(hosts: CrewHostsStore.load(path: CrewBoardPath.join(common, CrewHosts.file)),
                                  machines: try? CrewMachines.list(on: connection, timeout: 3), writer: manifest.board.writer,
                                  roles: manifest.roles.map(\.name), worktreeRoles: Set(manifest.roles.filter(\.worktree).map(\.name)), session: target.arguments[2])
    }

    /// Puts `role` on a machine, or on this Mac when `place` is nil (`CrewPlacementChange.save`). `accepted` moves it although its machine did not answer.
    func placeCrewRole(_ role: String, from machine: String?, to place: CrewPlacementChange.Place?, accepted: CrewPlacementChange.Unanswered? = nil,
                       root directory: String, runtimeRoot: URL = HerdrRuntimePaths.supportRoot,
                       cancellation: ProcessCancellation? = nil) async throws -> CrewPlacementChange.Outcome {
        try checkLocalCrewTarget()
        let connection = try connectedCrewSession(), session = target.arguments[2]
        // Unlimited: it can wait long for the project's lock.
        return try await BlockingWork.run(limited: false) {
            try CrewPlacementChange.save(role, from: machine, to: place, accepted: accepted, in: directory, session: session, connection: connection,
                                         runtimeRoot: runtimeRoot, isCancelled: { cancellation?.isCancelled == true })
        }
    }

    /// `crew` without the helper, once the connection is known to be local.
    func nativeCrew(_ operation: CrewOperation, root directory: String, space: String, draft: CrewDraft?,
                    revision: String?, preview: String?, acceptedOptions: String? = nil, acceptedRemote: String? = nil,
                    freshRoles: Set<String> = [], crewCLI: URL, runtimeRoot: URL,
                    cancellation: ProcessCancellation?, runs: CrewNativeRuns) async throws -> CrewReply {
        let session = target.arguments[2]
        switch operation {
        case .inspect:
            return try await BlockingWork.run { try CrewNative.inspect(directory) }
        case .board:
            return try await BlockingWork.run { try CrewNative.board(directory) }
        case .skill, .installSkill:
            // Unlimited: installing waits for the project's lock.
            return try await BlockingWork.run(limited: false) {
                let root = try CrewManifest.mainRootBlocking(of: directory)
                let skill = try CrewNativeSkill.manage(root: root, install: operation == .installSkill,
                                                       expected: revision, cancellation: cancellation)
                return .native(root: root, skill: skill)
            }
        case .save:
            let connection = try connectedCrewSession()
            guard let draft else { throw WorkspaceFileError.message("Missing role definitions") }
            let saved = try await CrewManifestStore.save(
                draft, in: directory, revision: revision, session: session,
                terminals: { try connection.call("terminal.list", [:], as: CoreTerminalRows<CoreTerminal>.self).terminals },
                remote: { .asking(connection) }, board: CrewNative.boardCheck)
            var reply = CrewReply.native(root: saved.root, manifest: saved.manifest, exists: true, revision: saved.revision,
                                         sibling: saved.sibling)
            reply.warnings = saved.warnings
            return reply
        case .plan:
            let connection = try connectedCrewSession()
            let appSpace = appSpaceID(of: space)
            return try await BlockingWork.run {
                let root = try CrewManifest.mainRootBlocking(of: directory)
                var reply = try runs.plan(root, space, appSpace, freshRoles, session, connection)
                // Whether this Mac already holds a confirmation of exactly these options.
                if var claude = reply.claude {
                    claude.accepted = CrewClaudeAcceptance.files(in: CrewClaudeAcceptance.directory(in: runtimeRoot))
                        .accepted(reply.crew) == claude.fingerprint
                    reply.claude = claude
                }
                // What is wrong with `claude` is shown with the plan but is no part of its token, which the
                // planner made: a start never reads it, so it cannot disagree with its preview.
                let available = runs.availability(CrewClaudeAvailability.requiredFlags(root: root))
                reply.warnings += CrewClaudeAvailability.warnings(available)
                return reply
            }
        case .start:
            // Unlimited: starting can wait long for the project's lock.
            return try await BlockingWork.run(limited: false) {
                let connection = try self.connectedCrewSession()
                let manifest = try CrewNative.inspect(directory)
                guard manifest.supported else {
                    throw WorkspaceFileError.message("Crew requires Claude roles and JSON memory.")
                }
                // Sensitive Claude options start only once the person confirmed them. The launcher checks
                // again under the project's lock and keeps the confirmation; this refuses first, before
                // the crew is claimed for the Space.
                let (loaded, _) = try CrewPlanner.load(root: manifest.root)
                try CrewClaudeAcceptance.files(in: CrewClaudeAcceptance.directory(in: runtimeRoot)).readOnly.authorize(
                    try CrewClaudeOptions.load(root: manifest.root, manifest: loaded, autoMode: CrewClaudeAvailability.autoMode()), crew: manifest.crew,
                    root: manifest.root, confirmed: acceptedOptions, preview: preview)
                let run = CrewNativeRuns.Start(
                    root: manifest.root, space: space, appSpace: self.appSpaceID(of: space), preview: preview,
                    revision: revision, acceptedOptions: acceptedOptions, acceptedRemote: acceptedRemote, freshRoles: freshRoles,
                    hc: self.target.executable, session: session,
                    crewCLI: crewCLI, runtimeRoot: runtimeRoot)
                return try self.startClaimedCrew(manifest.crew, in: space, cancellation: cancellation) {
                    try runs.start(run, connection, cancellation)
                }
            }
        }
    }
}
