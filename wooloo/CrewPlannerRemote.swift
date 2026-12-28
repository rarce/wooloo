import Foundation

extension CrewPlanner {
    /// Decides the roles the crew's hosts file places on a machine (`docs/crew-remote-hosts.md` §9, task 2.2), once the
    /// plan has decided the local ones, because a remote role calls back the hub, whose terminal it may be starting.
    ///
    /// A role whose prerequisites are all found is planned as any role is: created, or resumed with its recorded
    /// conversation, and started **after** the local roles, so that the hub's terminal exists when it is given as the
    /// remote terminal's `caller`. One with a problem is left alone with the reason, and each problem is a warning. The
    /// consent a start needs is the plan's too: it is part of the token, so the plan the person read is the one that starts.
    ///
    /// A role whose terminal exists is not here: the loop that calls this found it running or stopped, as for any role.
    static func planRemote(_ manifest: CrewManifest,
                           _ deferred: [(role: CrewManifest.Role, recorded: String?, replacing: CrewRemoteHub.Replacement?)],
                           _ remote: CrewRemotePlan.Input, front: HubFront?, state: CrewPlanState, create: inout [String],
                           resumed: inout [String: String], replacing: inout [String: CrewRemoteHub.Replacement],
                           into plan: inout CrewPlan) {
        let roles = manifest.roles.map { CrewRemotePlan.Role(name: $0.name, worktree: $0.worktree) }
        let hub = CrewRemotePlan.hubRole(hosts: remote.hosts, writer: manifest.board.writer, roles: roles)
        var facts = remote.facts
        facts.hub = front?.doubt ?? hubState(hub, in: plan)
        let found = CrewRemotePlan.verdicts(here: remote.here, hosts: remote.hosts, writer: manifest.board.writer, roles: roles, facts: facts,
                                            listed: Set(deferred.filter { $0.replacing != nil }.map(\.role.name)))

        for (role, recorded, replaced) in deferred {
            guard let verdict = found.first(where: { $0.role == role.name }), verdict.ready else {
                let sentences = CrewRemotePlan.warnings(found.filter { $0.role == role.name }, session: remote.here.session)
                plan.verdicts.append((role.name, .leaveAlone(sentences.first ?? "it cannot start on its machine")))
                let nobody = CrewRemotePlan.Problem.noRoleHere.message(role: role.name, machine: "", session: remote.here.session)
                for sentence in sentences where sentence != nobody { plan.steps.append(.warn(sentence)) }
                continue
            }
            if let replaced { replacing[role.name] = replaced }
            if let recorded {
                plan.verdicts.append((role.name, .resume(recorded)))
                resumed[role.name] = recorded
            } else {
                plan.verdicts.append((role.name, .create))
            }
            create.append(role.name)
            if let hub, let request = CrewHostsConsent.required(at: .starting, machine: verdict.machine, hub: hub,
                                                                core: remote.facts.machines?.first { $0.name == verdict.machine }?.id,
                                                                accepted: remote.accepted),
               !plan.consents.contains(request) {
                plan.consents.append(request)
            }
        }
        // A role whose tab is there and stopped is resumed in it as any role is, and still calls the hub back: without a hub
        // that runs or starts with this plan it has no one to call. A warning, not a refusal.
        if facts.hub == .absent {
            let waiting = Set(deferred.map { $0.role.name })
            for (role, verdict) in plan.verdicts where !waiting.contains(role) {
                guard let machine = remote.hosts.machine(of: role) else { continue }
                switch verdict {
                case .resume, .new, .create: plan.steps.append(.warn("\(role) on \(machine) has no lead to call back to"))
                default: break
                }
            }
        }
        // A hub that the file places on a machine is its mistake too, whatever the plan decided for the lead: it runs here, or nothing does.
        if hub == nil, !roles.isEmpty {
            plan.steps.append(.warn(CrewRemotePlan.Problem.noRoleHere.message(role: "", machine: "", session: remote.here.session)))
        } else if let hub, let machine = remote.hosts.machine(of: hub), roles.contains(where: { $0.name == hub }), !deferred.contains(where: { $0.role.name == hub }) {
            plan.steps.append(.warn(CrewRemotePlan.Problem.isTheHub.message(role: hub, machine: machine, session: remote.here.session)))
        }
        // The crew starts anyway: it works, and its board stays as it was.
        if hub != manifest.board.writer, let why = CrewRemotePlan.writerProblem(manifest.board.writer, in: remote.hosts) { plan.steps.append(.warn(why)) }
        // A role the hosts file places that the crew does not have is the file's mistake, said once.
        for verdict in found where verdict.problems.contains(.unknownRole) {
            plan.steps.append(.warn(CrewRemotePlan.Problem.unknownRole.message(role: verdict.role, machine: verdict.machine, session: remote.here.session)))
        }
        // The plan lists the roles in the manifest's order, whoever was decided last.
        let order = Dictionary(uniqueKeysWithValues: roles.enumerated().map { ($1.name, $0) })
        plan.verdicts = plan.verdicts.enumerated().sorted {
            (order[$0.element.role] ?? .max, $0.offset) < (order[$1.element.role] ?? .max, $1.offset)
        }.map(\.element)
    }

