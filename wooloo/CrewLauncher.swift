import Foundation

/// Starts a crew natively: the worktrees, the prompts, a kept terminal for each role, the agent's
/// launch line and the wait for its first status, and the record of its conversation. It does what
/// `herdr-crew`'s `wooloo-v1 start` does on herdr-core (`herdr::execute` over `hc`), and what
/// 0.17.0's `up` adds: a role whose conversation was recorded resumes it.
///
/// It runs inside `BlockingWork`, after the caller has claimed the crew for its Space, holding the
/// project's lock for the whole start so that the CLI, the helper and a second start wait.
enum CrewLauncher {
    /// Why a start stopped, in words for the Crew tab. After the first change it also says which
    /// roles are up, since a retry starts only the rest.
    struct Failure: LocalizedError, Equatable, Sendable {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// How long each wait lasts: the helper's, and shorter ones for tests.
    struct Timing: Sendable {
        /// A new terminal's shell may still be reading its startup files.
        var shellWait: TimeInterval = 30
        /// The agent's first status report.
        var readyWait: TimeInterval = 60
        /// How long a typed command may leave the shell in front before the agent counts as gone.
        var exitGrace: TimeInterval = 5
        var poll: TimeInterval = 0.25
        var lockWait: TimeInterval = CrewProjectLock.wait
        /// `git fetch` of a worktree's base, which falls back to the local ref when it fails.
        var fetch: TimeInterval = 60
        var worktree: TimeInterval = 300
        /// A restart's `/exit`: how long core may hold it (a person's draft) before it is cancelled, and how long the
        /// cancel is given (`CrewMessaging`'s numbers for a send); and how long the shell may take to come back.
        var restartSend: TimeInterval = CrewMessaging.draftBudget
        var restartCancel: TimeInterval = CrewMessaging.cancelGrace
        var exitWait: TimeInterval = CrewRestart.exitWait
        /// How long a Revoke waits for another command before it looks, without the project's lock, for what else gives access.
        var revokeWait: TimeInterval = 5
        /// How long it waits for what core says of a confirmed hub before it ends it by its address alone, and for core's answer to the end.
        var revokeLook: TimeInterval = 1
        var revokeKill: TimeInterval = 3
        /// How long a start that failed waits for a machine to say whether its role is up, which must not hold back what failed.
        var machineRead: TimeInterval = 2
    }

    /// What Claude's storage says of a conversation.
    enum SavedConversation: Equatable, Sendable {
        /// In this folder of `projects`.
        case saved(folder: String)
        case notFound
        /// There is no `projects`: Claude saved nothing here yet.
        case noProjects
        /// `projects`, or a folder of it, can't be read.
        case unreadable
    }

    /// Claude keeps each conversation at `projects/<folder>/<id>.jsonl` of its configuration directory, from its first
    /// turn on. Every folder is looked in: one saved from another folder exists all the same.
    static func savedConversation(_ id: String, configuration: String? = nil) -> SavedConversation {
        let projects = claudeDirectory(configuration) + "/projects"
        let folders: [String]
        do { folders = try FileManager.default.contentsOfDirectory(atPath: projects) } catch {
            return (error as? CocoaError)?.code == .fileReadNoSuchFile ? .noProjects : .unreadable
        }
        var unreadable = false
        for folder in folders {
            var status = stat()
            if stat("\(projects)/\(folder)/\(id).jsonl", &status) == 0 { return .saved(folder: "\(projects)/\(folder)") }
            if errno != ENOENT, errno != ENOTDIR { unreadable = true }
        }
        return unreadable ? .unreadable : .notFound
    }

    /// Whether it is saved, for a restart: true whenever that can't be told, no `projects` included, so that it is never
    /// taken for "nothing there".
    static func conversationSaved(_ id: String, configuration: String? = nil) -> Bool {
        savedConversation(id, configuration: configuration) != .notFound
    }

