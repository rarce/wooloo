import Foundation

/// Who listens to a `ReviewViewedMarks`. A listener removes itself when it is released, from any thread.
final class ReviewViewedObservers: @unchecked Sendable {
    typealias Handler = @MainActor (_ origin: AnyObject?) -> Void
    private let lock = NSLock()
    private var handlers: [UUID: Handler] = [:]

    func add(_ handler: @escaping Handler) -> UUID {
        let id = UUID()
        lock.lock()
        handlers[id] = handler
        lock.unlock()
        return id
    }

    func remove(_ id: UUID) {
        lock.lock()
        handlers[id] = nil
        lock.unlock()
    }

    var all: [Handler] {
        lock.lock()
        defer { lock.unlock() }
        return Array(handlers.values)
    }
}

/// Keeps a listener alive; releasing it stops the calls.
final class ReviewViewedObservation: @unchecked Sendable {
    private let observers: ReviewViewedObservers
    private let id: UUID

    fileprivate init(observers: ReviewViewedObservers, id: UUID) {
        self.observers = observers
        self.id = id
    }

    deinit { observers.remove(id) }
}

/// The viewed marks of one worktree, shared by every Review tab and every editor of it in the process (#450, D6), so
/// a mark made in one is seen by the others at once and a tab that saves writes these marks, not a copy it loaded
/// earlier. The marks file holds every worktree's marks; this object saves only its own root's, through the file's
/// single write queue.
///
/// A change calls the listeners with its `origin`, the object that made it, so that one does not redo what it
/// already did.
@MainActor
final class ReviewViewedMarks {
    let root: String
    let file: ReviewViewedFile
    private(set) var store: ReviewViewedStore
    /// The file could not be read (anything but "not there"): marks made meanwhile stay in memory and are saved once
    /// it can be read, so no other worktree's marks are replaced (m2 of #394).
    private(set) var loadFailed = false
    private let observers = ReviewViewedObservers()

    init(root: String, file: ReviewViewedFile) {
        self.root = root
        self.file = file
        switch file.loadResult() {
        case .store(let found): store = found
        case .missing: store = ReviewViewedStore()
        case .unreadable:
            store = ReviewViewedStore()
            loadFailed = true
        }
    }

    func observe(_ handler: @escaping ReviewViewedObservers.Handler) -> ReviewViewedObservation {
        ReviewViewedObservation(observers: observers, id: observers.add(handler))
    }

    func isViewed(_ key: ReviewViewedKey) -> Bool { store.isViewed(key) }

    /// Marks it; false when it already was.
    @discardableResult
    func mark(_ key: ReviewViewedKey, from origin: AnyObject? = nil) -> Bool {
        change(from: origin) { $0.mark(key) }
    }

    @discardableResult
    func unmark(_ key: ReviewViewedKey, from origin: AnyObject? = nil) -> Bool {
        change(from: origin) { $0.unmark(key) }
    }

    /// Marks it, or removes the mark; returns whether it is viewed now.
    @discardableResult
    func toggle(_ key: ReviewViewedKey, from origin: AnyObject? = nil) -> Bool {
        change(from: origin) { $0.toggle(key) }
        return isViewed(key)
    }

    /// What a read of Review's list found: see `ReviewViewedStore.prune`. Saves whether or not it dropped anything,
    /// as the review always has, since a load that failed may have recovered.
    func prune(computed: [ReviewViewedKey], absent: ((String) -> Bool)?, from origin: AnyObject? = nil) {
        change(from: origin, save: .always) { $0.prune(root: root, computed: computed, absent: absent) }
    }

    /// When a review opens. The marks in memory are the truth while the file loaded: a mark another tab made and has not
    /// saved yet is in them, and a read now would drop it. Only after a failed load is the file read again, and then
    /// what it holds joins the marks.
    func reloadForOpen(from origin: AnyObject? = nil) {
        guard loadFailed else { return }
        change(from: origin, save: .never) { store in
            if file.recover(root: root, into: &store) { loadFailed = false }
        }
    }

    /// Saves this root's marks. After a load that failed it first tries the file again; while it cannot be read,
    /// nothing is written, so no other worktree's marks are lost, and the marks stay in memory.
    func save(from origin: AnyObject? = nil) {
        if loadFailed {
            let before = store
            guard file.recover(root: root, into: &store) else { return }
            loadFailed = false
            if store != before { notify(origin) }
        }
        file.saveLater(root: root, from: store)
    }

    private enum SaveRule { case ifChanged, always, never }

    /// Applies `edit`, saves as `rule` says and tells the listeners if the marks differ.
    @discardableResult
    private func change(from origin: AnyObject?, save rule: SaveRule = .ifChanged, _ edit: (inout ReviewViewedStore) -> Void) -> Bool {
        let before = store
        var updated = store
        edit(&updated)
        store = updated
        let changed = store != before
        if rule == .always || (rule == .ifChanged && changed) { save(from: origin) }
        if changed { notify(origin) }
        return changed
    }

    private func notify(_ origin: AnyObject?) {
        for handler in observers.all { handler(origin) }
    }
}

/// The marks of the process, one object per file and worktree: a second review, or an editor, of the same worktree
/// gets the first one's. Held weakly: the file is the record, and what is not open has nothing to keep in step.
@MainActor
final class ReviewViewedBoard {
    static let shared = ReviewViewedBoard()

    private struct Entry { weak var marks: ReviewViewedMarks? }
    private var entries: [String: Entry] = [:]

    func marks(root: String, file: ReviewViewedFile = .standard) -> ReviewViewedMarks {
        let identity = file.url.path + "\u{0}" + root
        if let existing = entries[identity]?.marks { return existing }
        entries = entries.filter { $0.value.marks != nil }
        let created = ReviewViewedMarks(root: root, file: file)
        entries[identity] = Entry(marks: created)
        return created
    }
}
