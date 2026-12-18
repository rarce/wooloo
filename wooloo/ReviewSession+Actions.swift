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
                // `patchWasCut` is false on purpose: a patch over the read limit is `.tooLarge` and never partly
                // loaded, so a patch on screen is whole. The core refuses a cut one anyway.
                isLossless: file.isLossless, patchWasCut: false, hasUnsavedTab: unsavedPaths.contains(file.path),
                isStale: state.struckOut.contains(file.path) || isStale(file.path),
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
        pendingAnnouncement = nil
        if !touched.isEmpty { didChangeFiles(touched.map { ReviewChangedFile(path: $0, replaced: replaced[$0]) }) }
        // Busy until the read of what the action changed has landed: the hunks on screen are the old ones until then,
        // and a file's own refresh is not "stale" (that is for changes someone else made).
        refreshReleasingBusy(paths: touched.isEmpty ? nil : touched)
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
        // An undo or redo that wrote files tells the window, as the action itself did: clean tabs of them reload.
        undoManager.perform = { [weak self] entry, undoing in
            do {
                let applied = try await entry.apply(undoing: undoing, io: io)
                self?.didChangeFiles(applied.changedFiles(undoing: undoing))
                self?.announce("\(undoing ? "Undid" : "Redid") \(entry.name.lowercased())")
                return applied
            } catch let partial as ReviewUndoPartial {
                self?.didChangeFiles(partial.applied.changedFiles(undoing: partial.undoing))
                throw partial
            }
        }
        // One busy state for actions and undo steps: neither starts while the other runs (design 1).
        undoManager.isBlocked = { [weak self] in self?.isActing ?? false }
        undoManager.onStepStarted = { [weak self] in self?.isActing = true }
        undoManager.onMessage = { [weak self] message in self?.actionMessage = message }
        // The step stays busy until the read that follows it has landed: nothing acts on the hunks it changed.
        undoManager.onStepFinished = { [weak self] in
            guard let self else { return }
            self.refreshReleasingBusy(paths: nil)
        }
    }
}

/// The review's undo manager for a window, for ⌘Z when the keyboard is not in the table (a click on a SwiftUI
/// header button, say): the window delegate answers `windowWillReturnUndoManager` with it. A table registers when it
/// is in a window and leaves when it goes, so only a visible review answers, and any responder that has an undo
/// manager of its own (an editor) is asked first by the responder chain.
@MainActor
enum ReviewUndoFocus {
    private final class Entry { weak var manager: UndoManager?; init(_ manager: UndoManager) { self.manager = manager } }
    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func register(_ manager: UndoManager, in window: NSWindow) {
        entries[ObjectIdentifier(window)] = Entry(manager)
        ReviewUndoWindowDelegate.install(on: window)
    }

    static func unregister(_ manager: UndoManager, in window: NSWindow) {
        if entries[ObjectIdentifier(window)]?.manager === manager { entries[ObjectIdentifier(window)] = nil }
    }

    static func manager(for window: NSWindow) -> UndoManager? { entries[ObjectIdentifier(window)]?.manager }
}

/// Answers `windowWillReturnUndoManager` for a window that shows a review, whatever else the window has for a
/// delegate: it forwards every other message to the delegate that was there. `WorkspaceSessionWindowDelegate` (which
/// only exists when session backup is on) answers the same way itself, so it is left alone when present.
@MainActor
final class ReviewUndoWindowDelegate: NSObject, NSWindowDelegate {
    /// NSObject may query forwarding outside the main actor: the weak delegate is read under a lock.
    private final class Forwarding: @unchecked Sendable {
        private let lock = NSLock()
        private weak var value: NSWindowDelegate?
        var delegate: NSWindowDelegate? {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }
    private let forwarding = Forwarding()
    private static var retainKey: UInt8 = 0

    static func install(on window: NSWindow) {
        if window.delegate is ReviewUndoWindowDelegate || window.delegate is WorkspaceSessionWindowDelegate { return }
        let proxy = ReviewUndoWindowDelegate()
        proxy.forwarding.delegate = window.delegate
        // `NSWindow.delegate` does not retain: the window keeps the proxy.
        objc_setAssociatedObject(window, &retainKey, proxy, .OBJC_ASSOCIATION_RETAIN)
        window.delegate = proxy
    }

    override func responds(to selector: Selector!) -> Bool {
        if super.responds(to: selector) { return true }
        return forwarding.delegate?.responds(to: selector) ?? false
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { forwarding.delegate }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        ReviewUndoFocus.manager(for: window) ?? forwarding.delegate?.windowWillReturnUndoManager?(window)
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