    /// Whether a `claude` that runs the conversation `id` now keeps its records in this configuration directory: it
    /// writes `sessions/<pid>.json` there from its start, before any turn, and removes it on exit. A role's shell may
    /// set a `CLAUDE_CONFIG_DIR` the app does not have; then nothing is found, and `conversationSaved` says nothing
    /// about that role (#576).
    ///
    /// `front` is the pid of the program in front in the role's terminal. A record that a `claude` left behind may name a
    /// pid that another program has now, so only one of `front`'s process group counts: the group holds the `claude` that
    /// a launcher script started, too.
    static func conversationRuns(_ id: String, front: UInt64?, configuration: String? = nil) -> Bool {
        struct Record: Decodable { let sessionId: String; let pid: pid_t }
        guard let front = front.flatMap(pid_t.init(exactly:)), front > 0 else { return false }
        let group = getpgid(front)
        guard group > 0 else { return false }
        let sessions = claudeDirectory(configuration) + "/sessions"
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: sessions) else { return false }
        return files.contains { file in
            guard file.hasSuffix(".json"), let data = FileManager.default.contents(atPath: "\(sessions)/\(file)"),
                  let record = try? JSONDecoder().decode(Record.self, from: data), record.sessionId == id, record.pid > 0
            else { return false }
            return getpgid(record.pid) == group
        }
    }

    private static func claudeDirectory(_ configuration: String?) -> String {
        configuration ?? ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? NSHomeDirectory() + "/.claude"
    }

    /// What the machine provides, replaceable in tests.
    struct Tools: Sendable {
        var host: CrewBoardHost
        /// Runs Git without a terminal to ask for credentials, giving up after the time limit or when the
        /// start is cancelled.
        var git: @Sendable (_ directory: String, _ arguments: [String], _ timeout: TimeInterval,
                            _ cancellation: ProcessCancellation?) throws -> String
        var timing = Timing()
        /// The login shell a role's terminal runs.
        var shell: @Sendable () -> String
        var uuid: @Sendable () -> String = { UUID().uuidString.lowercased() }
        var hex: @Sendable (_ bytes: Int) -> String = { count in
            var generator = SystemRandomNumberGenerator()
            return (0..<count).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
        }
        /// RFC 3339 in the local zone, as the board stamps its updates.
        var now: @Sendable () -> String = { CrewLauncher.rfc3339(Date()) }
        var sleep: @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
        var clock: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        /// The version of the `claude` a launch runs, noted on its terminal (`crew.claude_version`); nil notes nothing.
        var claudeVersion: @Sendable () -> String? = { nil }
        /// Whether Claude saved the conversation with this id (it does at its first turn). True when that can't be told.
        var conversationSaved: @Sendable (_ id: String) -> Bool = { CrewLauncher.conversationSaved($0) }
        /// The same for Bring Up, which tells the cases apart.
        var savedConversation: @Sendable (_ id: String) -> SavedConversation = { CrewLauncher.savedConversation($0) }
        /// Whether the program in front in the role's terminal is a `claude` that runs this conversation and is seen where
        /// `conversationSaved` looks.
        var conversationRuns: @Sendable (_ id: String, _ front: UInt64?) -> Bool = { CrewLauncher.conversationRuns($0, front: $1) }
    }

    /// Runs `body`, giving any error from the crew's own helpers the words the Crew tab shows.
    static func words<Value>(_ body: () throws -> Value) throws -> Value {
        do { return try body() } catch let failure as CrewBoardReader.Failure { throw Failure(failure.message) }
    }

