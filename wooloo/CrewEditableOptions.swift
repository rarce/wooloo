import Foundation

/// The Claude options of a crew as the editor sees them, wherever they are written: `model`,
/// `effort` and `fallback_model` in `.herdr/crew.toml` (the only ones herdr-crew accepts), and the
/// rest in `.herdr/wooloo-crew.toml`. A nil value is not set at that level.
struct CrewClaudeSettings: Codable, Equatable, Sendable {
    var model: String?
    var effort: String?
    var fallbackModel: String?
    /// A `CrewClaudeOptions.PermissionMode` raw value.
    var permissionMode: String?
    var allowedTools: [String]?
    var disallowedTools: [String]?
    var tools: [String]?
    var addDir: [String]?
    var agent: String?

    init() {}

    init(manifest: CrewManifest.ClaudeOptions, sibling: CrewClaudeOptions.Source.Values) {
        model = manifest.model
        effort = manifest.effort
        fallbackModel = manifest.fallbackModel
        permissionMode = sibling.permissionMode?.rawValue
        allowedTools = sibling.allowedTools
        disallowedTools = sibling.disallowedTools
        tools = sibling.tools
        addDir = sibling.addDir
        agent = sibling.agent
    }

    /// What goes to `crew.toml`.
    var manifestOptions: CrewManifest.ClaudeOptions {
        CrewManifest.ClaudeOptions(model: model, effort: effort, fallbackModel: fallbackModel)
    }

    /// What goes to `wooloo-crew.toml`.
    var siblingValues: CrewClaudeOptions.Source.Values {
        var values = CrewClaudeOptions.Source.Values()
        values.permissionMode = permissionMode.flatMap(CrewClaudeOptions.PermissionMode.init(rawValue:))
        values.allowedTools = allowedTools
        values.disallowedTools = disallowedTools
        values.tools = tools
        values.addDir = addDir
        values.agent = agent
        return values
    }

    /// Whether a permission mode is set that does not name one of Claude's.
    var hasUnknownPermissionMode: Bool {
        permissionMode.map { CrewClaudeOptions.PermissionMode(rawValue: $0) == nil } ?? false
    }
}

extension CrewReply {
    /// What the editor changes beyond the roles' names and prompts, read from the manifest and the
    /// options file of a project.
    struct Editable: Codable, Equatable, Sendable {
        struct Role: Codable, Equatable, Sendable {
            var name: String
            var worktree: Bool
            var extra: Bool
            var startMessage: String?
            var claude: CrewClaudeSettings
        }

        var commonPrompt: String?
        var startMessage: String?
        var defaults: CrewClaudeSettings
        var roles: [Role]
        /// Whether `.herdr/wooloo-crew.toml` exists.
        var siblingExists: Bool
        /// Why that file cannot be edited (it does not parse, or cannot be read); nil when it can.
        var siblingProblem: String?
        /// A save of both files was left unfinished (`.herdr/wooloo-crew.saving`): a start is refused, and
        /// Save is offered, with nothing changed, to finish it.
        var unfinished = false

        init(manifest: CrewManifest, sibling: CrewManifestStore.Sibling) {
            let parsed = Self.parse(sibling, roleNames: Set(manifest.roles.map(\.name)))
            commonPrompt = manifest.commonPrompt
            startMessage = manifest.startMessage
            defaults = CrewClaudeSettings(manifest: manifest.claude, sibling: parsed.source.project)
            roles = manifest.roles.map { role in
                Role(name: role.name, worktree: role.worktree, extra: role.extra, startMessage: role.startMessage,
                     claude: CrewClaudeSettings(manifest: role.claudeOverrides,
                                                sibling: parsed.source.roles[role.name] ?? CrewClaudeOptions.Source.Values()))
            }
            siblingExists = sibling != .missing
            siblingProblem = parsed.problem
        }

        /// The fields of a crew that has no manifest yet: the options file's own defaults, which a first
        /// save keeps, and no role, so a file that names any is a problem to fix by hand.
        init(sibling: CrewManifestStore.Sibling) {
            let parsed = Self.parse(sibling, roleNames: [])
            defaults = CrewClaudeSettings(manifest: CrewManifest.ClaudeOptions(), sibling: parsed.source.project)
            roles = []
            siblingExists = sibling != .missing
            siblingProblem = parsed.problem
        }

        /// The file's values and the first thing wrong with it, worded with its line and column.
        static func parse(_ sibling: CrewManifestStore.Sibling, roleNames: Set<String>)
            -> (source: CrewClaudeOptions.Source, problem: String?) {
            switch sibling {
            case .missing:
                return (CrewClaudeOptions.Source(), nil)
            case .unreadable(let reason):
                return (CrewClaudeOptions.Source(), "\(CrewClaudeOptions.file): \(reason)")
            case .text(let text):
                let parsed = CrewClaudeOptions.parse(text, roleNames: roleNames)
                guard let first = parsed.problems.first else { return (parsed.source, nil) }
                let place = CrewTOML.lineColumn(in: text, offset: first.offset)
                return (parsed.source, "\(CrewClaudeOptions.file):\(place.line):\(place.column): \(first.message)")
            }
        }
    }
}
