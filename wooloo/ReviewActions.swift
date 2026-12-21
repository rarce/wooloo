import Foundation

// What the review surface lets a person do with a diff, as pure functions (epic #385, issue #392, design 1 and 6):
// which action is offered for a file, a hunk or a line selection, with the reason when it is not, and whether a
// discard asks and can be undone. The I/O is `ReviewActionRunner`; the session ties them to the table.

/// What availability needs to know about one file of the review.
struct ReviewActionFile: Equatable, Sendable {
    var path: String
    var kind: ReviewFileKind
    var isUntracked: Bool
    var isUnmerged: Bool
    /// The shown patch has hunks.
    var hasHunks: Bool
    var isLossless: Bool
    var patchWasCut: Bool
    /// An editor tab of this file in this worktree has unsaved changes.
    var hasUnsavedTab: Bool
    /// The file changed after its patch was loaded: an early refusal, never the safety (the core's check is).
    var isStale: Bool
    /// Intent-to-add (`git add -N`): its whole-file discard goes to the Trash like an untracked file's.
    var isIntentToAdd = false
}

struct ReviewActionContext: Sendable {
    var scope: ReviewScope
    /// While whitespace is ignored the patch is not the bytes on disk, so hunk and line targets are not offered.
    var ignoresWhitespace = false
    var whitespaceReason = DiffOptions.hunkActionsOffReason
    var isBusy = false
    /// Where the Space's folder is in its repository is known (`ReviewSession.repository`). A discard maps paths through
    /// it (the unsaved tabs, the editor tabs it reloads, the Trash), so it does not run on a guess.
    var repositoryIsKnown = true
    /// The Trash is this Mac's only.
    var isLocal = true
    var file: @Sendable (DiffFileKey) -> ReviewActionFile?

    init(scope: ReviewScope, file: @escaping @Sendable (DiffFileKey) -> ReviewActionFile?) {
        self.scope = scope
        self.file = file
    }
}

/// The review's `DiffActions`: availability is pure; `perform` is the session's.
struct ReviewActions: DiffActions {
    var context: ReviewActionContext
    var execute: @Sendable (DiffAction, DiffTarget) async throws -> Void = { _, _ in }
    /// Add Note is the notes' (epic #385, issue #393): it asks nothing of Git, so it answers here and is not run by
    /// the session's staging path.
    var notes: ReviewNoteActions?

    init(context: ReviewActionContext, execute: @escaping @Sendable (DiffAction, DiffTarget) async throws -> Void = { _, _ in }) {
        self.context = context
        self.execute = execute
    }

    static let working = "Working…"
    static let repositoryUnknown = "Git did not say where the repository is"
    static let readOnlyReason = "This view only reads"

    func perform(_ action: DiffAction, on target: DiffTarget) async throws {
        if action == .addNote { try await notes?.perform(action, on: target) } else { try await execute(action, target) }
    }

    /// The file a target is in; nil for lines of more than one file.
    static func fileKey(of target: DiffTarget) -> DiffFileKey? {
        switch target {
        case .file(let key): key
        case .hunk(let id): id.file
        case .lines(let ids):
            ids.first.map(\.file).flatMap { first in ids.allSatisfy { $0.file == first } ? first : nil }
        }
    }

    /// All and Branch only read: their headers show no Stage, Unstage or Discard button, only Add Note (#417 N8).
    func offersButton(_ action: DiffAction, for target: DiffTarget) -> Bool {
        guard action == .stage || action == .unstage || action == .discard else { return true }
        return context.scope == .unstaged || context.scope == .staged
    }

