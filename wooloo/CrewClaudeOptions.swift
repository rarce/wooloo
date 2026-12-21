import CryptoKit
import Foundation

/// The Claude Code options a crew's roles are started with beyond `crew.toml`: permission mode,
/// tools, extra directories and agent. They live in `.herdr/wooloo-crew.toml`, which herdr-crew
/// ignores (it rejects keys it does not know), indexed by role name:
///
///     [claude]                  # defaults of every role
///     permission_mode = "plan"
///
///     [roles.dev]               # one role; a key here replaces the default
///     permission_mode = "acceptEdits"
///     allowed_tools = ["Bash(git *)"]
///
/// A repository decides these for whoever starts its crew, so some are sensitive and need the
/// person's confirmation (`CrewClaudeAcceptance`), and some are refused outright.
///
/// **A mode that nothing sets is `auto`, wooloo's own default**, so that a crew's roles start without
/// stopping at every permission prompt (#502). It is an option like any other: it has its origin
/// (`woolooDefault`), it is sensitive, it is part of the fingerprint and so confirmed once, and `default` or
/// `manual` brings Claude's default mode back. The repository's own `.claude/settings.json` `defaultMode` no longer
/// applies to a crew's roles: every role is started with a mode, so a repository with `plan` there gets `auto`.
///
/// A `claude` whose `--help` does not offer `auto` among the choices of `--permission-mode` would exit on the flag,
/// so the default is not passed to it (`AutoMode`): the role starts in Claude's configured default mode and the plan
/// says so. An `auto` the person wrote is then an error, not a start that exits.
struct CrewClaudeOptions: Equatable, Sendable {
    static let file = ".herdr/wooloo-crew.toml"
    /// Largest file that is read, as for `crew.toml`.
    static let maxBytes = CrewManifestStore.maxManifestBytes

    enum Key: String, CaseIterable, Equatable, Sendable {
        case permissionMode = "permission_mode"
        case allowedTools = "allowed_tools"
        case disallowedTools = "disallowed_tools"
        case tools
        case addDir = "add_dir"
        case agent
    }

    /// `default` and `manual` both name Claude's default mode, and both are passed as
    /// `--permission-mode default`: without the flag Claude takes the mode the repository's own
    /// `.claude/settings.json` configures, which can be `acceptEdits`. Every role is started with a mode,
    /// so that file never decides it.
    enum PermissionMode: String, CaseIterable, Equatable, Sendable {
        case `default`, manual, acceptEdits, auto, plan, dontAsk
    }

    /// The mode a role gets when neither the role nor the project sets one.
    static let woolooDefaultMode = PermissionMode.auto

    /// Whether the `claude` that starts the roles offers `auto` as a choice of `--permission-mode`, read from its
    /// help. Unknown (no `claude`, or a help that does not list the choices) is treated as offered.
    enum AutoMode: Equatable, Sendable {
        case offered, notOffered, unknown
    }

    /// The plan's warning when the default could not be passed.
    static let noAutoNotice = "this claude has no auto mode; roles start in Claude's default mode. Update claude to start them in auto."

    /// The reason `auto` needs confirming; for wooloo's own default it also says that the repository's settings do not decide.
    static func autoReason(defaulted: Bool) -> String {
        "lets Claude decide which actions need approval"
            + (defaulted ? " (wooloo's default when nothing sets a mode: the repository's .claude/settings.json defaultMode does not apply to crew roles)" : "")
    }

    /// Where a path points: its real path, and whether every part of it exists.
    struct Resolved: Equatable, Sendable {
        let path: String
        let complete: Bool
    }

    enum Origin: String, Codable, Equatable, Sendable {
        case project, role
        /// Not set anywhere: wooloo's own default (`woolooDefaultMode`).
        case woolooDefault = "wooloo"
    }

    /// One option a role gets, with where it came from. `values` is one entry for a single value
    /// and the list otherwise; an `add_dir` is given as the absolute path it resolves to.
    struct Option: Equatable, Sendable {
        let key: Key
        let values: [String]
        let origin: Origin
        /// Why the option needs confirming; nil when it does not.
        let sensitive: String?
    }

