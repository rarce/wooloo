import Foundation

enum CrewOperation: String, Sendable { case inspect, plan, start }

struct CrewReply: Decodable, Sendable {
    struct Role: Decodable, Sendable {
        let name: String
        let agent: String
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
    let instances: [Instance]
    let version: Int
    let root: String
    let crew: String
    let supported: Bool
    let roles: [Role]
    let actions: [Action]
    let warnings: [String]
}

extension CoreSessionBackend {
    /// Phase 1 entry point for the Space controls. The caller supplies the pinned helper.
    func crew(_ operation: CrewOperation, root: String, space: String, helper: URL) async throws -> CrewReply {
        try await BlockingWork.run {
            guard self.target.banner == nil, self.target.arguments.count == 3,
                  self.target.arguments.prefix(2) == ["connect", "--session"] else {
                throw WorkspaceFileError.message("Crew requires a local core connection.")
            }
            let session = self.target.arguments[2]
            let environment = ["CREW_HC_BIN": self.target.executable, "HC_SESSION": session]
            func request(_ operation: CrewOperation, project: String? = nil, terminals: [Any] = []) throws -> CrewReply {
                let input = try JSONSerialization.data(withJSONObject: [
                    "version": 1, "operation": operation.rawValue, "root": project ?? root, "space": space, "terminals": terminals
                ])
                let data = try WorkspaceFiles.run(helper.path, ["wooloo-v1"], environment: environment,
                                                  input: input, limit: 4 << 20, timeout: operation == .start ? 900 : 30)
                let result = try JSONDecoder().decode(CrewReply.self, from: data)
                guard result.version == 1 else { throw WorkspaceFileError.message("Unsupported Crew protocol.") }
                return result
            }
            if operation == .inspect { return try request(.inspect) }
            let connection = try self.connectedCrewSession()
            let manifest = try request(.inspect)
            if operation == .plan {
                let data = try connection.callRaw("terminal.list", ["labels": ["herdr.space": manifest.crew]])
                let rpc = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                guard let result = rpc?["result"] as? [String: Any], let terminals = result["terminals"] as? [Any] else {
                    throw WorkspaceFileError.message("The core did not return its terminals.")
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
