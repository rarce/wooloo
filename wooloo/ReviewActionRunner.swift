import Foundation

// The I/O of the review's actions (epic #385, issue #392): each action reads what it needs in one round trip
// (`reviewPlanRead`), calls the staging core or the whole-file operations, and returns the undo entry that says
// what changed. It runs where blocking work is allowed; `ReviewSession` calls it through `WorkspaceFiles.blocking`.

/// One file an action works on.
struct ReviewActionFileRequest: @unchecked Sendable {
    var path: String
    var originalPath: String?
    /// Untracked in the review's list: its whole-file discard goes to the Trash.
    var isUntracked: Bool
    /// The chosen lines of the patch on screen (a hunk is all of its change lines); nil is the whole file.
    var selection: LineSelection?
}

/// What an action did: the undo entry for what is done, and the file it stopped at when it did not finish.
struct ReviewActionOutcome: @unchecked Sendable {
    var entry: ReviewUndoEntry?
    var done: [String] = []
    var failure: (path: String, error: Error)?
}

enum ReviewActionRunner {
    /// The plan reads of the files, each in one round trip.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func plans(_ files: [ReviewActionFileRequest], at location: WorkspaceFileLocation) throws -> [String: ReviewPlanRead] {
        var result: [String: ReviewPlanRead] = [:]
        for file in files { result[file.path] = try WorkspaceFiles.reviewPlanRead(for: file.path, originalPath: file.originalPath, at: location) }
        return result
    }

    /// Runs `action` on each file in order and stops at the first refusal. One undo entry covers the files done.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func run(_ action: DiffAction, name: String, files: [ReviewActionFileRequest], plans: [String: ReviewPlanRead],
                    at location: WorkspaceFileLocation) -> ReviewActionOutcome {
        var outcome = ReviewActionOutcome()
        var changes: [ReviewUndoChange] = []
        var indexChanges: [ReviewIndexChange] = []
        for file in files {
            guard let plan = plans[file.path] else { continue }
            do {
                switch try one(action, file: file, plan: plan, at: location) {
                case .index(let change): indexChanges.append(contentsOf: change)
                case .other(let change): if let change { changes.append(change) }
                }
                outcome.done.append(file.path)
            } catch {
                outcome.failure = (file.path, error)
                break
            }
        }
        // The index changes of every file are one entry, restored under one lock; others are kept in order.
        if !indexChanges.isEmpty { changes.insert(.index(indexChanges), at: 0) }
        if !changes.isEmpty { outcome.entry = ReviewUndoEntry(name: name, changes: changes).fittingTheCap() }
        return outcome
    }

    /// The entry a partial stage or unstage left: the base's mode with the new blob; none when the entry was removed.
    private static func entry(after result: StagingResult, mode: String?) -> GitIndexEntry? {
        result.newBlob.map { GitIndexEntry(mode: mode ?? "100644", blob: $0) }
    }

    private enum Done {
        case index([ReviewIndexChange])
        case other(ReviewUndoChange?)
    }

    private static func one(_ action: DiffAction, file: ReviewActionFileRequest, plan: ReviewPlanRead,
                            at location: WorkspaceFileLocation) throws -> Done {
        let before = plan.base.entry
        switch (action, file.selection) {
        case (.stage, nil):
            let after = try WorkspaceFiles.reviewStageFile(plan, at: location)
            return .index([ReviewIndexChange(path: file.path, before: before, after: after)])
        case (.unstage, nil):
            let after = try WorkspaceFiles.reviewUnstageFile(plan, at: location)
            var changes = [ReviewIndexChange(path: file.path, before: before, after: after.first ?? nil)]
            if let original = plan.originalPath, after.count > 1 {
                changes.append(ReviewIndexChange(path: original, before: plan.originalIndex, after: after[1]))
            }
            return .index(changes)
        case (.stage, let selection?):
            let result = try WorkspaceFiles.stage(selection, base: plan.base, at: location)
            return .index([ReviewIndexChange(path: file.path, before: before, after: entry(after: result, mode: before?.mode))])
        case (.unstage, let selection?):
            let result = try WorkspaceFiles.unstage(selection, base: plan.base, at: location)
            return .index([ReviewIndexChange(path: file.path, before: before, after: entry(after: result, mode: before?.mode))])
        case (.discard, let selection?):
            let result = try WorkspaceFiles.discard(selection, base: plan.base, at: location)
            return .other(try worktreeChange(plan, written: result.writtenHash, at: location))
        case (.discard, nil):
            return .other(try discardFile(plan, at: location))
        default:
            throw GitStagingError.refused("This action does not apply here")
        }
    }

    /// A whole-file discard: a tracked file returns to its index content; an untracked file goes to the Trash; an
    /// intent-to-add file loses its entry and goes to the Trash (design 4).
    private static func discardFile(_ plan: ReviewPlanRead, at location: WorkspaceFileLocation) throws -> ReviewUndoChange? {
        if let reason = WorkspaceFiles.reviewFileRefusal(plan) { throw GitStagingError.refused(reason) }
        guard let entry = plan.base.entry else {
            let item = try WorkspaceFiles.reviewTrashFile(path: plan.path, expecting: plan.rawHash, at: location)
            return .trashed(path: plan.path, item: item, rawHash: plan.rawHash, entry: nil)
        }
        if entry.intentToAdd {
            _ = try WorkspaceFiles.reviewWriteIndex([GitIndexChange(path: plan.path, expect: entry, write: .remove, workTreeToken: plan.rawHash)], at: location)
            do {
                let item = try WorkspaceFiles.reviewTrashFile(path: plan.path, expecting: plan.rawHash, at: location)
                return .trashed(path: plan.path, item: item, rawHash: plan.rawHash, entry: entry)
            } catch {
                // The file stayed, so the entry that went with it comes back.
                _ = try? WorkspaceFiles.reviewWriteIndex([GitIndexChange(path: plan.path, expect: nil, write: .intentToAdd)], at: location)
                throw error
            }
        }
        let written = try WorkspaceFiles.reviewDiscardFile(plan, at: location)
        return try worktreeChange(plan, written: written, at: location)
    }

    /// The "before" bytes come from the plan read, not from what the core decided against: for a hunk or line
    /// discard the core works on its own read, and the two may differ in raw line endings. The undo restores what was
    /// read here, which is what was on disk when the plan was made (the hash guard covers the rest).
    ///
    /// The undo change of a discard that wrote a file whose raw hash is `written` (printed by the script that wrote
    /// it). The bytes for a redo come from a read right after; they are kept only if they hash to `written`. Nil when
    /// the file before was too large to keep: the discard has no undo.
    private static func worktreeChange(_ plan: ReviewPlanRead, written: String?, at location: WorkspaceFileLocation) throws -> ReviewUndoChange? {
        let before = ReviewFileState(plan)
        guard before.kind == .absent || before.bytes != nil, let written else { return nil }
        var after = ReviewFileState(kind: .file, hash: written, bytes: nil, mode: plan.base.entry?.mode ?? "100644")
        if written == "-" { after = .absent }
        // A read right after the write; the bytes count only if they are the ones the script hashed.
        if let read = try? WorkspaceFiles.reviewPlanRead(for: plan.path, at: location), read.rawHash == written {
            after = ReviewFileState(read)
        }
        return .worktree(path: plan.path, before: before, after: after)
    }
}

