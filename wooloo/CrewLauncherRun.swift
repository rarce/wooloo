import Foundation

extension CrewLauncher {
    /// One start: the plan it carries out, where, and what it said on the way.
    final class Run {
        let manifest: CrewManifest
        let root: String
        let crew: String
        /// The Space the new terminals go to.
        let place: String
        /// The wooloo Space the crew was claimed for.
        let space: String
        let connection: CoreConnection
        let hc: String
        let session: String
        let tools: Tools
        let commonDirectory: String
        let cancellation: ProcessCancellation?
        /// The installed `wooloo-crew`, set before the steps run.
        var launcher = ""
        var skillInstalled = false
        /// The Claude options the plan was made from, which each role's line must still match.
        var claude = CrewClaudeOptions.none
        /// The roles that run on another machine, as this start launches them (`CrewLauncherRun` end of file).
        var remote = Remote()
        /// What the start said, in the order it said it: the plan's warnings and the ones met on the way.
        private(set) var warnings: [String] = []
        /// The terminal of each tab the plan has created.
        private var panes: [String: String] = [:]
        /// The roles whose conversation is named after the role alone, as the plan decided.
        private var readable: Set<String> = []
        /// The pid of the last agent a launch saw in front, and the version of `claude` read for this run's launches.
        private var launchedPid: Int64?
        private var launchVersion: String??
        /// A restart resumes without a fallback: it never starts a new conversation (`restartAgent`).
        var restarting = false
        /// The role is the hub of roles on machines, or one of them: it is not exited while a Revoke runs.
        var restartsStar = false
        /// Before the `/exit`, the role's `claude` was seen in the configuration directory that wooloo reads.
        var readsItsConversations = false
        /// The start that a Revoke makes once it is over.
        var followsRevoke = false
        /// Keeps the address of a hub that gives access, for a Revoke that can't read core's list (`CrewHubNotes`).
        var noteHub: (CrewHubNotes.Note) throws -> Void = { _ in }

        init(manifest: CrewManifest, root: String, crew: String, place: String, space: String, connection: CoreConnection,
             hc: String, session: String, tools: Tools, commonDirectory: String, cancellation: ProcessCancellation?) {
            self.manifest = manifest
            self.root = root
            self.crew = crew
            self.place = place
            self.space = space
            self.connection = connection
            self.hc = hc
            self.session = session
            self.tools = tools
            self.commonDirectory = commonDirectory
            self.cancellation = cancellation
        }

        // MARK: Checks before anything changes

        /// Every wait of a start asks this. One of a crew with a role on a machine also ends when a Revoke runs, which ends the hub under it.
        func checkCancelled() throws {
            if cancellation?.isCancelled == true { throw CancellationError() }
            try checkNoRevoke()
        }

        /// `herdr::execute`'s first loop: every file a start writes and every worktree it makes is
        /// checked before the first change, so a refusal leaves nothing half done.
        func preflight(_ plan: CrewPlan) throws {
            for step in plan.steps {
                switch step {
                case .writePrompt(let name, _) where isRemote(name): break
                case .writePrompt(_, let path), .writeSchema(let path), .seedStatus(let path):
                    _ = try validate(path, .file)
                case .createWorktree(_, let path, let remote, let branch):
                    _ = try validate(path, .directory)
                    do { try validateBase(remote: remote, branch: branch) } catch {
                        throw Failure("worktrees.base \"\(remote)/\(branch)\": \(Self.describe(error))")
                    }
                case .createTab(_, let label, let cwd):
                    if manifest.sessionRole(label)?.worktree == true {
                        _ = try validate(cwd, .directory)
                        if FileManager.default.fileExists(atPath: cwd) { try validateWorktree(cwd) }
                    }
                case .createRemoteTab, .dropRemoteTab, .startAgent, .resumeAgent, .warn: break
                }
            }
        }

        private func relative(_ path: String) -> String {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
        }

        private func validate(_ path: String, _ kind: CrewBoardHost.PathKind) throws -> String {
            switch tools.host.validate(root, relative(path), kind) {
            case .success(let canonical): return canonical
            case .failure(let failure): throw Failure(failure.message)
            }
        }

        private func validateWorktree(_ path: String) throws {
            try CrewLauncher.words { try CrewPlanInputs.validateWorktree(root, relative(path), host: tools.host) }
        }

        /// `git::validate_base`, offline: a configured remote and a branch name Git accepts.
        private func validateBase(remote: String, branch: String) throws {
            if remote.isEmpty || branch.isEmpty { throw Failure("use a configured remote and branch, such as origin/main") }
            if remote.hasPrefix("-") || branch.hasPrefix("-") { throw Failure("remote and branch names cannot start with -") }
            let remotes = try CrewLauncher.words { try tools.host.git(root, ["remote"]) }
            guard remotes.split(separator: "\n", omittingEmptySubsequences: false).contains(where: { $0 == remote }) else {
                throw Failure("remote \"\(remote)\" is not configured in this repository")
            }
            do { _ = try tools.host.git(root, ["check-ref-format", "refs/heads/\(branch)"]) } catch {
                throw Failure("\"\(branch)\" is not a valid Git branch name")
            }
        }

        // MARK: Steps

        func execute(_ plan: CrewPlan) throws {
            readable = plan.readableNames
            // Every role this plan starts where a machine takes part, before the first change: those that get a tab, and those of a machine that are resumed in theirs.
            remote.toPlace = placedRoles(in: plan)
            try checkPlacements(of: remote.toPlace + plan.steps.compactMap { step in
                switch step {
                case .startAgent(_, let name, .existing, _, _), .resumeAgent(_, let name, .existing, _, _): isRemote(name) ? name : nil
                default: nil
                }
            })
            // The roles whose conversation was not to be started a second time: they hold up nobody else, and are told at the end.
            var refused: [String] = []
            do { try carryOut(plan, refused: &refused) } catch let error where !refused.isEmpty && !(error is CancellationError) {
                throw failure(refused + [Self.describe(error)])
            }
            if !refused.isEmpty { throw failure(refused) }
        }

        /// The start's failure when it went on after leaving a role stopped. A failed start has no reply to carry its warnings, and
        /// these are about roles that did start: one may have a new conversation, or wait for an answer.
        private func failure(_ said: [String]) -> Failure {
            func sentences(_ texts: [String]) -> String {
                texts.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
            }
            var told = Set(said)
            let others = warnings.filter { told.insert($0).inserted }
            return Failure(sentences(said) + (others.isEmpty ? "" : " Also, from the rest of the start: " + sentences(others)))
        }

        private func carryOut(_ plan: CrewPlan, refused: inout [String]) throws {
            for (index, step) in plan.steps.enumerated() {
                try checkCancelled()
                if skips(step) { continue }
                switch step {
                case .warn(let message): if !plan.untilStarted.contains(message) { warnings.append(message) }
                case .dropRemoteTab(let replacement): try dropRemoteTab(replacement)
                case .createWorktree(_, let path, let remote, let branch): try createWorktree(path, remote: remote, branch: branch)
                case .createTab(let workspace, let label, let cwd):
                    if manifest.sessionRole(label)?.worktree == true { try validateWorktree(cwd) }
                    // A worktree takes minutes, and a hub made for a role that moved would be left at its shell.
                    try checkPlacements(of: remote.toPlace)
                    panes[label] = try createTerminal(in: workspace, label: label, cwd: cwd)
                    remote.toPlace.removeAll { $0 == label }
                    // A hub made because the old one ended without being closed leaves its record, which may still hold a machine's
                    // access: the finished ones of the hub go (`CrewRemoteHub.sweep`).
                    if remote.hub == label, !remote.hosts.isEmpty {
                        let failed = CrewLauncher.sweepHubRecords(crew: crew, hubRole: label, on: connection, sleep: tools.sleep, poll: tools.timing.poll)
                        if !failed.isEmpty {
                            addWarning("could not remove \(failed.joined(separator: ", ")): a machine may still read it until it is removed")
                        }
                    }
                case .createRemoteTab(let machine, let workspace, let label, let cwd):
                    try checkPlacements(of: remote.toPlace)
                    panes[label] = try createRemoteTerminal(on: machine, in: workspace, label: label, cwd: cwd)
                    remote.toPlace.removeAll { $0 == label }
                case .writePrompt(let name, let path):
                    if isRemote(name) {
                        try writeRemote(try remotePrompt(for: name, pane: try address(of: Self.pane(of: name, in: plan))), to: path, role: name)
                    } else {
                        // The hub of a crew with roles on machines says where they run (the other prompts are as they were).
                        let placed = name == remote.hub
                            ? manifest.roles.compactMap { role in remote.hosts.machine(of: role.name).map { (role.name, $0) } } : []
                        try write(path, CrewLauncherPrompt.render(manifest, name: name, launcher: launcher, skillInstalled: skillInstalled,
                                                                  readable: readable, remoteRoles: placed))
                    }
                case .startAgent(let args, let name, let pane, let prompt, let message):
                    try typing(to: name, in: pane) { try startAgent(name: name, pane: $0, prompt: prompt, args: args, message: message) }
                case .resumeAgent(let args, let name, let pane, let prompt, let session):
                    if restarting {
                        try restartAgent(name: name, pane: try address(of: pane), prompt: prompt, args: args, session: session)
                    } else {
                        do {
                            try typing(to: name, in: pane) { try resumeAgent(name: name, pane: $0, prompt: prompt, args: args, session: session) }
                        } catch let refusal as SecondConversation {
                            refused.append(refusal.message)
                            if name == remote.hub { refused += abandonRemoteRoles(in: plan.steps[(index + 1)...], hub: name) }
                        }
                    }
                case .writeSchema(let path): try write(path, CrewBoardSchema.generate(CrewBoardSchema.Input(manifest)))
                case .seedStatus(let path): try write(path, CrewBoardSchema.seed(writer: manifest.board.writer, now: tools.now()))
                }
            }
        }

