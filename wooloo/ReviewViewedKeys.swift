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

    /// Drops the marks of `root` that no key of `current` matches, and the root when none is left.
    mutating func prune(root: String, keeping current: [ReviewViewedKey]) {
        let tokens = Set(current.filter { $0.root == root }.map(\.token))
        guard let saved = marks[root] else { return }
        let kept = saved.intersection(tokens)
        marks[root] = kept.isEmpty ? nil : kept
    }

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