    /// Starts the crew of the project at `root`, the main checkout, in the Space `space` of the core
    /// that `connection` talks to. `hc` and `session` name that core for the terminals' environment;
    /// `crewCLI` is the `wooloo-crew` of this app, which is installed by digest under `runtimeRoot` for
    /// the prompts to run. `preview` is the token of the plan the person confirmed: a start whose plan
    /// has changed since is refused. `revision` is the manifest revision the caller read, kept for the
    /// shape of the call.
    ///
    /// `freshRoles` are the roles the person chose to start a new conversation for, over resuming the recorded
    /// one: the plan is made with them, so `preview` must be the token of a plan made with the same roles.
    ///
    /// The Claude options of `.herdr/wooloo-crew.toml` start only as the person confirmed them:
    /// `acceptedOptions` is the fingerprint they confirmed, and a start with options needs `preview`.
    /// The check is made here, under the project's lock, against the options the plan was made from,
    /// so that no caller can start a crew without it.
    ///
    /// The reply has the shape of the helper's: what was done to each role, the live terminals, the
    /// warnings the start gave. When a step fails the error says what failed and which roles are up;
    /// starting again does the rest.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func start(root: String, space: String, appSpace: String?, preview: String?, revision: String?,
                      acceptedOptions: String? = nil, acceptedRemote: String? = nil, freshRoles: Set<String> = [],
                      on connection: CoreConnection, hc: String, session: String,
                      crewCLI: URL, runtimeRoot: URL = HerdrRuntimePaths.supportRoot,
                      cancellation: ProcessCancellation?) throws -> CrewReply {
        try start(root: root, space: space, appSpace: appSpace, preview: preview, revision: revision,
                  acceptedOptions: acceptedOptions, acceptedRemote: acceptedRemote, freshRoles: freshRoles, on: connection, hc: hc,
                  session: session, crewCLI: crewCLI, runtimeRoot: runtimeRoot, cancellation: cancellation, tools: .live)
    }

    /// `afterRevoke` stands for the token in the start that a Revoke makes: it sees what the plan is made from, and the plan, and refuses by throwing.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func start(root: String, space: String, appSpace: String?, preview token: String?, revision: String?,
                      acceptedOptions: String? = nil, acceptedRemote: String? = nil, freshRoles: Set<String> = [],
                      on connection: CoreConnection, hc: String, session: String,
                      crewCLI: URL, runtimeRoot: URL, cancellation: ProcessCancellation?, tools: Tools,
                      acceptance: CrewClaudeAcceptance? = nil, hostsAcceptance: CrewHostsAcceptance? = nil,
                      afterRevoke: ((_ manifest: String, _ hosts: CrewHosts, _ plan: CrewPlan) throws -> Void)? = nil) throws -> CrewReply {
        func checkCancelled() throws { if cancellation?.isCancelled == true { throw CancellationError() } }
        try checkCancelled()
        let commonDirectory = try words { try CrewRoot.commonDirectory(of: root, git: tools.host.git) }
        // Held until the start is over: one command at a time changes a project.
        let lock = try CrewProjectLock(commonDirectory: commonDirectory, wait: tools.timing.lockWait,
                                       isCancelled: { cancellation?.isCancelled == true })
        defer { lock.release() }

        let (manifest, text) = try CrewPlanner.load(root: root)
        guard manifest.isEditable else { throw Failure(CrewPlanner.unsupported) }
        let crew = CrewPlanner.crewID(root: root)
        // A crew whose hosts file places no role on a machine reads, asks and starts exactly as it did.
        // One that cannot be read stops it: a role of a machine would start here under the conversation that runs there.
        let hosts = try CrewHostsStore.readable(root: root, host: tools.host)
        let machines = Set(hosts.machines.keys)
        let remoteAcceptance = hostsAcceptance ?? .files(in: CrewHostsAcceptance.directory(in: runtimeRoot))
        let terminals = try CrewPlanTerminal.read(on: connection, crew: crew, machines: machines)
        let seen = CrewPlanner.withFinished(terminals, hosts: hosts, crew: crew, on: connection)
        let unreached = Set(terminals.filter(\.unread).compactMap { CrewPlanner.machine(of: $0.address) })
        // What another core or session launched on a machine is not this crew's: only what the plan is told of machines includes it.
        let here = CrewRemotePlan.Here(core: connection.hello?.core.id ?? "", session: session)
        let ours = CrewPlanner.fromHere(terminals, hosts: hosts, here: here)
        // The options the plan is made from are the ones checked and started.
        var claude = CrewClaudeOptions.none
        var remoteInput: CrewRemotePlan.Input?
        let preview = try words {
            try CrewPlanner.preview(manifest, manifestText: text, terminals: ours, appSpace: appSpace, hosts: hosts) {
                var environment = try CrewPlanInputs.environment(for: manifest, host: tools.host, freshRoles: freshRoles)
                claude = environment.claude
                environment.remote = CrewRemoteFacts.input(hosts: hosts, crew: crew, here: here, on: connection, unreachable: unreached,
                                                           terminals: seen, acceptance: remoteAcceptance)
                remoteInput = environment.remote
                return environment
            }
        }
        try afterRevoke?(text, hosts, preview.plan)
        let token = afterRevoke == nil ? token : preview.token
        try CrewPlanner.validate(token: token, against: preview.token)
        try (acceptance ?? .files(in: CrewClaudeAcceptance.directory(in: runtimeRoot)))
            .authorize(claude, crew: crew, root: root, confirmed: acceptedOptions, preview: token)
        // A role on a machine starts only once the person accepted what that gives the machine (`CrewHostsConsent`).
        if !preview.consents.isEmpty {
            guard acceptedRemote == CrewPlanner.consentDigest(preview.consents) else {
                let names = preview.consents.map(\.machine).joined(separator: ", ")
                throw Failure("Running a role on \(names) needs your confirmation first. Preview the crew again and confirm it.")
            }
            do { try remoteAcceptance.record(crew, preview.consents.map(CrewHostsConsent.accepting)) } catch {
                throw Failure(error.localizedDescription)
            }
        }

        let own = CrewPlanner.crewTerminals(ours, crew: crew, hosts: hosts)
        let before = CrewPlanner.state(space: CrewPlanner.placement(own, wanted: appSpace, project: crew), terminals: own)
        // Where the plan's roles go: the crew's Space, else where a new crew belongs.
        let place = before.workspace?.id ?? CrewPlanner.placement([], wanted: appSpace, project: crew)
        // New roles join the wooloo Space the crew's oldest terminal is in, as they join its Space.
        let run = Run(manifest: manifest, root: root, crew: crew, place: place,
                      space: CrewPlanner.woolooSpace(own, wanted: space), connection: connection, hc: hc, session: session, tools: tools,
                      commonDirectory: commonDirectory, cancellation: cancellation)
        run.followsRevoke = afterRevoke != nil
        let notes = CrewHubNotes.files(in: CrewHubNotes.directory(in: runtimeRoot)), core = here.core
        run.noteHub = { try notes.record($0, crew, core) }
        if let remoteInput {
            let roles = manifest.roles.map { CrewRemotePlan.Role(name: $0.name, worktree: $0.worktree) }
            let hub = CrewRemotePlan.hubRole(hosts: hosts, writer: manifest.board.writer, roles: roles)
            run.remote = CrewLauncher.Run.Remote(
                hosts: hosts,
                server: here.core,
                cores: Dictionary(uniqueKeysWithValues: hosts.machines.keys.compactMap { machine in
                    remoteInput.facts.machines?.first { $0.name == machine }?.id.map { (machine, $0) }
                }),
                resolved: remoteInput.facts.probes.compactMapValues { probed in
                    if case .answered(let probe) = probed { return probe.physicalRoot } else { return nil }
                },
                hub: hub,
                hubAddress: own.first { $0.label("crew.tab") == hub && !$0.address.contains("/") }?.address,
                known: own.map(\.address).filter { $0.contains("/") },
                untold: Set(hosts.machines.compactMap { machine, placement in
                    // A machine whose terminals the core lists has answered, and what another session launched is not this crew's to tell of.
                    guard remoteInput.facts.presence[machine] != .absent, placement.session ?? session == session,
                          !terminals.contains(where: { $0.state == "live" && CrewPlanner.machine(of: $0.address) == machine }) else { return nil }
                    return placement.role
                }))
        }
        try run.preflight(preview.plan)
        // The prompts tell the roles which `wooloo-crew` to run: the copy kept by digest, which
        // outlives this app's location.
        let launcher = try installCLI(crewCLI, runtimeRoot: runtimeRoot)
        run.launcher = launcher.path
        run.skillInstalled = CrewPlanInputs.skillInstalled(root: root, host: tools.host)
        run.claude = claude

        do {
            try run.execute(preview.plan)
        } catch is CancellationError {
            // A machine may have been given access to a lead that was not resumed yet, which no cancel takes back.
            guard !run.remote.granted.isEmpty || !run.remote.mayHaveAccess.isEmpty,
                  let exposed = run.exposedHub(run.remote.hub, in: try? CrewPlanTerminal.read(on: connection, crew: crew)) else { throw CancellationError() }
            throw Failure("the start was cancelled. \(exposed)")
        } catch {
            throw Failure(run.failureMessage(error, terminals: { try CrewPlanTerminal.read(on: connection, crew: crew) }))
        }

        let observed = try CrewPlanTerminal.read(on: connection, crew: crew, machines: machines)
        let state = CrewPlanner.state(space: run.place, terminals: CrewPlanner.crewTerminals(
            CrewPlanner.fromHere(observed, hosts: hosts, here: here), crew: crew, hosts: hosts))
        try words { try CrewPlanner.validateInstances(state) }
        // What runs is kept too, so that closing a tab the helper started later gives a resume.
        run.rememberRunning(CrewPlanner.crewTerminals(observed, crew: crew))
        // What the start said, in plan order, then the names in use that the preview warned of.
        let nameWarnings = Array(preview.warnings.dropFirst(preview.plan.warnings.count))
        return try CrewPlanner.reply(manifest, revision: CrewManifestStore.revision(of: text, root: root), actions: preview.actions,
                                     steps: preview.steps, warnings: run.warnings + nameWarnings,
                                     instances: CrewPlanner.instances(of: state), preview: nil)
    }

    /// `wooloo-crew`, copied under `runtimeRoot` by digest (the prompts of a crew cite it, and a role
    /// may run long after this app was updated).
    static func installCLI(_ bundled: URL, runtimeRoot: URL) throws -> URL {
        guard FileManager.default.isExecutableFile(atPath: bundled.path) else {
            throw Failure("wooloo-crew is missing from this copy of wooloo (\(bundled.path)).")
        }
        do {
            return try CrewRuntime.executable(from: bundled, in: runtimeRoot, name: "wooloo-crew")
        } catch {
            throw Failure("could not install wooloo-crew: \(error.localizedDescription)")
        }
    }

    /// `now_rfc3339`: `%Y-%m-%dT%H:%M:%S%:z` in the system's zone.
    static func rfc3339(_ date: Date) -> String {
        var time = time_t(date.timeIntervalSince1970)
        var parts = tm()
        localtime_r(&time, &parts)
        var buffer = [CChar](repeating: 0, count: 32)
        strftime(&buffer, buffer.count, "%Y-%m-%dT%H:%M:%S", &parts)
        let offset = Int(parts.tm_gmtoff)
        let magnitude = abs(offset)
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) + (offset < 0 ? "-" : "+") + two(magnitude / 3600) + ":" + two(magnitude % 3600 / 60)
    }
}

extension CrewLauncher.Tools {
    /// The app's: its Git, its path checks, the user's shell.
    static var live: CrewLauncher.Tools {
        CrewLauncher.Tools(
            host: .live,
            git: { directory, arguments, timeout, cancellation in
                let location = WorkspaceFileLocation(machine: nil, session: "", workspaceID: "", workspaceLabel: "", root: directory)
                do {
                    let output = String(decoding: try WorkspaceFiles.git(location, arguments, limit: 1 << 20, timeout: timeout,
                                                                     cancellation: cancellation),
                                        as: UTF8.self)
                    return output.hasSuffix("\n") ? String(output.dropLast()) : output
                } catch {
                    throw CrewLauncher.Failure("git \(arguments.joined(separator: " ")) failed: \(error.localizedDescription)")
                }
            },
            shell: {
                let environment = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil }
                let login = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) }
                return environment ?? login ?? "/bin/sh"
            },
            claudeVersion: { CrewClaudeAvailability.probeVersion()?.description })
    }
}