    /// The role that is the crew's hub, from the hosts file's `hub` or else the board writer or the first local role.
    static func remoteHubRole(_ manifest: CrewManifest, _ remote: CrewRemotePlan.Input) -> String? {
        CrewRemotePlan.hubRole(hosts: remote.hosts, writer: manifest.board.writer,
                               roles: manifest.roles.map { CrewRemotePlan.Role(name: $0.name, worktree: $0.worktree) })
    }

    /// The crew's live terminals on this core that are its hub: those of the hub's role, and any that carries the mark (it granted access).
    static func liveHubs(in terminals: [CrewPlanTerminal], crew: String, hubRole: String?) -> [CrewPlanTerminal] {
        terminals.filter { CrewStarHealth.isLiveHub($0.star, crew: crew, hubRole: hubRole) }
    }

    /// The hub's live terminal on this core, as an identity: its address and the nonce it was made with. Nil when there is none or when
    /// there are several (`liveHubs`): then none is chosen.
    static func chosenHub(crew: String, hubRole: String?, in remote: CrewRemotePlan.Input) -> CrewRemoteHub.Identity? {
        CrewStarHealth.chosenHub(in: remote.terminals.map(\.star), crew: crew, hubRole: hubRole)
    }

    /// The hub role's live terminal on this core and what is in front of it (`CrewStarHealth.hub`).
    struct HubFront: Equatable {
        let role: String
        let address: String
        let state: CrewStarHealth.Hub

        /// What keeps a role from being started on a machine, whatever the plan decides for the hub's own.
        var doubt: CrewRemotePlan.Hub? {
            switch state {
            case .unknown: .unknown
            case .other(let program): .busy(program)
            case .ended, .shell, .agent: nil
            }
        }

        /// Why the hub's role is neither resumed nor started, for its verdict and for its warning: nothing is typed to a program that is not
        /// its shell, nor to a terminal that nothing is known of.
        var leftAlone: (why: String, warning: String)? {
            switch state {
            case .unknown: (CrewPlanner.noProgram(address), "\(role): \(CrewPlanner.noProgram(address))")
            case .other(let program): ("\(program) is in front, not Claude",
                                       "\(role) (\(address)) has \(program) in front, not Claude: what a role on a machine sends to it is typed there. "
                                           + "Exit it and press Bring Up")
            case .ended, .shell, .agent: nil
            }
        }

        /// What a hub at a shell means for the roles on machines, given what the plan does with it. It always says how to get back a Claude that is
        /// only suspended, which nothing in the terminal's record tells from one that ended.
        func atShell(_ verdict: CrewPlanVerdict?) -> (text: String, untilStarted: Bool) {
            let said = "\(role) (\(address)) is at a shell, not Claude: what a role on a machine sends to it is typed there as a command until "
            let suspended = "If Claude is only suspended there (Ctrl+Z), type fg in it"
            switch verdict {
            case .resume: return (said + "this plan resumes it. \(suspended) instead of starting this plan", true)
            case .new, .create, .repair: return (said + "this plan starts Claude in it. \(suspended) instead of starting this plan", true)
            default: return (said + "Claude runs there again. \(suspended)", false)
            }
        }
    }