    struct Role: Equatable, Sendable {
        let name: String
        let options: [Option]
        /// The Claude flags of the options that are set, in a fixed order.
        let arguments: [String]
    }

    /// Every Claude role of the crew; none for a crew with no Claude role.
    var roles: [Role] = []
    /// A digest of every option set, for every role; nil for a crew with no Claude role.
    var fingerprint: String?
    /// What the plan warns of about these options (the default mode could not be passed to this `claude`).
    var notices: [String] = []

    static let none = CrewClaudeOptions()

    var hasSensitive: Bool { roles.contains { $0.options.contains { $0.sensitive != nil } } }

    /// The flags `role` is started with (an extra instance has its role's).
    func arguments(role: String) -> [String] { roles.first { $0.name == role }?.arguments ?? [] }

    /// What the plan shows the person; `accepted` is for the caller to fill in from the registry.
    var summary: CrewClaudeSummary? {
        guard let fingerprint else { return nil }
        return CrewClaudeSummary(
            roles: roles.map { role in
                .init(name: role.name, options: role.options.map { option in
                    .init(key: option.key.rawValue, values: option.values, origin: option.origin.rawValue,
                          sensitive: option.sensitive)
                })
            }, fingerprint: fingerprint, accepted: false)
    }

    // MARK: Reading the file

    struct Problem: Equatable, Sendable {
        let offset: Int
        let message: String
    }

    /// What the file says before it is applied to a manifest: the project defaults and each role's.
    struct Source: Equatable, Sendable {
        struct Values: Equatable, Sendable {
            var permissionMode: PermissionMode?
            var allowedTools: [String]?
            var disallowedTools: [String]?
            var tools: [String]?
            var addDir: [String]?
            var agent: String?

            var isEmpty: Bool { self == Values() }
        }
        var project = Values()
        var roles: [String: Values] = [:]
    }

    static let maxEntries = 64
    static let maxEntryBytes = 512

    /// Keys that would run code from the repository, or skip every permission check.
    private static let refused: [String: String] = [
        "dangerously_skip_permissions": "wooloo never starts a role with its permission checks off",
        "settings": "it can add hooks and commands that run from the repository",
        "mcp_config": "it can start servers from the repository",
        "agents": "it can define agents with their own tools and permissions in the file",
        "plugin_dir": "it can load plugins from the repository",
    ]

    /// Reads the file's text. `roleNames` are the manifest's roles, the only ones it may name.
    static func parse(_ text: String, roleNames: Set<String>) -> (source: Source, problems: [Problem]) {
        var source = Source()
        var problems: [Problem] = []
        let document: CrewTOML.Table
        switch CrewTOML.parse(text) {
        case .failure(let error): return (source, [Problem(offset: error.offset ?? 0, message: error.message)])
        case .success(let table): document = table
        }
        for entry in document.entries {
            switch entry.key.name {
            case "claude":
                guard let table = entry.item.table else {
                    problems.append(.init(offset: entry.item.span.lowerBound, message: "claude: expected a table"))
                    continue
                }
                source.project = values(of: table, place: "claude", problems: &problems)
            case "roles":
                guard let roles = entry.item.table else {
                    problems.append(.init(offset: entry.item.span.lowerBound,
                                          message: "roles: expected tables named after roles, as [roles.<name>]"))
                    continue
                }
                for role in roles.entries {
                    guard let table = role.item.table else {
                        problems.append(.init(offset: role.item.span.lowerBound, message: "roles.\(role.key.name): expected a table"))
                        continue
                    }
                    if !roleNames.contains(role.key.name) {
                        problems.append(.init(offset: role.key.span.lowerBound,
                                              message: "roles.\(role.key.name): no such role in .herdr/crew.toml"))
                    }
                    source.roles[role.key.name] = values(of: table, place: "roles.\(role.key.name)", problems: &problems)
                }
            default:
                problems.append(.init(offset: entry.key.span.lowerBound,
                                      message: "\(entry.key.name): unknown table (expected claude or roles)"))
            }
        }
        return (source, problems.sorted { $0.offset < $1.offset })
    }

