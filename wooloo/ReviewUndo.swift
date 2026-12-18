import Foundation

// The review surface's undo (epic #385, issue #392, design 5): entries are states, not recipes. Each says what
// the index entry or the work-tree file was before and after an action; applying one writes the other state, and
// only if the thing is still as the action left it. A refusal changes nothing. Foundation only except the
// `UndoManager` facade at the end, so the logic is tested without a window.

/// A work-tree path as an undo entry keeps it: absent, a file with its bytes, or a symlink with its link text.
struct ReviewFileState: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case absent, file, symlink }

    var kind: Kind
    /// `wthash` of it: the bytes' raw hash, the link text's for a symlink, `-` for absent.
    var hash: String
    /// The bytes (the link text for a symlink) when they were kept; nil when too large or not read.
    var bytes: Data?
    /// The mode to give a file that has to be recreated: 100644, 100755 or 120000.
    var mode: String

    static let absent = ReviewFileState(kind: .absent, hash: "-", bytes: Data(), mode: "100644")

    /// Memory this state costs an entry.
    var keptBytes: Int { bytes?.count ?? 0 }

    /// What a plan read saw.
    init(_ plan: ReviewPlanRead) {
        switch plan.state {
        case .absent: self = .absent
        case .other: self = ReviewFileState(kind: .file, hash: plan.rawHash, bytes: nil, mode: "100644")
        case .file: self = ReviewFileState(kind: .file, hash: plan.rawHash, bytes: plan.bytes, mode: "100644")
        case .executable: self = ReviewFileState(kind: .file, hash: plan.rawHash, bytes: plan.bytes, mode: "100755")
        case .symlink: self = ReviewFileState(kind: .symlink, hash: plan.rawHash, bytes: plan.bytes, mode: "120000")
        }
    }

    init(kind: Kind, hash: String, bytes: Data?, mode: String) {
        self.kind = kind; self.hash = hash; self.bytes = bytes; self.mode = mode
    }
}

/// One path's index entry before and after an action; nil is "no entry", an entry's `intentToAdd` is that state.
struct ReviewIndexChange: Equatable, Sendable {
    var path: String
    var before: GitIndexEntry?
    var after: GitIndexEntry?
}

enum ReviewUndoChange: Equatable, Sendable {
    /// Stage, unstage and their restores: all paths are written under one lock, or none.
    case index([ReviewIndexChange])
    /// A discard of content: the file before and after.
    case worktree(path: String, before: ReviewFileState, after: ReviewFileState)
    /// A whole file in the Trash. `entry` is the intent-to-add index entry that went with it, if any.
    case trashed(path: String, item: WorkspaceTrashedItem, rawHash: String, entry: GitIndexEntry?)
}

struct ReviewUndoEntry: Equatable, Sendable {
    var name: String
    var changes: [ReviewUndoChange]

    /// Over the entry's cap, the "after" bytes go: an undo still works and a redo is refused as too large.
    func fittingTheCap() -> ReviewUndoEntry {
        guard keptBytes > ReviewUndoLimits.entry else { return self }
        var copy = self
        copy.changes = changes.map { change in
            guard case .worktree(let path, let before, var after) = change else { return change }
            after.bytes = nil
            return .worktree(path: path, before: before, after: after)
        }
        return copy
    }

    /// The files an application of this entry wrote that an editor tab may show, with what each replaced: the "after"
    /// bytes when undoing and the "before" bytes when redoing. A file the Trash took or returned, or one the step removed, has no tab to reload.
    func changedFiles(undoing: Bool) -> [ReviewChangedFile] {
        changes.compactMap { change in
            guard case .worktree(let path, let before, let after) = change else { return nil }
            // The state written is `before` when undoing and `after` when redoing: an absent one means the step
            // removed the file (the undo of a recreated file), so there is nothing for a tab to load.
            guard (undoing ? before : after).kind != .absent else { return nil }
            return ReviewChangedFile(path: path, replaced: (undoing ? after : before).bytes)
        }
    }

