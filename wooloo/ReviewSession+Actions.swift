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
                                   repositoryIsKnown: repository != nil,
                                   whitespace: options.ignoresWhitespace)
        if let cached = actionsCache, cached.key == key { return cached.actions }
        var table: [DiffFileKey: ReviewActionFile] = [:]
        for file in diff.files {
            guard let entry = state.entry(file.path) else { continue }
            let unmerged = entry.indexStatus == "U" || entry.worktreeStatus == "U"
                || (entry.indexStatus == "A" && entry.worktreeStatus == "A") || (entry.indexStatus == "D" && entry.worktreeStatus == "D")
            table[file.key] = ReviewActionFile(
                path: file.path, kind: entry.kind, isUntracked: entry.isUntracked, isUnmerged: unmerged, hasHunks: !file.hunks.isEmpty,
                // `patchWasCut` is false on purpose: a patch over the read limit is `.tooLarge` and never partly
                // loaded, so a patch on screen is whole. The core refuses a cut one anyway.
                isLossless: file.isLossless, patchWasCut: false, hasUnsavedTab: unsavedPaths.contains(file.path),
                isStale: state.struckOut.contains(file.path) || isStale(file.path),
                isIntentToAdd: !entry.isUntracked && entry.indexStatus == " " && entry.worktreeStatus == "A")
        }
        var context = ReviewActionContext(scope: scope) { table[$0] }
        context.isBusy = isActing
        context.isLocal = location.isLocal
        context.repositoryIsKnown = repository != nil
        context.ignoresWhitespace = options.ignoresWhitespace
        var result = ReviewActions(context: context)
        result.notes = noteActions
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
        // A note only reads the diff on screen, so it does not wait for an action to end.
        if action == .addNote {
            if case .unavailable(let reason?) = canAddNote(for: target) { actionMessage = reason } else { beginNote(for: target) }
            return
        }
        guard !isActing else { return }
        if case .unavailable(let reason) = actions.availability(of: action, for: target) {
            if let reason { actionMessage = reason }
            return
        }
        guard let requests = requests(for: target, action: action) else { return }
        let name = Self.entryName(action, target)
        actionMessage = nil
        resultMessage = nil
        pendingAnnouncement = ReviewAnnouncement.success(action, target: target, in: diff)
        isActing = true
        Task {
            await run(action, name: name, requests: requests, total: requests.count)
        }
    }

    /// "Stage all viewed": the viewed files of the Unstaged list, one at a time, stopping at the first refusal.
    func stageAllViewed() {
        guard !isActing, scope == .unstaged else { return }
        let files = viewedFilesToStage
        guard !files.isEmpty else { actionMessage = "No viewed files to stage"; return }
        let requests = files.map { ReviewActionFileRequest(path: $0.path, originalPath: $0.originalPath, isUntracked: $0.isUntracked, selection: nil) }
        actionMessage = nil
        resultMessage = nil
        pendingAnnouncement = "Staged \(requests.count) viewed \(requests.count == 1 ? "file" : "files"); ⌘Z to undo"
        isActing = true
        Task { await run(.stage, name: "Stage All Viewed", requests: requests, total: requests.count) }
    }

    /// The viewed files of the Unstaged list whose whole-file stage is available now: what "Stage all viewed" stages.
    var viewedFilesToStage: [ReviewFileEntry] {
        guard scope == .unstaged else { return [] }
        let actions = actions
        let keys = Dictionary(diff.files.map { ($0.path, $0.key) }, uniquingKeysWith: { first, _ in first })
        return state.activeFiles.filter { entry in
            guard let key = keys[entry.path] else { return false }
            return isViewed(entry.path) && actions.availability(of: .stage, for: .file(key)).isAvailable
        }
    }

    /// Whether "Stage all viewed" has a file to stage: the same filter as the command itself.
    var canStageAllViewed: Bool { !isActing && !viewedFilesToStage.isEmpty }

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
                    self.beginPendingNext()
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
        beginPendingNext()
        let outcome = (try? await WorkspaceFiles.blocking(at: location, priority: .userInitiated) {
            ReviewActionRunner.run(action, name: name, files: requests, plans: plans, at: location)
        }) ?? ReviewActionOutcome()
        if let entry = outcome.entry { undoManager.record(entry) }
        var message: String?
        if let failure = outcome.failure {
            let reason = Self.describe(failure.error, path: failure.path)
            message = total > 1 ? "\(action == .stage ? "Staged" : action == .unstage ? "Unstaged" : "Discarded") \(outcome.done.count) of \(total): \(reason)" : reason
        }
        // Only a discard changes files on disk; the tab reload compares with what it replaced.
        var replaced: [String: Data] = [:]
        if action == .discard { for path in outcome.done { replaced[path] = plans[path]?.bytes } }
        finish(message: message, touched: outcome.done, replaced: replaced)
    }

    private func finish(message: String?, touched: [String] = [], replaced: [String: Data] = [:]) {
        if let message { actionMessage = message }
        pendingNextCandidate = nil
        // Nothing was written: there is nothing to go on from.
        if touched.isEmpty { pendingNext = nil }
        // A key says nothing by itself: tell VoiceOver what it did, or why it did not.
        if let spoken = message ?? (touched.isEmpty ? nil : pendingAnnouncement), !spoken.isEmpty { announce(spoken) }
        // The strip says what VoiceOver is told, with Undo; a refusal is already in `actionMessage`.
        if message == nil, !touched.isEmpty, let result = pendingAnnouncement { showResult(result, canUndo: true) }
        pendingAnnouncement = nil
        if !touched.isEmpty { didChangeFiles(touched.map { ReviewChangedFile(path: $0, replaced: replaced[$0]) }) }
        // Busy until the read of what the action changed has landed: the hunks on screen are the old ones until then,
        // and a file's own refresh is not "stale" (that is for changes someone else made).
        refreshReleasingBusy(paths: touched.isEmpty ? nil : touched)
        controller.focus()
    }

    private static func describe(_ error: Error, path: String?) -> String {
        if let staging = error as? GitStagingError, staging == .changed, let path { return "\(path) changed on disk; reading its new version" }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: The message strip (#416)

    /// Shows what an action did, with the text VoiceOver is told, until `resultLifetime` has passed or another message,
    /// action or undo step replaces it. One message at a time: a refusal in `actionMessage` is cleared.
    func showResult(_ text: String, canUndo: Bool) {
        guard !text.isEmpty else { return }
        actionMessage = nil
        resultCounter += 1
        let id = resultCounter
        resultMessage = ReviewResultMessage(id: id, text: text, canUndo: canUndo)
        expire(id, after: resultLifetime)
    }

    /// Ends message `id` after `lifetime`. A newer message, or none, has its own life: only this one's timer ends it. It
    /// does not end it under the pointer or the keyboard (it goes a grace after they leave), and not at all while
    /// VoiceOver runs.
    func expire(_ id: Int, after lifetime: Duration) {
        Task { [weak self] in
            try? await Task.sleep(for: lifetime)
            guard let self, self.shownMessageID == id, !self.isVoiceOverEnabled() else { return }
            if self.isStripHeld { self.messageIsDue = true } else { self.clearMessage() }
        }
    }

    /// Ends the due message `id` after `resultGrace`, unless something replaced it, the strip was held or let go again
    /// meanwhile, or VoiceOver runs.
    func endAfterGrace(of id: Int) {
        let grace = resultGrace, token = graceToken
        Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard let self, self.graceToken == token, self.shownMessageID == id, !self.isStripHeld,
                  !self.isVoiceOverEnabled() else { return }
            self.clearMessage()
        }
    }

    private func clearMessage() {
        resultMessage = nil
        actionMessage = nil
    }

    /// The strip's Undo: the review's own undo manager, called directly, so it works with the keyboard anywhere
    /// (a note field, the find bar) and refuses as ⌘Z does when the file is not as the action left it.
    func undoLastResult() {
        guard resultMessage?.canUndo == true else { return }
        undoManager.undo()
        controller.focus()
    }

    /// Whether the strip's Undo can act now: no action or step is running, and there is something to undo.
    var canUndoFromStrip: Bool { resultMessage?.canUndo == true && undoManager.canUndo }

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
        // An undo or redo that wrote files tells the window, as the action itself did: clean tabs of them reload.
        undoManager.perform = { [weak self] entry, undoing in
            do {
                let applied = try await entry.apply(undoing: undoing, io: io)
                self?.didChangeFiles(applied.changedFiles(undoing: undoing))
                let spoken = "\(undoing ? "Undid" : "Redid") \(entry.name.lowercased())"
                self?.announce(spoken)
                self?.showResult(spoken, canUndo: false)
                return applied
            } catch let partial as ReviewUndoPartial {
                self?.didChangeFiles(partial.applied.changedFiles(undoing: partial.undoing))
                throw partial
            }
        }
        // One busy state for actions and undo steps: neither starts while the other runs (design 1).
        undoManager.isBlocked = { [weak self] in self?.isActing ?? false }
        undoManager.onStepStarted = { [weak self] in
            self?.resultMessage = nil
            self?.isActing = true
        }
        undoManager.onMessage = { [weak self] message in self?.actionMessage = message }
        // The step stays busy until the read that follows it has landed: nothing acts on the hunks it changed.
        undoManager.onStepFinished = { [weak self] in
            guard let self else { return }
            self.refreshReleasingBusy(paths: nil)
        }
    }
}

struct ReviewActionsKey: Equatable {
    var diff: Int
    var inputs: Int
    var scope: ReviewScope
    var acting: Bool
    var unsaved: Set<String>
    var repositoryIsKnown: Bool
    var whitespace: Bool
}
