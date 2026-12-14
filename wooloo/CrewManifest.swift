import Foundation

/// A problem in `.herdr/crew.toml`: herdr-crew's message and, when it points at a place, its
/// 1-based line and column (columns in Unicode scalar values, as herdr-crew counts them).
struct CrewManifestError: Error, Equatable, Sendable, CustomStringConvertible {
    let line: Int?
    let column: Int?
    let message: String

    var description: String {
        if let line, let column { return "\(CrewManifest.file):\(line):\(column): \(message)" }
        return "\(CrewManifest.file): \(message)"
    }
}

/// Every problem found in a manifest, in herdr-crew's order; never empty.
struct CrewManifestErrors: Error, Equatable, Sendable, CustomStringConvertible {
    let errors: [CrewManifestError]

    var first: CrewManifestError { errors[0] }
    var description: String { errors.map(\.description).joined(separator: "\n") }
}

/// `.herdr/crew.toml`, read and validated as herdr-crew does (`config.rs`), so that a manifest
/// either tool accepts the other accepts too. Every agent's options are read and checked, but only
/// Claude crews are editable here: see `readOnlyReason`.
struct CrewManifest: Equatable, Sendable {
    static let file = ".herdr/crew.toml"
    static let defaultBoardFile = ".herdr/status.json"
    static let supportedVersion: Int64 = 1
    /// Longest `start_message`, in bytes.
    static let maxStartMessage = 200
    static let placeholders = ["NAME", "REPO", "STATUS", "SCHEMA", "LAUNCHER", "PEERS", "MEMORY", "MEMORY_SCHEMA"]
    /// Placeholders that only have a value in wiki memory mode.
    static let wikiPlaceholders = ["MEMORY", "MEMORY_SCHEMA"]

    enum Kind: String, CaseIterable, Equatable, Sendable {
        case claude, codex, pi, agy
    }

    enum MemoryMode: String, Equatable, Sendable {
        case json, wiki
    }

    /// Claude Code's `--model`, `--effort` and `--fallback-model`.
    struct ClaudeOptions: Equatable, Sendable {
        static let keys = ["model", "effort", "fallback_model"]
        static let efforts = ["low", "medium", "high", "xhigh", "max"]

        var model: String?
        var effort: String?
        var fallbackModel: String?

        /// These options with any unset one taken from `defaults`.
        func inheriting(_ defaults: ClaudeOptions) -> ClaudeOptions {
            ClaudeOptions(model: model ?? defaults.model, effort: effort ?? defaults.effort,
                          fallbackModel: fallbackModel ?? defaults.fallbackModel)
        }