    /// How many files the entry covers (an index change counts all its paths).
    var pathCount: Int { changes.reduce(0) { $0 + $1.pathCount } }

    /// The bytes this entry holds in memory: both strings of every work-tree change.
    var keptBytes: Int {
        changes.reduce(0) { total, change in
            if case .worktree(_, let before, let after) = change { return total + before.keptBytes + after.keptBytes }
            return total
        }
    }
}

enum ReviewUndoLimits {
    /// Per file, and per entry counting both strings of every file.
    static let file = WorkspaceFiles.reviewUndoFileCap
    static let entry = 4_000_000
    static let levels = 50

    /// Whether a discard of files of these sizes can be undone, decided before anything is written: each file
    /// within the cap and both strings of all of them within the entry's.
    static func canUndoDiscard(sizes: [Int]) -> Bool {
        sizes.allSatisfy { $0 <= file } && sizes.reduce(0) { $0 + 2 * $1 } <= entry
    }
}

/// What applying an entry needs from the repository. The app's is `WorkspaceFiles`; tests use a fake.
protocol ReviewUndoIO: Sendable {
    func writeIndex(_ changes: [GitIndexChange]) async throws
    func indexEntry(_ path: String) async throws -> GitIndexEntry?
    /// `wthash` of a path: `-` when there is nothing.
    func hash(_ path: String) async throws -> String
    func writeFile(_ state: ReviewFileState, path: String, expecting hash: String) async throws
    func removeFile(path: String, expecting hash: String) async throws
    func trash(path: String, expecting hash: String) async throws -> WorkspaceTrashedItem
    /// Puts a trashed item back; refuses when its path is occupied.
    func untrash(_ item: WorkspaceTrashedItem) async throws
    func isOccupied(_ path: String) async -> Bool
}

/// An undo or redo that stopped partway: `applied` is the entry of what was done (to push on the other stack).
struct ReviewUndoPartial: Error, LocalizedError {
    var applied: ReviewUndoEntry
    var total: Int
    var failedPath: String
    var reason: Error
    var undoing: Bool

    var errorDescription: String? {
        let why = (reason as? LocalizedError)?.errorDescription ?? reason.localizedDescription
        let detail = reason as? GitStagingError == .changed ? "\(failedPath) changed" : why
        return "\(undoing ? "Undone" : "Redone") in \(applied.pathCount) of \(total) files: \(detail)"
    }
}

extension ReviewUndoChange {
    /// How many files the change covers: an index change covers all its paths.
    var pathCount: Int {
        if case .index(let paths) = self { return paths.count }
        return 1
    }

    /// The path an error about this change names.
    var firstPath: String {
        switch self {
        case .index(let paths): paths.first?.path ?? ""
        case .worktree(let path, _, _), .trashed(let path, _, _, _): path
        }
    }
}

enum ReviewUndoError: Error, Equatable, LocalizedError {
    case refused(String)

    var errorDescription: String? { if case .refused(let reason) = self { return reason } else { return nil } }
}

extension ReviewUndoEntry {
    /// Writes the other state of every change and returns the entry that undoes this application: what a redo
    /// applies after an undo, and the reverse. Nothing is written unless the checks hold; a failed entry is
    /// dropped by the caller.
    func apply(undoing: Bool, io: any ReviewUndoIO) async throws -> ReviewUndoEntry {
        // Check every work-tree file first, so a refusal in the second file does not follow a write to the first.
        for change in changes {
            if case .worktree(let path, let before, let after) = change {
                let expected = undoing ? after : before
                guard try await io.hash(path) == expected.hash else { throw GitStagingError.changed }
                let target = undoing ? before : after
                if target.kind != .absent, target.bytes == nil {
                    throw ReviewUndoError.refused("Not \(undoing ? "undone" : "redone"): the content was too large to keep")
                }
            }
        }
        var next: [ReviewUndoChange] = []
        for change in changes {
            do { try await applyOne(change, undoing: undoing, io: io, into: &next) } catch {
                // Stopped partway: what was applied stays applied, and its inverse is returned to the caller so the
                // stacks stay consistent and those files can still be redone. The rest is dropped.
                if next.isEmpty { throw error }
                throw ReviewUndoPartial(applied: ReviewUndoEntry(name: name, changes: next), total: pathCount,
                                        failedPath: change.firstPath, reason: error, undoing: undoing)
            }
        }
        return ReviewUndoEntry(name: name, changes: next)
    }

