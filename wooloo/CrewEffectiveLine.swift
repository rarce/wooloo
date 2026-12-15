import Foundation

/// What the editor's draft would start each role with, before it is saved: every Claude option with
/// where it comes from, and the launch line a start would type. It is the planner's own code: the
/// draft is rendered into both files exactly as a save would, read back as a start reads them, and
/// `CrewPlanner.agentArguments` and `CrewLauncher.Run.launchLine` make the line.
struct CrewOptionsPreview: Equatable, Sendable {
    struct Role: Equatable, Sendable {
        let name: String
        /// The options of this role: model, effort and fallback model when set, then the others.
        let options: [CrewClaudeSummary.Option]
        /// The line a fresh start would type; the conversation id is a placeholder.
        let line: String
    }

    let roles: [Role]
    /// Why the options file could not be read as the editor leaves it; nil when it can.
    let problem: String?

    /// Where a new conversation's id goes in a line that is not for starting.
    static let sessionPlaceholder = "<conversation-id>"

    /// The preview of `draft` over the project's files as they are now.
    /// `canonical` resolves the `add_dir` entries; tests replace it. `skillInstalled` is whether the
    /// project holds wooloo's skill, which a role in a worktree is given the checkout for.
    static func make(_ draft: CrewDraft, manifest text: String?, sibling: CrewManifestStore.Sibling, root: String,
                     skillInstalled: Bool = false, canonical: (String) -> CrewClaudeOptions.Resolved? = CrewClaudeOptions.canonicalPath) throws -> CrewOptionsPreview {
        let rendering = try CrewManifestEditor.render(draft, over: text, root: root)
        let manifest = rendering.manifest
        let siblingText = try CrewClaudeOptionsEditor.render(draft, over: sibling, old: rendering.previous, new: manifest)
            ?? sibling.text
        var source = CrewClaudeOptions.Source()
        var problem: String?
        if let siblingText {
            let read = CrewClaudeOptions.parse(siblingText, roleNames: Set(manifest.roles.map(\.name)))
            source = read.source
            if let first = read.problems.first {
                let place = CrewTOML.lineColumn(in: siblingText, offset: first.offset)
                problem = "\(CrewClaudeOptions.file):\(place.line):\(place.column): \(first.message)"
            }
        } else if case .unreadable(let reason) = sibling {
            problem = "\(CrewClaudeOptions.file): \(reason)"
        }
        let options = CrewClaudeOptions.make(source, manifest: manifest, canonical: canonical)
        var environment = CrewPlanner.Environment()
        environment.claude = options
        environment.skillInstalled = skillInstalled
        let roles = manifest.roles.filter { $0.kind == .claude }.map { role -> Role in
            var shown = modelOptions(of: role, in: manifest)
            // A file that sets nothing makes no entry for the role, and the mode is then Claude's own.
            shown += options.roles.first { $0.name == role.name }?.options.map { option in
                CrewClaudeSummary.Option(key: option.key.rawValue, values: option.values, origin: option.origin.rawValue,
                                         sensitive: option.sensitive)
            } ?? [CrewClaudeSummary.Option(key: CrewClaudeOptions.Key.permissionMode.rawValue,
                                           values: [CrewClaudeOptions.defaultModeText],
                                           origin: CrewClaudeOptions.Origin.claudeDefault.rawValue, sensitive: nil)]
            let line = CrewLauncher.Run.launchLine(
                conversationName: role.name, prompt: CrewPlanner.promptPath(manifest, role.name),
                args: CrewPlanner.agentArguments(manifest, environment, role.name), session: sessionPlaceholder,
                resume: false, message: manifest.startMessage(for: role.name))
            return Role(name: role.name, options: shown, line: line)
        }
        return CrewOptionsPreview(roles: roles, problem: problem)
    }

    /// `model`, `effort` and `fallback_model` as the role gets them, for those that are set.
    private static func modelOptions(of role: CrewManifest.Role, in manifest: CrewManifest) -> [CrewClaudeSummary.Option] {
        let rows: [(String, KeyPath<CrewManifest.ClaudeOptions, String?>)] = [
            ("model", \.model), ("effort", \.effort), ("fallback_model", \.fallbackModel),
        ]
        return rows.compactMap { key, path in
            let origin: String
            let value: String
            if let own = role.claudeOverrides[keyPath: path] {
                (origin, value) = (CrewClaudeOptions.Origin.role.rawValue, own)
            } else if let project = manifest.claude[keyPath: path] {
                (origin, value) = (CrewClaudeOptions.Origin.project.rawValue, project)
            } else {
                return nil
            }
            return CrewClaudeSummary.Option(key: key, values: [value], origin: origin, sensitive: nil)
        }
    }
}

extension CrewClaudeSummary.Option {
    /// The option as the editor's preview names it: the plan's titles, and those of the options that
    /// `crew.toml` holds.
    var displayTitle: String {
        switch key {
        case "model": "Model"
        case "effort": "Effort"
        case "fallback_model": "Fallback model"
        default: title
        }
    }
}