        var problems: [String] {
            var errors: [String] = []
            for (key, value) in [("model", model), ("effort", effort), ("fallback_model", fallbackModel)] {
                guard let value else { continue }
                if let problem = CrewManifest.plainValueProblem(key, value) {
                    errors.append(problem)
                } else if key == "effort", !Self.efforts.contains(value) {
                    errors.append("effort: expected one of \(Self.efforts.joined(separator: ", "))")
                } else if key == "fallback_model", value.split(separator: ",", omittingEmptySubsequences: false)
                    .contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    errors.append("fallback_model: a comma-separated list of model names")
                }
            }
            return errors
        }
    }

    /// Codex launch options, kept so the manifest stays valid; wooloo does not start Codex.
    struct CodexOptions: Equatable, Sendable {
        static let keys = ["model", "profile", "reasoning_effort", "sandbox", "approval_policy", "search", "additional_dirs"]
        static let efforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]

        var model: String?
        var profile: String?
        var reasoningEffort: String?
        var sandbox: String?
        var approvalPolicy: String?
        var search: String?
        var additionalDirs: [String]?

        func inheriting(_ defaults: CodexOptions) -> CodexOptions {
            CodexOptions(model: model ?? defaults.model, profile: profile ?? defaults.profile,
                         reasoningEffort: reasoningEffort ?? defaults.reasoningEffort,
                         sandbox: sandbox ?? defaults.sandbox, approvalPolicy: approvalPolicy ?? defaults.approvalPolicy,
                         search: search ?? defaults.search, additionalDirs: additionalDirs ?? defaults.additionalDirs)
        }

        var problems: [String] {
            var errors: [String] = []
            let values = [("model", model), ("profile", profile), ("reasoning_effort", reasoningEffort),
                          ("sandbox", sandbox), ("approval_policy", approvalPolicy), ("search", search)]
            for (key, value) in values {
                guard let value else { continue }
                if let problem = CrewManifest.plainValueProblem(key, value) {
                    errors.append(problem)
                    continue
                }
                let choices: [String]? = switch key {
                case "reasoning_effort": Self.efforts
                case "sandbox": ["read-only", "workspace-write", "danger-full-access"]
                case "approval_policy": ["on-request", "never"]
                case "search": ["disabled", "cached", "live"]
                default: nil
                }
                if let choices, !choices.contains(value) {
                    errors.append("\(key): expected one of \(choices.joined(separator: ", "))")
                }
                if key == "profile", !value.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }) {
                    errors.append("profile: use only letters, digits, '-' and '_'")
                }
            }
            errors += CrewManifest.directoryProblems(additionalDirs)
            return errors
        }
    }

    /// pi launch options, kept so the manifest stays valid; wooloo does not start pi.
    struct PiOptions: Equatable, Sendable {
        static let keys = ["provider", "model", "thinking"]
        static let thinking = ["off", "minimal", "low", "medium", "high", "xhigh", "max"]

        var provider: String?
        var model: String?
        var thinking: String?

        func inheriting(_ defaults: PiOptions) -> PiOptions {
            PiOptions(provider: provider ?? defaults.provider, model: model ?? defaults.model,
                      thinking: thinking ?? defaults.thinking)
        }

        var problems: [String] {
            var errors: [String] = []
            for (key, value) in [("provider", provider), ("model", model), ("thinking", thinking)] {
                guard let value else { continue }
                if let problem = CrewManifest.plainValueProblem(key, value) {
                    errors.append(problem)
                } else if key == "thinking", !Self.thinking.contains(value) {
                    errors.append("thinking: expected one of \(Self.thinking.joined(separator: ", "))")
                }
            }
            return errors
        }

        /// Checked on the effective options, after a role inherits the project's.
        var launchProblem: String? {
            provider != nil && model == nil ? "provider: requires an effective model in [pi] or [roles.pi]" : nil
        }
    }

    /// Antigravity (`agy`) launch options, kept so the manifest stays valid; wooloo does not start agy.
    struct AgyOptions: Equatable, Sendable {
        static let keys = ["model", "effort", "mode", "sandbox", "additional_dirs"]
        static let efforts = ["low", "medium", "high", "xhigh", "max"]
        static let modes = ["accept-edits", "auto", "plan"]

        var model: String?
        var effort: String?
        var mode: String?
        var sandbox: Bool?
        var additionalDirs: [String]?

        func inheriting(_ defaults: AgyOptions) -> AgyOptions {
            AgyOptions(model: model ?? defaults.model, effort: effort ?? defaults.effort, mode: mode ?? defaults.mode,
                       sandbox: sandbox ?? defaults.sandbox, additionalDirs: additionalDirs ?? defaults.additionalDirs)
        }

        var problems: [String] {
            var errors: [String] = []
            for (key, value) in [("model", model), ("effort", effort), ("mode", mode)] {
                guard let value else { continue }
                if let problem = CrewManifest.plainValueProblem(key, value) {
                    errors.append(problem)
                } else if key == "effort", !Self.efforts.contains(value) {
                    errors.append("effort: expected one of \(Self.efforts.joined(separator: ", "))")
                } else if key == "mode", !Self.modes.contains(value) {
                    errors.append("mode: expected one of \(Self.modes.joined(separator: ", "))")
                }
            }
            errors += CrewManifest.directoryProblems(additionalDirs)
            return errors
        }

        var launchProblem: String? {
            guard let model, effort != nil else { return nil }
            if model.utf8.starts(with: "gemini-pro-orchestrator-".utf8) {
                return "effort: orchestrator models manage reasoning automatically; omit effort"
            }
            if Self.efforts.contains(where: { model.utf8.reversed().starts(with: "-\($0)".utf8.reversed()) }) {
                return "effort: conflicts with a model slug that already ends in an effort level; use the base model name or omit effort"
            }
            return nil
        }
    }

    struct Board: Equatable, Sendable {
        let tab: String
        /// Relative to the root.
        let file: String
        let writer: String
    }

    struct Worktrees: Equatable, Sendable {
        /// Relative to the root.
        let dir: String
        let remote: String
        let branch: String
    }

    /// One `[[codex_workers]]` entry of a `codex_tree` crew.
    struct CodexWorker: Equatable, Sendable {
        let name: String
        let model: String?
        let reasoningEffort: String?
    }

    struct Role: Equatable, Sendable {
        let name: String
        let prompt: String
        let worktree: Bool
        let extra: Bool
        /// Overrides the top-level `start_message`; empty means none for this role.
        let startMessage: String?
        /// The agent it starts: its own `kind`, else the project's.
        let kind: Kind
        /// Effective options: the role's own over the project's.
        let claude: ClaudeOptions
        /// Only what the role's own `[roles.claude]` sets.
        let claudeOverrides: ClaudeOptions
        let codex: CodexOptions
        let pi: PiOptions
        let agy: AgyOptions

        /// The model and effort of the agent this role starts, as herdr-crew reports them.
        var modelAndEffort: (model: String?, effort: String?) {
            switch kind {
            case .claude: (claude.model, claude.effort)
            case .codex: (codex.model, codex.reasoningEffort)
            case .pi: (pi.model, pi.thinking)
            case .agy: (agy.model, agy.effort)
            }
        }
    }

    /// The project root: the main checkout holding `.herdr/crew.toml`.
    let root: String
    let version: Int64
    let codexTree: Bool
    let agyTree: Bool
    let kind: Kind
    /// Project defaults that every role inherits.
    let claude: ClaudeOptions
    let codex: CodexOptions
    let pi: PiOptions
    let agy: AgyOptions
    let label: String
    let board: Board
    let memory: MemoryMode
    let worktrees: Worktrees?
    /// Appended to every role's prompt.
    let commonPrompt: String?
    /// First message of a new conversation, unless the role has its own.
    let startMessage: String?
    let roles: [Role]
    let codexWorkers: [CodexWorker]
    /// The parsed document, with the byte range of every key and value, for editing in place.
    let document: CrewTOML.Table

    var isTree: Bool { codexTree || agyTree }
    var usesWikiMemory: Bool { memory == .wiki }

    /// Whether wooloo can edit and start this crew: Claude roles only, one tab per role and the
    /// JSON board. Others open read only, and herdr-crew still runs them.
    var isEditable: Bool { readOnlyReason == nil }

    /// Why wooloo can't edit this crew, in the words `CrewReply.readOnlyReason` uses; nil when it can.
    var readOnlyReason: String? {
        var reasons: [String] = []
        let others = roles.filter { $0.kind != .claude }
        if !others.isEmpty {
            let agents = Set(others.map { $0.kind.rawValue.capitalized }).sorted()
            reasons.append("\(agents.joined(separator: " and ")) roles (\(others.map(\.name).joined(separator: ", ")))")
        }
        if codexTree { reasons.append("Codex tree topology") }
        if agyTree { reasons.append("agy tree topology") }
        if memory != .json { reasons.append("Wiki memory") }
        guard !reasons.isEmpty else { return nil }
        return "wooloo can’t edit this crew because of its " + reasons.joined(separator: " and ")
            + ". It edits crews of Claude roles with JSON memory. Edit it with herdr-crew, or choose Bring Up in Terminal…"
    }

    func role(_ name: String) -> Role? { roles.first { $0.name == name } }

    /// If `name` is an extra instance (`<role with extra>-N`, N ≥ 2), its base role and number.
    func extraInstance(_ name: String) -> (role: Role, number: Int)? {
        for role in roles where role.extra {
            if let number = Self.extraNumber(name, base: role.name) { return (role, number) }
        }
        return nil
    }

    /// The role that defines a session: the role itself or the base role of an extra instance.
    func sessionRole(_ name: String) -> Role? { role(name) ?? extraInstance(name)?.role }

    /// A session's place in the board and tab order: its role's index and instance number (1 for the role itself).
    func sessionOrder(_ name: String) -> (index: Int, instance: Int)? {
        if let index = roles.firstIndex(where: { $0.name == name }) { return (index, 1) }
        guard let (base, number) = extraInstance(name),
              let index = roles.firstIndex(where: { $0.name == base.name }) else { return nil }
        return (index, number)
    }

    /// Tabs that belong to the crew: its roles, their extra instances and the board.
    func isKnownTab(_ label: String) -> Bool { label == board.tab || sessionOrder(label) != nil }

    /// The first message of a new conversation of `session`: its role's, else the project's. An
    /// empty role value means none.
    func startMessage(for session: String) -> String? {
        guard let role = sessionRole(session) else { return nil }
        let message = role.startMessage ?? startMessage
        return message?.isEmpty == false ? message : nil
    }

    var boardPath: String { (root as NSString).appendingPathComponent(board.file) }

    func worktreePath(_ session: String) -> String? {
        guard let worktrees else { return nil }
        return ((root as NSString).appendingPathComponent(worktrees.dir) as NSString).appendingPathComponent(session)
    }

    /// `[a-z][a-z0-9_-]{0,31}`, the shape of a herdr agent name.
    static func isAgentName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, ("a"..."z").contains(first), name.utf8.count <= 32 else { return false }
        return name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" }
    }

    /// The number N if `name` is `<base>-N` with N ≥ 2 written without leading zeros.
    static func extraNumber(_ name: String, base: String) -> Int? {
        // Bytes, as Rust's `strip_prefix` compares them: a combining mark after the `-` must not
        // merge with it into one Character.
        let prefix = Array(base.utf8) + [UInt8(ascii: "-")]
        let bytes = Array(name.utf8)
        guard bytes.starts(with: prefix) else { return nil }
        let digits = bytes[prefix.count...]
        guard let first = digits.first, first != UInt8(ascii: "0"),
              digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
              let number = UInt32(String(decoding: digits, as: UTF8.self)), number >= 2 else { return nil }
        return Int(number)
    }
}

