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

    func load() -> ReviewViewedStore {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ReviewViewedStore.self, from: $0) } ?? ReviewViewedStore()
    }

    /// Saves `root`'s marks into the file, as it is now, atomically and readable by the user only.
    func save(root: String, from store: ReviewViewedStore) {
        var saved = load()
        saved.adopt(root: root, from: store)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".review-viewed-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temporary.path, url.path) != 0 { try? FileManager.default.removeItem(at: temporary) }
    }
}