        /// Gives up the roles on machines that `steps` would still start: the `hub` they call back is stopped. What is said of each.
        private func abandonRemoteRoles(in steps: ArraySlice<CrewPlanStep>, hub: String) -> [String] {
            steps.compactMap { step in
                switch step {
                case .startAgent(_, let name, _, _, _), .resumeAgent(_, let name, _, _, _):
                    guard let machine = remote.hosts.machine(of: name) else { return nil }
                    remote.abandoned.insert(name)
                    remote.toPlace.removeAll { $0 == name }
                    return "\(name) was not started on \(machine), because it calls back \(hub)."
                default: return nil
                }
            }
        }

        /// Types to `name` in `pane`. One on a machine that was there may be getting a message, whose send let the project's lock go: the role is then
        /// left alone (`CrewSendLock`). Nobody waits for a role's lock while holding the project's.
        private func typing(to name: String, in pane: CrewPlanPane, _ body: (String) throws -> Void) throws {
            let address = try address(of: pane)
            guard case .existing = pane, isRemote(name) else { return try body(address) }
            guard let lock = sendLock(of: name) else { return }
            defer { lock.release() }
            try body(address)
        }

        /// The lock of the messages to `role`, without waiting. Nil gives the role up: a message is on its way, or nothing says whether one is.
        fileprivate func sendLock(of role: String) -> CrewSendLock? {
            let why: String
            do { return try CrewSendLock(commonDirectory: commonDirectory, role: role, wait: 0) } catch CrewSaveError.busy {
                why = "a message to it is still being sent"
            } catch { why = "whether a message to it is being sent is not known (\(Self.describe(error)))" }
            remote.abandoned.insert(role)
            remote.toPlace.removeAll { $0 == role }
            warnings.append("\(role): left alone: \(why); press Bring Up again later")
            return nil
        }

        /// The terminal in which the plan starts or resumes `name`: the one made for it, or the one it already has.
        private static func pane(of name: String, in plan: CrewPlan) -> CrewPlanPane {
            for step in plan.steps {
                switch step {
                case .startAgent(_, name, let pane, _, _), .resumeAgent(_, name, let pane, _, _): return pane
                default: continue
                }
            }
            return .ofTab(name)
        }

        private func address(of pane: CrewPlanPane) throws -> String {
            switch pane {
            case .existing(let address): return address
            case .ofTab(let label):
                guard let address = panes[label] else { throw Failure("no pane for \"\(label)\"") }
                return address
            }
        }

        private func createWorktree(_ path: String, remote: String, branch: String) throws {
            _ = try validate(path, .directory)
            // Offline, the local ref of the remote's branch is what the worktree starts from.
            do { _ = try tools.git(root, ["fetch", "--quiet", remote, branch], tools.timing.fetch, cancellation) } catch {
                // A cancelled fetch is not an offline one.
                try checkCancelled()
                warnings.append("could not fetch \(remote)/\(branch); using the local ref (\(Self.describe(error)))")
            }
            try checkCancelled()
            do {
                _ = try tools.git(root, ["worktree", "add", "--quiet", "--detach", path, "\(remote)/\(branch)"],
                                  tools.timing.worktree, cancellation)
            } catch {
                // A cancelled add is a cancellation, not a failed worktree.
                try checkCancelled()
                throw error
            }
            try validateWorktree(path)
        }

        /// Replaces a generated file without following links, or creates it, whatever it holds (a
        /// corrupted prompt must not block a start).
        private func write(_ path: String, _ text: String) throws {
            try CrewManifestStore.overwrite(relative(path), root: root, with: text)
        }

        // MARK: Terminals

        /// A kept login shell in a new tab of `workspace` (`hc::new_tab`): labelled for the crew and the
        /// Space, started through `env` so that the role's `wooloo-crew` finds this core.
        private func createTerminal(in workspace: String, label: String, cwd: String) throws -> String {
            let instance = tools.hex(8)
            let labels = terminalLabels(in: workspace, label: label, instance: instance)
            let argv = shellArgv(instance: instance)
            do {
                return try connection.call("terminal.run", ["argv": argv, "cwd": cwd, "labels": labels,
                                                            "no_parent": true, "no_notify": true, "keep": true],
                                           as: CoreTerminal.self).address
            } catch {
                throw Failure("could not create tab \"\(label)\": \(Self.describe(error))")
            }
        }

        /// The program of a role's terminal on this core: a login shell with the variables the role's `wooloo-crew` reads.
        private func shellArgv(instance: String) -> [String] {
            ["/usr/bin/env", "-u", "HC_SOCKET", "CREW_HC_BIN=\(hc)", "HC_SESSION=\(session)",
             "WOOLOO_CREW_INSTANCE=\(instance)", "CREW_HOST=herdr-core", tools.shell(), "-l"]
        }

        /// On a role's terminal: the pid of its shell once that shell was put back (`restoringShell`). `exec` keeps the pid, and so does a
        /// startup file that ends in another `exec`. A shell that core starts later has another one, except by chance (`restoreShell`).
        static let shellLabel = "crew.shell"

        /// The line that makes the shell of a role's terminal the one it was created with, nil when core never replaced that one (#520).
        ///
        /// Core starts a kept terminal again, after `hc server stop` and start or a lost holder, at the same address and with its labels, but with
        /// a plain shell of its own: the variables that the creating `env` set are gone, so the role's `wooloo-crew` refuses to send,
        /// and on Linux it is no login shell, so `claude` may not be in its `PATH`. The terminal's record tells: its `argv` is then that shell's.
        /// The command is the one of a new terminal, with nothing added: a shell may refuse more (tcsh takes `-l` only alone), and one that refuses
        /// its options closes the terminal. The instance is the terminal's `crew.core` label; one without it was never bound, and stays as it is
        /// (`CrewPlanner.warnUnbound`).
        private func restoringShell(of name: String, _ facts: Facts) -> String? {
            guard let instance = facts.labels["crew.core"], !instance.isEmpty, let created = facts.argv, !created.isEmpty,
                  !created.contains("WOOLOO_CREW_INSTANCE=\(instance)") else { return nil }
            let argv = isRemote(name) ? CrewRemoteLaunch.argv(instance: instance) : shellArgv(instance: instance)
            return (["exec"] + argv).map(CrewPlanner.shellWord).joined(separator: " ")
        }

        private static func isRestored(_ facts: Facts) -> Bool {
            facts.pid.map { facts.labels[shellLabel] == String($0) } ?? false
        }

        /// The line whose effect tells that the shell was put back: read by the shell in front, it labels the terminal with that shell's pid when the
        /// shell has the instance, and with `none` when it has not. The label then says that the variables are there **and** that the shell is
        /// past its startup files and reads what is typed. In `sh`, and with nothing that csh or fish read differently inside quotes.
        private func shellCheck(of name: String, instance: String) -> String {
            ["/bin/sh", "-c", "s=none; [ \"$WOOLOO_CREW_INSTANCE\" = \"$1\" ] && s=$PPID; "
                + "exec \"$0\" label \"$HC_TERMINAL_ID\" \"\(Self.shellLabel)=$s\" >/dev/null 2>&1",
             isRemote(name) ? "hc" : hc, instance].map(CrewPlanner.shellWord).joined(separator: " ")
        }

        /// `terminal.get`'s facts that the launch reads.
        struct Facts: Decodable {
            struct Foreground: Decodable { let pid: Int64?; let argv: [String]? }
            struct Status: Decodable { let state: String?; let app: String? }
            private struct LossyStatus: Decodable {
                let value: Status?
                init(from decoder: Decoder) throws { value = try? Status(from: decoder) }
            }
            let pid: Int64?
            /// The program the terminal was started with, or the shell core replaced it with.
            let argv: [String]?
            let foreground: Foreground?
            let status: Status?
            /// Child records, which core 0.1.23 and later list: a dialog may be a subagent's.
            let records: [String: Status]
            let statusMs: Int64?
            let labels: [String: String]
            /// The terminal's `state` (`live`, or why it ended).
            let state: String?
            let turn: UInt64?

            enum CodingKeys: String, CodingKey { case pid, argv, foreground, status, records, statusMs = "status_ms", labels, state, turn }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                pid = try values.decodeIfPresent(Int64.self, forKey: .pid)
                argv = try? values.decodeIfPresent([String].self, forKey: .argv)
                foreground = try values.decodeIfPresent(Foreground.self, forKey: .foreground)
                status = try values.decodeIfPresent(Status.self, forKey: .status)
                records = (try? values.decode([String: LossyStatus].self, forKey: .records))?.compactMapValues(\.value) ?? [:]
                statusMs = try values.decodeIfPresent(Int64.self, forKey: .statusMs)
                labels = (try? values.decode([String: String].self, forKey: .labels)) ?? [:]
                state = try values.decodeIfPresent(String.self, forKey: .state)
                turn = try values.decodeIfPresent(UInt64.self, forKey: .turn)
            }

            /// The program asks the person something, from its root or a child record (`AgentStatusRules.needsYou`).
            var needsYou: Bool {
                func convert(_ status: Status) -> CoreStatus? { status.state.map { CoreStatus(state: $0, app: nil, msg: nil, title: nil) } }
                return AgentStatusRules.needsYou(root: status.flatMap(convert), records: records.compactMapValues(convert))
            }

            /// What a restart reads of the terminal (`CrewRestart.verdict`).
            var restartFacts: CrewRestart.Facts {
                func convert(_ status: Status) -> CoreStatus? { status.state.map { CoreStatus(state: $0, app: status.app, msg: nil, title: nil) } }
                let effective = AgentStatusRules.effective(root: status.flatMap(convert), records: records.compactMapValues(convert),
                                                           turn: turn, seen: labels["herdr.seen"].flatMap(UInt64.init))
                return CrewRestart.Facts(live: state == nil || state == "live", shellPid: pid, foregroundPid: foreground?.pid,
                                         foregroundArgv: foreground?.argv ?? [], app: status?.app, state: effective?.state,
                                         coreState: status?.state, asking: needsYou, labels: labels)
            }

            /// The shell itself is in the foreground: nothing runs in it.
            var shellInFront: Bool {
                if let front = foreground?.pid, let pid { return front == pid }
                return false
            }
        }