// MARK: - Parsing and validation

extension CrewManifest {
    /// Parses and validates `text`, the content of `<root>/.herdr/crew.toml`. Unknown keys are all
    /// reported at once; after them, the first malformed value; after that, every problem found.
    static func parse(text: String, root: String) -> Result<CrewManifest, CrewManifestErrors> {
        func at(_ offset: Int?, _ message: String) -> CrewManifestError {
            guard let offset else { return CrewManifestError(line: nil, column: nil, message: message) }
            let (line, column) = CrewTOML.lineColumn(in: text, offset: offset)
            return CrewManifestError(line: line, column: column, message: message)
        }
        let document: CrewTOML.Table
        switch CrewTOML.parse(text) {
        case .success(let table): document = table
        case .failure(let error): return .failure(CrewManifestErrors(errors: [at(error.offset, error.message)]))
        }
        let unknown = unknownKeys(document)
        if !unknown.isEmpty { return .failure(CrewManifestErrors(errors: unknown.map { at($0.offset, $0.message) })) }
        let raw: RawConfig
        do {
            raw = try RawConfig(CrewTOML.Item(value: .table(document), span: 0..<0))
        } catch let failure as Mismatch {
            return .failure(CrewManifestErrors(errors: [at(failure.offset, failure.message)]))
        } catch {
            return .failure(CrewManifestErrors(errors: [at(nil, "\(error)")]))
        }

        var errors: [CrewManifestError] = []
        func err(_ message: String) { errors.append(at(nil, message)) }

        for (key, value) in [("board.file", raw.board.file), ("worktrees.dir", raw.worktrees?.dir)] {
            if let value, let why = relativePathProblem(value) { err("\(key) \(debugQuoted(value)): \(why)") }
        }
        if raw.version != supportedVersion {
            err("version \(raw.version) is not supported (supports \(supportedVersion))")
        }
        if raw.roles.isEmpty { err("roles[] is empty: at least one role is needed") }
        var treeContradiction = false
        var codexTree = false
        switch (raw.codexTree, raw.experimentalCodexTree) {
        case let (a?, b?) where a != b:
            treeContradiction = true
            err("codex_tree and experimental_codex_tree cannot have contradictory values")
        case let (value?, _), let (_, value?): codexTree = value
        default: break
        }
        var agyTree = false
        switch (raw.agyTree, raw.experimentalAgyTree) {
        case let (a?, b?) where a != b:
            err("agy_tree and experimental_agy_tree cannot have contradictory values")
        case let (value?, _), let (_, value?): agyTree = value
        default: break
        }
        if codexTree && agyTree { err("codex_tree and agy_tree cannot both be enabled") }
        func kind(of role: RawRole) -> Kind { role.kind ?? raw.kind }
        if codexTree && (raw.roles.count != 1 || raw.roles.contains { kind(of: $0) != .codex || $0.worktree || $0.extra }) {
            err("codex_tree requires exactly one Codex coordinator without worktree or extra")
        }
        if agyTree && (raw.roles.count != 1 || raw.roles.contains { kind(of: $0) != .agy || $0.worktree || $0.extra }) {
            err("agy_tree requires exactly one agy coordinator without worktree or extra")
        }
        if !codexTree && !treeContradiction && !raw.codexWorkers.isEmpty {
            err("codex_workers applies only with codex_tree = true")
        }
        for (i, worker) in raw.codexWorkers.enumerated() {
            if !isAgentName(worker.name) || worker.name.contains("-") {
                err("codex_workers[\(i)].name \"\(worker.name)\": must match [a-z][a-z0-9_]{0,31}")
            }
            if let j = raw.codexWorkers[..<i].firstIndex(where: { $0.name == worker.name }) {
                err("codex_workers[\(i)].name \"\(worker.name)\" is repeated (already in codex_workers[\(j)])")
            }
            for problem in CodexOptions(model: worker.model, reasoningEffort: worker.reasoningEffort).problems {
                err("codex_workers[\(i)].\(problem)")
            }
        }
        raw.claude.problems.forEach { err("claude.\($0)") }
        raw.codex.problems.forEach { err("codex.\($0)") }
        raw.pi.problems.forEach { err("pi.\($0)") }
        raw.agy.problems.forEach { err("agy.\($0)") }
        for (i, role) in raw.roles.enumerated() {
            role.claude?.problems.forEach { err("roles[\(i)].claude.\($0)") }
            role.codex?.problems.forEach { err("roles[\(i)].codex.\($0)") }
            role.pi?.problems.forEach { err("roles[\(i)].pi.\($0)") }
            role.agy?.problems.forEach { err("roles[\(i)].agy.\($0)") }
            let roleKind = kind(of: role)
            if roleKind == .pi, let problem = (role.pi ?? PiOptions()).inheriting(raw.pi).launchProblem {
                err("roles[\(i)].pi.\(problem)")
            }
            if roleKind == .agy, let problem = (role.agy ?? AgyOptions()).inheriting(raw.agy).launchProblem {
                err("roles[\(i)].agy.\(problem)")
            }
            // pi reads a positional argument that starts with "@" as a file to attach.
            if roleKind == .pi, (role.startMessage ?? raw.startMessage)?.utf8.first == UInt8(ascii: "@") {
                err("roles[\(i)]: the start_message of a pi role must not start with \"@\", which pi would read as a file to attach")
            }
            if !isAgentName(role.name) {
                err("roles[\(i)].name \"\(role.name)\": must match [a-z][a-z0-9_-]{0,31}")
            } else if role.extra && role.name.utf8.count > 29 {
                err("roles[\(i)].name \"\(role.name)\": with extra = true, at most 29 characters to leave room for -NN")
            }
            if let j = raw.roles[..<i].firstIndex(where: { $0.name == role.name }) {
                err("roles[\(i)].name \"\(role.name)\" is repeated (already in roles[\(j)])")
            }
            for other in raw.roles where other.extra && extraNumber(role.name, base: other.name) != nil {
                err("roles[\(i)].name \"\(role.name)\" clashes with the extra instances of \(other.name)")
            }
            if role.name == raw.board.tab {
                err("board.tab \"\(raw.board.tab)\" is the same as the name of roles[\(i)]")
            }
            if role.worktree && raw.worktrees == nil {
                err("roles[\(i)] \(role.name) asks for a worktree but [worktrees] is missing")
            }
        }
        if !raw.roles.isEmpty && !raw.roles.contains(where: { $0.name == raw.board.writer }) {
            err("board.writer \"\(raw.board.writer)\" is not a role in roles[]")
        }
        var worktrees: Worktrees?
        if let raw = raw.worktrees {
            if let slash = raw.base.firstIndex(of: "/"), slash != raw.base.startIndex,
               raw.base.index(after: slash) != raw.base.endIndex {
                worktrees = Worktrees(dir: raw.dir, remote: String(raw.base[..<slash]),
                                      branch: String(raw.base[raw.base.index(after: slash)...]))
            } else {
                err("worktrees.base \"\(raw.base)\": must look like remote/branch")
            }
        }
        var memory = MemoryMode.json
        switch raw.memory {
        case nil, "json"?: break
        case "wiki"?: memory = .wiki
        case let other?: err("memory.mode \"\(other)\": expected \"json\" or \"wiki\"")
        }

        // Placeholders are looked up in the source of each prompt, so that the error points at
        // its line and column.
        let bytes = Array(text.utf8)
        for (place, span) in promptSpans(document) {
            for (offset, name) in placeholderNames(in: Array(bytes[span])) {
                let why: String
                if !placeholders.contains(name) {
                    why = "\(place): unknown placeholder {{\(name)}}"
                } else if memory == .json && wikiPlaceholders.contains(name) {
                    why = "\(place): placeholder {{\(name)}} needs [memory] mode = \"wiki\""
                } else {
                    continue
                }
                errors.append(at(span.lowerBound + offset, why))
            }
        }
        for (place, span, value) in stringSpans(document, key: "start_message") {
            if let why = startMessageProblem(value) { errors.append(at(span.lowerBound, "\(place): \(why)")) }
        }
        if !errors.isEmpty { return .failure(CrewManifestErrors(errors: errors)) }

        return .success(CrewManifest(
            root: root, version: raw.version, codexTree: codexTree, agyTree: agyTree, kind: raw.kind,
            claude: raw.claude, codex: raw.codex, pi: raw.pi, agy: raw.agy, label: raw.label,
            board: Board(tab: raw.board.tab, file: raw.board.file ?? defaultBoardFile, writer: raw.board.writer),
            memory: memory, worktrees: worktrees, commonPrompt: raw.commonPrompt, startMessage: raw.startMessage,
            roles: raw.roles.map { role in
                Role(name: role.name, prompt: role.prompt, worktree: role.worktree, extra: role.extra,
                     startMessage: role.startMessage, kind: role.kind ?? raw.kind,
                     claude: (role.claude ?? ClaudeOptions()).inheriting(raw.claude),
                     claudeOverrides: role.claude ?? ClaudeOptions(),
                     codex: (role.codex ?? CodexOptions()).inheriting(raw.codex),
                     pi: (role.pi ?? PiOptions()).inheriting(raw.pi),
                     agy: (role.agy ?? AgyOptions()).inheriting(raw.agy))
            },
            codexWorkers: raw.codexWorkers.map { CodexWorker(name: $0.name, model: $0.model, reasoningEffort: $0.reasoningEffort) },
            document: document))
    }