    private func applyOne(_ change: ReviewUndoChange, undoing: Bool, io: any ReviewUndoIO, into next: inout [ReviewUndoChange]) async throws {
        switch change {
            case .index(let paths):
                let writes = paths.map { path in
                    Self.write(path.path, expect: undoing ? path.after : path.before, to: undoing ? path.before : path.after)
                }
                try await io.writeIndex(writes)
                next.append(change)
            case .worktree(let path, let before, let after):
                let expected = undoing ? after : before
                let target = undoing ? before : after
                if target.kind == .absent {
                    try await io.removeFile(path: path, expecting: expected.hash)
                } else {
                    try await io.writeFile(target, path: path, expecting: expected.hash)
                }
                next.append(change)
            case .trashed(let path, let item, let rawHash, let entry):
                if undoing {
                    guard await !io.isOccupied(path) else { throw ReviewUndoError.refused("Not undone: \(path) exists again") }
                    if entry != nil, try await io.indexEntry(path) != nil { throw ReviewUndoError.refused("Not undone: \(path) is in the index again") }
                    try await io.untrash(item)
                    if entry != nil {
                        do {
                            try await io.writeIndex([GitIndexChange(path: path, expect: nil, write: .intentToAdd)])
                        } catch {
                            // The entry could not come back: the file goes back to the Trash, so the undo is refused whole.
                            _ = try? await io.trash(path: path, expecting: rawHash)
                            throw error
                        }
                    }
                    next.append(change)
                } else {
                    if let entry {
                        try await io.writeIndex([GitIndexChange(path: path, expect: entry, write: .remove, workTreeToken: rawHash)])
                    }
                    do {
                        let moved = try await io.trash(path: path, expecting: rawHash)
                        next.append(.trashed(path: path, item: moved, rawHash: rawHash, entry: entry))
                    } catch {
                        if entry != nil { _ = try? await io.writeIndex([GitIndexChange(path: path, expect: nil, write: .intentToAdd)]) }
                        throw error
                    }
                }
        }
    }

    /// The write that takes a path's entry from `expect` to `target`.
    private static func write(_ path: String, expect: GitIndexEntry?, to target: GitIndexEntry?) -> GitIndexChange {
        let write: GitIndexChange.Write
        if let target {
            write = target.intentToAdd ? .intentToAdd : .entry(mode: target.mode, blob: target.blob)
        } else {
            write = .remove
        }
        return GitIndexChange(path: path, expect: expect, write: write)
    }
}

/// The two stacks of an undo manager, without the manager: the pure part of `ReviewUndoManager`.
struct ReviewUndoStacks: Equatable, Sendable {
    private(set) var undo: [ReviewUndoEntry] = []
    private(set) var redo: [ReviewUndoEntry] = []

    var undoName: String? { undo.last?.name }
    var redoName: String? { redo.last?.name }

    /// A new action: it is the next undo and the redo stack is gone, as in any editor.
    mutating func record(_ entry: ReviewUndoEntry) {
        undo.append(entry)
        if undo.count > ReviewUndoLimits.levels { undo.removeFirst(undo.count - ReviewUndoLimits.levels) }
        redo = []
    }

    mutating func popUndo() -> ReviewUndoEntry? { undo.popLast() }
    mutating func popRedo() -> ReviewUndoEntry? { redo.popLast() }
    /// What an undo applied: the entry that redoes it.
    mutating func pushRedo(_ entry: ReviewUndoEntry) { redo.append(entry) }
    mutating func pushUndo(_ entry: ReviewUndoEntry) { undo.append(entry) }
    mutating func removeAll() { undo = []; redo = [] }
}