        private func facts(of pane: String, for name: String) throws -> Facts {
            do { return try connection.call("terminal.get", ["terminal": pane], as: Facts.self) } catch {
                throw Failure("could not start \(name) in \(pane): \(Self.describe(error))")
            }
        }

        private func label(_ pane: String, _ labels: [String: String], for name: String) throws {
            do { _ = try connection.call("terminal.label", ["terminal": pane, "labels": labels], as: CrewLauncher.Accepted.self) } catch {
                throw Failure("could not start \(name) in \(pane): \(Self.describe(error))")
            }
        }

        // MARK: Agents

        /// What a launched agent did.
        enum Launch: Equatable {
            /// It reported a status: whether it waits for an answer (blocked at a dialog).
            case reported(waiting: Bool)
            /// It runs but reported nothing yet.
            case silent
            /// The shell is back in front: the agent exited.
            case exited
            /// Nothing came to the front, and the shell may not have read the line yet (one that was put back, `restoreShell`).
            case unread
        }

        private func warnUnread(_ name: String, _ pane: String) {
            warnings.append("\(name) did not start in \(pane) yet: its shell may still be reading its startup files. Check that tab before you press Bring Up again")
        }

        /// Claude's options that take every word up to the next flag: a message after one of them would be
        /// read as one more of its values.
        static let variadicFlags: Set<String> = ["--add-dir", "--allowed-tools", "--allowedTools", "--disallowed-tools",
                                                 "--disallowedTools", "--tools"]

        /// `launch_line`: `claude`, the conversation and its name, the role's arguments and the first
        /// message. `conversationName` is what `-n` gets (`CrewConversationNames`): a resumed
        /// conversation is given the name it was started with, so that the prompt it recorded, which
        /// cites the helper's `wooloo-peer`, still finds it.
        ///
        /// **Unlike the helper**, the message follows a `--` when a variadic option (`--add-dir` of a
        /// role in a worktree, `--allowed-tools`) comes before it: the helper types it right after, where
        /// Claude takes it for one of that option's values.
        static func launchLine(conversationName: String, prompt: String, args: [String], session: String, resume: Bool,
                               message: String?) -> String {
            var words = ["claude", resume ? "--resume" : "--session-id", session, "-n", conversationName]
            words += ["--append-system-prompt-file", prompt] + args
            if let message, !resume {
                if args.contains(where: variadicFlags.contains) { words.append("--") }
                words.append(message)
            }
            return words.map(CrewPlanner.shellWord).joined(separator: " ")
        }

        /// Notes that wooloo names `conversation` after its role (`CrewConversationNames`): the error that
        /// kept it from being noted, or nil. A cancellation is not such an error: it ends the start.
        private func note(_ conversation: String) throws -> Error? {
            try checkCancelled()
            do {
                try CrewConversationNames.mark(commonDirectory: commonDirectory, conversation: conversation,
                                               isCancelled: { cancellation?.isCancelled == true })
                return nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return error
            }
        }

        /// The name `claude` is given for a conversation `name` is about to start. One that wooloo names
        /// after the role is noted first, and before any label holds it, so that a start that stops on the
        /// way never leaves a conversation of wooloo's that looks like the helper's; when it cannot be
        /// noted, it is named in the helper's way, which is never wrong.
        private func newConversationName(_ name: String, conversation: String) throws -> String {
            guard readable.contains(name) else { return CrewConversationNames.name(role: name, conversation: conversation, readable: false) }
            if let error = try note(conversation) {
                warnings.append("could not note the name of \(name)'s conversation (\(Self.describe(error))); "
                    + "it is named \(name)-\(conversation), and the crew keeps names of that form until all roles are started fresh")
                return CrewConversationNames.name(role: name, conversation: conversation, readable: false)
            }
            return CrewConversationNames.name(role: name, conversation: conversation, readable: true)
        }

        /// The extra directories a role's line names, looked at again now that its worktree exists: a link
        /// committed on the base branch can have turned one into somewhere else since the plan was made.
        /// A directory is what was fingerprinted, which the person saw and confirmed, or the role is not
        /// started.
        private func checkDirectories(of name: String) throws {
            // Its directories are the machine's own, and the plan refused any that is a worktree's.
            guard !isRemote(name) else { return }
            guard let role = manifest.sessionRole(name),
                  let option = claude.roles.first(where: { $0.name == role.name })?.options.first(where: { $0.key == .addDir })
            else { return }
            for planned in option.values {
                let now = CrewClaudeOptions.canonicalPath(planned)
                guard now?.path == planned else {
                    throw Failure("\(name) was not started: its add_dir \(planned) now points to "
                        + "\(now?.path ?? "a place that cannot be resolved"), not where the plan said. Preview the crew again")
                }
            }
        }

        /// Keeps the digest of the prompt `conversation` of `name` is started with, so that a later plan can
        /// say when the manifest's prompt has moved on from it. Not being able to is a warning: the
        /// conversation starts, only without a change of its prompt being noticed.
        private func notePrompt(of name: String, conversation: String) throws {
            guard let role = manifest.sessionRole(name) else { return }
            try checkCancelled()
            do {
                try CrewConversationNames.recordPrompt(
                    commonDirectory: commonDirectory, conversation: conversation,
                    digest: CrewConversationNames.promptDigest(manifest, role: role),
                    isCancelled: { cancellation?.isCancelled == true })
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                warnings.append("could not note the prompt of \(name)'s conversation (\(Self.describe(error))); "
                    + "a later change to it will not be pointed out")
            }
        }

        private func startAgent(name: String, pane: String, prompt: String, args: [String], message: String?) throws {
            try checkDirectories(of: name)
            try checkRemoteCheckout(of: name, in: pane)
            let conversation = tools.uuid()
            // Nothing is noted until the shell can take the line: when it never can, the tab stays one where no agent was launched, and the
            // next start is a new conversation with its first message, not the resume of one that never began.
            let launched = try launch(name: name, pane: pane) {
                // Named, and noted, before the label that holds it, and all of it before the line is typed.
                let conversationName = try newConversationName(name, conversation: conversation)
                try notePrompt(of: name, conversation: conversation)
                try label(pane, ["crew.agent": name, "crew.kind": "claude", "crew.session": conversation], for: name)
                return Self.launchLine(conversationName: conversationName, prompt: prompt, args: args,
                                       session: conversation, resume: false, message: message)
            }
            switch launched {
            case .reported(false): break
            case .reported(true), .silent:
                warnings.append("\(name) in \(pane) is waiting for an answer at startup; check that tab")
            case .unread: warnUnread(name, pane)
            case .exited: throw Failure(Self.exited(name, pane))
            }
            recordVersion(name: name, pane: pane)
            remember(name: name, session: conversation)
        }

        private func resumeAgent(name: String, pane: String, prompt: String, args: [String], session conversation: String) throws {
            try checkDirectories(of: name)
            try checkRemoteCheckout(of: name, in: pane)
            // The id is typed into a shell line: one that is not safe is no conversation to resume.
            guard CrewPlanSessions.validSession(conversation) else {
                warnings.append("\(name): the saved conversation id is not usable; started a new conversation in \(pane)")
                // A new conversation is given its role's first message, as a new one always is.
                try startAgent(name: name, pane: pane, prompt: prompt, args: args, message: manifest.startMessage(for: name))
                return
            }
            try label(pane, ["crew.agent": name, "crew.kind": "claude", "crew.session": conversation], for: name)
            // Named as it was started: after the role alone only if wooloo started it so.
            let conversationName = CrewConversationNames.name(role: name, conversation: conversation,
                                                              readable: readable.contains(name))
            let line = Self.launchLine(conversationName: conversationName, prompt: prompt, args: args, session: conversation,
                                       resume: true, message: nil)
            switch try launch(name: name, pane: pane, line: { line }) {
            case .reported(false): break
            case .reported(true), .silent:
                warnings.append("\(name) resumed in \(pane) but waits for an answer; check that tab")
            case .unread: warnUnread(name, pane)
            case .exited:
                // `claude --resume` exits when it has no such conversation: the agent died before its first message was
                // saved, or never ran. Start that conversation instead, with the first message that a new one is given.
                // Claude looks for the id among the conversations of the folder it runs in, for `--resume` and for the
                // refusal of a `--session-id` that is taken (2.1.354). So one that was saved from another folder would not
                // be touched, and this one, under the same id, would be a second one: it is looked for first.
                try refuseASecondConversation(of: name, pane: pane, conversation: conversation)
                guard let waiting = try startAnew(name: name, pane: pane, prompt: prompt, args: args,
                                                  conversationName: conversationName, conversation: conversation) else {
                    throw Failure(Self.exited(name, pane))
                }
                warnings.append("\(name): session \(conversation) had no saved conversation in this folder; started a new one in \(pane)"
                    + (waiting ? ", where it waits for an answer" : ""))
            }
            recordVersion(name: name, pane: pane)
            remember(name: name, session: conversation)
        }

        /// Why a role was left stopped instead of given a second conversation. Unlike any other failure, it does not stop the
        /// start of the other roles (`execute`).
        private struct SecondConversation: Error { let message: String }

        /// Throws `SecondConversation`, with what the person can do, when `conversation` is saved or that can't be told; nothing
        /// is typed then.
        ///
        /// Two cases can't be told from here and start as if it was never saved (#576): a role whose shell sets another
        /// `CLAUDE_CONFIG_DIR`, which the app does not see, and a role on a machine, of which this Mac's folder says
        /// nothing, so it is not read.
        private func refuseASecondConversation(of name: String, pane: String, conversation: String) throws {
            guard !isRemote(name) else { return }
            let why: String
            switch tools.savedConversation(conversation) {
            case .notFound, .noProjects: return
            case .saved(let folder):
                why = "its conversation \(conversation) is saved in \(folder)"
            case .unreadable:
                why = "whether its conversation \(conversation) is saved could not be checked, because Claude's projects folder cannot be read"
            }
            throw SecondConversation(message: "claude --resume ended in \(pane), and \(why). No new conversation was started and \(name) is stopped; see that tab. "
                + "To go on with the conversation, run claude --resume \(conversation) in the folder it was started from. To leave it, "
                + "press Bring Up and choose Start a new conversation for \(name).")
        }