    /// Reads and validates `<root>/.herdr/crew.toml` off the main thread; nil when there is none.
    static func read(root: String) async throws -> Result<CrewManifest, CrewManifestErrors>? {
        try await WorkspaceFiles.blocking(on: nil) { try readBlocking(root: root) }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func readBlocking(root: String) throws -> Result<CrewManifest, CrewManifestErrors>? {
        let path = (root as NSString).appendingPathComponent(file)
        // herdr-crew's `load_config` runs `files::validate` first: a symlinked `.herdr` or
        // `crew.toml`, or anything but a regular file, is refused rather than followed.
        let resolved: String
        switch validatePath(root: root, relative: file, kind: .file) {
        case .success(let path): resolved = path
        case .failure(let problem):
            return .failure(CrewManifestErrors(errors: [CrewManifestError(line: nil, column: nil, message: problem.message)]))
        }
        var status = stat()
        guard lstat(resolved, &status) == 0 else { return nil }
        let data = try Data(contentsOf: URL(fileURLWithPath: resolved))
        guard let text = String(data: data, encoding: .utf8) else {
            return .failure(CrewManifestErrors(errors: [CrewManifestError(line: nil, column: nil, message: "stream did not contain valid UTF-8")]))
        }
        return parse(text: text, root: root)
    }

    enum PathKind: Sendable { case file, directory }

    struct PathProblem: Error, Equatable, Sendable { let message: String }

    /// A port of herdr-crew's `files::validate`: every existing component of `relative` below
    /// the canonical root must be a real directory, and the last one a regular file (or
    /// directory), never a symlink. Missing components are allowed. Returns the path under the
    /// canonical root, so `/tmp` aliases on macOS still work.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func validatePath(root: String, relative: String, kind: PathKind) -> Result<String, PathProblem> {
        let shown = (root as NSString).appendingPathComponent(relative)
        if let why = relativePathProblem(relative) { return .failure(PathProblem(message: "\(shown): \(why)")) }
        guard let canonical = realpath(root, nil) else {
            return .failure(PathProblem(message: String(cString: strerror(errno))))
        }
        var current = String(cString: canonical)
        free(canonical)
        let slash = UInt8(ascii: "/"), dot = UInt8(ascii: ".")
        let components = Array(relative.utf8).split(separator: slash, omittingEmptySubsequences: true)
            .filter { !$0.elementsEqual([dot]) }
        for (index, component) in components.enumerated() {
            current += "/" + String(decoding: component, as: UTF8.self)
            let directory = index + 1 < components.count || kind == .directory
            var status = stat()
            if lstat(current, &status) != 0 {
                if errno == ENOENT { continue }
                return .failure(PathProblem(message: "could not inspect \(current): \(String(cString: strerror(errno)))"))
            }
            let type = status.st_mode & S_IFMT
            if type == S_IFLNK { return .failure(PathProblem(message: "\(current) must not be a symlink")) }
            if directory ? type != S_IFDIR : type != S_IFREG {
                return .failure(PathProblem(message: "\(current) must be a regular \(directory ? "directory" : "file")"))
            }
        }
        return .success(current)
    }

