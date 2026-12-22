import Foundation

/// The identity of a file's content as a reviewer has seen it (epic #385, D8): the worktree, the path, the
/// path's blob in HEAD (the empty blob for an added file) and the hash of the working-tree file's bytes (`-`
/// for a deleted one). It names no scope, so staging a hunk leaves it as it was; an edit changes
/// `contentHash`, a commit or checkout changes `headBlob`.
struct ReviewViewedKey: Hashable, Sendable {
    let root: String
    let path: String
    let headBlob: String
    let contentHash: String

    static let deleted = "-"

    /// The token saved for the key under its root.
    var token: String { [path, headBlob, contentHash].joined(separator: "\u{0}") }
}

/// The viewed marks of every worktree, saved as `[root: [token]]`.
struct ReviewViewedStore: Equatable, Codable, Sendable {
    private(set) var marks: [String: Set<String>] = [:]

    func isViewed(_ key: ReviewViewedKey) -> Bool { marks[key.root]?.contains(key.token) == true }

    mutating func mark(_ key: ReviewViewedKey) { marks[key.root, default: []].insert(key.token) }

    mutating func unmark(_ key: ReviewViewedKey) {
        marks[key.root]?.remove(key.token)
        if marks[key.root]?.isEmpty == true { marks[key.root] = nil }
    }

    /// Marks it, or removes the mark; returns whether it is viewed now.
    @discardableResult
    mutating func toggle(_ key: ReviewViewedKey) -> Bool {
        if isViewed(key) { unmark(key); return false }
        mark(key)
        return true
    }

    /// Drops the marks of `root` that a read has shown to be stale, path by path, and the root when none is left.
    /// A mark goes when this read computed a different key for its path (the file or HEAD changed), or, when
    /// `absent` is given, when the path is not in it (a path no longer changed anywhere). A mark never goes
    /// because its path is missing from this read's scope or because its key could not be computed: a scope
    /// change or a failed hash batch must not forget what was reviewed.
    mutating func prune(root: String, computed: [ReviewViewedKey], absent isAbsent: ((String) -> Bool)? = nil) {
        guard let saved = marks[root] else { return }
        let latest = Dictionary(computed.filter { $0.root == root }.map { ($0.path, $0.token) }, uniquingKeysWith: { first, _ in first })
        let kept = saved.filter { token in
            let path = Self.path(of: token)
            if let current = latest[path] { return current == token }
            return !(isAbsent?(path) ?? false)
        }
        marks[root] = kept.isEmpty ? nil : kept
    }

    /// Replaces `root`'s marks with `other`'s, leaving every other worktree's alone, so a window saving its
    /// worktree does not erase what another window saved for another.
    mutating func adopt(root: String, from other: ReviewViewedStore) { marks[root] = other.marks[root] }

    /// Adds the marks `other` holds for `root` to this store's: a window whose first read of the file failed, and
    /// that has marked files since, keeps both what it marked and what the file held.
    mutating func merge(root: String, from other: ReviewViewedStore) {
        let union = (marks[root] ?? []).union(other.marks[root] ?? [])
        marks[root] = union.isEmpty ? nil : union
    }

    static func path(of token: String) -> String { String(token.split(separator: "\u{0}", maxSplits: 1, omittingEmptySubsequences: false)[0]) }

    func viewedCount(in keys: [ReviewViewedKey]) -> Int { keys.filter(isViewed).count }
}

/// Hashes already computed, so a refresh rehashes only what may have changed. An entry is valid for a path
/// while its `signature` (its status letters, line counts and size) is the same; the owner drops paths the
/// events named, and every path when an SSH fingerprint changed, because a digest of the scope names no
/// path and an edit can keep the counts and the size.
struct ReviewHashCache: Sendable {
    private var entries: [String: (signature: String, hash: String)] = [:]

    func hash(for path: String, signature: String) -> String? {
        guard let entry = entries[path], entry.signature == signature else { return nil }
        return entry.hash
    }

    mutating func store(_ hash: String, for path: String, signature: String) { entries[path] = (signature, hash) }

    mutating func invalidate(_ paths: [String]) { paths.forEach { entries[$0] = nil } }

    mutating func invalidateAll() { entries.removeAll() }

    /// Forgets the hashes of the paths that do not start with `prefix` (the listing's paths outside a Space's folder).
    /// In a Space that is a folder of its repository nothing watches the files outside it, so a read named by an event
    /// is also when an edit of those is noticed. The cost: every such read hashes the changed files outside the folder
    /// again, one batched `hash-object` for the few files the listing shows there, at the pace of the events'
    /// throttle. That is acceptable because it happens only in a subfolder Space, and the alternative is a viewed mark that
    /// stays on a file edited without changing its counts. At the top `prefix` is empty and nothing is dropped.
    mutating func invalidate(outside prefix: String) {
        guard !prefix.isEmpty else { return }
        entries = entries.filter { $0.key.hasPrefix(prefix) }
    }

    /// The paths of `signatures` whose hash is missing or stale.
    func missing(_ signatures: [String: String]) -> [String] {
        signatures.filter { hash(for: $0.key, signature: $0.value) == nil }.map(\.key).sorted()
    }
}

/// Where the viewed marks are kept: `review-viewed.json` beside the session files, in
/// `WOOLOO_SESSION_STORAGE_ROOT` when it is set (so a check never touches the real marks).
struct ReviewViewedFile: Sendable {
    let url: URL

