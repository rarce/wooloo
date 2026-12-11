import CryptoKit
import Foundation
import SwiftUI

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

    /// The Space that holds the crew's claim, if any. Reads the layout only: it never opens a transport.
    func crewOwner(of crew: String) async throws -> String? {
        try await BlockingWork.run {
            let connection = try self.connectedCrewSession()
            return try self.arrangement(on: connection).structure.crewSpaces[crew]
        }
    }

    /// Phase 1 entry point for the Space controls. The caller supplies the pinned helper.
    func crew(_ operation: CrewOperation, root: String, space: String, helper: URL, draft: CrewDraft? = nil,
              revision: String? = nil, preview: String? = nil, runtimeRoot: URL = HerdrRuntimePaths.supportRoot,
              cancellation: ProcessCancellation? = nil) async throws -> CrewReply {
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
                                                  input: input, limit: 4 << 20, timeout: operation == .start ? 900 : 30,
                                                  cancellation: operation == .start ? cancellation : nil)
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
            if cancellation?.isCancelled == true { throw CancellationError() }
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

/// What the helper's startup plan says, in words. `create` and `running` are the verbs known
/// today; any other passes through as the helper wrote it.
enum CrewPlanWords {
    static func isRunning(_ action: String) -> Bool { action == "running" }

    /// How a role's action reads in the plan: "Starts in a new terminal", "Already running".
    static func verb(_ action: String) -> String {
        switch action {
        case "create": "Starts in a new terminal"
        case "running": "Already running"
        default: action.capitalized
        }
    }

    /// The roles a start would act on: those not already running.
    static func rolesToStart(_ actions: [CrewReply.Action]) -> [String] {
        actions.filter { !isRunning($0.action) }.map(\.role)
    }

    /// "Will start lead and dev. reviewer is already running." The plan page's first line.
    static func summary(_ actions: [CrewReply.Action]) -> String? {
        guard !actions.isEmpty else { return nil }
        let todo = rolesToStart(actions)
        let running = actions.filter { isRunning($0.action) }.map(\.role)
        var parts: [String] = []
        if !todo.isEmpty { parts.append("Will start \(list(todo)).") }
        if !running.isEmpty { parts.append("\(list(running)) \(running.count == 1 ? "is" : "are") already running.") }
        return parts.joined(separator: " ")
    }

    /// The button that confirms the plan: "Start 2 Roles", or nil when every role already runs.
    static func startTitle(_ actions: [CrewReply.Action]) -> String? {
        let count = rolesToStart(actions).count
        guard count > 0 else { return actions.isEmpty ? "Start Crew" : nil }
        return count == 1 ? "Start 1 Role" : "Start \(count) Roles"
    }

    /// What a finished start did: "Crew started: 2 started, 1 already running."
    static func result(_ actions: [CrewReply.Action]) -> String {
        let started = actions.filter { $0.action == "create" }.count
        let running = actions.filter { isRunning($0.action) }.count
        let other = actions.count - started - running
        var parts: [String] = []
        if started > 0 { parts.append("\(started) started") }
        if other > 0 { parts.append("\(other) recovered") }
        if running > 0 { parts.append("\(running) already running") }
        return parts.isEmpty ? "Crew started." : "Crew started: " + parts.joined(separator: ", ") + "."
    }

    private static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        default: names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }
}

/// A crew start that runs outside any sheet: the sheet starts it and closes, and the Crew tab
/// shows its progress and result. One start at a time per window.
@MainActor
final class CrewStartModel: ObservableObject {
    struct Run: Equatable {
        let identity: [String]
        let space: String
        /// The roles the start will act on.
        let roles: [String]
        /// How many of them have a new live terminal.
        var started = 0
        var cancelling = false
    }

    struct Outcome: Equatable {
        enum Kind: Equatable { case started, stopped, failed }
        let identity: [String]
        let kind: Kind
        let message: String
    }

    @Published private(set) var run: Run?
    @Published private(set) var outcome: Outcome?
    /// Said to VoiceOver on start and on each result.
    var announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    var pollInterval: Duration = .seconds(2)

    private var task: Task<Void, Never>?
    private var cancellation: ProcessCancellation?

    static let stoppedMessage = "Crew start stopped. Roles already started keep running; preview the startup again to recover the rest."

    /// Starts the crew in the background. `space` is the Space's label. `start` runs the helper,
    /// which `cancel()` can stop; `live` names the roles that have a live terminal now. False
    /// while another start runs.
    @discardableResult
    func begin(identity: [String], space: String, roles: [String],
               start: @escaping @MainActor (ProcessCancellation) async throws -> CrewReply,
               live: @escaping @MainActor () async throws -> Set<String>) -> Bool {
        guard run == nil else { return false }
        outcome = nil
        let cancellation = ProcessCancellation()
        self.cancellation = cancellation
        run = Run(identity: identity, space: space, roles: roles)
        announce("Starting the crew in \(space).")
        task = Task { [weak self] in
            let baseline = (try? await live()) ?? []
            let poller = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: self?.pollInterval ?? .seconds(2))
                    guard !Task.isCancelled, let now = try? await live() else { continue }
                    self?.recordStarted(now.subtracting(baseline).intersection(roles).count)
                }
            }
            do {
                let reply = try await start(cancellation)
                poller.cancel()
                self?.finish(identity, .started, CrewPlanWords.result(reply.actions))
            } catch {
                poller.cancel()
                if cancellation.isCancelled || error is CancellationError {
                    self?.finish(identity, .stopped, Self.stoppedMessage)
                } else {
                    self?.finish(identity, .failed, error.localizedDescription
                        + " Some roles may have started; preview the startup again before retrying.")
                }
            }
        }
        return true
    }

    /// Stops the helper. Whatever it already started keeps running.
    func cancel() {
        guard var current = run, !current.cancelling else { return }
        current.cancelling = true
        run = current
        cancellation?.cancel()
    }

    func dismissOutcome() { outcome = nil }

    private func recordStarted(_ count: Int) {
        guard var current = run, current.started != count else { return }
        current.started = count
        run = current
    }

    private func finish(_ identity: [String], _ kind: Outcome.Kind, _ message: String) {
        run = nil
        task = nil
        cancellation = nil
        outcome = Outcome(identity: identity, kind: kind, message: message)
        announce(message)
    }
}