        /// Starts `conversation` under its own id, with the prompt of now and the role's first message: for one that
        /// `--resume` did not find. Whether it waits for an answer, or nil when `claude` exited at once.
        private func startAnew(name: String, pane: String, prompt: String, args: [String], conversationName: String,
                               conversation: String) throws -> Bool? {
            try checkDirectories(of: name)
            try notePrompt(of: name, conversation: conversation)
            let line = Self.launchLine(conversationName: conversationName, prompt: prompt, args: args,
                                       session: conversation, resume: false, message: manifest.startMessage(for: name))
            switch try launch(name: name, pane: pane, line: { line }) {
            case .reported(let blocked): return blocked
            case .silent: return true
            case .unread:
                warnUnread(name, pane)
                return false
            case .exited: return nil
            }
        }

        /// Resumes the conversation the role was launched with, as `resumeAgent` does, and **never** starts another: an
        /// unusable id is refused (the restart checks it before `/exit`), and a `--resume` that exits leaves the role
        /// stopped, with no `--session-id` line typed, because a new binary that cannot read the session would replace
        /// the role's context with an empty one. The one exception is a conversation that Claude never saved, which wooloo
        /// takes as so only if it saw the role's `claude` in the folder it looks in (`readsItsConversations`), and holds
        /// nothing to replace (a role that had no turn): it is started under the same id, as Bring Up does, and Claude
        /// refuses that id if it has it after all.
        private func restartAgent(name: String, pane: String, prompt: String, args: [String], session conversation: String) throws {
            try checkDirectories(of: name)
            try checkRemoteCheckout(of: name, in: pane)
            guard CrewPlanSessions.validSession(conversation) else { throw Restart.CouldNotResume(session: conversation) }
            try label(pane, ["crew.agent": name, "crew.kind": "claude", "crew.session": conversation], for: name)
            let conversationName = CrewConversationNames.name(role: name, conversation: conversation,
                                                              readable: readable.contains(name))
            let line = Self.launchLine(conversationName: conversationName, prompt: prompt, args: args, session: conversation,
                                       resume: true, message: nil)
            switch try launch(name: name, pane: pane, line: { line }) {
            case .reported(false): break
            case .reported(true), .silent:
                warnings.append("\(name) resumed in \(pane) but waits for an answer; check that tab")
            case .unread: warnUnread(name, pane)
            case .exited:
                guard readsItsConversations, !tools.conversationSaved(conversation),
                      let waiting = try startAnew(name: name, pane: pane, prompt: prompt, args: args,
                                                  conversationName: conversationName, conversation: conversation)
                else { throw Restart.CouldNotResume(session: conversation) }
                warnings.append("\(name) had no turn yet; started its conversation again in \(pane)"
                    + (waiting ? ", where it waits for an answer" : ""))
            }
            recordVersion(name: name, pane: pane)
            remember(name: name, session: conversation)
        }

        // MARK: Restart

        /// What the terminal of `name` says now, for a restart.
        func restartFacts(pane: String, name: String) throws -> CrewRestart.Facts {
            try facts(of: pane, for: name).restartFacts
        }

        /// The first half of a restart: checks that `name` may restart (`CrewRestart.verdict`, with Claude's prompt read off the
        /// screen), types `/exit` and waits for the shell. Returns nil when the shell is back in front, so the resume may
        /// go on, or what to say of the role when it is left as it was. Nothing is typed after `/exit`.
        func exitClaude(name: String, pane: String) throws -> CrewRestart.Outcome? {
            func said(_ verdict: CrewRestart.Verdict) -> CrewRestart.Outcome? {
                switch verdict {
                case .ready: nil
                case .notRunning: .leftAlone("not running")
                case .busy(let why), .refused(let why): .leftAlone(why)
                }
            }
            let first = CrewRestart.verdict(try restartFacts(pane: pane, name: name))
            if let outcome = said(first) { return outcome }
            // Core cannot be asked for a draft, and one older than 60 s no longer holds a send: the screen says.
            let screen: String
            do { screen = try connection.call("terminal.read", ["terminal": pane, "lines": 0], as: CoreReadResult.self).text } catch {
                throw Failure("could not read the prompt of \(name) in \(pane): \(Self.describe(error))")
            }
            var draft = PromptDraft.read(screen)
            // The text has no styles: what Claude suggests after a turn reads like a draft until the screen is painted.
            if draft == .text, paintedPromptHoldsOnlySuggestion(pane) { draft = .empty }
            let current = try restartFacts(pane: pane, name: name)
            let verdict = CrewRestart.verdict(current, draft: draft)
            let far = CrewPlanner.machine(of: pane), turn = far == nil ? nil : try facts(of: pane, for: name).turn
            let look = far.map { machine in
                "look at its terminal on \(machine)" + (CrewMachines.advised("attach", terminal: pane, session: session).map { " (\($0))" } ?? "")
            } ?? "check its tab"
            if let outcome = said(verdict) { return outcome }
            guard case .ready(let sendIf) = verdict else { return .leftAlone("not ready") }
            try checkCancelled()
            if restartsStar, CrewRevokeLock.isTaken(in: commonDirectory) { return .leftAlone("a Revoke is running, or another program holds \(CrewRevokeLock.fileName)") }
            var parameters: [String: Any] = ["terminal": pane, "text": CrewRestart.exitText]
            if let sendIf { parameters["if"] = sendIf }
            do {
                let answer = try connection.callRaw("terminal.send", parameters, timeout: tools.timing.restartSend,
                                                    cancelling: tools.timing.restartCancel)
                _ = try CoreConnection.result(CrewLauncher.Accepted.self, from: answer)
            } catch let error as CoreProtocolError {
                switch error {
                // Refused before anything was typed.
                case .remote(let kind, _) where far != nil && ["not_found", "finished", "permission_denied", "forbidden", "denied", "invalid_params"].contains(kind):
                    throw Failure("could not exit \(name) in \(pane): \(Self.describe(error)); nothing was typed")
                case .remote(let kind, _) where far != nil && kind != "blocked" && kind != "status_mismatch":
                    // Core answers a cancel at once for a machine, whose own core may be typing already.
                    if let outcome = try afterUncertainExit(name: name, pane: pane, turn: turn, waits: kind == "cancelled", look: look) { return outcome }
                    return nil
                case .timedOut where far != nil, .closed where far != nil:
                    if let outcome = try afterUncertainExit(name: name, pane: pane, turn: turn, waits: false, look: look) { return outcome }
                    return nil
                case .remote(let kind, _) where kind == "cancelled":
                    // Held past the budget and cancelled: nothing was typed.
                    return .leftAlone("has a draft")
                case .remote(let kind, _) where kind == "blocked" || kind == "status_mismatch":
                    return .leftAlone("it changed state; ask again")
                case .timedOut:
                    // Core said nothing, not even to the cancel: `/exit` may have been typed, so this is no "left alone".
                    return .failed("core did not answer the /exit; it may have been typed, so \(look), then press Bring Up")
                default:
                    throw Failure("could not exit \(name) in \(pane): \(Self.describe(error))")
                }
            }
            // `/exit` is typed: from here no cancel and no error may read as "left alone". A shell back in front ends the
            // wait whatever else happened (the caller then says the role is stopped); a cancel or an error before it says
            // honestly that the exit was sent and may not have finished.
            let sentWords = "/exit was sent; the restart was stopped before it finished, so \(look), then press Bring Up"
            let since = tools.clock()
            while true {
                let waited = tools.clock() - since
                let shellInFront: Bool
                do { shellInFront = try facts(of: pane, for: name).shellInFront } catch {
                    return .failed("\(sentWords) (\(Self.describe(error)))")
                }
                switch CrewRestart.exitStep(shellInFront: shellInFront, waited: waited, limit: tools.timing.exitWait) {
                case .exited: return nil
                case .timedOut: return .didNotExit
                case .waiting:
                    if cancellation?.isCancelled == true { return .failed(sentWords) }
                    tools.sleep(tools.timing.poll)
                }
            }
        }

        /// What to say of a role on a machine when core did not say whether `/exit` was typed there. Nil when its shell is back in front: it was. It is
        /// left alone only when the screen proves that nothing was typed: Claude in front, no turn since, and a draft that does not hold it. Claude's own
        /// suggestion is no such draft: it holds back no send. Nothing is typed again.
        private func afterUncertainExit(name: String, pane: String, turn: UInt64?, waits: Bool, look: String) throws -> CrewRestart.Outcome? {
            let unknown = CrewRestart.Outcome.failed("herdr-core could not say whether /exit was typed: \(look). If Claude ended there, press Bring Up; "
                + "if it still runs, restart it again")
            let since = tools.clock()
            while true {
                guard let now = try? facts(of: pane, for: name) else { return unknown }
                if now.shellInFront { return nil }
                if !waits || tools.clock() - since >= tools.timing.restartCancel {
                    guard now.restartFacts.claudeInFront, now.turn == turn,
                          let screen = try? connection.call("terminal.read", ["terminal": pane, "lines": 0], as: CoreReadResult.self).text,
                          PromptDraft.read(screen) == .text, let box = PromptDraft.box(in: PromptDraft.lines(of: screen)),
                          !box.contents.contains(where: { $0.contains(CrewRestart.exitText) }),
                          !paintedPromptHoldsOnlySuggestion(pane) else { return unknown }
                    return .leftAlone("has a draft")
                }
                tools.sleep(tools.timing.poll)
            }
        }