    // MARK: Checks

    /// A value passed as its own argument: nonempty, one line, and not readable as an option.
    fileprivate static func plainValueProblem(_ key: String, _ value: String) -> String? {
        value.isEmpty || value.utf8.first == UInt8(ascii: "-") || value.unicodeScalars.contains(where: isControl)
            ? "\(key): must be a nonempty value without control characters or a leading '-'" : nil
    }

    fileprivate static func directoryProblems(_ directories: [String]?) -> [String] {
        (directories ?? []).compactMap { directory in
            if directory.isEmpty || directory.unicodeScalars.contains(where: isControl) {
                return "additional_dirs: paths must be nonempty UTF-8 without control characters"
            }
            if directory.utf8.first != UInt8(ascii: "/"), let problem = relativePathProblem(directory) {
                return "additional_dirs: \(problem)"
            }
            return nil
        }
    }

    /// Rust's `char::is_control`: the C0 and C1 controls and DEL.
    static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
    }

    /// Why a path from the manifest does not name something strictly inside the checkout.
    static func relativePathProblem(_ path: String) -> String? {
        // Rust's `Path::components` splits bytes on `/`; Swift's `split` and `hasPrefix` compare
        // Characters, so `/` followed by a combining mark would not count as a separator.
        let slash = UInt8(ascii: "/"), dot = UInt8(ascii: ".")
        let bytes = Array(path.utf8)
        let components = bytes.split(separator: slash, omittingEmptySubsequences: true).filter { $0.elementsEqual([dot]) == false }
        if bytes.first == slash || components.contains(where: { $0.elementsEqual([dot, dot]) }) {
            return "must be relative to the project, without .."
        }
        if components.isEmpty { return "must name a path inside the project" }
        let git = Array(".git".utf8)
        let isGit: (ArraySlice<UInt8>) -> Bool = { component in
            component.count == git.count && zip(component, git).allSatisfy { a, b in
                (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(a) ? a + 32 == b : a == b
            }
        }
        if components.contains(where: isGit) { return "must not point inside Git metadata (.git)" }
        return nil
    }

    /// Why a `start_message` cannot be an agent's first prompt: herdr types it into the shell, so
    /// it must be one line, and a leading `-` would read as an option. Empty is allowed.
    static func startMessageProblem(_ message: String) -> String? {
        if message.unicodeScalars.contains(where: isControl) { return "must be one line, without control characters" }
        if message.utf8.count > maxStartMessage { return "\(message.utf8.count) bytes, at most \(maxStartMessage)" }
        if message.utf8.first == UInt8(ascii: "-") { return "must not start with \"-\", which the agent would read as an option" }
        return nil
    }

    /// Each `{{NAME}}` in `source`: its byte offset and the name between the braces.
    static func placeholderNames(in source: [UInt8]) -> [(offset: Int, name: String)] {
        var found: [(Int, String)] = []
        var from = 0
        let open = UInt8(ascii: "{"), close = UInt8(ascii: "}")
        func find(_ byte: UInt8, after start: Int) -> Int? {
            var index = start
            while index + 1 < source.count {
                if source[index] == byte && source[index + 1] == byte { return index }
                index += 1
            }
            return nil
        }
        while let start = find(open, after: from) {
            guard let end = find(close, after: start + 2) else { break }
            found.append((start, String(decoding: source[(start + 2)..<end], as: UTF8.self)))
            from = end + 2
        }
        return found
    }

    /// Unknown keys of every table herdr-crew knows, by position. Checked before the types so
    /// that all of them are reported at once.
    private static func unknownKeys(_ root: CrewTOML.Table) -> [(offset: Int, message: String)] {
        let rootKeys = ["codex_tree", "experimental_codex_tree", "agy_tree", "experimental_agy_tree", "version", "kind",
                        "claude", "codex", "pi", "agy", "workspace", "board", "memory", "worktrees", "common_prompt",
                        "start_message", "roles", "codex_workers"]
        let agentKeys: [(String, [String])] = [("claude", ClaudeOptions.keys), ("codex", CodexOptions.keys),
                                               ("pi", PiOptions.keys), ("agy", AgyOptions.keys)]
        let tableKeys = Dictionary(uniqueKeysWithValues: agentKeys + [
            ("workspace", ["label"]), ("board", ["tab", "file", "writer"]), ("memory", ["mode"]), ("worktrees", ["dir", "base"]),
        ])
        let roleKeys = ["name", "prompt", "worktree", "extra", "start_message", "kind", "claude", "codex", "pi", "agy"]
        var found: [(Int, String)] = []
        func check(_ table: CrewTOML.Table, _ known: [String], _ place: String) {
            for entry in table.entries where !known.contains(entry.key.name) {
                found.append((entry.key.span.lowerBound, "unknown key \"\(entry.key.name)\" in \(place)"))
            }
        }
        check(root, rootKeys, "the top level")
        for entry in root.entries {
            let key = entry.key.name
            if let known = tableKeys[key] {
                if let table = entry.item.table { check(table, known, "[\(key)]") }
            } else if key == "codex_workers", let items = entry.item.array?.items {
                for (i, item) in items.enumerated() {
                    if let table = item.table { check(table, ["name", "model", "reasoning_effort"], "codex_workers[\(i)]") }
                }
            } else if key == "roles", let items = entry.item.array?.items {
                for (i, item) in items.enumerated() {
                    guard let table = item.table else { continue }
                    check(table, roleKeys, "roles[\(i)]")
                    for (agent, known) in agentKeys {
                        if let options = table[agent]?.table { check(options, known, "roles[\(i)].\(agent)") }
                    }
                }
            }
        }
        return found.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element)
    }

    /// The role tables, in file order.
    private static func roleTables(_ root: CrewTOML.Table) -> [CrewTOML.Table] {
        (root["roles"]?.array?.items ?? []).compactMap(\.table)
    }

    /// `common_prompt` and each `roles[i].prompt` that is a string, with the range of its value.
    private static func promptSpans(_ root: CrewTOML.Table) -> [(String, Range<Int>)] {
        var spans: [(String, Range<Int>)] = []
        if let item = root["common_prompt"], item.string != nil { spans.append(("common_prompt", item.span)) }
        for (i, role) in roleTables(root).enumerated() {
            if let item = role["prompt"], item.string != nil { spans.append(("roles[\(i)].prompt", item.span)) }
        }
        return spans.sorted { $0.1.lowerBound < $1.1.lowerBound }
    }

    /// The top-level `key` and each `roles[i].<key>` that is a string: place, range and value.
    private static func stringSpans(_ root: CrewTOML.Table, key: String) -> [(String, Range<Int>, String)] {
        var spans: [(String, Range<Int>, String)] = []
        if let item = root[key], let value = item.string { spans.append((key, item.span, value)) }
        for (i, role) in roleTables(root).enumerated() {
            if let item = role[key], let value = item.string { spans.append(("roles[\(i)].\(key)", item.span, value)) }
        }
        return spans.sorted { $0.1.lowerBound < $1.1.lowerBound }
    }

    /// A string as Rust's `{:?}` writes it, for messages that quote a value.
    static func debugQuoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case "\n": out += "\\n"
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\0": out += "\\0"
            default:
                // Rust's `escape_debug`: anything not printable (controls, format, private use,
                // unassigned, separators other than the ASCII space) and every grapheme-extending
                // mark, such as a combining accent, anywhere in the string.
                let category = scalar.properties.generalCategory
                if isControl(scalar) || scalar.properties.isGraphemeExtend
                    || (scalar != " " && category == .spaceSeparator)
                    || [.format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate].contains(category) {
                    out += "\\u{\(String(scalar.value, radix: 16))}"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}