    private static func normalized(_ key: String) -> String {
        var name = Substring(key.lowercased())
        while name.hasPrefix("-") { name = name.dropFirst() }
        return name.replacingOccurrences(of: "-", with: "_")
    }

    private static func values(of table: CrewTOML.Table, place: String, problems: inout [Problem]) -> Source.Values {
        var values = Source.Values()
        func fail(_ at: Int, _ message: String) { problems.append(.init(offset: at, message: "\(place).\(message)")) }
        for entry in table.entries {
            let name = entry.key.name
            let at = entry.key.span.lowerBound
            guard let key = Key(rawValue: name) else {
                let plain = normalized(name)
                if let reason = refused[plain] {
                    fail(at, "\(name): not supported, \(reason)")
                } else if let spelled = Key(rawValue: plain) {
                    fail(at, "\(name): unknown key; write \(spelled.rawValue)")
                } else {
                    fail(at, "\(name): unknown key (expected \(Key.allCases.map(\.rawValue).joined(separator: ", ")))")
                }
                continue
            }
            let item = entry.item
            switch key {
            case .permissionMode:
                guard let text = item.string else { fail(item.span.lowerBound, "permission_mode: expected a string"); continue }
                if let mode = PermissionMode(rawValue: text) {
                    values.permissionMode = mode
                } else if text.lowercased().contains("bypass") || text.lowercased().contains("dangerously") {
                    fail(item.span.lowerBound, "permission_mode: \(text) is not supported, wooloo never starts a role with its permission checks off")
                } else {
                    fail(item.span.lowerBound, "permission_mode: expected one of \(PermissionMode.allCases.map(\.rawValue).joined(separator: ", "))")
                }
            case .agent:
                guard let text = item.string else { fail(item.span.lowerBound, "agent: expected a string"); continue }
                if validAgent(text) { values.agent = text } else {
                    fail(item.span.lowerBound, "agent: expected the name of an agent in .claude/agents (letters, digits, . _ : -)")
                }
            case .allowedTools, .disallowedTools, .tools, .addDir:
                guard let list = list(item, key: key.rawValue, place: place, problems: &problems) else { continue }
                switch key {
                case .allowedTools: values.allowedTools = list
                case .disallowedTools: values.disallowedTools = list
                case .tools: values.tools = list
                default: values.addDir = list
                }
            }
        }
        return values
    }

    /// A list of strings, each fit to be an argument after a flag: not empty, no control characters,
    /// and not starting with `-`, which Claude would read as another flag (`--settings` smuggled in a
    /// list of tools).
    private static func list(_ item: CrewTOML.Item, key: String, place: String, problems: inout [Problem]) -> [String]? {
        guard let array = item.array, !array.isArrayOfTables else {
            problems.append(.init(offset: item.span.lowerBound, message: "\(place).\(key): expected a list of strings"))
            return nil
        }
        if array.items.count > maxEntries {
            problems.append(.init(offset: item.span.lowerBound, message: "\(place).\(key): at most \(maxEntries) entries"))
            return nil
        }
        var result: [String] = []
        var failed = false
        for entry in array.items {
            guard let text = entry.string else {
                problems.append(.init(offset: entry.span.lowerBound, message: "\(place).\(key): expected a list of strings"))
                failed = true
                continue
            }
            if let reason = invalidEntry(text, directory: key == "add_dir") {
                problems.append(.init(offset: entry.span.lowerBound, message: "\(place).\(key): \(reason)"))
                failed = true
            } else {
                result.append(text)
            }
        }
        return failed ? nil : result
    }