        /// Attaches to `pane` watching only (nothing is typed, its size stays) and reads the styled screen. False when
        /// it can't be read.
        private func paintedPromptHoldsOnlySuggestion(_ pane: String) -> Bool {
            struct Size: Decodable { let cols: Int; let rows: Int }
            guard let size = try? connection.call("terminal.get", ["terminal": pane], as: Size.self),
                  let attached = try? connection.call("terminal.attach", ["terminal": pane, "cols": size.cols, "rows": size.rows,
                                                                          "history": 0, "observe": true] as [String: Any],
                                                      as: CoreAttachResult.self) else { return false }
            let lock = NSLock()
            var paint = Data()
            connection.route(channel: attached.channel, onData: { data in lock.withLock { paint.append(data) } }, onClose: {})
            defer { connection.discard(channel: attached.channel) }
            // The paint has no end mark: it is whole once no more of it comes. A part of one leaves the cursor elsewhere.
            var seen = 0
            for _ in 0..<8 {
                tools.sleep(tools.timing.poll)
                let count = lock.withLock { paint.count }
                if count > 0, count == seen { break }
                seen = count
            }
            return CrewLauncher.paintHoldsOnlySuggestion(lock.withLock { paint }, cols: size.cols, rows: size.rows)
        }

        /// The version of `claude` a launch in this run runs, read once.
        private func currentVersion() -> String? {
            if let launchVersion { return launchVersion }
            let version = tools.claudeVersion()
            launchVersion = .some(version)
            return version
        }

        /// Notes on the terminal the version of the Claude the last launch put in front and its pid, so that the roster can
        /// tell a role that runs an older one (`CrewRestart.startedVersion`). Nothing is noted without both; not being
        /// able to is no failure of the launch. A role on a machine runs that machine's `claude`, never this Mac's.
        private func recordVersion(name: String, pane: String) {
            guard let pid = launchedPid, pid >= 0 else { return }
            let found: String?
            if let machine = CrewPlanner.machine(of: pane) { found = CrewMachines.claudeVersion(on: connection, machine: machine) } else { found = currentVersion() }
            let labels: [String: String]
            if let version = found.flatMap(CrewClaudeAvailability.Version.init(parsing:))?.description {
                labels = [CrewRestart.versionLabel: version, CrewRestart.pidLabel: String(pid)]
            } else {
                // The one noted is that of the Claude that was there before.
                guard let old = try? facts(of: pane, for: name).labels[CrewRestart.versionLabel], !old.isEmpty else { return }
                labels = [CrewRestart.versionLabel: ""]
            }
            // Neither a refusal nor a Cancel stops here: the agent is in front already, and either would call a role that runs "stopped".
            do {
                _ = try connection.call("terminal.label", ["terminal": pane, "labels": labels], as: CrewLauncher.Accepted.self)
            } catch {
                warnings.append("could not note the version of claude that \(name) runs (\(Self.describe(error)))")
            }
        }

        private static func exited(_ name: String, _ pane: String) -> String {
            "claude exited as soon as it started in \(pane); see that tab"
        }

        /// Keeps the conversation of every Claude role that is running, whoever started it: the helper
        /// 0.16.1 recorded nothing, so a conversation it started could not be resumed once its tab was
        /// closed. The terminal's `crew.session` must be the conversation its Claude runs.
        func rememberRunning(_ terminals: [CrewPlanTerminal]) {
            for terminal in terminals where !terminal.shellInFront && terminal.foreground?.pid != nil {
                guard let name = terminal.label("crew.tab"), manifest.sessionRole(name)?.kind == .claude,
                      let session = terminal.label("crew.session"), CrewPlanSessions.validSession(session),
                      CrewPlanner.claudeConversation(of: terminal) == session else { continue }
                remember(name: name, session: session)
            }
        }

        /// Keeps the conversation beyond its terminal, so that a later start resumes it even when the
        /// tab is gone.
        private func remember(name: String, session conversation: String) {
            do {
                try CrewPlanSessions.record(commonDirectory: commonDirectory, name: name, agent: "claude",
                                            session: conversation, isCancelled: { cancellation?.isCancelled == true })
            } catch {
                warnings.append("could not keep the session of \(name) for a later resume: \(Self.describe(error))")
            }
        }

        /// Waits until the pane's shell is in front, and has been for `steady`, and says what the terminal is then. `starting` is one that may
        /// still run its startup files, whose programs core does not always tell from the shell (`CrewMachines.readers`), and which may ask
        /// something that one key answers (the update question of oh-my-zsh): what wooloo types would be the answer, so the person's is waited for.
        private func awaitShell(name: String, pane: String, starting: Bool = false, steady: TimeInterval = 0) throws -> Facts {
            try awaitShell(name: name, pane: pane, starting: starting, prompt: false, steady: steady).facts
        }

        /// Waits also until the shell is at its prompt, when that can be told. One that is still in line mode after `exitGrace`, with nothing else
        /// there, may read its files for longer or may not edit its line at all: `reads` is false then.
        private func awaitPrompt(name: String, pane: String) throws -> (facts: Facts, reads: Bool) {
            try awaitShell(name: name, pane: pane, starting: true, prompt: true, steady: 0)
        }

        private func awaitShell(name: String, pane: String, starting: Bool, prompt: Bool, steady: TimeInterval) throws -> (facts: Facts, reads: Bool) {
            var since = tools.clock()
            var asksForKey = false
            var inLineMode: TimeInterval?
            var inFront: TimeInterval?
            var readers: [CrewMachines.Reader] = []
            // The terminal is in line mode and what else runs there could not be read: a doubt is no reason to type.
            var hidden = false
            while true {
                try checkCancelled()
                let now = try facts(of: pane, for: name)
                let looked = tools.clock()
                if now.shellInFront {
                    let start = inFront ?? looked
                    inFront = start
                    if looked - start >= steady {
                        let answer = starting ? input(of: pane, now) : nil
                        let asked = asksForKey
                        asksForKey = answer.flatMap(CrewMachines.mode) == .key
                        // Answered: the shell goes on with its files, and has the time of a new one for them.
                        if asked, !asksForKey { since = looked }
                        readers = answer.flatMap(CrewMachines.readers) ?? []
                        hidden = answer.map(CrewMachines.hidesReaders) ?? false
                        if readers.isEmpty, !asksForKey, !hidden {
                            guard prompt, let answer, startsUp(now, answer) else { return (now, true) }
                            inLineMode = inLineMode ?? looked
                            if looked - inLineMode! >= tools.timing.exitGrace { return (now, false) }
                        } else {
                            (inFront, inLineMode) = (nil, nil)
                        }
                    }
                } else {
                    if asksForKey { since = looked }
                    (inFront, inLineMode, readers, asksForKey, hidden) = (nil, nil, [], false, false)
                }
                if inFront == nil, looked - since >= tools.timing.shellWait {
                    if asksForKey {
                        throw Failure("could not start \(name): the shell in \(pane) is asking something and waits for a key; answer it there, "
                            + "and press Bring Up again")
                    }
                    if hidden {
                        throw Failure("could not start \(name): a program may be reading the terminal \(pane), and the processes there could not be listed; "
                            + "look at that tab, answer what it asks, and press Bring Up again")
                    }
                    guard !readers.isEmpty else { throw Failure("could not start \(name) in \(pane): its shell is not in the foreground") }
                    throw Failure("could not start \(name): \(CrewMachines.named(readers)) may be reading the terminal \(pane); answer it or end it, "
                        + "and press Bring Up again")
                }
                tools.sleep(tools.timing.poll)
            }
        }

        /// What the terminal says of its shell beyond core's record. Nil when it could not be asked: what core says is all there is then.
        private func input(of pane: String, _ facts: Facts) -> CrewMachines.Exec? {
            guard let shell = facts.pid else { return nil }
            return try? CrewMachines.exec(on: connection, machine: CrewRemoteMessaging.machine(of: pane),
                                          line: CrewMachines.inputLine(shell: shell), timeout: 5)
        }

        /// The shell in front is not at its prompt, though it is one that would show it there: it reads its startup files, or runs a line.
        private func startsUp(_ facts: Facts, _ answer: CrewMachines.Exec) -> Bool {
            switch CrewMachines.mode(answer) {
            case .key: true
            case .line: CrewMachines.editsItsLine(facts.foreground?.argv)
            case .prompt, nil: false
            }
        }

        private func type(_ line: String, name: String, pane: String) throws {
            do {
                // Core pastes the line and presses Enter once the person stops typing.
                _ = try connection.call("terminal.send", ["terminal": pane, "text": line], as: CrewLauncher.Accepted.self, timeout: 90)
            } catch {
                throw Failure("could not start \(name) in \(pane): \(Self.describe(error))")
            }
        }

        /// What the shell in front said of itself (`shellCheck`).
        private enum Shell { case restored, bare, silent }

        /// Types `shellCheck` once the shell has been in front for `steady`, and waits for its label as long as a new shell is given. A program that
        /// the startup files run (`ssh-add` asking for a passphrase) would take the line for its answer: nothing is typed while one is in front.
        private func askShell(name: String, pane: String, instance: String, steady: TimeInterval = 0) throws -> Shell {
            // What an earlier check left would be taken for this one's answer.
            if try facts(of: pane, for: name).labels[Self.shellLabel] != nil { try label(pane, [Self.shellLabel: ""], for: name) }
            _ = try awaitShell(name: name, pane: pane, starting: true, steady: steady)
            try type(shellCheck(of: name, instance: instance), name: name, pane: pane)
            let since = tools.clock()
            while tools.clock() - since < tools.timing.shellWait {
                try checkCancelled()
                let now = try facts(of: pane, for: name)
                if Self.isRestored(now) { return .restored }
                if now.labels[Self.shellLabel] != nil { return .bare }
                tools.sleep(tools.timing.poll)
            }
            return .silent
        }