    /// Why a terminal that core has no program for yet is left alone: core is bringing it back, or has not looked at it.
    static func noProgram(_ address: String) -> String {
        "\(address) has no program yet, or it could not be read; its role is left as it is. Preview again"
    }

    /// Nil when no role is on a machine, or the hub's role has no live terminal here or more than one.
    static func hubFront(crew: String, hubRole: String?, in remote: CrewRemotePlan.Input?) -> HubFront? {
        guard let remote, let hubRole, remote.hosts.machine(of: hubRole) == nil else { return nil }
        let own = remote.terminals.filter { CrewStarHealth.isLiveHub($0.star, crew: crew, hubRole: hubRole) && $0.label("crew.tab") == hubRole }
        guard own.count == 1, let hub = own.first else { return nil }
        return HubFront(role: hubRole, address: hub.address, state: CrewStarHealth.hub(hub.hubRead))
    }

    /// The live terminals of `role` on `machine`, of those the core lists.
    static func terminals(of role: String, on machine: String, crew: String, in terminals: [CrewPlanTerminal]) -> [CrewPlanTerminal] {
        live(on: machine, crew: crew, in: terminals).filter { $0.label("crew.tab") == role }
    }

    /// The role of a live terminal of the crew on `machine` that is not `role`, of those the core lists. A machine holds one role, so
    /// nothing is started beside it.
    static func otherRole(than role: String, on machine: String, crew: String, in terminals: [CrewPlanTerminal]) -> String? {
        live(on: machine, crew: crew, in: terminals).compactMap { $0.label("crew.tab") }.first { !$0.isEmpty && $0 != role }
    }

    private static func live(on machine: String, crew: String, in terminals: [CrewPlanTerminal]) -> [CrewPlanTerminal] {
        terminals.filter {
            $0.state == "live" && Self.machine(of: $0.address) == machine && Self.crew(of: $0).map { CrewBoardText.same($0, crew) } == true
        }
    }

    /// Why a role that the hosts file places on a machine may not be started, resumed or replaced, whatever else the plan says of it: another role of the
    /// crew runs there, or the core's list does not show it and its machine did not say that it is absent. Nil for a role that is not placed.
    static func remoteRefusal(_ role: String, crew: String, in remote: CrewRemotePlan.Input) -> String? {
        guard let machine = remote.hosts.machine(of: role) else { return nil }
        if let other = otherRole(than: role, on: machine, crew: crew, in: remote.terminals) {
            return "\(role): \(machine) still runs \(other), another role of this crew; stop it first"
        }
        if let placement = remote.hosts.placement(on: machine), placement.session == remote.here.session,
           let now = CrewMachines.newName(of: placement, placedOn: machine, in: remote.facts.machines) {
            return CrewRemotePlan.Problem.renamed(now).message(role: role, machine: machine, session: remote.here.session)
        }
        // It is replaced only on the machine it was launched on, and on another one no session can bring it up or stop it.
        if let placement = remote.hosts.placement(on: machine), CrewMachines.isAnother(machine, than: placement, in: remote.facts.machines) {
            return CrewRemotePlan.Problem.anotherMachine.message(role: role, machine: machine, session: remote.here.session)
        }
        guard terminals(of: role, on: machine, crew: crew, in: remote.terminals).isEmpty else { return nil }
        if let session = heldBy(role, on: machine, in: remote) { return started(role, from: session) }
        return CrewRemotePlan.presenceProblem(on: machine, facts: remote.facts)?.message(role: role, machine: machine, session: remote.here.session)
    }

    // MARK: Which core and session a role comes from (design.md, "Phase 4", H5 and H6)

    private static func started(_ role: String, from session: String) -> String {
        "\(role) was started from session \(session); bring it up from there or stop it first"
    }

    /// The other session that launched the role placed on `machine`, for a role that this core does not list there, until it is released: the
    /// machine it was launched on (the same core, by its id) answers that it does not run there.
    static func heldBy(_ role: String, on machine: String, in remote: CrewRemotePlan.Input) -> String? {
        guard let placement = remote.hosts.placement(on: machine), let session = placement.session, session != remote.here.session else { return nil }
        return placement.core != nil && remote.facts.presence[machine] == .absent ? nil : session
    }