// MARK: - Root resolution

extension CrewManifest {
    /// The main checkout of the repository holding `directory`, where `.herdr/crew.toml` lives,
    /// resolved as herdr-crew does (`git::main_root`): a linked worktree maps to its main checkout,
    /// a main checkout or a submodule to its own top level. Local directories only.
    static func mainRoot(of directory: String) async throws -> String {
        try await WorkspaceFiles.blocking(on: nil) { try mainRootBlocking(of: directory) }
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func mainRootBlocking(of directory: String) throws -> String {
        func git(_ path: String, _ args: [String]) throws -> String {
            let location = WorkspaceFileLocation(machine: nil, session: "", workspaceID: "", workspaceLabel: "", root: path)
            let data = try WorkspaceFiles.git(location, args, limit: 64_000)
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        func canonical(_ path: String) -> String? {
            guard let pointer = Darwin.realpath(path, nil) else { return nil }
            defer { free(pointer) }
            return String(cString: pointer)
        }
        if (try? git(directory, ["rev-parse", "--is-bare-repository"])) == "true" {
            throw WorkspaceFileError.message("\(directory) is a bare repository; crew needs a working checkout")
        }
        guard let commonDir = try? git(directory, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) else {
            throw WorkspaceFileError.message("\(directory) is not inside a git repository")
        }
        let unresolved = WorkspaceFileError.message("cannot locate the main checkout for \(directory); run crew from the main checkout")
        guard let common = canonical(commonDir) else { throw unresolved }
        let gitDirPath = try git(directory, ["rev-parse", "--path-format=absolute", "--git-dir"])
        guard let gitDir = canonical(gitDirPath) else { throw unresolved }
        // Main checkouts and submodules can keep their metadata somewhere else entirely.
        if gitDir == common { return try git(directory, ["rev-parse", "--show-toplevel"]) }
        // A linked worktree normally has its main checkout beside the shared .git directory;
        // verify it so relocated metadata cannot select an unrelated repository.
        let candidate = (common as NSString).deletingLastPathComponent
        guard let root = try? git(candidate, ["rev-parse", "--show-toplevel"]),
              let rootGitDir = try? git(root, ["rev-parse", "--path-format=absolute", "--git-dir"]),
              canonical(rootGitDir) == common else { throw unresolved }
        return root
    }
}

// MARK: - Typed reading (herdr-crew's serde structs)

/// A value of the wrong type or shape, with serde's message and where it is.
private struct Mismatch: Error {
    let message: String
    let offset: Int
}

/// How serde names a value it did not expect.
private func unexpected(_ item: CrewTOML.Item) -> String {
    switch item.value {
    case .string(let text): return "string \(CrewManifest.debugQuoted(text))"
    case .integer(let integer):
        if let value = integer.value { return "integer `\(value)`" }
        return "integer `\(bigDecimal(integer))` as i128"
    case .float(let float): return "floating point `\(rustFloat(float.value))`"
    case .boolean(let value): return "boolean `\(value)`"
    case .datetime, .table: return "map"
    case .array: return "sequence"
    }
}

private func mismatch(_ item: CrewTOML.Item, _ expected: String) -> Mismatch {
    Mismatch(message: "invalid type: \(unexpected(item)), expected \(expected)", offset: item.span.lowerBound)
}

/// An integer too large for 64 bits, in decimal.
private func bigDecimal(_ integer: CrewTOML.Integer) -> String {
    var negative = false
    var digits = Substring(integer.digits)
    if digits.first == "-" || digits.first == "+" {
        negative = digits.first == "-"
        digits = digits.dropFirst()
    }
    var decimal: [UInt8] = [0] // little-endian base-10 digits
    for character in digits {
        guard var carry = character.hexDigitValue else { continue }
        for index in decimal.indices {
            let value = Int(decimal[index]) * integer.radix + carry
            decimal[index] = UInt8(value % 10)
            carry = value / 10
        }
        while carry > 0 {
            decimal.append(UInt8(carry % 10))
            carry /= 10
        }
    }
    while decimal.count > 1, decimal.last == 0 { decimal.removeLast() }
    return (negative ? "-" : "") + decimal.reversed().map(String.init).joined()
}

/// A float as Rust's `Display` writes it, with `.0` for whole numbers, as serde quotes it.
private func rustFloat(_ value: Double) -> String {
    if value.isNaN { return "NaN" }
    if value.isInfinite { return value < 0 ? "-inf" : "inf" }
    var text = "\(value)"
    let negative = text.hasPrefix("-")
    if negative { text.removeFirst() }
    if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
        let exponent = Int(text[text.index(after: e)...]) ?? 0
        let mantissa = String(text[..<e])
        let parts = mantissa.split(separator: ".", omittingEmptySubsequences: false)
        var digits = String(parts[0]) + (parts.count > 1 ? String(parts[1]) : "")
        let point = parts[0].count + exponent
        if point >= digits.count {
            text = digits + String(repeating: "0", count: point - digits.count)
        } else if point <= 0 {
            text = "0." + String(repeating: "0", count: -point) + digits
        } else {
            digits.insert(".", at: digits.index(digits.startIndex, offsetBy: point))
            text = digits
        }
    }
    if !text.contains(".") { text += ".0" }
    return (negative ? "-" : "") + text
}

/// Reads one struct's fields from a table as serde does: entries in key order, then the first
/// missing required field.
private struct Fields {
    let table: CrewTOML.Table
    let span: Range<Int>