/// `ReviewUndoIO` over the repository of one location. Each call is blocking work for the location's machine.
struct ReviewRepositoryIO: ReviewUndoIO {
    let location: WorkspaceFileLocation

    func writeIndex(_ changes: [GitIndexChange]) async throws {
        let location = location
        try await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            _ = try WorkspaceFiles.reviewWriteIndex(changes, at: location)
        }
    }

    func indexEntry(_ path: String) async throws -> GitIndexEntry? {
        let location = location
        return try await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            try WorkspaceFiles.reviewPlanRead(for: path, at: location).base.entry
        }
    }

    func hash(_ path: String) async throws -> String {
        let location = location
        return try await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            try WorkspaceFiles.reviewHash(path: path, at: location)
        }
    }

    func writeFile(_ state: ReviewFileState, path: String, expecting hash: String) async throws {
        let location = location
        guard let bytes = state.bytes else { throw ReviewUndoError.refused("The content was too large to keep") }
        try await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            _ = try WorkspaceFiles.reviewRestoreBytes(bytes, symlink: state.kind == .symlink, mode: state.mode, expecting: hash,
                                                      path: path, at: location)
        }
    }

    func removeFile(path: String, expecting hash: String) async throws {
        let location = location
        try await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            try WorkspaceFiles.reviewRemoveFile(path: path, expecting: hash, at: location)
        }
    }

    func trash(path: String, expecting hash: String) async throws -> WorkspaceTrashedItem {
        let location = location
        return try await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            try WorkspaceFiles.reviewTrashFile(path: path, expecting: hash, at: location)
        }
    }

    func untrash(_ item: WorkspaceTrashedItem) async throws {
        let location = location
        try await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            try WorkspaceFiles.restore(item.trashPath, to: item.path, at: location)
        }
    }

    func isOccupied(_ path: String) async -> Bool {
        let location = location
        return ((try? await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            try WorkspaceFiles.reviewIsOccupied(path: path, at: location)
        }) ?? true)
    }
}

extension WorkspaceFiles {
    /// `wthash` of a path: its raw hash, the link text's for a symlink, `-` when there is nothing.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewHash(path: String, at location: WorkspaceFileLocation) throws -> String {
        try validateRelativePath(path)
        let script = workTreeHashFunction + "\np=\(quote(path)); f=\"./$p\"\nwthash \"$f\"\n"
        let answer = try gitScript(script, at: location, label: "git review hash", limit: 4_000)
        return String(decoding: answer, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? "-"
    }

    /// Whether anything (a file, a link, a folder) is at a path.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func reviewIsOccupied(path: String, at location: WorkspaceFileLocation) throws -> Bool {
        try validateRelativePath(path)
        let script = "p=\(quote(path)); f=\"./$p\"\nif [ -e \"$f\" ] || [ -L \"$f\" ]; then echo yes; else echo no; fi\n"
        let answer = try gitScript(script, at: location, label: "git review occupied", limit: 4_000)
        return String(decoding: answer, as: UTF8.self).split(separator: "\n").last == "yes"
    }
}