    static func invalidEntry(_ text: String, directory: Bool) -> String? {
        if text.isEmpty { return "an entry is empty" }
        if text.utf8.count > maxEntryBytes { return "an entry is longer than \(maxEntryBytes) bytes" }
        if text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return "an entry has a control character" }
        if text.hasPrefix("-") { return "an entry starts with -, which Claude would read as a flag" }
        if directory, text.hasPrefix("~") { return "write the path in full or relative to the role's checkout, not with ~" }
        return nil
    }

    static func validAgent(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, text.utf8.count <= 64 else { return false }
        func alphanumeric(_ scalar: Unicode.Scalar) -> Bool {
            (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z") || (scalar >= "0" && scalar <= "9")
        }
        return alphanumeric(first)
            && text.unicodeScalars.allSatisfy { alphanumeric($0) || "._:-".unicodeScalars.contains($0) }
    }

    // MARK: Applying it to a manifest

    /// The options of every Claude role of `manifest` under `source`: each role's own keys over the
    /// project's, `add_dir` resolved against the role's checkout with `canonical` (nil when it cannot
    /// be known), the sensitive ones marked, and the digest of what is set.
    ///
    /// `autoMode` is what the `claude` that will start the roles offers: when it has no `auto`, a role whose mode is
    /// wooloo's default is given no mode at all (Claude's configured default), which is nothing to confirm.
    static func make(_ source: Source, manifest: CrewManifest, autoMode: AutoMode = .unknown,
                     canonical: (String) -> Resolved? = CrewClaudeOptions.canonicalPath) -> CrewClaudeOptions {
        let root = canonical(manifest.root)?.path ?? manifest.root
        var inside = [root]
        if let worktrees = manifest.worktrees {
            let directory = (manifest.root as NSString).appendingPathComponent(worktrees.dir)
            inside.append(canonical(directory)?.path ?? directory)
        }
        func isInside(_ path: String) -> Bool { inside.contains { path == $0 || path.hasPrefix($0 + "/") } }

        var roles: [Role] = []
        var digest: [(String, CrewJSON)] = []
        var leftToClaude = false
        for role in manifest.roles where role.kind == .claude {
            let own = source.roles[role.name] ?? Source.Values()
            let checkout = role.worktree ? (manifest.worktreePath(role.name) ?? manifest.root) : manifest.root
            var options: [Option] = []
            var set: [(String, CrewJSON)] = []

            func pick<Value>(_ path: KeyPath<Source.Values, Value?>) -> (Value, Origin)? {
                if let value = own[keyPath: path] { return (value, .role) }
                if let value = source.project[keyPath: path] { return (value, .project) }
                return nil
            }
            // Nothing sets the mode: wooloo's own default, an option like the others.
            let (mode, origin) = pick(\.permissionMode) ?? (woolooDefaultMode, Origin.woolooDefault)
            let reason: String? = switch mode {
            case .acceptEdits: "edits files without asking"
            case .auto: autoReason(defaulted: origin == .woolooDefault)
            default: nil
            }
            // Both spellings of the default are the same start.
            let isDefault = mode == .default || mode == .manual
            let value = isDefault ? PermissionMode.default.rawValue : mode.rawValue
            if origin == .woolooDefault, mode == .auto, autoMode == .notOffered {
                // This claude would exit on `--permission-mode auto`: Claude's configured default it is.
                leftToClaude = true
            } else {
                options.append(Option(key: .permissionMode, values: [value], origin: origin, sensitive: reason))
                set.append((Key.permissionMode.rawValue, .string(value)))
            }
            if let (tools, origin) = pick(\.allowedTools) {
                options.append(Option(key: .allowedTools, values: tools, origin: origin,
                                      sensitive: tools.isEmpty ? nil : "runs these tools without asking"))
                set.append((Key.allowedTools.rawValue, .array(tools.map(CrewJSON.string))))
            }
            for (key, path) in [(Key.disallowedTools, \Source.Values.disallowedTools), (.tools, \Source.Values.tools)] {
                if let (tools, origin) = pick(path) {
                    options.append(Option(key: key, values: tools, origin: origin, sensitive: nil))
                    set.append((key.rawValue, .array(tools.map(CrewJSON.string))))
                }
            }
            var directories: [String] = []
            if let (entries, origin) = pick(\.addDir) {
                var outside: [String] = []
                var missing: [String] = []
                for entry in entries {
                    let absolute = entry.hasPrefix("/") ? entry : (checkout as NSString).appendingPathComponent(entry)
                    let known = canonical(absolute)
                    let resolved = known?.path ?? lexicalPath(absolute)
                    directories.append(resolved)
                    if known == nil || !isInside(resolved) {
                        outside.append(resolved)
                    } else if known?.complete == false {
                        // Part of it is not there yet (a role's worktree is made by the start): a link
                        // committed there could point anywhere, so where it goes is checked at start.
                        missing.append(resolved)
                    }
                }
                var reasons: [String] = []
                if !outside.isEmpty { reasons.append("gives access to \(outside.joined(separator: ", ")), outside the repository") }
                if !missing.isEmpty { reasons.append("\(missing.joined(separator: ", ")) does not exist yet; where it points is checked at start") }
                options.append(Option(key: .addDir, values: directories, origin: origin,
                                      sensitive: reasons.isEmpty ? nil : reasons.joined(separator: "; ")))
                set.append((Key.addDir.rawValue, .array(directories.map(CrewJSON.string))))
            }
            if let (agent, origin) = pick(\.agent) {
                options.append(Option(
                    key: .agent, values: [agent], origin: origin,
                    sensitive: "runs .claude/agents/\(agent).md from the repository; its tools and permissions are not shown here"))
                set.append((Key.agent.rawValue, .string(agent)))
            }
            roles.append(Role(name: role.name, options: options, arguments: arguments(of: options)))
            if !set.isEmpty { digest.append((role.name, .object(CrewJSON.Object(pairs: set)))) }
        }
        guard !roles.isEmpty else { return .none }
        let notices = leftToClaude ? [noAutoNotice] : []
        guard !digest.isEmpty else { return CrewClaudeOptions(roles: roles, fingerprint: nil, notices: notices) }
        let text = "wooloo-claude-options-v1\n" + CrewJSON.object(CrewJSON.Object(pairs: digest)).compact
        return CrewClaudeOptions(roles: roles, fingerprint: sha256(text), notices: notices)
    }

    private static func arguments(of options: [Option]) -> [String] {
        var arguments: [String] = []
        for option in options {
            switch option.key {
            case .permissionMode: arguments += ["--permission-mode"] + option.values
            case .allowedTools: if !option.values.isEmpty { arguments += ["--allowed-tools"] + option.values }
            case .disallowedTools: if !option.values.isEmpty { arguments += ["--disallowed-tools"] + option.values }
            // `--tools ""` is none of the built-in tools.
            case .tools: arguments += ["--tools"] + (option.values.isEmpty ? [""] : option.values)
            case .addDir: if !option.values.isEmpty { arguments += ["--add-dir"] + option.values }
            case .agent: arguments += ["--agent"] + option.values
            }
        }
        return arguments
    }

    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Paths

    /// `path` made absolute and free of `.` and `..`, without looking at the disk.
    static func lexicalPath(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    /// The real path of `path`, walking it one component at a time so that a `..` after a symlink
    /// goes to the link's target's parent, and a part that does not exist yet is kept as written
    /// (`complete` is then false). Nil when a link on the way cannot be resolved.
    static func canonicalPath(_ path: String) -> Resolved? {
        guard path.hasPrefix("/") else { return nil }
        var complete = true
        var current = "/"
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                current = (current as NSString).deletingLastPathComponent
                if current.isEmpty { current = "/" }
                continue
            }
            let next = current == "/" ? "/" + part : current + "/" + part
            var status = stat()
            if lstat(next, &status) != 0 {
                // Nothing there yet, so nothing below it is a link either.
                complete = false
                current = next
                continue
            }
            guard let pointer = realpath(next, nil) else { return nil }
            current = String(cString: pointer)
            free(pointer)
        }
        return Resolved(path: current, complete: complete)
    }

    // MARK: Loading

    /// The options of the crew at `manifest.root`: the file read without following links and applied
    /// to the manifest. A file that is missing sets nothing (each role gets the default mode); one that does not parse, or sets an
    /// option wooloo refuses, is an error with its line and column. So is an `auto` that the file sets when
    /// `autoMode` says this `claude` has none: a start that would exit is refused in the plan.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func load(root: String, manifest: CrewManifest, autoMode: AutoMode = .unknown,
                     canonical: (String) -> Resolved? = CrewClaudeOptions.canonicalPath) throws -> CrewClaudeOptions {
        if CrewManifestStore.isUnfinished(root: root) {
            throw CrewPlanner.Failure(CrewManifestStore.unfinishedMessage(root: root))
        }
        let data: Data?
        do {
            data = try CrewManifestStore.readFile(file, root: root, limit: maxBytes)
        } catch {
            throw CrewPlanner.Failure("\(CrewBoardPath.join(root, file)): \(error.localizedDescription)")
        }
        // No file sets nothing, and a role still starts with wooloo's default mode.
        guard let data else { return make(Source(), manifest: manifest, autoMode: autoMode, canonical: canonical) }
        let bytes = Array(data)
        guard CrewJSON.isValidUTF8(bytes) else { throw CrewPlanner.Failure("\(CrewBoardPath.join(root, file)): not valid UTF-8") }
        let text = String(decoding: bytes, as: UTF8.self)
        let (source, problems) = parse(text, roleNames: Set(manifest.roles.map(\.name)))
        if !problems.isEmpty {
            throw CrewPlanner.Failure(problems.map { problem in
                let (line, column) = CrewTOML.lineColumn(in: text, offset: problem.offset)
                return "\(CrewBoardPath.join(root, file)):\(line):\(column): \(problem.message)"
            }.joined(separator: "\n"))
        }
        let made = make(source, manifest: manifest, autoMode: autoMode, canonical: canonical)
        if autoMode == .notOffered, made.roles.contains(where: { role in
            role.options.contains { $0.key == .permissionMode && $0.values == ["auto"] && $0.origin != .woolooDefault }
        }) {
            throw CrewPlanner.Failure("\(CrewBoardPath.join(root, file)): this claude has no auto mode: update it, or set permission_mode")
        }
        return made
    }
}

