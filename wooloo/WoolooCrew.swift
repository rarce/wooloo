import CryptoKit
import Foundation

enum CrewOperation: String, Sendable { case inspect, save, plan, start, board, skill, installSkill = "installskill" }

struct CrewReply: Decodable, Sendable {
    struct Role: Decodable, Sendable {
        let name: String
        let agent: String
        let prompt: String?
        let checkout: String?
        let model, effort: String?
    }
    struct Action: Decodable, Sendable {
        let role: String
        let action: String
    }
    struct Instance: Decodable, Sendable {
        let role: String
        let address: String
        let session: String?
    }
    struct Skill: Decodable, Sendable {
        let existing: String?
        let template: String
        let revision: String
    }
    let skill: Skill?
    let board: CrewBoard?
    let topology, memory: String?
    let workers: [String]?
    let instances: [Instance]
    let exists: Bool?
    let revision: String?
    let preview: String?
    let writer: String?
    let version: Int
    let root: String
    let crew: String
    let supported: Bool
    let roles: [Role]
    let steps: [String]?
    let actions: [Action]
    let warnings: [String]

    func workerNames(for prompt: String) -> [String] {
        var names = workers ?? []
        // Older generated tree manifests describe native workers only in the coordinator prompt.
        for line in prompt.split(separator: "\n") where line.hasPrefix("- ") && line.hasSuffix("):") {
            let declaration = line.dropFirst(2)
            if let marker = declaration.range(of: " (task_name: ") ?? declaration.range(of: " (TypeName: ") {
                let name = String(declaration[..<marker.lowerBound])
                if !names.contains(name) && !names.contains(name.replacingOccurrences(of: "-", with: "_")) {
                    names.append(name)
                }
            }
        }
        return names
    }

}

struct CrewDraft: Equatable, Sendable {
    struct Role: Identifiable, Equatable, Sendable {
        let id = UUID()
        var original: String?
        var name: String
        var prompt: String
    }
    var roles: [Role]
    var writer: UUID?

    init(reply: CrewReply) {
        roles = reply.roles.map { Role(original: $0.name, name: $0.name, prompt: $0.prompt ?? "") }
        if reply.exists == false {
            roles = [Role(name: "lead", prompt: "Coordinate the crew, assign tasks, and keep the shared board current.")]
        }
        writer = roles.first(where: { $0.name == reply.writer })?.id ?? roles.first?.id
    }

    var payload: [String: Any] {
        ["writer": roles.first(where: { $0.id == writer })?.name ?? "",
         "roles": roles.map { role -> [String: String] in
            var value = ["name": role.name, "prompt": role.prompt]
            value["original"] = role.original
            return value
         }]
    }
}

enum CrewRoleSymbol {
    static func name(for role: String) -> String {
        var parts = role.lowercased().split { $0 == "-" || $0 == "_" }.map(String.init)
        while let last = parts.last, Int(last) != nil || last == "a" || last == "b" { parts.removeLast() }
        switch parts.last {
        case "lead", "leader", "coordinator": return "flag"
        case "review", "reviewer": return "checkmark.bubble"
        case "dev", "developer", "implementer": return "chevron.left.forwardslash.chevron.right"
        case "design", "designer": return "paintpalette"
        case "research", "researcher": return "magnifyingglass"
        default: return "person"
        }
    }
}

enum CrewRuntime {
    /// Prompts retain the exact executable they were generated with across app moves and updates.
    static func executable(from bundleHelper: URL, in support: URL) throws -> URL {
        let manager = FileManager.default
        let bytes = try Data(contentsOf: bundleHelper, options: .mappedIfSafe)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let directory = support.appendingPathComponent("runtime/crew").appendingPathComponent(digest)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("herdr-crew")
        if manager.isExecutableFile(atPath: destination.path) { return destination }
        let staging = directory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: bundleHelper, to: staging)
        do { try manager.moveItem(at: staging, to: destination) }
        catch { if !manager.isExecutableFile(atPath: destination.path) { throw error } }
        return destination
    }
}

