import AppKit
import Foundation

// The review session's actions (epic #385, issue #392): which are offered, what a click does, the confirmation
// for a discard, undo and redo. The decisions are `ReviewActions`, `ReviewDiscardPlan` and `ReviewUndo`; the I/O is
// `ReviewActionRunner`. This is the glue, on the main actor, and runs one action at a time per worktree.

/// What a discard asks the person before it runs: shown as a sheet by the surface.
struct ReviewDiscardPrompt: Identifiable {
    let id = UUID()
    var plan: ReviewDiscardPlan
    var run: @MainActor () -> Void
}

extension ReviewSession {
    // MARK: Availability

    /// The actions the table offers now. Cached by what it depends on, so a SwiftUI pass does not rebuild it.
    var actions: ReviewActions {
        let key = ReviewActionsKey(diff: diffRevision, inputs: inputsRevision, scope: scope, acting: isActing, unsaved: unsavedPaths,
                                   whitespace: options.ignoresWhitespace)
        if let cached = actionsCache, cached.key == key { return cached.actions }
        var table: [DiffFileKey: ReviewActionFile] = [:]
        for file in diff.files {
            guard let entry = state.entry(file.path) else { continue }
            let unmerged = entry.indexStatus == "U" || entry.worktreeStatus == "U"
                || (entry.indexStatus == "A" && entry.worktreeStatus == "A") || (entry.indexStatus == "D" && entry.worktreeStatus == "D")
            table[file.key] = ReviewActionFile(
                path: file.path, kind: entry.kind, isUntracked: entry.isUntracked, isUnmerged: unmerged, hasHunks: !file.hunks.isEmpty,
                isLossless: file.isLossless, patchWasCut: false, hasUnsavedTab: unsavedPaths.contains(file.path),
                isStale: state.struckOut.contains(file.path),
                isIntentToAdd: !entry.isUntracked && entry.indexStatus == " " && entry.worktreeStatus == "A")
        }
        var context = ReviewActionContext(scope: scope) { table[$0] }
        context.isBusy = isActing
        context.isLocal = location.isLocal
        context.ignoresWhitespace = options.ignoresWhitespace
        let result = ReviewActions(context: context)
        actionsCache = (key, result)
        return result
    }

    /// The paths of editor tabs with unsaved changes in this worktree, from the window.
    func setUnsavedPaths(_ paths: Set<String>) {
        guard paths != unsavedPaths else { return }
        unsavedPaths = paths
        actionsChanged()
    }

    // MARK: Perform

    /// A click on a button or menu item. Does nothing while an action runs.
    func perform(_ action: DiffAction, on target: DiffTarget) {
        guard !isActing else { return }
        if case .unavailable(let reason) = actions.availability(of: action, for: target) {
            if let reason { actionMessage = reason }
            return
        }
        guard let requests = requests(for: target, action: action) else { return }
        let name = Self.entryName(action, target)
        actionMessage = nil
        isActing = true
        Task {
            await run(action, name: name, requests: requests, total: requests.count)
        }
    }

    /// "Stage all viewed": the viewed files of the Unstaged list, one at a time, stopping at the first refusal.
    func stageAllViewed() {
        guard !isActing, scope == .unstaged else { return }
        let files = state.activeFiles.filter { entry in
            guard let key = diff.files.first(where: { $0.path == entry.path })?.key else { return false }
            return isViewed(entry.path) && actions.availability(of: .stage, for: .file(key)).isAvailable
        }
        guard !files.isEmpty else { actionMessage = "No viewed files to stage"; return }
        let requests = files.map { ReviewActionFileRequest(path: $0.path, originalPath: $0.originalPath, isUntracked: $0.isUntracked, selection: nil) }
        actionMessage = nil
        isActing = true
        Task { await run(.stage, name: "Stage All Viewed", requests: requests, total: requests.count) }
    }

    /// Whether a "Stage all viewed" would have a file to stage.
    var canStageAllViewed: Bool {
        guard scope == .unstaged, !isActing else { return false }
        return state.activeFiles.contains { isViewed($0.path) }
    }

