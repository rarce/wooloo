import Foundation

/// Writes the Claude options the editor sets that herdr-crew does not accept into
/// `.herdr/wooloo-crew.toml`, by editing the file's text in place as `CrewManifestEditor` does for
/// `crew.toml`: comments, layout and anything the editor has no say in stay byte for byte. A role is
/// renamed or removed there with its role in `crew.toml`.
///
/// The result is read back with the parser a start uses, and refused unless it says exactly what
/// the draft meant. The file is created only when an option is set, and never deleted.
enum CrewClaudeOptionsEditor {
    /// The lines a new file starts with.
    static let preface = """
    # Claude Code options for the crews wooloo starts. herdr-crew does not read this file: a role
    # started with `herdr-crew up` gets none of them.
    #
    # [claude] holds the defaults of every role; [roles.<name>] replaces them for one role.
    """

    private typealias Values = CrewClaudeOptions.Source.Values

    /// The file after saving `draft` next to the manifest `new`, which replaces `old`; nil when it
    /// stays as it is. Nothing is read from or written to disk.
    static func render(_ draft: CrewDraft, over sibling: CrewManifestStore.Sibling, old: CrewManifest?,
                       new: CrewManifest) throws -> String? {
        let oldNames = Set(old?.roles.map(\.name) ?? [])
        let pairs = zip(draft.roles, new.roles).map { (draft: $0, name: $1.name) }
        let kept = Set(draft.roles.compactMap(\.original))
        let removed = oldNames.subtracting(kept)
        let renames = pairs.filter { $0.draft.original != nil && !CrewManifestEditor.same($0.draft.original ?? "", $0.name) }

        if draft.editsFields {
            try validate(draft.defaults, place: "Crew defaults")
            for pair in pairs { try validate(pair.draft.claude, place: pair.name) }
        }

        let (current, problem) = CrewReply.Editable.parse(sibling, roleNames: oldNames)
        // What the file says once its roles are renamed and removed.
        var carried = CrewClaudeOptions.Source(project: current.project)
        for pair in pairs {
            if let original = pair.draft.original, let values = current.roles[original] { carried.roles[pair.name] = values }
        }
        var target = CrewClaudeOptions.Source(project: draft.editsFields ? draft.defaults.siblingValues : current.project)
        for pair in pairs {
            target.roles[pair.name] = draft.editsFields ? pair.draft.claude.siblingValues : carried.roles[pair.name]
        }
        target = normalized(target)

        if let problem {
            guard normalized(carried) == target, renames.isEmpty, removed.isEmpty else {
                throw CrewSaveError.refused("\(problem). Fix \(CrewClaudeOptions.file) before changing the options or the "
                    + "roles it names.")
            }
            return nil
        }
        let touched = renames.contains { current.roles[$0.draft.original ?? ""] != nil } || removed.contains { current.roles[$0] != nil }
        if normalized(carried) == target, !touched { return nil }

        var edit = CrewTOMLEdit(sibling.text ?? "")
        var document: CrewTOML.Table?
        if let text = sibling.text, case .success(let parsed) = CrewTOML.parse(text) { document = parsed }
        let project = try document?["claude"].map { try CrewTOMLEdit.Target($0) }
        let rolesItem = document?["roles"]
        let roles = try rolesItem.map { try CrewTOMLEdit.Target($0) }

        // Roles that are gone take their tables with them; one that is renamed keeps its table.
        for name in removed {
            guard let roles, let entry = roles.table.entry(name) else { continue }
            let child = try CrewTOMLEdit.Target(entry.item)
            if child.table.kind == .header, child.table.entries.allSatisfy({ !isTable($0.item) }) {
                edit.removeTable(child, withComments: true)
            } else {
                try edit.remove(name, from: roles)
            }
        }
        for pair in renames {
            guard let original = pair.draft.original, let entry = roles?.table.entry(original) else { continue }
            edit.replace(entry.key.span, with: CrewTOMLEdit.key(pair.name))
        }

        var blocks: [String] = []
        // The project's defaults.
        let projectChanges = changes(from: carried.project, to: target.project, edit: edit)
        if !projectChanges.isEmpty {
            if let project {
                try update(project, projectChanges, in: &edit)
            } else {
                let block = edit.table("[claude]", projectChanges.compactMap { change in change.value.map { (change.key, $0) } })
                if let first = firstRolesHeader(rolesItem) {
                    edit.insert(table: block, above: first)
                } else {
                    blocks.append(block)
                }
            }
        }
        // Each role's.
        for pair in pairs {
            let wanted = target.roles[pair.name] ?? Values()
            let had = carried.roles[pair.name] ?? Values()
            let roleChanges = changes(from: had, to: wanted, edit: edit)
            guard !roleChanges.isEmpty else { continue }
            if let original = pair.draft.original, let entry = roles?.table.entry(original) {
                try update(try CrewTOMLEdit.Target(entry.item), roleChanges, in: &edit)
            } else {
                if let roles, roles.table.kind != .header && roles.table.kind != .implicit {
                    throw CrewSaveError.refused("wooloo can’t add a role to \(CrewClaudeOptions.file) because its roles are "
                        + "not written as [roles.<name>] tables. Edit the file by hand.")
                }
                blocks.append(edit.table("[roles.\(CrewTOMLEdit.key(pair.name))]",
                                         roleChanges.compactMap { change in change.value.map { (change.key, $0) } }))
            }
        }
        if sibling.text == nil {
            guard !blocks.isEmpty else { return nil }
            blocks.insert(preface + edit.newline, at: 0)
        }
        edit.append(blocks)

        let text = try edit.result()
        if text == sibling.text { return nil }
        let read = CrewClaudeOptions.parse(text, roleNames: Set(new.roles.map(\.name)))
        guard read.problems.isEmpty, normalized(read.source) == target else {
            throw CrewSaveError.refused("wooloo can’t make this change without altering other parts of "
                + "\(CrewClaudeOptions.file). Edit the file by hand.")
        }
        return text
    }

