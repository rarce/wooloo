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
        let found = CrewRemotePlan.verdicts(hosts: remote.hosts, writer: manifest.board.writer, roles: roles, facts: facts,
                                            listed: Set(deferred.filter { $0.replacing != nil }.map(\.role.name)))

        for (role, recorded, replaced) in deferred {
            guard let verdict = found.first(where: { $0.role == role.name }), verdict.ready else {
                let sentences = CrewRemotePlan.warnings(found.filter { $0.role == role.name })
                plan.verdicts.append((role.name, .leaveAlone(sentences.first ?? "it cannot start on its machine")))
                for sentence in sentences { plan.steps.append(.warn(sentence)) }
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
        // A role the hosts file places that the crew does not have is the file's mistake, said once.
        for verdict in found where verdict.problems.contains(.unknownRole) {
            plan.steps.append(.warn(CrewRemotePlan.Problem.unknownRole.message(role: verdict.role, machine: verdict.machine)))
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
        guard terminals(of: role, on: machine, crew: crew, in: remote.terminals).isEmpty else { return nil }
        return CrewRemotePlan.presenceProblem(on: machine, facts: remote.facts)?.message(role: role, machine: machine)
    }

    /// What `CrewRemoteHub.judge` makes of the role's terminal on its machine, nil when the role has none there (a role that is not
    /// on a machine, or has no live terminal yet).
    static func remoteStanding(_ role: CrewManifest.Role, crew: String, chosen: CrewRemoteHub.Identity?,
                               in remote: CrewRemotePlan.Input) -> CrewRemoteHub.Standing? {
        guard let machine = remote.hosts.machine(of: role.name), let placement = remote.hosts.placement(on: machine),
              let terminal = terminals(of: role.name, on: machine, crew: crew, in: remote.terminals).first else { return nil }
        let claimed = CrewRemoteHub.claimed(by: terminal.labels)
        let resolved = remote.facts.probes[machine].flatMap { probed -> String? in
            if case .answered(let probe) = probed { return probe.physicalRoot } else { return nil }
        }
        return CrewRemoteHub.judge(role: role.name, machine: machine, terminal: terminal,
                                   status: claimed.flatMap { remote.hubStatuses[$0.address] }, chosen: chosen,
                                   root: placement.root, resolvedRoot: resolved)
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
        consents.isEmpty ? nil : CrewManifestStore.revision(of: consents.map { "\($0.machine)\n\($0.hub)\n\($0.text)" }.joined(separator: "\n--\n"))
    }
}
