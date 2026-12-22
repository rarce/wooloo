import Foundation

extension CrewPlanner {
    /// The reply of a plan or a start, shaped as the helper's `wooloo-v1` answers, so that the Crew
    /// tab reads it unchanged: the roles and what happens to each, the steps worth showing, the
    /// warnings, the live terminals and, for a plan, the token a start must present.
    static func reply(_ manifest: CrewManifest, revision: String?, actions: [(role: String, action: String)],
                      steps: [String], warnings: [String], instances: [Preview.Instance], preview: String?,
                      claude: CrewClaudeSummary? = nil, consents: [CrewHostsConsent.Request] = [],
                      revoke: CrewReply.Revoke? = nil, freshStartsIt: Set<String> = []) throws -> CrewReply {
        let root = manifest.root
        let roles = manifest.roles.map { role -> [String: Any] in
            let (model, effort) = role.modelAndEffort
            return ["name": role.name, "agent": role.kind.rawValue, "prompt": role.prompt,
                    "checkout": role.worktree ? (CrewLauncherPrompt.worktreePath(manifest, role.name) ?? root) : root,
                    "model": model ?? NSNull(), "effort": effort ?? NSNull()]
        }
        var value: [String: Any] = [
            "version": 1, "root": root, "crew": crewID(root: root), "exists": true, "supported": true,
            "revision": revision ?? NSNull(), "writer": manifest.board.writer, "topology": "Tabs", "memory": "JSON",
            "workers": [String](), "roles": roles, "steps": steps, "warnings": warnings,
            "actions": actions.map { action -> [String: Any] in
                let row: [String: Any] = ["role": action.role, "action": action.action]
                return freshStartsIt.contains(action.role) ? row.merging(["freshStartsIt": true]) { $1 } : row
            },
            "instances": instances.map { ["role": $0.role, "address": $0.address, "session": $0.session ?? NSNull()] as [String: Any] },
        ]
        if let preview { value["preview"] = preview }
        var reply = try JSONDecoder().decode(CrewReply.self, from: JSONSerialization.data(withJSONObject: value))
        reply.claude = claude
        reply.revoke = revoke
        if !consents.isEmpty {
            reply.consents = consents
            reply.consentsFingerprint = consentDigest(consents)
        }
        return reply
    }

    /// The native `plan` of the crew at `root`, the main checkout: its manifest, the terminals of the
    /// core `connection` talks to and the project's files, as a reply with the preview token. Nothing
    /// is written. `session` is the one `connection` talks to. `space` is the wooloo Space the crew is claimed for; a plan does not read it.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func planReply(root: String, space: String, appSpace: String?, fresh: Bool = false,
                          freshRoles: Set<String> = [], session: String, on connection: CoreConnection) throws -> CrewReply {
        try planReply(root: root, appSpace: appSpace, fresh: fresh, freshRoles: freshRoles, session: session, on: connection, host: .live,
                      hostsAcceptance: .files(in: CrewHostsAcceptance.directory(in: HerdrRuntimePaths.supportRoot)))
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func planReply(root: String, appSpace: String?, fresh: Bool, freshRoles: Set<String> = [], session: String,
                          on connection: CoreConnection, host: CrewBoardHost,
                          hostsAcceptance: CrewHostsAcceptance = .none) throws -> CrewReply {
        let bundle = try planBundle(root: root, appSpace: appSpace, fresh: fresh, freshRoles: freshRoles, session: session, on: connection, host: host,
                                    hostsAcceptance: hostsAcceptance)
        let plan = bundle.preview
        // Machines the hosts file no longer names that can still reach the hub: Revoke is offered with what it would do.
        var revoke: CrewReply.Revoke?
        if !plan.plan.strays.isEmpty,
           let found = try CrewLauncher.revocation(root: root, appSpace: appSpace, session: session, on: connection, host: host,
                                                   hostsAcceptance: hostsAcceptance) {
            revoke = CrewReply.Revoke(machines: plan.plan.strays, fingerprint: found.revocation.fingerprint)
        }
        return try reply(bundle.manifest, revision: CrewManifestStore.revision(of: bundle.text, root: root), actions: plan.actions,
                         steps: plan.steps, warnings: plan.warnings, instances: plan.instances, preview: plan.token, claude: plan.claude,
                         consents: plan.consents, revoke: revoke, freshStartsIt: plan.plan.freshStartsIt)
    }
}