    // MARK: Pieces

    private static func isTable(_ item: CrewTOML.Item) -> Bool {
        if case .table(let table) = item.value { return table.header != nil }
        if case .array(let array) = item.value { return array.isArrayOfTables }
        return false
    }

    private static func normalized(_ source: CrewClaudeOptions.Source) -> CrewClaudeOptions.Source {
        var source = source
        source.roles = source.roles.filter { !$0.value.isEmpty }
        return source
    }

    /// Where the file's first `[roles…]` header is, if it has one.
    private static func firstRolesHeader(_ item: CrewTOML.Item?) -> Int? {
        guard let table = item?.table else { return nil }
        let headers = ([table.header] + table.entries.map { $0.item.table?.header }).compactMap { $0?.lowerBound }
        return headers.min()
    }

    /// What `target` says about the keys of `source` that differ, in the file's key order, as the TOML
    /// source of each value, nil for a key to remove.
    private static func changes(from had: Values, to wanted: Values, edit: CrewTOMLEdit) -> [(key: String, value: String?)] {
        var changes: [(key: String, value: String?)] = []
        func note<Value: Equatable>(_ key: CrewClaudeOptions.Key, _ old: Value?, _ new: Value?, _ text: (Value) -> String) {
            if old != new { changes.append((key.rawValue, new.map(text))) }
        }
        let string = { (value: String) in edit.string(value, singleLine: true) }
        note(.permissionMode, had.permissionMode, wanted.permissionMode) { string($0.rawValue) }
        note(.allowedTools, had.allowedTools, wanted.allowedTools, CrewTOMLEdit.list)
        note(.disallowedTools, had.disallowedTools, wanted.disallowedTools, CrewTOMLEdit.list)
        note(.tools, had.tools, wanted.tools, CrewTOMLEdit.list)
        note(.addDir, had.addDir, wanted.addDir, CrewTOMLEdit.list)
        note(.agent, had.agent, wanted.agent, string)
        return changes
    }

    /// Applies `changes` to a table of the file; a table left with nothing goes, unless it holds a comment.
    private static func update(_ target: CrewTOMLEdit.Target, _ changes: [(key: String, value: String?)],
                               in edit: inout CrewTOMLEdit) throws {
        let removing = Set(changes.filter { $0.value == nil }.map(\.key))
        let adding = changes.contains { $0.value != nil && target.table.entry($0.key) == nil }
        if !adding, Set(target.table.keys).subtracting(removing).isEmpty, edit.isRemovable(target) {
            edit.removeTable(target)
        } else {
            try edit.apply(changes, to: target)
        }
    }

    /// Why the options cannot be saved, in words for the person; nil when they can.
    static func problem(of settings: CrewClaudeSettings) -> String? {
        if let mode = settings.permissionMode, CrewClaudeOptions.PermissionMode(rawValue: mode) == nil {
            return "permission mode \(mode) is not one of \(CrewClaudeOptions.PermissionMode.allCases.map(\.rawValue).joined(separator: ", "))"
        }
        let lists: [(String, [String]?)] = [("allowed_tools", settings.allowedTools), ("disallowed_tools", settings.disallowedTools),
                                            ("tools", settings.tools), ("add_dir", settings.addDir)]
        for (key, list) in lists {
            guard let list else { continue }
            if list.count > CrewClaudeOptions.maxEntries { return "\(key): at most \(CrewClaudeOptions.maxEntries) entries" }
            for entry in list {
                if let why = CrewClaudeOptions.invalidEntry(entry, directory: key == "add_dir") { return "\(key): \(why)" }
            }
        }
        if let agent = settings.agent, !CrewClaudeOptions.validAgent(agent) {
            return "agent: expected the name of an agent in .claude/agents (letters, digits, . _ : -)"
        }
        return nil
    }

    private static func validate(_ settings: CrewClaudeSettings, place: String) throws {
        if let why = problem(of: settings) { throw CrewSaveError.refused("\(place): \(why)") }
    }
}