    /// Where a terminal on a machine comes from; what its placement names counts only for the role that is placed there.
    static func origin(of terminal: CrewPlanTerminal, hosts: CrewHosts, here: CrewRemotePlan.Here) -> CrewStarHealth.Origin {
        let placement = placedRole(of: terminal, hosts: hosts).flatMap { _ in machine(of: terminal.address).flatMap { hosts.placement(on: $0) } }
        return CrewStarHealth.origin(labels: terminal.labels, core: here.core, placedSession: placement?.session,
                                     labelsExpected: placement?.core != nil, session: here.session)
    }

    /// `terminals` without those on machines that another core or session launched, which are not this crew's to count: neither its Space nor
    /// its roles' tabs come from them. What runs on a machine is told from the whole list, never from this.
    static func fromHere(_ terminals: [CrewPlanTerminal], hosts: CrewHosts, here: CrewRemotePlan.Here) -> [CrewPlanTerminal] {
        guard !hosts.isEmpty else { return terminals }
        return terminals.filter { terminal in
            guard terminal.address.contains("/") else { return true }
            switch origin(of: terminal, hosts: hosts, here: here) {
            case .here, .unsaid: return true
            case .anotherCore, .anotherSession: return false
            }
        }
    }

    /// A live terminal on a machine that says that it is a role which the hosts file does not place there: the role was taken off or moved while
    /// it ran, the file is gone, or the machine wrote the label. Which core or session it says launched it does not matter.
    struct Claim: Equatable {
        let role: String
        let machine: String
        let address: String
        /// It names the conversation that the plan would resume. Two agents would then work as the role, under one id. A machine can know that
        /// id without having run the role (design.md, "What a machine's row counts for"), so it never holds back the hub.
        let sameConversation: Bool
        /// Which core started it. Two Macs with the project at the same path have the same crew, so the crew's label doesn't say it.
        let origin: CrewStarHealth.Origin
        /// The core's session that lists it, for the commands to run.
        let session: String
        /// The machine where the role is placed, when this may be the role itself: this core started it, and with no list of machines nothing says
        /// whether that machine has another name now. Nil when it is known to be a copy.
        var mayBeOn: String?

        /// An address that isn't a plain one is the machine's own text, and is not shown.
        private var seen: String { "\(machine) has a terminal that says it is \(role)" + (CrewRemoteMessaging.isPlainAddress(address) ? " (\(address))" : "") }

        /// Of a terminal that another core started, or may have: no command that ends it, since it may be the working role of another Mac.
        private var notOurs: String? {
            func maybe(_ session: String?) -> String { "(\(session.map { "its session is called \($0); " } ?? "")it may be on another Mac)" }
            switch origin {
            case .here: return nil
            case .anotherCore(let theirs): return "Another herdr-core started it \(maybe(theirs))"
            case .anotherSession(let theirs): return "Nothing proves that this herdr-core started it \(maybe(theirs))"
            case .unsaid: return "Nothing proves that this herdr-core started it \(maybe(nil))"
            }
        }

        /// It may be the working role, so no command and no advice to close it.
        private var unsure: String? {
            mayBeOn.map { "\(seen). wooloo could not read the machines of this core, so it doesn't know whether that is \(role) itself, on \($0) under another name, "
                + "or a copy of it. Refresh the plan to read them again" }
        }

        /// Why the role is left alone, and the ways out.
        var why: String {
            if let unsure { return unsure }
            if let notOurs {
                return "\(seen) with the conversation that \(role) would resume, so its role is left as it is. \(notOurs). Start a new conversation for \(role)"
            }
            return whyHere
        }

        private var whyHere: String {
            "\(seen) with the conversation that \(role) would resume, and \(CrewHosts.file) does not place \(role) there, so its role is left as it is. "
                + "Start a new conversation for \(role), or close that terminal on \(machine) (its conversation stays there), or take \(machine) out of "
                + "herdr-core with \(CrewMachines.advised("machine rm \(CrewPlanner.shellWord(machine))", session: session)), which only suspends the access it has until it is added again"
        }