    private func run(_ action: DiffAction, name: String, requests: [ReviewActionFileRequest], total: Int) async {
        let location = location
        let plans: [String: ReviewPlanRead]
        do {
            plans = try await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
                try ReviewActionRunner.plans(requests, at: location)
            }
        } catch {
            finish(message: Self.describe(error, path: requests.first?.path))
            return
        }
        if action == .discard {
            let plan = ReviewDiscardPlan(items: requests.map { request in
                let read = plans[request.path]
                let trashed = request.selection == nil && (read?.base.entry == nil || read?.base.entry?.intentToAdd == true)
                return .init(path: request.path, wholeFile: request.selection == nil, toTrash: trashed, size: read?.size ?? 0)
            })
            if plan.asks {
                // Decided before anything is written: the sheet runs the same plans when confirmed.
                isActing = false
                discardPrompt = ReviewDiscardPrompt(plan: plan) { [weak self] in
                    guard let self, !self.isActing else { return }
                    self.isActing = true
                    Task { await self.write(action, name: name, requests: requests, plans: plans, total: total) }
                }
                return
            }
        }
        await write(action, name: name, requests: requests, plans: plans, total: total)
    }

    private func write(_ action: DiffAction, name: String, requests: [ReviewActionFileRequest], plans: [String: ReviewPlanRead],
                       total: Int) async {
        let location = location
        let outcome = (try? await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            ReviewActionRunner.run(action, name: name, files: requests, plans: plans, at: location)
        }) ?? ReviewActionOutcome()
        if let entry = outcome.entry { undoManager.record(entry) }
        var message: String?
        if let failure = outcome.failure {
            let reason = Self.describe(failure.error, path: failure.path)
            message = total > 1 ? "\(action == .stage ? "Staged" : action == .unstage ? "Unstaged" : "Discarded") \(outcome.done.count) of \(total): \(reason)" : reason
        }
        finish(message: message, touched: outcome.done)
    }

    private func finish(message: String?, touched: [String] = []) {
        isActing = false
        if let message { actionMessage = message }
        if !touched.isEmpty { didChangeFiles(touched) }
        refresh(manual: false, paths: touched.isEmpty ? nil : touched)
        controller.focus()
    }

    private static func describe(_ error: Error, path: String?) -> String {
        if let staging = error as? GitStagingError, staging == .changed, let path { return "\(path) changed on disk: refresh the diff" }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: Targets

    private func requests(for target: DiffTarget, action: DiffAction) -> [ReviewActionFileRequest]? {
        guard let key = ReviewActions.fileKey(of: target), let file = diff.files.first(where: { $0.key == key }),
              let entry = state.entry(file.path) else { return nil }
        func request(_ selection: LineSelection?) -> ReviewActionFileRequest {
            ReviewActionFileRequest(path: entry.path, originalPath: entry.originalPath, isUntracked: entry.isUntracked, selection: selection)
        }
        switch target {
        case .file: return [request(nil)]
        case .hunk(let id):
            guard let hunk = file.hunks.first(where: { $0.id == id }) else { return nil }
            let chosen = Set(hunk.lines.enumerated().filter { $0.element.kind != .context }.map { DiffLineID.hunkLine(id, ordinal: $0.offset) })
            return chosen.isEmpty ? nil : [request(LineSelection(file: file, chosen: chosen))]
        case .lines(let ids):
            let changed = Set(ids.filter { id in
                guard case .hunkLine(let hunkID, let ordinal) = id, let hunk = file.hunks.first(where: { $0.id == hunkID }),
                      ordinal < hunk.lines.count else { return false }
                return hunk.lines[ordinal].kind != .context
            })
            guard !changed.isEmpty else { actionMessage = "Select added or removed lines"; return nil }
            return [request(LineSelection(file: file, chosen: changed))]
        }
    }

    private static func entryName(_ action: DiffAction, _ target: DiffTarget) -> String {
        let verb = DiffActionBar.title(action)
        switch target {
        case .file: return "\(verb) File"
        case .hunk: return "\(verb) Hunk"
        case .lines(let ids): return ids.count == 1 ? "\(verb) Line" : "\(verb) Lines"
        }
    }

    // MARK: Undo

    /// Connects the undo manager to this worktree's repository. Called once, from `init`.
    func configureUndo() {
        let io = ReviewRepositoryIO(location: location)
        undoManager.perform = { entry, undoing in try await entry.apply(undoing: undoing, io: io) }
        undoManager.onMessage = { [weak self] message in self?.actionMessage = message }
        undoManager.onStepFinished = { [weak self] in
            guard let self else { return }
            self.actionsChanged()
            self.refresh(manual: false)
        }
    }
}

struct ReviewActionsKey: Equatable {
    var diff: Int
    var inputs: Int
    var scope: ReviewScope
    var acting: Bool
    var unsaved: Set<String>
    var whitespace: Bool
}