/// What the plan tells the person about the Claude options of a crew: each role's options with
/// where they came from, which need confirming and why. Part of the plan's reply.
struct CrewClaudeSummary: Codable, Equatable, Sendable {
    struct Option: Codable, Equatable, Sendable {
        let key: String
        let values: [String]
        /// `project`, `role` or `default`.
        let origin: String
        /// Why it needs confirming, when it does.
        let sensitive: String?
    }
    struct Role: Codable, Equatable, Sendable {
        let name: String
        let options: [Option]
    }

    let roles: [Role]
    /// What a start presents as accepted.
    let fingerprint: String
    /// This Mac holds a confirmation of exactly these options.
    var accepted: Bool

    var hasSensitive: Bool { roles.contains { $0.options.contains { $0.sensitive != nil } } }
    var needsConfirmation: Bool { hasSensitive && !accepted }
}

extension CrewClaudeSummary.Option {
    /// The option as the plan names it.
    var title: String {
        switch key {
        case "permission_mode": "Permission mode"
        case "allowed_tools": "Allowed tools"
        case "disallowed_tools": "Disallowed tools"
        case "tools": "Tools"
        case "add_dir": "Extra directories"
        case "agent": "Agent"
        default: key
        }
    }

    var valueText: String { values.isEmpty ? "none" : values.joined(separator: ", ") }

    /// Where the value comes from.
    var originText: String {
        switch origin {
        case "project": "project default"
        case "role": "set for this role"
        default: "wooloo default"
        }
    }
}