    func availability(of action: DiffAction, for target: DiffTarget) -> DiffActionAvailability {
        if action == .addNote { return notes?.availability(of: action, for: target) ?? .unavailable(reason: nil) }
        guard action == .stage || action == .unstage || action == .discard else { return .unavailable(reason: nil) }
        // The scope decides whether the action exists here, before anything else: a busy review does not show
        // Unstage in Unstaged.
        switch (context.scope, action) {
        case (.unstaged, .stage), (.unstaged, .discard), (.staged, .unstage): break
        case (.unstaged, _), (.staged, .stage): return .unavailable(reason: nil)
        case (.staged, .discard): return .unavailable(reason: "Discard works on unstaged changes; switch to Unstaged")
        case (.all, _), (.branch, _):
            let wanted = action == .unstage ? "Staged" : "Unstaged"
            return .unavailable(reason: "\(Self.readOnlyReason); switch to \(wanted)")
        default: return .unavailable(reason: nil)
        }
        if context.isBusy { return .unavailable(reason: Self.working) }
        if case .lines(let ids) = target, ids.isEmpty { return .unavailable(reason: nil) }
        guard let key = Self.fileKey(of: target) else { return .unavailable(reason: "Select lines in one file") }
        guard let file = context.file(key) else { return .unavailable(reason: nil) }
        if action == .discard, !context.repositoryIsKnown { return .unavailable(reason: Self.repositoryUnknown) }
        if file.isUnmerged { return .unavailable(reason: "Resolve the conflict first") }
        if file.kind == .submodule { return .unavailable(reason: "Submodules change as a whole: use Git in a terminal") }
        if file.isStale { return .unavailable(reason: "The file changed; reading its new version") }

        if case .file = target {
            if action == .discard {
                if file.hasUnsavedTab { return .unavailable(reason: "Save or close the editor tab first") }
                if file.isUntracked || file.isIntentToAdd, !context.isLocal { return .unavailable(reason: "The Trash is only available on this Mac") }
            }
            return .available
        }
        // A hunk or a line selection.
        if context.ignoresWhitespace { return .unavailable(reason: context.whitespaceReason) }
        if file.isUntracked { return .unavailable(reason: action == .discard ? "Discard the whole file instead" : "Stage the whole file first") }
        switch file.kind {
        case .binary, .lfsPointer: return .unavailable(reason: file.kind == .binary ? "Binary file" : "Stored with Git LFS")
        case .symlink: return .unavailable(reason: "Symlinks change as a whole")
        case .tooLarge: return .unavailable(reason: "Too large for line actions")
        case .text, .submodule: break
        }
        if !file.isLossless { return .unavailable(reason: DiffFile.notUTF8Note) }
        if file.patchWasCut { return .unavailable(reason: "The diff is too large to change by hand") }
        if !file.hasHunks { return .unavailable(reason: "Only the whole file can change") }
        if action == .discard, file.hasUnsavedTab { return .unavailable(reason: "Save or close the editor tab first") }
        return .available
    }
}

/// Whether a discard asks first and whether it can be undone, decided from what the plan reads saw and before
/// anything is written (design 3 and 6).
struct ReviewDiscardPlan: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        var path: String
        /// The whole file is discarded, not a hunk or lines of it.
        var wholeFile: Bool
        /// It goes to the Trash (an untracked or intent-to-add file), whose undo does not need kept bytes.
        var toTrash: Bool
        /// The work-tree file's size in bytes: what an undo has to keep.
        var size: Int
    }

    var items: [Item]

    var undoable: Bool { ReviewUndoLimits.canUndoDiscard(sizes: items.filter { !$0.toTrash }.map(\.size)) }
    var asks: Bool { !undoable || items.count >= 2 || items.contains { $0.wholeFile } }
    var movesToTrash: Bool { items.contains { $0.toTrash } }

    /// The sheet's text: what is discarded, and that it can or cannot be undone.
    var title: String {
        if items.count == 1, let item = items.first { return "Discard changes in \(item.path)?" }
        return "Discard changes in \(items.count) files?"
    }

    var detail: String {
        var parts: [String] = []
        if movesToTrash { parts.append("New files move to the Trash.") }
        parts.append(undoable ? "You can undo this." : "This cannot be undone: the content is too large to keep.")
        return parts.joined(separator: " ")
    }
}