        /// What is said when it holds nothing back.
        var warning: String {
            if let unsure { return unsure }
            if let notOurs { return "\(seen). \(notOurs), so it does not count as \(role) here and wooloo leaves it alone" }
            let end = CrewMachines.advised("kill", terminal: address, session: session).map { "(\($0) on this Mac ends it)" } ?? "on \(machine)"
            return "\(seen), and \(CrewHosts.file) does not place \(role) there. It does not count as \(role): if its agent still runs there, close it "
                + "\(end), or two agents work as \(role)"
        }
    }

    /// The claim to `role` that core's list shows, that of the conversation `session` first. A machine that does not answer is not in the list, so
    /// this says nothing of it.
    static func claim(of role: String, resuming session: String?, crew: String, in remote: CrewRemotePlan.Input) -> Claim? {
        // The machine where the role is placed, when it has another name now: what this core started there is the role and no copy, and `remoteRefusal`
        // says what to do.
        let renamed = remote.hosts.machine(of: role).flatMap { machine in
            remote.hosts.placement(on: machine).flatMap { CrewMachines.newName(of: $0, placedOn: machine, in: remote.facts.machines) }
        }
        // With a list that failed and a noted id that can't be told. Without the id the name is all there is.
        let placed = remote.hosts.machine(of: role)
        let unread = remote.facts.machinesUnread && placed.flatMap(remote.hosts.placement(on:))?.core != nil
        let claims = remote.terminals.compactMap { terminal -> Claim? in
            guard terminal.state == "live", let machine = machine(of: terminal.address), placedRole(of: terminal, hosts: remote.hosts) == nil,
                  terminal.label("crew.tab").map({ CrewBoardText.same($0, role) }) == true, crewOf(terminal, is: crew) else { return nil }
            let origin = CrewStarHealth.origin(labels: terminal.labels, core: remote.here.core, placedSession: nil, labelsExpected: true,
                                               session: remote.here.session)
            if origin == .here, machine == renamed { return nil }
            return Claim(role: role, machine: machine, address: terminal.address,
                         sameConversation: session != nil && terminal.label("crew.session") == session,
                         origin: origin, session: remote.here.session, mayBeOn: unread && origin == .here ? placed : nil)
        }
        return claims.first(where: \.sameConversation) ?? claims.first
    }

    /// Why a role that is placed on a machine is left alone when more than one live terminal is its: nothing says which one is, and the other roles
    /// do not wait for it. Nil for a role that is not placed.
    static func several(_ role: String, crew: String, state: CrewPlanState, in remote: CrewRemotePlan.Input) -> String? {
        guard let machine = remote.hosts.machine(of: role) else { return nil }
        let there = terminals(of: role, on: machine, crew: crew, in: remote.terminals).map(\.address)
        let tabs = (state.workspace?.tabs ?? []).filter { !$0.onMachine && CrewBoardText.same($0.label, role) }
        let here = (state.workspace?.panes ?? []).filter { pane in tabs.contains { CrewBoardText.same($0.id, pane.tabID) } }.map(\.id)
        guard !there.isEmpty, there.count + here.count > 1 else { return nil }
        // A machine can make any number of them.
        let named = (here + there).prefix(3).joined(separator: ", ") + (here.count + there.count > 3 ? ", …" : "")
        return "\(role): \(here.count + there.count) live terminals say they are \(role) (\(named)); its role is left as it is. Close all but one"
    }

