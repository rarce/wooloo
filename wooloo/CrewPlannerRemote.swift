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
    static func planRemote(_ manifest: CrewManifest, _ deferred: [(role: CrewManifest.Role, recorded: String?)],
                           _ remote: CrewRemotePlan.Input, state: CrewPlanState, create: inout [String],
                           resumed: inout [String: String], into plan: inout CrewPlan) {
        let roles = manifest.roles.map { CrewRemotePlan.Role(name: $0.name, worktree: $0.worktree) }
        let hub = CrewRemotePlan.hubRole(hosts: remote.hosts, writer: manifest.board.writer, roles: roles)
        var facts = remote.facts
        facts.hub = hubState(hub, in: plan)
        let found = CrewRemotePlan.verdicts(hosts: remote.hosts, writer: manifest.board.writer, roles: roles, facts: facts)

        for (role, recorded) in deferred {
            guard let verdict = found.first(where: { $0.role == role.name }), verdict.ready else {
                let sentences = CrewRemotePlan.warnings(found.filter { $0.role == role.name })
                plan.verdicts.append((role.name, .leaveAlone(sentences.first ?? "it cannot start on its machine")))
                for sentence in sentences { plan.steps.append(.warn(sentence)) }
                continue
            }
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
        if hubState(hub, in: plan) == .absent {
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