    init(_ item: CrewTOML.Item, name: String) throws {
        guard let table = item.table else { throw mismatch(item, "struct \(name)") }
        self.table = table
        span = item.span
    }

    /// The entries, in the order serde visits them.
    var entries: [(key: String, value: CrewTOML.Item)] { table.entries.map { ($0.key.name, $0.item) } }

    func require<T>(_ value: T?, _ name: String) throws -> T {
        guard let value else { throw Mismatch(message: "missing field `\(name)`", offset: span.lowerBound) }
        return value
    }
}

private func string(_ item: CrewTOML.Item) throws -> String {
    guard let text = item.string else { throw mismatch(item, "a string") }
    return text
}

private func boolean(_ item: CrewTOML.Item) throws -> Bool {
    guard case .boolean(let value) = item.value else { throw mismatch(item, "a boolean") }
    return value
}

private func int64(_ item: CrewTOML.Item) throws -> Int64 {
    guard case .integer(let integer) = item.value else { throw mismatch(item, "i64") }
    if let value = integer.value { return value }
    let decimal = bigDecimal(integer)
    if UInt64(decimal) != nil {
        throw Mismatch(message: "invalid value: integer `\(decimal)`, expected i64", offset: item.span.lowerBound)
    }
    throw mismatch(item, "i64")
}

private func sequence(_ item: CrewTOML.Item) throws -> [CrewTOML.Item] {
    guard let array = item.array else { throw mismatch(item, "a sequence") }
    return array.items
}

private func paths(_ item: CrewTOML.Item) throws -> [String] {
    try sequence(item).map { element in
        guard let text = element.string else { throw mismatch(element, "path string") }
        return text
    }
}

private func agentKind(_ item: CrewTOML.Item) throws -> CrewManifest.Kind {
    let variants = "expected one of `claude`, `codex`, `pi`, `agy`"
    switch item.value {
    case .string(let text):
        guard let kind = CrewManifest.Kind(rawValue: text) else {
            throw Mismatch(message: "unknown variant `\(text)`, \(variants)", offset: item.span.lowerBound)
        }
        return kind
    case .table(let table):
        guard table.entries.count == 1, let entry = table.entries.first else {
            let message = table.entries.isEmpty ? "wanted exactly 1 element, found 0 elements"
                : "wanted exactly 1 element, more than 1 element"
            throw Mismatch(message: message, offset: item.span.lowerBound)
        }
        guard let kind = CrewManifest.Kind(rawValue: entry.key.name) else {
            throw Mismatch(message: "unknown variant `\(entry.key.name)`, \(variants)", offset: entry.key.span.lowerBound)
        }
        // toml's `TableEnumDeserializer::unit_variant`: the value must be an empty table or an
        // empty array.
        switch entry.item.value {
        case .table(let value) where value.entries.isEmpty: return kind
        case .array(let values) where values.items.isEmpty: return kind
        case .table: throw Mismatch(message: "expected empty table", offset: entry.item.span.lowerBound)
        case .array: throw Mismatch(message: "expected empty array", offset: entry.item.span.lowerBound)
        default:
            throw Mismatch(message: "expected table, found \(entry.item.value.typeName)", offset: entry.item.span.lowerBound)
        }
    default:
        throw Mismatch(message: "wanted string or table", offset: item.span.lowerBound)
    }
}

private extension CrewManifest.ClaudeOptions {
    init(_ item: CrewTOML.Item) throws {
        self.init()
        for (key, value) in try Fields(item, name: "ClaudeOptions").entries {
            switch key {
            case "model": model = try string(value)
            case "effort": effort = try string(value)
            case "fallback_model": fallbackModel = try string(value)
            default: break
            }
        }
    }
}

private extension CrewManifest.CodexOptions {
    init(_ item: CrewTOML.Item) throws {
        self.init()
        for (key, value) in try Fields(item, name: "CodexOptions").entries {
            switch key {
            case "model": model = try string(value)
            case "profile": profile = try string(value)
            case "reasoning_effort": reasoningEffort = try string(value)
            case "sandbox": sandbox = try string(value)
            case "approval_policy": approvalPolicy = try string(value)
            case "search": search = try string(value)
            case "additional_dirs": additionalDirs = try paths(value)
            default: break
            }
        }
    }
}

private extension CrewManifest.PiOptions {
    init(_ item: CrewTOML.Item) throws {
        self.init()
        for (key, value) in try Fields(item, name: "PiOptions").entries {
            switch key {
            case "provider": provider = try string(value)
            case "model": model = try string(value)
            case "thinking": thinking = try string(value)
            default: break
            }
        }
    }
}

private extension CrewManifest.AgyOptions {
    init(_ item: CrewTOML.Item) throws {
        self.init()
        for (key, value) in try Fields(item, name: "AgyOptions").entries {
            switch key {
            case "model": model = try string(value)
            case "effort": effort = try string(value)
            case "mode": mode = try string(value)
            case "sandbox": sandbox = try boolean(value)
            case "additional_dirs": additionalDirs = try paths(value)
            default: break
            }
        }
    }
}

private struct RawBoard {
    var tab: String
    var file: String?
    var writer: String