        /// Types `line` (`restoringShell`) and has the new shell say that it has its variables. A shell that an earlier launch put back is only
        /// asked: its label alone does not tell, since a shell that core starts after a reboot may get the same pid. Without the answer it
        /// wants, a warning and not a failure: the role still starts, though it may not be able to send. False when no answer came: then
        /// nothing says that the shell reads what is typed.
        private func restoreShell(name: String, pane: String, line: String, before: Facts) throws -> Bool {
            let instance = before.labels["crew.core"] ?? ""
            var shell = Self.isRestored(before) ? try askShell(name: name, pane: pane, instance: instance) : .bare
            if shell == .bare {
                _ = try awaitShell(name: name, pane: pane, starting: true)
                try type(line, name: name, pane: pane)
                // One look is not enough here. A shell may read ahead, and what the old one has read is lost with it, so it is given the time to
                // go (on a Mac nothing shows when it did: core's shell has the same command line). And core looks at what is in front only every
                // half second, so a program that the startup files have just run may not show yet.
                shell = try askShell(name: name, pane: pane, instance: instance, steady: min(1, tools.timing.exitGrace))
            }
            if shell == .restored { return true }
            warnings.append("core replaced the shell of \(name) in \(pane), and it could not be told that its variables were set again, so \(name) may not be able to "
                + "message its peers; if its messages are refused, exit Claude there and press Bring Up again")
            return shell == .bare
        }

        /// Waits for the prompt of the pane's shell, puts the shell back when core replaced it, types the line and waits for the agent's first
        /// status report after it: a status left by an earlier program does not count. `line` is asked for once the shell can take it.
        private func launch(name: String, pane: String, line: () throws -> String) throws -> Launch {
            let timing = tools.timing
            var before = try awaitShell(name: name, pane: pane)
            // One that was put back and gave no answer may still be in its startup files.
            var reads = true
            if let restoring = restoringShell(of: name, before) {
                reads = try restoreShell(name: name, pane: pane, line: restoring, before: before)
                before = try awaitShell(name: name, pane: pane, starting: true)
            } else {
                (before, reads) = try awaitPrompt(name: name, pane: pane)
            }
            let line = try line()
            // Making it takes calls of its own (the labels), and a Cancel meanwhile types nothing.
            try checkCancelled()
            try type(line, name: name, pane: pane)
            let sent = tools.clock()
            // Since when the shell may have been done with the line, as far as is known.
            var quiet = sent
            // A program was in front since then: Claude, or while the line waits to be read, one that the startup files run.
            var seen = false
            while true {
                try checkCancelled()
                let current = try facts(of: pane, for: name)
                // The status may arrive before core refreshes the foreground sample: an immediate retry
                // would then try to resume an agent that already runs.
                let confirmed = current.foreground?.pid != nil && !current.shellInFront
                let asking = current.needsYou
                launchedPid = nil
                if let state = current.status?.state ?? (asking ? "blocked" : nil),
                   current.statusMs != before.statusMs || before.status == nil, confirmed {
                    launchedPid = current.foreground?.pid
                    return .reported(waiting: asking || !["idle", "done", "working"].contains(state))
                }
                if current.shellInFront {
                    if seen, reads { return .exited }
                    // A line that the shell may not have read yet is not one that ended, and a second one would be typed into the first one's Claude.
                    if seen || tools.clock() - quiet >= timing.exitGrace {
                        let answer = input(of: pane, current)
                        if let answer, startsUp(current, answer) {
                            // Not back at its prompt: it starts slowly, or is about to run the line.
                            (quiet, reads, seen) = (tools.clock(), false, false)
                        } else if reads {
                            return .exited
                        } else if let answer, CrewMachines.mode(answer) == .prompt {
                            // At its prompt now: it has read the line, or is about to, and Claude is given the time that any launch has.
                            (quiet, reads, seen) = (tools.clock(), true, false)
                        } else if seen {
                            // One whose prompt cannot be told.
                            return .exited
                        }
                    }
                    if !reads, tools.clock() - sent >= timing.shellWait { return .unread }
                } else if current.foreground?.argv?.contains(where: { $0.contains(Self.shellLabel + "=") }) != true {
                    // Anything in front but the check of the shell, which a late sample may still show.
                    seen = true
                }
                if tools.clock() - sent >= timing.readyWait {
                    launchedPid = confirmed ? current.foreground?.pid : nil
                    return .silent
                }
                tools.sleep(timing.poll)
            }
        }

        // MARK: Failure

        /// `kind: message` for a refusal of core, as `hc` prints it; anything else in its own words.
        static func describe(_ error: Error) -> String {
            if case CoreProtocolError.remote(let kind, let message) = error { return "\(kind ?? "error"): \(message)" }
            return error.localizedDescription
        }

        /// What a failed step says, and which roles are up now: a start again does the rest.
        func failureMessage(_ error: Error, terminals: () throws -> [CrewPlanTerminal]) -> String {
            var message = Self.describe(error)
            while message.hasSuffix(".") { message.removeLast() }
            guard let read = try? terminals() else { return message + "." + (exposedHub(remote.hub, in: nil).map { " " + $0 } ?? "") }
            let onMachines = rolesOnMachines(listed: read)
            let state = CrewPlanner.state(space: place, terminals: CrewPlanner.crewTerminals(read, crew: crew) + onMachines.up)
            let names = Set(state.agents.compactMap(\.name))
            let up = names.filter { manifest.sessionOrder($0) != nil }.sorted {
                let (a, b) = (manifest.sessionOrder($0)!, manifest.sessionOrder($1)!)
                return (a.index, a.instance) < (b.index, b.instance)
            }
            let unread = onMachines.unread.map { " Whether \($0.role) is up on \($0.machine) could not be read." }.joined()
            return message + (up.isEmpty && !unread.isEmpty ? ". Up now on this Mac: none" : ". Up now: " + (up.isEmpty ? "none" : up.joined(separator: ", "))) + "." + unread
                + (exposedHub(remote.hub, in: read + onMachines.up).map { " " + $0 } ?? "")
        }
    }

    /// `terminal.send`'s and `terminal.label`'s answers: nothing the launcher reads.
    struct Accepted: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

// MARK: Roles on another machine

extension CrewLauncher.Run {
    /// What a start knows about the roles the hosts file places on a machine (`docs/crew-remote-hosts.md` §8). Empty for a crew with
    /// none, and then nothing below does anything.
    struct Remote {
        var hosts = CrewHosts()
        /// The id of this core, and that of each machine's, as this start's plan read them.
        var server = ""
        var cores: [String: String] = [:]
        /// What each machine said its root really is (`pwd -P`), for a root written through a link.
        var resolved: [String: String] = [:]
        /// The role the remote roles call back, and its terminal when it was there before this start.
        var hub: String?
        var hubAddress: String?
        /// The hub terminals this start has marked (`CrewRemoteHub.markLabel`), and the nonce the hub was made with.
        var marked: Set<String> = []
        var hubCores: [String: String?] = [:]
        /// A role's hub as its machine names it (`parent` read on the machine), validated, by role.
        var hubNames: [String: String] = [:]
        /// The machines that this start's runs gave access to the hub's terminal, and those whose run failed, which may have it.
        var granted: Set<String> = []
        var mayHaveAccess: Set<String> = []
        /// The roles whose replacement was given up (what runs there changed or is busy): their other steps are not run.
        var abandoned: Set<String> = []
        /// The roles whose tab this start has still to make, on this Mac or on a machine (`checkPlacements`).
        var toPlace: [String] = []
        /// This crew's live terminals on machines when the start began, and those it ended since.
        var known: [String] = []
        var ended: Set<String> = []
        /// The roles whose machine did not say, as the start began, whether they run there.
        var untold: Set<String> = []
    }

    func isRemote(_ role: String) -> Bool { remote.hosts.machine(of: role) != nil }

    /// What to say when a start or a restart leaves the terminal of `hub` without Claude while a machine has access to it: what a program there types is then
    /// run as a command. A role's terminal is made before the lead is resumed, so "Up now: none" says nothing of it. Nil when Claude is in front, or when no machine
    /// is known to have access. `terminals` is nil when they could not be read.
    func exposedHub(_ hub: String?, in terminals: [CrewPlanTerminal]?) -> String? {
        guard let hub else { return nil }
        let found = CrewPlanner.liveHubs(in: terminals ?? [], crew: crew, hubRole: hub).first { $0.label("crew.tab") == hub }
        if terminals != nil, found == nil { return nil }
        let there: String
        switch found.map({ CrewStarHealth.hub($0.hubRead) }) ?? .unknown {
        case .agent, .ended: return nil
        case .shell: there = "\(hub)’s terminal is at a shell, not Claude"
        case .other(let program): there = "\(hub)’s terminal has \(program) in front, not Claude"
        case .unknown: there = "What runs in \(hub)’s terminal could not be read"
        }
        var sure = remote.granted
        if let found {
            let identity = CrewStarHealth.Identity(address: found.address, core: found.label("crew.core"))
            for terminal in terminals ?? [] {
                guard let machine = CrewPlanner.machine(of: terminal.address), CrewHosts.validMachine(machine),
                      CrewRemoteMessaging.claimedHub(by: terminal.labels)?.matches(identity) == true else { continue }
                sure.insert(machine)
            }
        }
        let names = sure.sorted(), others = remote.mayHaveAccess.subtracting(sure).sorted()
        // The mark says that a machine was given access, and a machine that doesn't answer is not in the list.
        guard !names.isEmpty || !others.isEmpty || found?.labels[CrewRemoteHub.markLabel] != nil else { return nil }
        let who: String
        if names.count == 1 { who = "\(names[0]) already has access to it" } else if !names.isEmpty {
            who = "\(names.joined(separator: ", ")) already have access to it"
        } else { who = "\(others.isEmpty ? "a machine" : others.joined(separator: ", ")) may already have access to it" }
        return "\(there), and \(who): what a program there types is run on this Mac as a command. Start Claude in it again, or press Revoke to end the access."
    }

    /// Something the start has to say beyond the plan's own warnings.
    func addWarning(_ message: String) { warnings.append(message) }

    /// Whether a step belongs to a role whose replacement was given up: it is left as it is, and nothing is started in its place.
    func skips(_ step: CrewPlanStep) -> Bool {
        guard !remote.abandoned.isEmpty else { return false }
        switch step {
        case .createRemoteTab(_, _, let label, _): return remote.abandoned.contains(label)
        // Its old terminal is ended only for a new one.
        case .dropRemoteTab(let replacement): return remote.abandoned.contains(replacement.role)
        case .writePrompt(let name, _), .startAgent(_, let name, _, _, _), .resumeAgent(_, let name, _, _, _):
            return remote.abandoned.contains(name)
        default: return false
        }
    }

