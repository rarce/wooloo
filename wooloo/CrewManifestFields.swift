import Foundation

/// Writes what the editor changes in `.herdr/crew.toml` besides names and prompts: `worktree`,
/// `extra`, `start_message`, `common_prompt` and the `model`, `effort` and `fallback_model` of the
/// crew and of each role. Only the keys herdr-crew accepts are written; the other Claude options
/// are `CrewClaudeOptionsEditor`'s.
enum CrewManifestFields {
    /// `text`, whose manifest is `manifest`, with the draft's fields in place of its own.
    static func apply(_ draft: CrewDraft, to text: String, manifest: CrewManifest) throws -> String {
        var edit = CrewTOMLEdit(text)
        let document = manifest.document

        var root: [(key: String, value: String?)] = []
        if !same(manifest.commonPrompt, draft.commonPrompt) {
            root.append(("common_prompt", draft.commonPrompt.map { edit.string($0, singleLine: false) }))
        }
        if !same(manifest.startMessage, draft.startMessage) {
            root.append(("start_message", draft.startMessage.map { edit.string($0, singleLine: false) }))
        }
        if !root.isEmpty { try edit.apply(root, to: CrewTOMLEdit.Target(document: document)) }

        var blocks: [String] = []
        let project = options(from: manifest.claude, to: draft.defaults.manifestOptions, edit: edit)
        if !project.isEmpty {
            if let item = document["claude"] {
                try update(CrewTOMLEdit.Target(item), project, in: &edit)
            } else {
                blocks.append(edit.table("[claude]", project.compactMap { change in change.value.map { (change.key, $0) } }))
            }
        }

        guard let array = document["roles"]?.array else { return try finish(edit, blocks) }
        for ((role, draftRole), item) in zip(zip(manifest.roles, draft.roles), array.items) {
            var changes: [(key: String, value: String?)] = []
            if role.worktree != draftRole.worktree { changes.append(("worktree", draftRole.worktree ? "true" : nil)) }
            if role.extra != draftRole.extra { changes.append(("extra", draftRole.extra ? "true" : nil)) }
            if !same(role.startMessage, draftRole.startMessage) {
                changes.append(("start_message", draftRole.startMessage.map { edit.string($0, singleLine: item.table?.kind == .inline) }))
            }
            let target = try CrewTOMLEdit.Target(item)
            if !changes.isEmpty { try edit.apply(changes, to: target) }

            let own = options(from: role.claudeOverrides, to: draftRole.claude.manifestOptions, edit: edit)
            guard !own.isEmpty else { continue }
            if let claude = target.table["claude"] {
                try update(CrewTOMLEdit.Target(claude), own, in: &edit)
            } else if target.table.kind == .inline {
                let entries = own.compactMap { change in change.value.map { "\(CrewTOMLEdit.key(change.key)) = \($0)" } }
                if !entries.isEmpty { try edit.apply([("claude", "{ " + entries.joined(separator: ", ") + " }")], to: target) }
            } else if own.contains(where: { $0.value != nil }) {
                // A table of the role's own, right after its values and before its other subtables.
                let block = edit.table("[roles.claude]", own.compactMap { change in change.value.map { (change.key, $0) } })
                edit.insert(edit.newline + block, at: edit.bodyEnd(target))
            }
        }
        return try finish(edit, blocks)
    }

    private static func finish(_ edit: CrewTOMLEdit, _ blocks: [String]) throws -> String {
        var edit = edit
        edit.append(blocks)
        return try edit.result()
    }

    private static func same(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): CrewManifestEditor.same(a, b)
        default: false
        }
    }

    /// The changes of `model`, `effort` and `fallback_model`, as TOML source or nil to remove the key.
    private static func options(from had: CrewManifest.ClaudeOptions, to wanted: CrewManifest.ClaudeOptions,
                                edit: CrewTOMLEdit) -> [(key: String, value: String?)] {
        [("model", had.model, wanted.model), ("effort", had.effort, wanted.effort),
         ("fallback_model", had.fallbackModel, wanted.fallbackModel)].compactMap { key, old, new in
            same(old, new) ? nil : (key, new.map { edit.string($0, singleLine: true) })
        }
    }

    /// Applies `changes` to a `claude` table; one left with no key goes, unless it holds a comment.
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
}