    /// Why a role that is listed on its machine is not this session's to touch: another core or session launched it, or nothing says which did
    /// and its hub is not on this core. One such terminal is enough, whatever others the role has there. Nil when it may be judged by its hub.
    static func launchedElsewhere(_ role: String, crew: String, in remote: CrewRemotePlan.Input) -> String? {
        guard let machine = remote.hosts.machine(of: role) else { return nil }
        var others: [String] = [], unsaid: [String] = []
        for terminal in terminals(of: role, on: machine, crew: crew, in: remote.terminals) {
            switch origin(of: terminal, hosts: remote.hosts, here: remote.here) {
            case .here: break
            case .anotherCore(let session):
                let called = session.map { "its session is called \($0); " } ?? ""
                return "\(role) was started by another herdr-core (\(called)it may be on another Mac), so its role is left as it is. "
                    + "Bring it up from the wooloo that started it, or stop it on \(machine)"
            case .anotherSession(let session): others.append(started(role, from: session))
            case .unsaid:
                // One that could not be read, or whose hub could not, is a doubt that `CrewRemoteHub.judge` names.
                guard !terminal.unread, let claimed = CrewRemoteHub.claimed(by: terminal.labels),
                      CrewStarHealth.isFoundHere(claimed, status: remote.hubStatuses[claimed.address]) == false else { break }
                unsaid.append("nothing says which session started \(role), and its hub \(claimed.address) is not on this core; "
                    + "bring it up from the session that started it, or stop it")
            }
        }
        return others.first ?? unsaid.first
    }

    /// What `CrewRemoteHub.judge` makes of the role's terminal on its machine, nil when the role has none there (a role that is not
    /// on a machine, or has no live terminal yet).
    static func remoteStanding(_ role: CrewManifest.Role, crew: String, chosen: CrewRemoteHub.Identity?, recorded: String?,
                               in remote: CrewRemotePlan.Input) -> CrewRemoteHub.Standing? {
        guard let machine = remote.hosts.machine(of: role.name), let placement = remote.hosts.placement(on: machine),
              let terminal = terminals(of: role.name, on: machine, crew: crew, in: remote.terminals).first else { return nil }
        let claimed = CrewRemoteHub.claimed(by: terminal.labels)
        let resolved = remote.facts.probes[machine].flatMap { probed -> String? in
            if case .answered(let probe) = probed { return probe.physicalRoot } else { return nil }
        }
        return CrewRemoteHub.judge(role: role.name, machine: machine, terminal: terminal,
                                   status: claimed.flatMap { remote.hubStatuses[$0.address] }, chosen: chosen,
                                   root: placement.root, resolvedRoot: resolved, recorded: recorded)
    }

    /// Whether the hub's terminal is there for a remote role to call back, from what the plan decided for the hub's role.
    private static func hubState(_ hub: String?, in plan: CrewPlan) -> CrewRemotePlan.Hub {
        guard let hub, let verdict = plan.verdicts.first(where: { CrewBoardText.same($0.role, hub) })?.verdict else { return .absent }
        switch verdict {
        case .occupied: return .live
        case .create, .resume, .new: return .startsWithThePlan
        case .noAgent, .repair, .leaveAlone: return .absent
        }
    }

    /// The text of the consents a plan asks for, in the token (so the words read are the words started).
    static func consentDigest(_ consents: [CrewHostsConsent.Request]) -> String? {
        consents.isEmpty ? nil : CrewManifestStore.revision(of: consents.map { "\($0.machine)\n\($0.core ?? "")\n\($0.hub)\n\($0.text)" }.joined(separator: "\n--\n"))
    }
}

// Here and not beside the rest: `wooloo-crew` compiles that file, without the planner.
extension CrewMachines {
    /// `hc` with `words`, between backquotes, for a person to run in a terminal of this Mac. Every text that gives such a command makes it here: it
    /// names the core's session, and drops the socket that would win over it. In a Terminal window `hc` alone reaches the default core, where the
    /// same address may be another terminal. `env` makes it the same line in any shell.
    static func advised(_ words: String, session: String) -> String { "`\(command(words, session: session))`" }

    /// The same command bare, for a line of its own that is copied whole.
    static func command(_ words: String, session: String) -> String { "env -u HC_SOCKET HC_SESSION=\(CrewPlanner.shellWord(session)) hc \(words)" }

    /// `hc` with `verb` on the terminal at `address`, as `command` gives it. Nil when the address isn't a plain one: a machine writes part of it, and it
    /// would run in a shell of this Mac.
    static func command(_ verb: String, terminal address: String, session: String) -> String? {
        CrewRemoteMessaging.isPlainAddress(address) ? command("\(verb) \(address)", session: session) : nil
    }

    /// The same between backquotes.
    static func advised(_ verb: String, terminal address: String, session: String) -> String? {
        command(verb, terminal: address, session: session).map { "`\($0)`" }
    }
}