    static var standard: ReviewViewedFile {
        let override = ProcessInfo.processInfo.environment["WOOLOO_SESSION_STORAGE_ROOT"]
        let root = override.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("wooloo", isDirectory: true)
        return ReviewViewedFile(url: root.appendingPathComponent("review-viewed.json"))
    }

    /// What is saved, including every `saveLater` made before: a read waits for the writes ahead of it.
    func load() -> ReviewViewedStore {
        // `flush` waits on the queue: called from it, this would hang. Trap instead.
        dispatchPrecondition(condition: .notOnQueue(Self.writes.queue))
        Self.flush()
        return read()
    }

    /// What reading the file found. Only a file that is not there is "missing": any other failure is not a reason
    /// to write an empty file over the marks of every other worktree.
    enum ReadResult {
        case store(ReviewViewedStore)
        case missing
        case unreadable(String)
    }

    /// Where a read or write that was skipped is said, so a person can find out why marks did not save.
    nonisolated(unsafe) static var report: @Sendable (String) -> Void = { NSLog("%@", $0) }

    func readResult() -> ReadResult {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let nsError = error as NSError
            let missing = (nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileReadNoSuchFile.rawValue)
                || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT))
            return missing ? .missing : .unreadable(error.localizedDescription)
        }
        guard let store = try? JSONDecoder().decode(ReviewViewedStore.self, from: data) else {
            return .unreadable("the file is not a review-viewed file")
        }
        return .store(store)
    }

    /// `load()` with what the read found, so a window can tell a file that is not there from one it could not read.
    func loadResult() -> ReadResult {
        dispatchPrecondition(condition: .notOnQueue(Self.writes.queue))
        Self.flush()
        return readResult()
    }

    /// A window whose load failed saves nothing until the file reads again; then its marks join the file's entry
    /// for `root`, and saving resumes. False while the file still cannot be read.
    func recover(root: String, into store: inout ReviewViewedStore) -> Bool {
        switch loadResult() {
        case .unreadable(let reason):
            Self.report("review-viewed.json was not read, marks are kept in memory: \(reason)")
            return false
        case .store(let found):
            store.merge(root: root, from: found)
            return true
        case .missing:
            return true
        }
    }

    private func read() -> ReviewViewedStore {
        if case .store(let store) = readResult() { return store }
        return ReviewViewedStore()
    }

    /// One serial queue for every writer in the process, with the writes waiting for it coalesced by file and
    /// worktree: only the last value of each is written, and two windows never interleave a read-modify-write.
    private final class Writes: @unchecked Sendable {
        let queue = DispatchQueue(label: "dev.wooloo.review-viewed", qos: .utility)
        let lock = NSLock()
        var pending: [String: (file: ReviewViewedFile, root: String, store: ReviewViewedStore)] = [:]
        var scheduled = false
    }
    private static let writes = Writes()

    /// Saves `root`'s marks off the calling thread. The latest value wins.
    func saveLater(root: String, from store: ReviewViewedStore) {
        let writes = Self.writes
        writes.lock.lock()
        writes.pending[url.path + "\u{0}" + root] = (self, root, store)
        let start = !writes.scheduled
        writes.scheduled = true
        writes.lock.unlock()
        guard start else { return }
        writes.queue.async {
            while true {
                writes.lock.lock()
                let batch = writes.pending
                writes.pending = [:]
                if batch.isEmpty { writes.scheduled = false }
                writes.lock.unlock()
                if batch.isEmpty { return }
                for entry in batch.values { entry.file.save(root: entry.root, from: entry.store) }
            }
        }
    }

    /// Waits until every `saveLater` made so far is written (tests, and a quit).
    static func flush() { writes.queue.sync {} }

    /// A readable file that does not decode is moved to `review-viewed.json.unreadable`, so nothing in it is lost.
    private static func setAsideIfNotOurs(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), (try? JSONDecoder().decode(ReviewViewedStore.self, from: data)) == nil else {
            return false
        }
        let aside = url.appendingPathExtension("unreadable")
        try? FileManager.default.removeItem(at: aside)
        guard (try? FileManager.default.moveItem(at: url, to: aside)) != nil else { return false }
        report("review-viewed.json did not decode: kept as \(aside.lastPathComponent)")
        return true
    }

    /// Saves `root`'s marks into the file, as it is now, atomically and readable by the user only. Call it on
    /// the queue (`saveLater`), or where blocking is fine.
    func save(root: String, from store: ReviewViewedStore) {
        var saved: ReviewViewedStore
        switch readResult() {
        case .store(let found): saved = found
        case .missing: saved = ReviewViewedStore()
        case .unreadable(let reason):
            // Writing now would replace every other worktree's marks with this one's. A file that cannot be read
            // is kept as it is; one that is not ours is set aside once, and then marks save again.
            if FileManager.default.fileExists(atPath: url.path), Self.setAsideIfNotOurs(url) {
                saved = ReviewViewedStore()
            } else {
                Self.report("review-viewed.json was not saved: \(reason)")
                return
            }
        }
        saved.adopt(root: root, from: store)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".review-viewed-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temporary.path, url.path) != 0 { try? FileManager.default.removeItem(at: temporary) }
    }
}