#if canImport(AppKit)
import AppKit

/// The undo manager of one review surface. The stacks are `ReviewUndoStacks`; this is the face the Edit menu and
/// the responder chain talk to, with the work done by `perform`, which applies an entry and throws a refusal.
/// A refused entry is dropped, and the message goes to `onMessage`. It runs one step at a time. Used from the main
/// thread only (the responder chain's); it is not actor-isolated because `UndoManager`'s members are not.
final class ReviewUndoManager: UndoManager {
    private(set) var stacks = ReviewUndoStacks()
    private var isWorking = false
    var perform: (ReviewUndoEntry, Bool) async throws -> ReviewUndoEntry = { entry, _ in entry }
    var onMessage: (String) -> Void = { _ in }
    /// Called when a step ended, whether it was applied or refused, so the owner can refresh what it shows.
    var onStepFinished: () -> Void = {}
    /// Called right after a step began, so the owner can show it as busy (the same state as a running action).
    var onStepStarted: () -> Void = {}
    /// True while something else runs: no step starts, and the menu items are off.
    var isBlocked: () -> Bool = { false }

    override init() {
        super.init()
        levelsOfUndo = ReviewUndoLimits.levels
    }

    func record(_ entry: ReviewUndoEntry) {
        assertNoForeignRegistration()
        stacks.record(entry)
    }

    /// The manager's own stacks are never used: a registration through any API (the closure form included) would
    /// make `UndoManager`'s own `canUndo` or `canRedo` true. It is checked wherever the review touches its stacks,
    /// so a leak is a failing test. What it cannot see is a notebook that registered here from a stale
    /// `@Environment(\.undoManager)` between two of those calls.
    private func assertNoForeignRegistration() {
        assert(!super.canUndo && !super.canRedo, "A foreign undo registration landed in the review's undo manager")
    }

    // Nothing but the review's own entries goes on these stacks. A view that registers here (a notebook asked for the
    // window's undo manager, say) would have its step offered by the review's menu item: it shows up in debug.
    override func registerUndo(withTarget target: Any, selector: Selector, object anObject: Any?) {
        assertionFailure("Only ReviewUndoEntry values are recorded in the review's undo manager")
    }

    override func prepare(withInvocationTarget target: Any) -> Any {
        assertionFailure("Only ReviewUndoEntry values are recorded in the review's undo manager")
        return super.prepare(withInvocationTarget: target)
    }

    override var canUndo: Bool { !isWorking && !isBlocked() && stacks.undoName != nil }
    override var canRedo: Bool { !isWorking && !isBlocked() && stacks.redoName != nil }
    override var undoMenuItemTitle: String { stacks.undoName.map { "Undo " + $0 } ?? "Undo" }
    override var redoMenuItemTitle: String { stacks.redoName.map { "Redo " + $0 } ?? "Redo" }
    override func removeAllActions() { stacks.removeAll() }

    override func undo() { step(undoing: true) }
    override func redo() { step(undoing: false) }

    private func step(undoing: Bool) {
        assertNoForeignRegistration()
        guard !isWorking, !isBlocked(), let entry = undoing ? stacks.popUndo() : stacks.popRedo() else { return }
        isWorking = true
        onStepStarted()
        Task { @MainActor in
            do {
                let inverse = try await perform(entry, undoing)
                if undoing { stacks.pushRedo(inverse) } else { stacks.pushUndo(inverse) }
            } catch let partial as ReviewUndoPartial {
                if undoing { stacks.pushRedo(partial.applied) } else { stacks.pushUndo(partial.applied) }
                onMessage(partial.errorDescription ?? "Partly done")
            } catch {
                let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                onMessage(reason.hasPrefix("Not ") ? reason : "Not \(undoing ? "undone" : "redone"): \(reason)")
            }
            isWorking = false
            onStepFinished()
        }
    }
}
#endif
