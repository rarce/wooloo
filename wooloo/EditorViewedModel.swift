#if os(macOS)
import Combine
import Foundation

/// The editor's viewed state of its file (#450): Review's key for the file, computed off the main thread, and the
/// worktree's shared marks. The item and ⌥⌘V read and change them here; Review, which holds the same marks, shows
/// a change made here at once, and this shows one made there.
@MainActor
final class EditorViewedModel: ObservableObject {
    /// What the model reaches outside itself, replaced in tests.
    @MainActor
    struct Dependencies {
        var board: ReviewViewedBoard = .shared
        var file: ReviewViewedFile = .standard
        /// Review's key for `path` of the worktree at `worktree`: nil when a part is unknown.
        var key: @Sendable (_ worktree: WorkspaceFileLocation, _ path: String) async -> WorkspaceFiles.ReviewViewedFileKey? = { worktree, path in
            (try? await WorkspaceFiles.blocking(at: worktree, priority: .userInitiated) {
                try WorkspaceFiles.reviewViewedKey(path: path, at: worktree)
            }) ?? nil
        }
    }

    /// What the key is computed from: the file and what it holds on disk, which a new version of the file changes.
    struct Identity: Equatable {
        var location: WorkspaceFileLocation
        var root: String
        var path: String
        var version: String?
        /// Which state of the repository the key was read in: a commit, a stage or an unstage changes the HEAD blob
        /// and whether Review lists the file, with nothing of the file's own changing.
        var repository: Int
    }

    /// The key of the file as it is on disk and whether Review lists it; nil until it is known, and when it cannot be.
    @Published private(set) var read: WorkspaceFiles.ReviewViewedFileKey?
    var key: ReviewViewedKey? { read?.key }
    /// The key is of the file as it is now, not of the version before the last reload or save.
    @Published private(set) var isCurrent = false
    @Published private(set) var isViewed = false
    @Published private(set) var hasWorktree = false
    @Published private(set) var isDirty = false

    /// The file became viewed, here or in Review: the change on disk it showed has been seen (#444).
    var onBecameViewed: (() -> Void)?

    private let dependencies: Dependencies
    private var identity: Identity?
    private var marks: ReviewViewedMarks?
    private var observation: ReviewViewedObservation?
    private var epoch = 0
    private var computing: Task<Void, Never>?

    init(_ dependencies: Dependencies? = nil) { self.dependencies = dependencies ?? Dependencies() }

    /// What the item shows now; nil when there is none.
    var item: EditorViewedItem? {
        EditorViewedItem.of(key: key, isListed: read?.isListed ?? false, hasWorktree: hasWorktree, isCurrent: isCurrent, isDirty: isDirty, isViewed: isViewed)
    }

    /// The editor's file, its worktree (nil outside Git or while it is not known) and its state. Called when any of
    /// them may have changed: it asks for the key again only when the file or its version did.
    func update(location: WorkspaceFileLocation, resolved: EditorWorktree.Resolved?, version: String?, isDirty: Bool,
                repository: Int = 0) {
        if self.isDirty != isDirty { self.isDirty = isDirty }
        guard let resolved else {
            if hasWorktree || identity != nil { forget() }
            return
        }
        let wanted = Identity(location: location, root: resolved.root, path: resolved.path, version: version, repository: repository)
        guard wanted != identity else { return }
        let sameFile = identity.map { $0.location == location && $0.root == resolved.root && $0.path == resolved.path } ?? false
        // A change of the repository alone asks again without disabling the item: the file is what it was.
        let sameVersion = sameFile && identity?.version == version
        identity = wanted
        hasWorktree = true
        follow(root: resolved.root, in: location)
        if !sameFile { setKey(nil, current: false) } else if !sameVersion { if isCurrent { isCurrent = false } }
        compute(wanted)
    }

    /// Marks the file viewed: the key it has on disk, the one Review lists it under. False when it cannot be.
    @discardableResult
    func mark() -> Bool {
        guard let marks, let key, item?.isEnabled == true, !isViewed else { return false }
        marks.mark(key, from: self)
        refreshViewed()
        return true
    }

    @discardableResult
    func unmark() -> Bool {
        guard let marks, let key, item?.isEnabled == true, isViewed else { return false }
        marks.unmark(key, from: self)
        refreshViewed()
        return true
    }

    func toggle() {
        if isViewed { unmark() } else { mark() }
    }

    /// The document or its Space changed to something with no worktree.
    func forget() {
        epoch += 1
        computing?.cancel()
        identity = nil
        marks = nil
        observation = nil
        hasWorktree = false
        setKey(nil, current: false)
    }

    // MARK: Private

    private func follow(root: String, in location: WorkspaceFileLocation) {
        let shared = dependencies.board.marks(root: root, file: dependencies.file)
        guard shared !== marks else { return }
        marks = shared
        observation = shared.observe { [weak self] origin in
            guard let self, origin !== self else { return }
            refreshViewed()
        }
    }

    private func compute(_ wanted: Identity) {
        epoch += 1
        let mine = epoch
        computing?.cancel()
        let worktree = WorkspaceFileLocation(machine: wanted.location.machine, session: wanted.location.session,
                                             workspaceID: wanted.location.workspaceID,
                                             workspaceLabel: wanted.location.workspaceLabel,
                                             root: wanted.root, backend: wanted.location.backend)
        let ask = dependencies.key
        computing = Task { [weak self] in
            let found = await ask(worktree, wanted.path)
            guard let self, mine == epoch, !Task.isCancelled else { return }
            setKey(found, current: true)
        }
    }

    private func setKey(_ new: WorkspaceFiles.ReviewViewedFileKey?, current: Bool) {
        if read != new { read = new }
        if isCurrent != current { isCurrent = current }
        refreshViewed()
    }

    private func refreshViewed() {
        let now = key.map { marks?.isViewed($0) ?? false } ?? false
        guard now != isViewed else { return }
        isViewed = now
        if now { onBecameViewed?() }
    }
}
#endif