    /// The terminals of this crew's roles that are live on their machines now, and the roles of which that could not be told: core leaves the terminals
    /// of a machine that does not answer out of its list with no error, so each one this start knows of is asked for by its address.
    func rolesOnMachines(listed: [CrewPlanTerminal]) -> (up: [CrewPlanTerminal], unread: [(role: String, machine: String)]) {
        let here = CrewRemotePlan.Here(core: remote.server, session: session)
        func ours(_ terminals: [CrewPlanTerminal], on machine: String) -> [CrewPlanTerminal] {
            CrewPlanner.crewTerminals(CrewPlanner.fromHere(terminals, hosts: remote.hosts, here: here), crew: crew, hosts: remote.hosts)
                .filter { CrewPlanner.machine(of: $0.address) == machine }
        }
        var up: [CrewPlanTerminal] = [], unread: [(role: String, machine: String)] = []
        for (machine, placement) in remote.hosts.sorted {
            var addresses = ours(listed, on: machine).map(\.address)
            for address in remote.known + [panes[placement.role]].compactMap({ $0 })
            where CrewPlanner.machine(of: address) == machine && !addresses.contains(address) && !remote.ended.contains(address) {
                addresses.append(address)
            }
            if addresses.isEmpty, remote.untold.contains(placement.role) { unread.append((placement.role, machine)) }
            for address in addresses {
                do {
                    up += ours([try connection.call("terminal.get", ["terminal": address], as: CrewPlanTerminal.self, timeout: tools.timing.machineRead)], on: machine)
                } catch CoreProtocolError.remote(let kind, _) where kind == "not_found" {} catch {
                    // The machine's other terminals would take as long again.
                    unread.append((placement.role, machine))
                    break
                }
            }
        }
        return (up, unread)
    }

    /// The roles that `plan` makes a tab for.
    private func placedRoles(in plan: CrewPlan) -> [String] {
        plan.steps.compactMap { step in
            switch step {
            case .createTab(_, let label, _), .createRemoteTab(_, _, let label, _): label
            default: nil
            }
        }
    }

    /// Stops the start when the hosts file no longer says of `roles` what the plan was made from: it is read again before the first change, before
    /// each tab and before a role's old terminal is ended, so that what the person did not approve ends nothing. The project's lock is held, but a
    /// person can edit the file. Nothing is asked once no role of a machine is left among them: what is made follows the plan, as if edited after it.
    func checkPlacements(of roles: [String]) throws {
        guard roles.contains(where: isRemote) else { return }
        try checkNoRevoke()
        let held: CrewHosts
        switch CrewHostsStore.load(path: CrewBoardPath.join(commonDirectory, CrewHosts.file)) {
        case .hosts(let hosts): held = hosts
        case .missing: held = CrewHosts()
        case .unreadable: throw CrewLauncher.Failure("\(CrewHosts.file) cannot be read any more, so the start stopped. \(CrewHostsStore.Unreadable.advice)")
        }
        // The hub's role too, whose tab may be made already: the others call it back.
        if let changed = remote.hosts.firstChange(in: held, of: roles + [remote.hub].compactMap { $0 }) {
            throw CrewLauncher.Failure("\(changed) was changed since the plan was read, so the start stopped. Preview it again")
        }
    }

    /// Stops the start while a Revoke runs (`CrewRevokeLock`). It looks and then acts, so a hub can still be made just after: the Revoke looks again
    /// once this start is over. A crew with no role on a machine does not look at the file. A restart looks
    /// once, before `/exit` (`exitClaude`): after it the lead would only be left stopped.
    func checkNoRevoke() throws {
        guard !restarting, !remote.hosts.isEmpty, CrewRevokeLock.isTaken(in: commonDirectory) else { return }
        throw CrewLauncher.Failure(CrewRevokeLock.stopped(in: commonDirectory, afterRevoke: followsRevoke))
    }

    /// Ends a remote role's terminal whose hub is gone, so that the same plan makes it again: what runs there is read again first
    /// (it must be what the plan read, and idle, with nothing typed in its prompt), then it is killed and its record removed. Anything
    /// that is not so gives the role up, with its reason, and the role stays where it was.
    func dropRemoteTab(_ replacement: CrewRemoteHub.Replacement) throws {
        let (role, address) = (replacement.role, replacement.address)
        func giveUp(_ why: String) {
            remote.abandoned.insert(role)
            remote.toPlace.removeAll { $0 == role }
            warnings.append("\(role): left alone: \(why); Bring Up replaces it when it is safe")
        }
        guard let lock = sendLock(of: role) else { return }
        defer { lock.release() }
        let now: CrewPlanTerminal
        do { now = try connection.call("terminal.get", ["terminal": address], as: CrewPlanTerminal.self) } catch {
            return giveUp("it could not be read again (\(Self.describe(error)))")
        }
        guard replacement.launched ? now.labels["crew.session"] == replacement.session : CrewRemoteHub.isUnlaunched(now.labels), now.labels["crew.tab"] == role,
              CrewRemoteHub.claimed(by: now.labels) == replacement.hub, isOurs(now) else {
            return giveUp("it changed since the plan was read")
        }
        if now.state == "live", !replacement.launched {
            // No conversation is lost with it, but someone may use its shell, or it may still ask what stopped the start.
            if let used = CrewRemoteHub.inFront(of: now) ?? inUse(now) { return giveUp(used) }
        }
        if now.state == "live" {
            var facts: CrewRestart.Facts
            do { facts = try restartFacts(pane: address, name: role) } catch { return giveUp("it could not be read again (\(Self.describe(error)))") }
            if facts.claudeInFront {
                let screen: String
                do { screen = try connection.call("terminal.read", ["terminal": address, "lines": 0], as: CoreReadResult.self).text } catch {
                    return giveUp("its prompt could not be read (\(Self.describe(error)))")
                }
                var draft = PromptDraft.read(screen)
                // As in a restart: what Claude suggests after a turn is no draft, and a paint that can't be read leaves it one. It takes a moment, so what
                // runs there is read again.
                if draft == .text, paintedPromptHoldsOnlySuggestion(address) {
                    draft = .empty
                    do { facts = try restartFacts(pane: address, name: role) } catch { return giveUp("it could not be read again (\(Self.describe(error)))") }
                }
                switch CrewRestart.verdict(facts, draft: draft) {
                case .ready, .notRunning: break
                case .busy(let why), .refused(let why): return giveUp(why)
                }
            }
        }
        // Last: from here on the old terminal goes, and the new one is made only where the plan says.
        try checkPlacements(of: remote.toPlace)
        // The terminal and its record are all that may name the conversation, until the new one has resumed it.
        if replacement.launched, let session = replacement.session { remember(name: role, session: session) }
        if now.state == "live" {
            do { _ = try connection.call("terminal.kill", ["terminal": address], as: CrewLauncher.Accepted.self) }
            catch CoreProtocolError.remote(let kind, _) where kind == "not_found" {} catch {
                throw CrewLauncher.Failure("could not end \(role) on \(replacement.machine): \(Self.describe(error))")
            }
        }
        remote.ended.insert(address)
        // The record goes once the program has: a live terminal is refused by `rm`.
        for attempt in 0..<5 {
            do {
                _ = try connection.call("terminal.rm", ["terminal": address], as: CrewLauncher.Accepted.self)
                return
            } catch CoreProtocolError.remote(let kind, _) where kind == "not_found" {
                return
            } catch CoreProtocolError.remote(let kind, _) where kind == "live" && attempt < 4 {
                tools.sleep(tools.timing.poll)
            } catch {
                warnings.append("\(role): the old terminal \(address) could not be removed (\(Self.describe(error)))")
                return
            }
        }
    }

    /// Why the shell in front of `terminal`, on a machine, is not to be ended (`CrewMachines.inUse`), asked there now.
    private func inUse(_ terminal: CrewPlanTerminal) -> String? {
        let answer = terminal.pid.flatMap { shell in
            try? CrewMachines.exec(on: connection, machine: CrewRemoteMessaging.machine(of: terminal.address),
                                   line: CrewMachines.occupantsLine(shell: Int64(shell)), timeout: 5)
        }
        return CrewMachines.inUse(answer, argv: terminal.foreground?.argv)
    }

    /// Whether the terminal still says what the plan replaced it for: this core or session launched it, or nothing does (its hub was then found
    /// here, by the nonce that the caller compared).
    private func isOurs(_ terminal: CrewPlanTerminal) -> Bool {
        switch CrewPlanner.origin(of: terminal, hosts: remote.hosts, here: .init(core: remote.server, session: session)) {
        case .here, .unsaid: true
        case .anotherCore, .anotherSession: false
        }
    }

    /// The labels every role's terminal is made with, local or not.
    private func terminalLabels(in workspace: String, label: String, instance: String) -> [String: String] {
        // The id the tab holds until its agent starts is not a conversation: nothing has started under it,
        // and a start that stops here leaves a tab the planner knows is unlaunched (no `crew.agent`),
        // which resumes what is recorded for the role or starts a new conversation, and never this id.
        // So it is not noted as one wooloo names.
        [
            "herdr.space": workspace, "herdr.tab": "\(workspace)-\(tools.hex(4))", "crew.core": instance,
            "crew.project": crew, CoreStructure.spaceLabel: space,
            // A crash after the run leaves enough identity for the planner to recover this role.
            "crew.kind": "claude", "crew.session": tools.uuid(), "crew.tab": label,
        ]
    }