extension CoreSessionBackend {
    func openCrewUp(root: String, space: String, helper: URL) async throws -> String {
        let manifest = try await crew(.inspect, root: root, space: space, helper: helper)
        return try await BlockingWork.run {
            let connection = try self.connectedCrewSession()
            let executable = try CrewRuntime.executable(
                from: helper.deletingLastPathComponent().appendingPathComponent("herdr-crew-up"),
                in: HerdrRuntimePaths.supportRoot)
            let existing = try self.mutate { structure, terminals in
                try structure.claimCrew(manifest.crew, in: space, terminals: terminals)
                return terminals.first { $0.state == "live" && !$0.address.contains("/")
                    && $0.labels["wooloo.crew.up"] == manifest.crew }?.address
            }
            if let existing { return existing }
            // Keep diagnostics visible after up exits. All project-controlled arguments are positional.
            let script = #"""
            "$1" --root "$2" up --no-attach
            printf '\nPress Return to close this terminal.'
            read -r answer
            """#
            let appSpace = self.appSpaceID(of: space)
            let args = ["/usr/bin/env", "-u", "HC_SOCKET", "HC_SESSION=" + self.target.arguments[2],
                        "CREW_HOST=herdr-core", "CREW_HERDR_APP_BIN=/usr/bin/false", "CREW_HC_BIN=" + self.target.executable,
                        // Where a new crew goes; without an app Space, one of its own.
                        "CREW_HC_SPACE=" + (appSpace ?? manifest.crew), "/bin/sh", "-c", script, "crew-up",
                        executable.path, manifest.root]
            let tab = HerdrAppStructure.newTabID()
            var labels = [CoreStructure.spaceLabel: space, "wooloo.crew.up": manifest.crew]
            // Unfiled and wooloo's own Spaces are not the app's: labelled for it, it would make
            // a Space of them.
            if let appSpace {
                labels[HerdrAppStructure.spaceLabel] = appSpace
                labels[HerdrAppStructure.tabLabel] = tab
            }
            let params: [String: Any] = ["argv": args, "name": "up-" + manifest.crew, "cwd": manifest.root,
                                         "labels": labels, "no_parent": true]
            let address = try connection.call("terminal.run", params, as: CoreTerminal.self).address
            try self.mutate { structure, _ in
                guard let destination = structure.spaces.firstIndex(where: { $0.id == space }) else { return }
                if let (s, t) = structure.tab(of: address) {
                    let old = structure.spaces[s].tabs[t]
                    guard old.root == .terminal(address), !old.explicitlyFiled else { return }
                    structure.spaces[s].tabs.remove(at: t)
                }
                structure.spaces[destination].tabs.append(.init(id: tab, name: "Crew up", root: .terminal(address)))
            }
            return address
        }
    }

    /// Phase 1 entry point for the Space controls. The caller supplies the pinned helper.
    func crew(_ operation: CrewOperation, root: String, space: String, helper: URL, draft: CrewDraft? = nil,
              revision: String? = nil, preview: String? = nil, runtimeRoot: URL = HerdrRuntimePaths.supportRoot) async throws -> CrewReply {
        try await BlockingWork.run {
            guard self.target.banner == nil, self.target.arguments.count == 3,
                  self.target.arguments.prefix(2) == ["connect", "--session"] else {
                throw WorkspaceFileError.message("Crew requires a local core connection.")
            }
            let session = self.target.arguments[2]
            let environment = ["CREW_HC_BIN": self.target.executable, "HC_SESSION": session]
            func request(_ operation: CrewOperation, project: String? = nil, terminals: [Any] = []) throws -> CrewReply {
                var payload: [String: Any] = [
                    "version": 1, "operation": operation.rawValue, "root": project ?? root, "space": space, "terminals": terminals
                ]
                payload["appSpace"] = self.appSpaceID(of: space)
                payload["revision"] = revision
                payload["preview"] = preview
                payload["draft"] = draft?.payload
                let input = try JSONSerialization.data(withJSONObject: payload)
                let executable = try (operation == .plan || operation == .start)
                    ? CrewRuntime.executable(from: helper, in: runtimeRoot) : helper
                let data = try WorkspaceFiles.run(executable.path, ["wooloo-v1"], environment: environment,
                                                  input: input, limit: 4 << 20, timeout: operation == .start ? 900 : 30)
                let result = try JSONDecoder().decode(CrewReply.self, from: data)
                guard result.version == 1 else { throw WorkspaceFileError.message("Unsupported Crew protocol.") }
                return result
            }
            if [.inspect, .board, .skill, .installSkill].contains(operation) { return try request(operation) }
            let connection = try self.connectedCrewSession()
            if operation == .save { return try request(.save) }
            let manifest = try request(.inspect)
            if operation == .plan {
                let list = try connection.call("terminal.list", [:], as: CoreListResult.self)
                var terminals: [[String: Any]] = []
                for terminal in list.terminals where terminal.crewID == manifest.crew && !terminal.address.contains("/") {
                    let data = try connection.callRaw("terminal.get", ["terminal": terminal.address])
                    let rpc = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    if let error = rpc?["error"] as? [String: Any] {
                        let kind = (error["data"] as? [String: Any])?["kind"] as? String
                        if kind == "not_found" { continue }
                        throw CoreProtocolError.remote(kind: kind, message: error["message"] as? String ?? "Could not inspect the terminal.")
                    }
                    guard let facts = rpc?["result"] as? [String: Any] else {
                        throw WorkspaceFileError.message("The core did not return terminal details.")
                    }
                    terminals.append(facts)
                }
                return try request(.plan, project: manifest.root, terminals: terminals)
            }
            guard manifest.supported else { throw WorkspaceFileError.message("Crew requires Claude roles and JSON memory.") }
            try self.mutate { structure, terminals in
                try structure.claimCrew(manifest.crew, in: space, terminals: terminals)
            }
            let reply = try request(.start, project: manifest.root)
            // Reconciliation also runs on reconnect if the helper or app exits before this write.
            try self.mutate { _, _ in () }
            return reply
        }
    }
}