    init(_ item: CrewTOML.Item) throws {
        let fields = try Fields(item, name: "RawBoard")
        var tab: String?, file: String?, writer: String?
        for (key, value) in fields.entries {
            switch key {
            case "tab": tab = try string(value)
            case "file": file = try string(value)
            case "writer": writer = try string(value)
            default: break
            }
        }
        self.tab = try fields.require(tab, "tab")
        self.file = file
        self.writer = try fields.require(writer, "writer")
    }
}

private struct RawWorktrees {
    var dir: String
    var base: String

    init(_ item: CrewTOML.Item) throws {
        let fields = try Fields(item, name: "RawWorktrees")
        var dir: String?, base: String?
        for (key, value) in fields.entries {
            switch key {
            case "dir": dir = try string(value)
            case "base": base = try string(value)
            default: break
            }
        }
        self.dir = try fields.require(dir, "dir")
        self.base = try fields.require(base, "base")
    }
}

private struct RawCodexWorker {
    var name: String
    var model: String?
    var reasoningEffort: String?

    init(_ item: CrewTOML.Item) throws {
        let fields = try Fields(item, name: "RawCodexWorker")
        var name: String?, model: String?, effort: String?
        for (key, value) in fields.entries {
            switch key {
            case "name": name = try string(value)
            case "model": model = try string(value)
            case "reasoning_effort": effort = try string(value)
            default: break
            }
        }
        self.name = try fields.require(name, "name")
        self.model = model
        reasoningEffort = effort
    }
}

private struct RawRole {
    var name: String
    var prompt: String
    var worktree = false
    var extra = false
    var startMessage: String?
    var kind: CrewManifest.Kind?
    var claude: CrewManifest.ClaudeOptions?
    var codex: CrewManifest.CodexOptions?
    var pi: CrewManifest.PiOptions?
    var agy: CrewManifest.AgyOptions?

    init(_ item: CrewTOML.Item) throws {
        let fields = try Fields(item, name: "RawRole")
        var name: String?, prompt: String?
        for (key, value) in fields.entries {
            switch key {
            case "name": name = try string(value)
            case "prompt": prompt = try string(value)
            case "worktree": worktree = try boolean(value)
            case "extra": extra = try boolean(value)
            case "start_message": startMessage = try string(value)
            case "kind": kind = try agentKind(value)
            case "claude": claude = try CrewManifest.ClaudeOptions(value)
            case "codex": codex = try CrewManifest.CodexOptions(value)
            case "pi": pi = try CrewManifest.PiOptions(value)
            case "agy": agy = try CrewManifest.AgyOptions(value)
            default: break
            }
        }
        self.name = try fields.require(name, "name")
        self.prompt = try fields.require(prompt, "prompt")
    }
}

private struct RawConfig {
    var codexTree: Bool?
    var experimentalCodexTree: Bool?
    var agyTree: Bool?
    var experimentalAgyTree: Bool?
    var kind = CrewManifest.Kind.claude
    var claude = CrewManifest.ClaudeOptions()
    var codex = CrewManifest.CodexOptions()
    var pi = CrewManifest.PiOptions()
    var agy = CrewManifest.AgyOptions()
    var version: Int64
    var label: String
    var board: RawBoard
    var memory: String?
    var worktrees: RawWorktrees?
    var commonPrompt: String?
    var startMessage: String?
    var roles: [RawRole] = []
    var codexWorkers: [RawCodexWorker] = []

    init(_ item: CrewTOML.Item) throws {
        let fields = try Fields(item, name: "RawConfig")
        var version: Int64?, label: String?, board: RawBoard?
        for (key, value) in fields.entries {
            switch key {
            case "codex_tree": codexTree = try boolean(value)
            case "experimental_codex_tree": experimentalCodexTree = try boolean(value)
            case "agy_tree": agyTree = try boolean(value)
            case "experimental_agy_tree": experimentalAgyTree = try boolean(value)
            case "kind": kind = try agentKind(value)
            case "claude": claude = try CrewManifest.ClaudeOptions(value)
            case "codex": codex = try CrewManifest.CodexOptions(value)
            case "pi": pi = try CrewManifest.PiOptions(value)
            case "agy": agy = try CrewManifest.AgyOptions(value)
            case "version": version = try int64(value)
            case "workspace":
                let workspace = try Fields(value, name: "RawWorkspace")
                var found: String?
                for (key, value) in workspace.entries where key == "label" { found = try string(value) }
                label = try workspace.require(found, "label")
            case "board": board = try RawBoard(value)
            case "memory":
                let memory = try Fields(value, name: "RawMemory")
                for (key, value) in memory.entries where key == "mode" { self.memory = try string(value) }
            case "worktrees": worktrees = try RawWorktrees(value)
            case "common_prompt": commonPrompt = try string(value)
            case "start_message": startMessage = try string(value)
            case "roles": roles = try sequence(value).map(RawRole.init)
            case "codex_workers": codexWorkers = try sequence(value).map(RawCodexWorker.init)
            default: break
            }
        }
        self.version = try fields.require(version, "version")
        self.label = try fields.require(label, "workspace")
        self.board = try fields.require(board, "board")
    }
}