    /// A kept login shell on `machine`, in the role's root there, whose caller is the hub (`CrewRemoteLaunch`).
    func createRemoteTerminal(on machine: String, in workspace: String, label: String, cwd: String) throws -> String {
        guard let hub = remote.hub, let hubAddress = panes[hub] ?? remote.hubAddress else {
            throw CrewLauncher.Failure("could not create tab \"\(label)\" on \(machine): the hub has no terminal to call back")
        }
        guard let planned = remote.hosts.placement(on: machine), planned.role == label else {
            throw CrewLauncher.Failure("could not create tab \"\(label)\" on \(machine): it is not placed there")
        }
        guard !remote.server.isEmpty, let machineCore = remote.cores[machine] else {
            throw CrewLauncher.Failure("could not create tab \"\(label)\" on \(machine): \(remote.server.isEmpty ? "the hub's core" : "its core") "
                + "gave no id, so nothing was started there")
        }
        try checkMachine(machine, is: machineCore, for: label)
        // Who launches it and where, before anything runs: a start that fails after the run leaves a live role, which must not be taken for
        // another session's, nor for one that never ran. Without the note no run is sent. The start holds the project's lock.
        do {
            try CrewHostsStore.update(commonDirectory: commonDirectory, holdingTheLock: true) {
                try $0.launched(planned, on: machine, by: session, core: machineCore)
            }
        } catch CrewHosts.Failure.placementChanged {
            throw CrewLauncher.Failure("could not create tab \"\(label)\" on \(machine): where \(label) runs was changed since the plan was read, "
                + "so nothing was started there. Preview it again")
        } catch {
            throw CrewLauncher.Failure("could not create tab \"\(label)\" on \(machine): could not note which session starts it "
                + "(\(Self.describe(error))), so nothing was started there")
        }
        // The mark next: a machine is given access by this run, so the hub is known to have granted it even if the run fails
        // half way, and without the mark no run is sent.
        let core = try markHub(hubAddress, before: label, on: machine)
        // The last moment: this run is what gives the machine access.
        try checkNoRevoke()
        try checkMachine(machine, is: machineCore, for: label)
        let instance = tools.hex(8)
        let terminal = CrewRemoteLaunch.Terminal(machine: machine, hub: hubAddress, root: cwd, instance: instance, hubCore: core,
                                                 server: remote.server, session: session,
                                                 labels: terminalLabels(in: workspace, label: label, instance: instance))
        let address: String
        do {
            address = try connection.call("terminal.run", CrewRemoteLaunch.runParameters(terminal), as: CoreTerminal.self).address
            remote.granted.insert(machine)
        } catch {
            // A run that failed half way may have given it.
            remote.mayHaveAccess.insert(machine)
            throw CrewLauncher.Failure("could not create tab \"\(label)\" on \(machine): \(Self.describe(error))")
        }
        guard address.hasPrefix(machine + "/") else {
            throw CrewLauncher.Failure("could not create tab \"\(label)\" on \(machine): core started it as \(address), not on that machine")
        }
        // The hub as this machine's core names it goes in the prompt: read now, validated, from the role's own terminal.
        remote.hubNames[label] = try readHubName(of: address, role: label, on: machine)
        return address
    }

    /// Refuses a machine that isn't the one the plan read, by the id of its core: its name may lead to another by now, and the access was accepted for that one.
    private func checkMachine(_ machine: String, is core: String, for label: String) throws {
        func no(_ why: String) -> CrewLauncher.Failure {
            CrewLauncher.Failure("could not create tab \"\(label)\" on \(machine): \(why), so nothing was started there. Preview it again")
        }
        guard let machines = try? CrewMachines.list(on: connection) else { throw no("herdr-core's machines could not be read again") }
        guard let now = machines.first(where: { $0.name == machine }) else { throw no("it is no longer among herdr-core's machines") }
        guard now.id == core else { throw no("it is not the machine it was when the plan was read") }
    }

    /// Labels the hub's own terminal with `crew.remote` on its own core (a machine cannot label it), once per start, and reads the
    /// nonce it was made with. A failure stops the run that would grant the machine access.
    private func markHub(_ hub: String, before label: String, on machine: String) throws -> String? {
        if remote.marked.contains(hub), let known = remote.hubCores[hub] { return known }
        do {
            _ = try connection.call("terminal.label", ["terminal": hub, "labels": [CrewRemoteHub.markLabel: "1"]], as: CrewLauncher.Accepted.self)
            let record = try connection.call("terminal.get", ["terminal": hub], as: CrewPlanTerminal.self)
            remote.marked.insert(hub)
            remote.hubCores[hub] = .some(record.labels["crew.core"])
            // Only a Revoke that can't read core's list needs it, so without it the start goes on.
            do { try noteHub(.init(address: hub, createdMs: record.createdMs, role: remote.hub)) } catch {
                warnings.append("could not note which terminal the hub is (\(Self.describe(error))): a Revoke needs herdr-core's list then")
            }
            return record.labels["crew.core"]
        } catch {
            throw CrewLauncher.Failure("could not create tab \"\(label)\" on \(machine): the hub \(hub) could not be marked "
                                        + "as one that gave access (\(Self.describe(error))), so nothing was started there")
        }
    }

    /// `hc --json get <tN>` on the machine: the `parent` of the role's terminal as the machine's own core reports it, which is the
    /// hub's address there (not the name the hub gives itself). Only a machine name and a terminal id go further.
    private func readHubName(of address: String, role: String, on machine: String) throws -> String {
        switch CrewLauncher.hubName(of: address, on: machine, connection: connection) {
        case .success(let name): return name
        case .failure(let reason):
            throw CrewLauncher.Failure("\(role) was not started on \(machine): could not tell how its core names the hub (\(reason.message)); the terminal \(address) is left as a shell")
        }
    }

    /// The prompt of a role on a machine: the hub is named as that machine's core names it, which is read there, from the role's own
    /// terminal, and validated (`CrewRemoteHub.hubAddress`); a machine that cannot say leaves the role not started.
    func remotePrompt(for role: String, pane: String) throws -> String {
        guard let machine = remote.hosts.machine(of: role), let placement = remote.hosts.placement(on: machine), let hubRole = remote.hub else {
            throw CrewLauncher.Failure("\(role) has no machine or no hub to call back")
        }
        let hub = try remote.hubNames[role] ?? readHubName(of: pane, role: role, on: machine)
        return CrewRemotePrompt.render(manifest, name: role, machine: machine, root: placement.root, hub: hub, hubRole: hubRole)
    }

    /// Writes `text` to `path` on the machine `role` runs on, which has no access to this Mac's files.
    func writeRemote(_ text: String, to path: String, role: String) throws {
        guard let machine = remote.hosts.machine(of: role) else { return }
        do {
            let result = try CrewMachines.write(on: connection, machine: machine, path: path, text: text)
            guard result.succeeded else {
                let why = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw CrewLauncher.Failure("could not write \(path) on \(machine): \(why.isEmpty ? "exit \(result.code.map(String.init) ?? "?")" : why)")
            }
        } catch let failure as CrewLauncher.Failure {
            throw failure
        } catch {
            throw CrewLauncher.Failure("could not write \(path) on \(machine): \(Self.describe(error))")
        }
    }

    /// A role on a machine starts only where its checkout is: the terminal's `foreground.cwd`, which core reads from the
    /// process (the physical directory), equals the root, or what the machine says the root is. The top-level `cwd` says only
    /// where the run asked to start and is not read (`CrewHostsPath`).
    func checkRemoteCheckout(of name: String, in pane: String) throws {
        guard let machine = remote.hosts.machine(of: name), let placement = remote.hosts.placement(on: machine) else { return }
        let since = tools.clock()
        while true {
            try checkCancelled()
            let reported: String?
            do { reported = try connection.call("terminal.get", ["terminal": pane], as: RemoteWhere.self).foreground?.cwd } catch {
                throw CrewLauncher.Failure("could not start \(name) in \(pane): \(Self.describe(error))")
            }
            let comparison = CrewHostsPath.compare(root: placement.root, resolvedRoot: remote.resolved[machine], reported: reported)
            if comparison == .same { return }
            // The first poll of the machine's core may not have happened yet.
            if comparison != .unreported || tools.clock() - since >= tools.timing.shellWait {
                let why = CrewHostsPath.explain(comparison, machine: machine) ?? "its checkout cannot be checked"
                throw CrewLauncher.Failure("\(name) was not started on \(machine): \(why)")
            }
            tools.sleep(tools.timing.poll)
        }
    }

    /// `terminal.get`'s answer, of what the checkout check reads.
    private struct RemoteWhere: Decodable {
        struct Foreground: Decodable { let cwd: String? }
        let foreground: Foreground?
    }
}

extension CrewLauncher {
    /// How the core of `machine` names the hub of the terminal `address` there; the failure is why it can't be told.
    static func hubName(of address: String, on machine: String, connection: CoreConnection) -> Result<String, Failure> {
        guard CrewRemoteMessaging.isPlainAddress(address) else { return .failure(Failure("the address of its terminal is not a machine name and a terminal id")) }
        let line = CrewMachines.posix("hc --json get \(address.dropFirst(machine.count + 1))")
        do {
            let answer = try CrewMachines.exec(on: connection, machine: machine, line: line)
            let parent = answer.succeeded ? CrewRemoteHub.parent(inGetJSON: answer.stdout) : nil
            if let parent, let name = CrewRemoteHub.hubAddress(fromParent: parent) { return .success(name) }
            return .failure(Failure(answer.succeeded ? "its parent is not a machine name and a terminal id" : "exit \(answer.code.map(String.init) ?? "?")"))
        } catch {
            return .failure(Failure(Run.describe(error)))
        }
    }
}

extension CrewHosts {
    /// What `held` says otherwise than this one, in words, of the crew's hub and of where `roles` run: the machine and the root, or that a role runs here. Nil when
    /// nothing did. The session and the core that a launch notes are no change.
    func firstChange(in held: CrewHosts, of roles: [String]) -> String? {
        if let role = roles.first(where: { role in
            let (before, now) = (machine(of: role), held.machine(of: role))
            return before != now || before.flatMap(placement)?.root != now.flatMap(held.placement)?.root
        }) { return "where \(role) runs" }
        return hub == held.hub ? nil : "the crew's hub"
    }
}
