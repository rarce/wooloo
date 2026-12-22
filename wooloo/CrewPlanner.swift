import Foundation

/// herdr-crew's plan for a host that owns its Space, ported without I/O: `hc::state_of`,
/// `plan::plan_layout` in embedded mode (herdr-crew 0.16.1 with wooloo's patch, and the
/// recorded conversations of 0.17.0's `up`), `validate_instances` and the preview token of
/// `wooloo-v1`. Everything it needs comes in as values; `CrewPlanInputs` reads them.
enum CrewPlanner {
    struct Failure: LocalizedError, Equatable, Sendable, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
        var errorDescription: String? { description }
    }

    /// What the plan needs to know outside the terminals.
    struct Environment: Equatable, Sendable {
        /// Sessions whose worktree already exists.
        var worktrees: Set<String> = []
        /// The host resumes agents that are gone: a lost agent's tab is left as a shell.
        var resume = true
        /// Each session's last conversation, kept beyond its terminal (`sessions.rs`).
        var recorded: [String: Recorded] = [:]
        /// The conversations wooloo started itself, named after their role; any other one was started
        /// by the helper (`CrewConversationNames`).
        var nativeConversations: Set<String> = []
        /// The digest of the prompt each conversation wooloo started was started with.
        var promptDigests: [String: String] = [:]
        /// The user chose a new conversation for every role over resuming the recorded ones.
        var fresh = false
        /// The roles whose recorded conversation the user chose not to resume, one by one.
        var freshRoles: Set<String> = []
        /// Whether `role` starts a new conversation over the recorded one.
        func startsFresh(_ role: String) -> Bool { fresh || freshRoles.contains { CrewBoardText.same($0, role) } }
        /// The conversation a role with no terminal of its own resumes: the one recorded for it, unless it starts fresh.
        func recordedSession(of role: CrewManifest.Role) -> String? {
            recorded[role.name].flatMap { resume && !startsFresh(role.name) && $0.kind == role.kind ? $0.session : nil }
        }
        var statusExists = false
        /// The current content of `.herdr/status.schema.json`, when there is one.
        var currentSchema: String?
        /// Whether wooloo's skill is installed in the project: roles in worktrees then see it.
        var skillInstalled = false
        /// The Claude options of `.herdr/wooloo-crew.toml`, applied to the roles.
        var claude = CrewClaudeOptions.none
        /// The roles that run on another machine and what is known about them: nil for a crew with none, whose plan is
        /// then what it was (`docs/crew-remote-hosts.md` §11).
        var remote: CrewRemotePlan.Input?
        /// The Space the roles go to; `preview` sets it.
        var place: String

        init(place: String = "") { self.place = place }
    }

    struct Recorded: Equatable, Sendable {
        let kind: CrewManifest.Kind
        let session: String
    }

    static let unsupported = "Wooloo start requires Claude roles and JSON memory"
    static let schemaFile = ".herdr/status.schema.json"
    static let promptsDirectory = ".herdr/prompts"

    // MARK: Terminals

    /// A crew's id, stable for its main checkout (`hc::space_id`).
    static func crewID(root: String) -> String { CrewManifestTransition.crewID(root: root) }

    /// The crew a terminal belongs to: its `crew.project`, or for one made before that label, the
    /// Space named after the project (`hc::crew_of`).
    static func crew(of terminal: CrewPlanTerminal) -> String? {
        CrewStarHealth.crew(of: terminal.labels)
    }

    /// The live terminals of the crew `crew` that a plan reads: those of this core (an address with a
    /// `/` belongs to another machine), and on a machine those of the role that the crew's `hosts` file places there (`placedRole`): any other
    /// `/` address is still left out.
    static func crewTerminals(_ terminals: [CrewPlanTerminal], crew: String, hosts: CrewHosts = CrewHosts()) -> [CrewPlanTerminal] {
        terminals.filter { terminal in
            terminal.state == "live" && (Self.crew(of: terminal).map { CrewBoardText.same($0, crew) } ?? false)
                && (!terminal.address.contains("/") || placedRole(of: terminal, hosts: hosts) != nil)
        }
    }

    /// The role that a terminal on a machine counts for: the one that the hosts file places there, when the terminal says that it is that one.
    /// Nil for any other, and for one of this core. It is the rule of who gets a message (`CrewRemoteMessaging.isRecipient`). A machine writes the labels of its terminals, so what they say decides nothing else: not
    /// another role's tab, agent or conversation, nor the crew's Space (`state`, `placement`, `woolooSpace`).
    static func placedRole(of terminal: CrewPlanTerminal, hosts: CrewHosts) -> String? {
        guard terminal.address.contains("/"), let role = terminal.label("crew.tab"),
              CrewRemoteMessaging.isRecipient(address: terminal.address, role: role, hosts: hosts) else { return nil }
        return role
    }

    /// The machine an address belongs to (`build-box/t4`): nil for one of this core.
    static func machine(of address: String) -> String? {
        address.firstIndex(of: "/").map { String(address[..<$0]) }
    }

    /// A crew stays in the Space its oldest terminal lives in; a new one joins `wanted`, and without
    /// that a Space named after the project (`hc::placement`). A terminal on a machine does not choose it (`placedRole`).
    static func placement(_ terminals: [CrewPlanTerminal], wanted: String?, project: String) -> String {
        var oldest: (created: UInt64, space: String)?
        for terminal in terminals {
            guard !terminal.address.contains("/"), let space = terminal.label("herdr.space"), !space.isEmpty else { continue }
            let created = terminal.createdMs ?? .max
            // The first of equal ages stays, as `min_by_key` keeps it.
            if oldest == nil || created < oldest!.created { oldest = (created, space) }
        }
        return oldest?.space ?? wanted ?? project
    }

    /// The wooloo Space a crew's new terminals go to: the one its oldest terminal is in, like the Space of
    /// `placement`, so that the roles of a crew the helper started stay together; else `wanted`.
    static func woolooSpace(_ terminals: [CrewPlanTerminal], wanted: String) -> String {
        var oldest: (created: UInt64, space: String)?
        for terminal in terminals {
            guard !terminal.address.contains("/"), let space = terminal.label(CoreStructure.spaceLabel), !space.isEmpty else { continue }
            let created = terminal.createdMs ?? .max
            if oldest == nil || created < oldest!.created { oldest = (created, space) }
        }
        return oldest?.space ?? wanted
    }

    /// The crew's state from its Space's terminals, those with `crew.tab` (`hc::state_of`). One on a machine is of the role that is placed
    /// there (`placedRole`), whatever its labels say of its tab and its agent: its tab is its own address, which no tab of this core has.
    static func state(space: String, terminals: [CrewPlanTerminal]) -> CrewPlanState {
        var tabs: [CrewPlanState.Tab] = []
        var panes: [CrewPlanState.Pane] = []
        var agents: [CrewPlanState.Agent] = []
        for terminal in terminals {
            let address = terminal.address
            let onMachine = address.contains("/")
            guard let tab = onMachine ? address : terminal.label("herdr.tab") else { continue }
            if let name = terminal.label("crew.tab"), !tabs.contains(where: { CrewBoardText.same($0.id, tab) }) {
                tabs.append(.init(id: tab, label: name, onMachine: onMachine))
            }
            let session = terminal.label("crew.session").flatMap { $0.isEmpty ? nil : $0 }
            var pane = CrewPlanState.Pane(id: address, tabID: tab, agentSession: session, sessionAgent: terminal.label("crew.kind"))
            let crewAgent = terminal.label("crew.agent").flatMap { onMachine && !$0.isEmpty ? terminal.label("crew.tab") : $0 }
            pane.launchedAgent = crewAgent.flatMap { $0.isEmpty ? nil : $0 }
            pane.hasCore = terminal.label("crew.core").map { !$0.isEmpty } ?? false
            if let name = terminal.label("crew.tab"), let session {
                pane.helperNamed = claudeName(of: terminal).map { $0 == "\(name)-\(session)" } ?? false
            }
            panes.append(pane)
            // An agent runs while something other than the shell is in front and either the crew
            // started it or it reports a status. Right after a core restart a kept terminal has no
            // foreground yet: it is coming back as a shell, so it has no agent.
            let app = terminal.statusApp
            let inFront = terminal.foreground?.pid != nil && !terminal.shellInFront
            if inFront, crewAgent != nil || app != nil {
                agents.append(.init(kind: app.map(kind(ofApp:)) ?? terminal.label("crew.kind"), name: crewAgent,
                                    tabID: tab, paneID: address))
            }
        }
        return CrewPlanState(
            workspace: panes.isEmpty ? nil : .init(id: space, tabs: tabs, panes: panes), agents: agents)
    }

    /// The agent kind from an OSC 7501 `app`.
    static func kind(ofApp app: String) -> String {
        switch app {
        case "claude-code": "claude"
        case "antigravity": "agy"
        default: app
        }
    }

    /// `validate_instances`: a start is refused while two live terminals claim the same role tab or
    /// one tab holds two terminals. Those on machines are not counted: a machine would stop the whole crew with a label, so the plan leaves
    /// only their role alone (`several`).
    static func validateInstances(_ state: CrewPlanState) throws {
        guard let workspace = state.workspace else { return }
        var labels: [[UInt8]] = []
        for tab in workspace.tabs where !tab.onMachine {
            let bytes = Array(tab.label.utf8)
            if labels.contains(bytes) { throw Failure("multiple live terminals claim the same crew role or tab") }
            labels.append(bytes)
        }
        var tabsWithPane: Set<[UInt8]> = []
        for pane in workspace.panes where !tabsWithPane.insert(Array(pane.tabID.utf8)).inserted {
            throw Failure("multiple live terminals claim the same crew role or tab")
        }
    }

    // MARK: Plan

    /// The plan of `manifest` for `state`: `plan_layout` with the host owning the Space.
    static func plan(_ manifest: CrewManifest, state: CrewPlanState, environment e: Environment) throws -> CrewPlan {
        guard manifest.isEditable else { throw Failure(unsupported) }
        let same = CrewBoardText.same
        var plan = CrewPlan()
        let workspace = state.workspace
        let tabs = workspace?.tabs ?? []

        let foreign = tabs.filter { !manifest.isKnownTab($0.label) && state.agent(inTab: $0.id) != nil }
        for tab in foreign {
            plan.steps.append(.warn(
                "tab \"\(tab.label)\" (\(tab.id)) has a live agent that belongs to no role; no agent will be started "
                    + "until it is renamed with its role's label: herdr tab rename \(tab.id) <role>"))
        }

        var create: [String] = []
        var resumed: [String: String] = [:]
        let remote = e.remote.flatMap { $0.hosts.isEmpty ? nil : $0 }
        var deferred: [(role: CrewManifest.Role, recorded: String?, replacing: CrewRemoteHub.Replacement?)] = []
        var replacing: [String: CrewRemoteHub.Replacement] = [:]
        // A crew whose hosts file names no machine any more can still have machines that reach its hub: only that is read of it then.
        let known = e.remote
        let crew = known == nil ? "" : crewID(root: manifest.root)
        let hubRole = known.flatMap { remoteHubRole(manifest, $0) }
        let hubIdentity = known.flatMap { chosenHub(crew: crew, hubRole: hubRole, in: $0) }
        // Two live terminals that are the hub cannot be told apart as the one a role calls back: the roles on machines are left as they are.
        let severalHubs = known.map { liveHubs(in: $0.terminals, crew: crew, hubRole: hubRole).map(\.address) } ?? []
        let ambiguous = severalHubs.count > 1 ? "more than one terminal is the hub (\(severalHubs.joined(separator: ", "))); its role is left as it is" : nil
        if let ambiguous { plan.steps.append(.warn("roles on machines: " + ambiguous)) }
        let front = hubFront(crew: crew, hubRole: hubRole, in: remote)
        // Whether the role is left alone because a machine where it is not placed says that it holds the conversation that this plan would
        // resume. A claim that holds nothing back is still said.
        var saidClaims: Set<String> = []
        func heldByClaim(_ role: String, resuming session: String?) -> Bool {
            saidClaims.insert(role)
            guard let known, let claim = claim(of: role, resuming: session, crew: crew, in: known) else { return false }
            guard claim.sameConversation, hubRole.map({ same($0, role) }) != true else {
                plan.steps.append(.warn(claim.warning))
                return false
            }
            plan.verdicts.append((role, .leaveAlone(claim.why)))
            plan.steps.append(.warn(claim.why))
            // Under another name now, its machine still runs it: nothing is to be started.
            if claim.renamed == nil { plan.freshStartsIt.insert(role) }
            return true
        }
        for role in manifest.roles {
            // What is in front of the hub decides it before what the state reads as an agent does: another program is none.
            if let front, front.role == role.name, let left = front.leftAlone {
                plan.verdicts.append((role.name, .leaveAlone(left.why)))
                plan.steps.append(.warn(left.warning))
                continue
            }
            // Whose role it is comes before anything its hub says: the address of another core's hub is another terminal's here.
            if let remote, let why = launchedElsewhere(role.name, crew: crew, in: remote) {
                plan.verdicts.append((role.name, .leaveAlone(why)))
                plan.steps.append(.warn(why))
                continue
            }
            if let remote, let why = several(role.name, crew: crew, state: state, in: remote) {
                plan.verdicts.append((role.name, .leaveAlone(why)))
                plan.steps.append(.warn(why))
                continue
            }
            // A role on a machine whose own hub is gone is replaced, and one whose hub cannot be told is left alone, before anything
            // else is read of it: only what is known makes a drop (`CrewRemoteHub.judge`).
            if let ambiguous, let remote, remote.hosts.machine(of: role.name) != nil {
                plan.verdicts.append((role.name, .leaveAlone(ambiguous)))
                continue
            }
            // The same for a role on a machine: a terminal with no program yet is not a stopped one, whatever its hub.
            if let remote, let machine = remote.hosts.machine(of: role.name),
               let unknown = terminals(of: role.name, on: machine, crew: crew, in: remote.terminals)
                   .first(where: { !$0.unread && CrewStarHealth.hub($0.hubRead) == .unknown }) {
                plan.verdicts.append((role.name, .leaveAlone(noProgram(unknown.address))))
                plan.steps.append(.warn("\(role.name): \(noProgram(unknown.address))"))
                continue
            }
            if let remote, let standing = remoteStanding(role, crew: crew, chosen: hubIdentity, recorded: e.recordedSession(of: role), in: remote) {
                switch standing {
                case .current: break
                case .leaveAlone(let why):
                    plan.verdicts.append((role.name, .leaveAlone(why)))
                    plan.steps.append(.warn("\(role.name): \(why)"))
                    continue
                case .replace(var replacement):
                    replacement.startsAnew = e.startsFresh(role.name)
                    if heldByClaim(role.name, resuming: replacement.resumes) { continue }
                    if let why = remoteRefusal(role.name, crew: crew, in: remote) {
                        plan.verdicts.append((role.name, .leaveAlone(why)))
                        plan.steps.append(.warn(why))
                        continue
                    }
                    deferred.append((role, replacement.resumes, replacement))
                    continue
                }
            }
            if let agent = state.agents.first(where: { $0.name.map { same($0, role.name) } ?? false }) {
                plan.verdicts.append((role.name, .occupied(describe(agent))))
                warnAgentMismatch(&plan.steps, role: role, agent: agent)
                warnPromptChanged(manifest, role, running: agent, state: state, environment: e, into: &plan)
                continue
            }
            let sameTabs = tabs.filter { same($0.label, role.name) }
            if !sameTabs.isEmpty {
                if let agent = sameTabs.lazy.compactMap({ state.agent(inTab: $0.id) }).first {
                    plan.verdicts.append((role.name, .occupied(describe(agent))))
                    warnAgentMismatch(&plan.steps, role: role, agent: agent)
                    warnPromptChanged(manifest, role, running: agent, state: state, environment: e, into: &plan)
                } else if heldByClaim(role.name, resuming: stoppedConversation(role, tabs: sameTabs, workspace: workspace, environment: e)) {
                } else if let machine = remote?.hosts.machine(of: role.name), remote?.unreachable.contains(machine) == true {
                    // Its record could not be read, so nothing in the list says whether anything runs there: nothing is planned.
                    let why = "\(machine) could not be reached; its role is left as it is"
                    plan.verdicts.append((role.name, .leaveAlone(why)))
                    plan.steps.append(.warn("\(role.name): \(why)"))
                } else if let remote, let why = remoteRefusal(role.name, crew: crew, in: remote) {
                    // Resuming the tab that is here would open the conversation twice if the role runs on its machine.
                    plan.verdicts.append((role.name, .leaveAlone(why)))
                    plan.steps.append(.warn(why))
                } else if let remote, let machine = remote.hosts.machine(of: role.name), let front, let doubt = front.doubt,
                          let problem = CrewRemotePlan.hubProblem(doubt, hub: front.role) {
                    let why = problem.message(role: role.name, machine: machine, session: remote.here.session)
                    plan.verdicts.append((role.name, .leaveAlone(why)))
                    plan.steps.append(.warn(why))
                } else {
                    stoppedTab(manifest, role, tabs: sameTabs, workspace: workspace, environment: e, into: &plan)
                    if let front, front.role == role.name, front.state == .shell {
                        let said = front.atShell(plan.verdicts.last?.verdict)
                        plan.steps.append(.warn(said.text))
                        if said.untilStarted { plan.untilStarted.insert(said.text) }
                    }
                }
                continue
            }
            if heldByClaim(role.name, resuming: e.recordedSession(of: role)) { continue }
            // A machine holds one role of a crew: another one that still runs there is said before anything else, and then a session that
            // launched the role and has not released it.
            if let remote, let machine = remote.hosts.machine(of: role.name),
               otherRole(than: role.name, on: machine, crew: crew, in: remote.terminals) != nil || heldBy(role.name, on: machine, in: remote) != nil,
               let why = remoteRefusal(role.name, crew: crew, in: remote) {
                plan.verdicts.append((role.name, .leaveAlone(why)))
                plan.steps.append(.warn(why))
                continue
            }
            if let first = foreign.first {
                plan.verdicts.append((role.name, .leaveAlone("foreign agent in \"\(first.label)\"")))
                continue
            }
            // A role that runs on a machine is decided once the hub is, below: it needs the hub's terminal to call back.
            if remote?.hosts.machine(of: role.name) != nil {
                deferred.append((role, e.recordedSession(of: role), nil))
                continue
            }
            // A crew whose tabs are gone resumes each role's recorded conversation in a new tab.
            if let recorded = e.recorded[role.name], e.resume, !e.startsFresh(role.name), recorded.kind == role.kind {
                plan.verdicts.append((role.name, .resume(recorded.session)))
                warnPromptChanged(manifest, role, session: recorded.session, resuming: true, environment: e, into: &plan)
                resumed[role.name] = recorded.session
            } else {
                plan.verdicts.append((role.name, .create))
            }
            create.append(role.name)
        }

        // A copy of a role on a machine where it is not placed is said whatever the plan does with the role: also while it runs in its place, since
        // a role can be moved while its old machine does not answer (`CrewPlacementChange`).
        if let known {
            for role in manifest.roles where !saidClaims.contains(role.name) {
                if let claim = claim(of: role.name, resuming: nil, crew: crew, in: known) { plan.steps.append(.warn(claim.warning)) }
            }
        }
        if let remote {
            planRemote(manifest, deferred, remote, front: front, state: state, create: &create, resumed: &resumed, replacing: &replacing, into: &plan)
        }
        // A machine that is no longer named and can still reach the hub is said once, and Revoke is what ends it.
        if let known {
            plan.strays = CrewRemoteHub.strays(in: known.terminals, crew: crew, declared: Set(known.hosts.machines.keys), hub: hubIdentity)
            for machine in plan.strays {
                plan.steps.append(.warn("\(machine) can still reach \(hubRole ?? "the hub") until its terminal is replaced; Revoke ends it"))
            }
        }
        for name in create { tabSteps(manifest, e, &plan.steps, name, replacing: replacing[name]) }
        for name in create {
            let pane = CrewPlanPane.ofTab(name)
            if let session = resumed[name] {
                resumeSteps(manifest, e, &plan.steps, name, pane: pane, session: session)
            } else {
                agentSteps(manifest, e, &plan.steps, name, pane: pane)
            }
        }

        plan.readableNames = readableNames(plan.verdicts, state: state, environment: e, manifest: manifest)

        let schema = CrewBoardSchema.generate(CrewBoardSchema.Input(manifest))
        if e.currentSchema.map({ !same($0, schema) }) ?? true {
            plan.steps.append(.writeSchema(path: join(manifest.root, schemaFile)))
        }
        if !e.statusExists { plan.steps.append(.seedStatus(path: join(manifest.root, manifest.board.file))) }
        return plan
    }

    /// The roles whose conversation is named after the role alone (`CrewConversationNames`): a resumed
    /// one that wooloo started, and a new one while the crew holds no conversation the helper started.
    /// The helper's own `wooloo-peer`, which old prompts cite, finds only conversations named
    /// `<role>-<uuid>`; so one that it started, live (named so) or kept (a pane's `crew.session` or a
    /// recorded session that wooloo did not start), keeps every new conversation of the crew in that
    /// name too. Those that this plan replaces do not count: their old prompts go with them.
    static func readableNames(_ verdicts: [(role: String, verdict: CrewPlanVerdict)], state: CrewPlanState,
                              environment e: Environment, manifest: CrewManifest) -> Set<String> {
        let same = CrewBoardText.same
        var replaced: [String] = []
        for (role, verdict) in verdicts {
            switch verdict {
            case .create, .new: replaced.append(role)
            default: break
            }
        }
        func isReplaced(_ role: String) -> Bool { replaced.contains { same($0, role) } }
        func helperStarted(_ session: String) -> Bool { !e.nativeConversations.contains(session) }
        var helperCrew = false
        if let workspace = state.workspace {
            for pane in workspace.panes where !pane.id.contains("/") && (pane.helperNamed || pane.agentSession.map(helperStarted) == true) {
                // The id an unlaunched tab was made with names no conversation.
                if isUnlaunched(pane) { continue }
                // A recorded agent that is not Claude holds no conversation that gets a name.
                if let agent = pane.sessionAgent, agent != CrewManifest.Kind.claude.rawValue { continue }
                if let tab = workspace.tabs.first(where: { same($0.id, pane.tabID) }), isReplaced(tab.label) { continue }
                helperCrew = true
                break
            }
        }
        if !helperCrew {
            helperCrew = e.recorded.contains { role, record in
                // A record of a role that is no longer in the manifest has no prompt that cites anyone.
                manifest.sessionRole(role) != nil && record.kind == .claude && helperStarted(record.session) && !isReplaced(role)
            }
        }
        var readable: Set<String> = []
        for (role, verdict) in verdicts {
            switch verdict {
            case .create, .new: if !helperCrew { readable.insert(role) }
            case .resume(let session): if !helperStarted(session) { readable.insert(role) }
            default: break
            }
        }
        return readable
    }

    private static func describe(_ agent: CrewPlanState.Agent) -> String {
        agent.name.map { "agent \"\($0)\" in \(agent.paneID)" } ?? "unnamed agent in \(agent.paneID)"
    }

    /// A conversation keeps the prompt it was started with, which Claude recorded and uses again on a resume,
    /// whatever the manifest says now. When the digest kept for the conversation is not the role's prompt
    /// of today, the plan says so and suggests a new conversation. A conversation with no digest (the
    /// helper's, or one from before it was kept) is never compared: nothing says what it was started with.
    private static func warnPromptChanged(_ manifest: CrewManifest, _ role: CrewManifest.Role, session: String,
                                          resuming: Bool, environment e: Environment, into plan: inout CrewPlan) {
        guard role.kind == .claude, let started = e.promptDigests[session],
              started != CrewConversationNames.promptDigest(manifest, role: role) else { return }
        plan.steps.append(.warn(resuming
            ? "\(role.name) resumes a conversation that was started with an earlier prompt, and a resumed "
                + "conversation keeps it; the prompt in the manifest has changed since. Start a new conversation "
                + "for \(role.name) to use the new prompt"
            : "\(role.name) is running a conversation that was started with an earlier prompt; the prompt in the "
                + "manifest has changed since. Save its work and start a new conversation for \(role.name) to use "
                + "the new prompt"))
    }

    private static func warnPromptChanged(_ manifest: CrewManifest, _ role: CrewManifest.Role,
                                          running agent: CrewPlanState.Agent, state: CrewPlanState,
                                          environment e: Environment, into plan: inout CrewPlan) {
        guard agent.kind == CrewManifest.Kind.claude.rawValue,
              let session = state.workspace?.panes.first(where: { $0.id == agent.paneID })?.agentSession else { return }
        warnPromptChanged(manifest, role, session: session, resuming: false, environment: e, into: &plan)
    }

    private static func warnAgentMismatch(_ steps: inout [CrewPlanStep], role: CrewManifest.Role, agent: CrewPlanState.Agent) {
        if let running = agent.kind, !CrewBoardText.same(running, role.kind.rawValue) {
            steps.append(.warn(
                "role \(role.name) is still running \(running); configured agent is \(role.kind.rawValue) for new "
                    + "conversations. Its current instructions have not changed. Save its work and "
                    + "close its tab before running up to start a new conversation with the configured "
                    + "agent; recovery keeps the original agent and context"))
        }
    }

    /// wooloo's own tab of a role that no agent was launched in: `crew.core`, `crew.kind` and the id it was made
    /// with, and no `crew.agent`. The helper's tab before its launch has neither of the first two labels.
    static func isUnlaunched(_ pane: CrewPlanState.Pane) -> Bool {
        pane.hasCore && pane.launchedAgent == nil && pane.agentSession != nil
            && pane.sessionAgent == CrewManifest.Kind.claude.rawValue
    }

    /// What a role's tab that exists with no agent in it holds.
    private struct Stopped {
        /// The first terminal with a conversation of its own.
        let sessionPane: CrewPlanState.Pane?
        /// wooloo's own tab that no agent was launched in, when no other holds a conversation.
        let unlaunched: CrewPlanState.Pane?
        /// The terminal's record, else the one kept beyond it.
        let recorded: (pane: CrewPlanState.Pane, kind: CrewManifest.Kind, session: String)?
    }

    private static func stopped(_ role: CrewManifest.Role, tabs: [CrewPlanState.Tab], workspace: CrewPlanState.Workspace?,
                                environment e: Environment) -> Stopped {
        let tabPanes = (workspace?.panes ?? []).filter { pane in tabs.contains { CrewBoardText.same($0.id, pane.tabID) } }
        // wooloo's own tab that no agent was launched in yet holds the id it was made with, which no
        // conversation has: a start that stopped after making the tab leaves it so, and that id must not
        // shadow what was recorded for the role. Any other session label is offered as it always was.
        let sessionPane = tabPanes.first { $0.agentSession != nil && !isUnlaunched($0) }
        let unlaunched = sessionPane == nil && role.kind == .claude ? tabPanes.first(where: isUnlaunched) : nil
        // The terminal's record, else the one kept beyond it.
        var recorded: (pane: CrewPlanState.Pane, kind: CrewManifest.Kind, session: String)?
        if let pane = sessionPane {
            // A recorded agent that is none of the four kinds is not a record to resume.
            if let session = pane.agentSession, let kind = launchedKind(of: pane, role: role) {
                recorded = (pane, kind, session)
            }
        } else if let pane = tabPanes.first, let record = e.recorded[role.name] {
            recorded = (pane, record.kind, record.session)
        }
        return Stopped(sessionPane: sessionPane, unlaunched: unlaunched, recorded: recorded)
    }

    /// The conversation that `stoppedTab` resumes, nil when it resumes none.
    private static func stoppedConversation(_ role: CrewManifest.Role, tabs: [CrewPlanState.Tab], workspace: CrewPlanState.Workspace?,
                                            environment e: Environment) -> String? {
        guard e.resume, !e.startsFresh(role.name), let recorded = stopped(role, tabs: tabs, workspace: workspace, environment: e).recorded,
              recorded.kind == role.kind else { return nil }
        return recorded.session
    }

    /// A role's tab that exists with no agent in it.
    private static func stoppedTab(_ manifest: CrewManifest, _ role: CrewManifest.Role, tabs: [CrewPlanState.Tab],
                                   workspace: CrewPlanState.Workspace?, environment e: Environment,
                                   into plan: inout CrewPlan) {
        let found = stopped(role, tabs: tabs, workspace: workspace, environment: e)
        let (sessionPane, unlaunched, recorded) = (found.sessionPane, found.unlaunched, found.recorded)
        if e.resume, e.startsFresh(role.name), let (pane, _, _) = recorded {
            plan.verdicts.append((role.name, .new))
            warnUnbound(role, pane: pane, into: &plan)
            agentSteps(manifest, e, &plan.steps, role.name, pane: .existing(pane.id))
            return
        }
        if e.resume, let (pane, kind, session) = recorded, kind == role.kind {
            plan.verdicts.append((role.name, .resume(session)))
            warnPromptChanged(manifest, role, session: session, resuming: true, environment: e, into: &plan)
            warnUnbound(role, pane: pane, into: &plan)
            resumeSteps(manifest, e, &plan.steps, role.name, pane: .existing(pane.id), session: session)
            return
        }
        // Nothing was ever started in it, and nothing was recorded: a new conversation in the same tab. What
        // is recorded for the role, if anything, is resumed above and never replaced.
        if e.resume, recorded == nil, let pane = unlaunched {
            plan.verdicts.append((role.name, .new))
            warnUnbound(role, pane: pane, into: &plan)
            agentSteps(manifest, e, &plan.steps, role.name, pane: .existing(pane.id))
            return
        }
        plan.verdicts.append((role.name, .noAgent))
        let recordedAgent = sessionPane?.sessionAgent
        if let agent = recordedAgent, CrewManifest.Kind(rawValue: agent) == nil {
            plan.steps.append(.warn("tab \(role.name) has no agent; its recorded \(agent) session must be recovered with that agent's own resume command"))
            return
        }
        let recordedKind = recordedAgent.flatMap(CrewManifest.Kind.init(rawValue:)) ?? role.kind
        let session = sessionPane?.agentSession
        switch recordedKind {
        case .codex:
            plan.steps.append(.warn("tab \(role.name) has no agent; use `herdr-crew codex-resume <binding>` in that tab with its saved binding from `herdr-crew codex-list` (recorded session: \(session ?? "unknown"))"))
        case .pi:
            plan.steps.append(.warn(session.map {
                "tab \(role.name) has no agent; restart it there with `pi --session \(shellWord($0))`"
            } ?? "tab \(role.name) has no agent and herdr knows no session; close the tab and run `herdr-crew up` to start it again with its prompt"))
        case .agy:
            plan.steps.append(.warn(session.map {
                "tab \(role.name) has no agent; restart it there with `agy --conversation \(shellWord($0))`"
            } ?? "tab \(role.name) has no agent and herdr knows no session; close the tab and run `herdr-crew up` to start it again with its prompt"))
        case .claude:
            plan.steps.append(.warn(session.map {
                "tab \(role.name) has no agent; restart it there with `claude -r \(shellWord($0)) -n \(role.name)`"
            } ?? "tab \(role.name) has no agent and herdr knows no session; restart it there with `claude -r \(role.name)` and pick its conversation, or, if it never had one, close the tab and run `herdr-crew up`"))
        }
    }

    /// The agent a stopped pane's record is of: its `crew.kind`. **Unlike the helper**, a pane that has no
    /// `crew.kind` at all but was launched for a role (`crew.agent`) holds that Claude role's conversation:
    /// the label came later than the other two, and a crew made before it could not be resumed. A pane
    /// without `crew.agent` never had an agent launched, so there is nothing to resume.
    private static func launchedKind(of pane: CrewPlanState.Pane, role: CrewManifest.Role) -> CrewManifest.Kind? {
        if let agent = pane.sessionAgent { return CrewManifest.Kind(rawValue: agent) }
        return pane.launchedAgent != nil && role.kind == .claude ? .claude : nil
    }

    /// A tab from before `crew.core` runs in a shell that has no `WOOLOO_CREW_INSTANCE`: its agent
    /// resumes, but neither the helper's CLI nor wooloo's can tell which terminal sends. The tab is left
    /// as it is.
    private static func warnUnbound(_ role: CrewManifest.Role, pane: CrewPlanState.Pane, into plan: inout CrewPlan) {
        guard !pane.hasCore else { return }
        plan.steps.append(.warn(
            "tab \(role.name) is not bound to this core (it has no crew.core label), so \(role.name) cannot message its peers; "
                + "close the tab and start again to give \(role.name) a new one"))
    }

    /// `s` as one shell word, quoted only when it needs it, for a command the user copies.
    static func shellWord(_ text: String) -> String {
        let plain = Set("/._-+:".utf8)
        if !text.isEmpty, text.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || plain.contains($0) }) {
            return text
        }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func join(_ root: String, _ relative: String) -> String { CrewBoardPath.join(root, relative) }

    /// Where a role's prompt is: in its checkout, which for a role on a machine is the root it has there.
    static func promptPath(_ manifest: CrewManifest, _ e: Environment, _ name: String) -> String {
        if let machine = e.remote?.hosts.machine(of: name), let placement = e.remote?.hosts.placement(on: machine) {
            return join(placement.root, "\(promptsDirectory)/\(name).txt")
        }
        return promptPath(manifest, name)
    }

    static func promptPath(_ manifest: CrewManifest, _ name: String) -> String {
        join(manifest.root, "\(promptsDirectory)/\(name).txt")
    }

    private static func tabSteps(_ manifest: CrewManifest, _ e: Environment, _ steps: inout [CrewPlanStep], _ name: String,
                                 replacing: CrewRemoteHub.Replacement? = nil) {
        guard let role = manifest.sessionRole(name) else { return }
        if let machine = e.remote?.hosts.machine(of: name), let placement = e.remote?.hosts.placement(on: machine) {
            // Never a worktree: the plan refuses one on a machine (`CrewRemotePlan`).
            if let replacing { steps.append(.dropRemoteTab(replacing)) }
            steps.append(.createRemoteTab(machine: machine, workspace: e.place, label: name, cwd: placement.root))
            return
        }
        var cwd = manifest.root
        if role.worktree, let worktrees = manifest.worktrees {
            let path = join(join(manifest.root, worktrees.dir), name)
            if !e.worktrees.contains(name) {
                steps.append(.createWorktree(name: name, path: path, remote: worktrees.remote, branch: worktrees.branch))
            }
            cwd = path
        }
        steps.append(.createTab(workspace: e.place, label: name, cwd: cwd))
    }

    /// `AgentOptions::args`: the model options of the role, its Claude options from
    /// `.herdr/wooloo-crew.toml`, and the project's checkout when a role in a worktree has wooloo's
    /// skill in it.
    static func agentArguments(_ manifest: CrewManifest, _ e: Environment, _ name: String) -> [String] {
        guard let role = manifest.sessionRole(name) else { return [] }
        var arguments: [String] = []
        for (flag, value) in [("--model", role.claude.model), ("--effort", role.claude.effort),
                              ("--fallback-model", role.claude.fallbackModel)] {
            if let value { arguments += [flag, value] }
        }
        arguments += e.claude.arguments(role: role.name)
        if role.worktree, role.kind == .claude, e.skillInstalled { arguments += ["--add-dir", manifest.root] }
        return arguments
    }

    private static func resumeSteps(_ manifest: CrewManifest, _ e: Environment, _ steps: inout [CrewPlanStep], _ name: String,
                                    pane: CrewPlanPane, session: String) {
        let path = promptPath(manifest, e, name)
        steps.append(.writePrompt(name: name, path: path))
        steps.append(.resumeAgent(args: agentArguments(manifest, e, name), name: name, pane: pane, prompt: path, session: session))
    }

    private static func agentSteps(_ manifest: CrewManifest, _ e: Environment, _ steps: inout [CrewPlanStep], _ name: String,
                                   pane: CrewPlanPane) {
        let path = promptPath(manifest, e, name)
        steps.append(.writePrompt(name: name, path: path))
        steps.append(.startAgent(args: agentArguments(manifest, e, name), name: name, pane: pane, prompt: path,
                                 message: manifest.startMessage(for: name)))
    }

    // MARK: Names in use

    /// A live Claude session of the core, other than `role`'s own terminal, that already carries the
    /// name `role`: peers are found by name, so two of them make `SendMessage` ambiguous.
    static func sessionNameWarnings(_ plan: CrewPlan, manifest: CrewManifest, terminals: [CrewPlanTerminal]) -> [String] {
        var warnings: [String] = []
        for (role, verdict) in plan.verdicts {
            switch verdict {
            case .create, .resume, .repair, .new: break
            case .occupied, .noAgent, .leaveAlone: continue
            }
            // A conversation named `<role>-<uuid>` has a name nothing else carries.
            guard plan.readableNames.contains(role) else { continue }
            for terminal in terminals where terminal.state == "live" && !terminal.address.contains("/") {
                guard claudeName(of: terminal).map({ CrewBoardText.same($0, role) }) ?? false else { continue }
                warnings.append(
                    "another live Claude session in terminal \(terminal.address) is already named \"\(role)\"; "
                        + "SendMessage finds peers by name, so messages to \(role) will not name one session alone. "
                        + "Close it or rename it before starting \(role)")
            }
        }
        return warnings
    }

    /// The arguments of the Claude a terminal runs in front, after the program.
    private static func claudeArguments(of terminal: CrewPlanTerminal) -> ArraySlice<String>? {
        CrewStarHealth.claudeArguments(terminal.foreground?.argv)
    }

    /// The `-n`/`--name` a terminal's Claude was started with.
    static func claudeName(of terminal: CrewPlanTerminal) -> String? {
        guard let arguments = claudeArguments(of: terminal) else { return nil }
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            if argument == "-n" || argument == "--name" { return index + 1 < arguments.endIndex ? arguments[index + 1] : nil }
            for prefix in ["--name=", "-n="] where argument.hasPrefix(prefix) { return String(argument.dropFirst(prefix.count)) }
            index += 1
        }
        return nil
    }

    /// The conversation a terminal's Claude runs: the value of `--resume` or `--session-id`.
    static func claudeConversation(of terminal: CrewPlanTerminal) -> String? {
        guard let arguments = claudeArguments(of: terminal) else { return nil }
        // Only its options: what follows `--` is the first message. `--fork-session` makes a resume run a
        // new conversation, not the one it names.
        let options = Array(arguments.prefix { $0 != "--" })
        guard !options.contains("--fork-session") else { return nil }
        return zip(options, options.dropFirst()).first { $0.0 == "--resume" || $0.0 == "--session-id" }?.1
    }

    // MARK: Preview

    /// A plan, with the token that a start must present to prove it plans the same.
    struct Preview: Equatable, Sendable {
        let plan: CrewPlan
        let warnings: [String]
        let token: String
        let instances: [Instance]
        /// The Claude options the roles start with, when `.herdr/wooloo-crew.toml` sets any.
        var claude: CrewClaudeSummary?
        /// What the person must accept before a role runs on a machine (`CrewHostsConsent`); empty when nothing does.
        var consents: [CrewHostsConsent.Request] = []
        /// What the reply names as steps: the worktrees to create, and the remote terminals to end and make again.
        var steps: [String] {
            plan.steps.compactMap {
                switch $0 {
                case .createWorktree, .dropRemoteTab: $0.text
                default: nil
                }
            }
        }
        var actions: [(role: String, action: String)] { plan.verdicts.map { ($0.role, $0.verdict.action) } }

        struct Instance: Equatable, Sendable {
            let role: String
            let address: String
            let session: String?
        }

        static func == (lhs: Preview, rhs: Preview) -> Bool {
            lhs.plan == rhs.plan && lhs.warnings == rhs.warnings && lhs.token == rhs.token && lhs.instances == rhs.instances
                && lhs.claude == rhs.claude && lhs.consents == rhs.consents
        }
    }

    /// `crew`'s plan from the core's terminals: the crew's own filtered and read, the instances
    /// validated, the plan made and the token taken. `others` are all the live terminals of the
    /// core, for the names in use. `manifestText` is the manifest's source, whose revision the token
    /// holds.
    static func preview(_ manifest: CrewManifest, manifestText: String?, terminals: [CrewPlanTerminal],
                        appSpace: String?, hosts: CrewHosts = CrewHosts(), environment: Environment) throws -> Preview {
        try preview(manifest, manifestText: manifestText, terminals: terminals, appSpace: appSpace, hosts: hosts) { environment }
    }

    /// The same, reading the environment (the worktrees on disk) only after the manifest is known
    /// to be supported and the terminals are valid, in the order the helper refuses things.
    static func preview(_ manifest: CrewManifest, manifestText: String?, terminals: [CrewPlanTerminal],
                        appSpace: String?, hosts: CrewHosts = CrewHosts(),
                        environment makeEnvironment: () throws -> Environment) throws -> Preview {
        guard manifest.isEditable else { throw Failure(unsupported) }
        let crew = crewID(root: manifest.root)
        let own = crewTerminals(terminals, crew: crew, hosts: hosts)
        let space = placement(own, wanted: appSpace, project: crew)
        let state = Self.state(space: space, terminals: own)
        try validateInstances(state)
        var environment = try makeEnvironment()
        environment.place = state.workspace?.id ?? placement([], wanted: appSpace, project: crew)
        let plan = try Self.plan(manifest, state: state, environment: environment)
        let warnings = plan.warnings + sessionNameWarnings(plan, manifest: manifest, terminals: terminals) + environment.claude.notices
        let token = token(revision: manifestText.map(CrewManifestStore.revision(of:)), plan: plan, warnings: warnings, state: state,
                           claude: environment.claude.fingerprint)
        return Preview(plan: plan, warnings: warnings, token: token, instances: instances(of: state),
                       claude: environment.claude.summary, consents: plan.consents)
    }

    /// The crew's terminals, one per role tab, in the order the tabs were found.
    static func instances(of state: CrewPlanState) -> [Preview.Instance] {
        guard let workspace = state.workspace else { return [] }
        return workspace.tabs.compactMap { tab in
            guard let pane = workspace.panes.first(where: { CrewBoardText.same($0.tabID, tab.id) }) else { return nil }
            return Preview.Instance(role: tab.label, address: pane.id, session: pane.agentSession)
        }
    }

    /// The token of a plan: a digest of the manifest's revision, what the plan does and says, and
    /// which conversation each pane holds, and the fingerprint of the Claude options when there is
    /// one. A crew with a Claude role always has one (wooloo's default mode is an option, #502), so the
    /// token is the helper's only for a crew without Claude roles, or whose roles are all left to Claude's
    /// own default mode because this `claude` has no `auto` and nothing else is set. A start whose plan
    /// hashes differently must be previewed again.
    static func token(revision: String?, plan: CrewPlan, warnings: [String], state: CrewPlanState,
                      claude: String? = nil) -> String {
        var sessions = CrewJSON.Object()
        if let panes = state.workspace?.panes {
            var pairs: [(key: String, value: CrewJSON)] = []
            for pane in panes { pairs.append((pane.id, pane.agentSession.map(CrewJSON.string) ?? .null)) }
            sessions = CrewJSON.Object(pairs: pairs)
        }
        let actions = plan.verdicts.map { entry -> CrewJSON in
            CrewJSON.object(CrewJSON.Object(pairs: [("role", .string(entry.role)), ("action", .string(entry.verdict.action))]))
        }
        var items: [CrewJSON] = [
            revision.map(CrewJSON.string) ?? .null,
            .array(actions),
            .array(warnings.map(CrewJSON.string)),
            .array(plan.actions.map { .string($0.text) }),
            state.workspace == nil ? .null : .object(sessions),
        ]
        if let claude { items.append(.string(claude)) }
        // Only a crew with a role on a machine has any, so the token of every other crew is what it was.
        if let consents = consentDigest(plan.consents) { items.append(.string(consents)) }
        let signature = CrewJSON.array(items)
        return CrewManifestStore.revision(of: signature.compact)
    }

    /// A start presents the token of the preview it was confirmed from: refused when the plan since
    /// changed.
    static func validate(token expected: String?, against current: String) throws {
        if let expected, expected != current { throw Failure("The crew plan changed. Preview again before starting.") }
    }
}
