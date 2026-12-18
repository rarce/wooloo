import Foundation

struct ReviewLineCounts: Equatable, Sendable {
    let additions: Int
    let deletions: Int
}

/// What a changed file is, which decides whether it gets hunks or a placeholder (epic #385, D13).
enum ReviewFileKind: Equatable, Sendable {
    case text, binary, lfsPointer, submodule, symlink, tooLarge

    /// The banner a file without hunks shows under its header.
    func banner(detail: String? = nil) -> String? {
        switch self {
        case .text, .symlink: nil
        case .binary: "Binary file"
        case .lfsPointer: "Git LFS pointer"
        case .submodule: detail.map { "Submodule changed (\($0))" } ?? "Submodule changed"
        case .tooLarge: detail.map { "Too large to show (\($0))" } ?? "Too large to show"
        }
    }

    var hasHunks: Bool { self == .text || self == .symlink }
}

/// One changed file of a review, as the first-load read reports it.
struct ReviewFileEntry: Equatable, Identifiable, Sendable {
    let path: String
    var originalPath: String?
    var indexStatus: Character = " "
    var worktreeStatus: Character = " "
    /// Nil while unknown.
    var counts: ReviewLineCounts?
    var kind: ReviewFileKind = .text
    var isUntracked = false
    /// The path's blob in HEAD, or the repository's empty blob for an added file.
    var headBlob = ""
    /// The hash of the working-tree file's bytes, `-` when it is deleted.
    var contentHash = ""

    var id: String { path }

    /// What makes a cached hash or a loaded patch stale: the status, the counts and the HEAD blob.
    var signature: String {
        "\(indexStatus)\(worktreeStatus)|\(counts.map { "\($0.additions)/\($0.deletions)" } ?? "?")|\(headBlob)|\(originalPath ?? "")"
    }

    /// Nil while a part of the key is unknown (a path with a newline, a failed lookup): the file shows as not viewed.
    func viewedKey(root: String) -> ReviewViewedKey? {
        guard !headBlob.isEmpty, !contentHash.isEmpty else { return nil }
        return ReviewViewedKey(root: root, path: path, headBlob: headBlob, contentHash: contentHash)
    }
}

/// The review's list and what it keeps across refreshes. Pure: the window's model wraps it.
struct ReviewState: Equatable, Sendable {
    enum Load: Equatable, Sendable {
        case notLoaded, loading, loaded
        case failed(String)
    }

    /// The outcome of applying a read.
    struct Refresh: Equatable, Sendable {
        var added: [String] = []
        /// Paths with no changes left: struck out, or removed by a manual refresh.
        var gone: [String] = []
        /// Paths whose entry changed: their patch is stale.
        var invalidated: [String] = []

        var isEmpty: Bool { added.isEmpty && gone.isEmpty && invalidated.isEmpty }
    }

    /// In path order, struck-out files included.
    private(set) var files: [ReviewFileEntry] = []
    private(set) var struckOut: Set<String> = []
    private(set) var loads: [String: Load] = [:]
    /// What a patch showed about a file (an LFS pointer, too large), kept while the file's entry is the same.
    private var kinds: [String: KnownKind] = [:]
    private struct KnownKind: Equatable, Sendable { let kind: ReviewFileKind; let token: String }
    var collapsed: Set<String> = []

    /// Byte order of the path, which is git's.
    static func precedes(_ left: String, _ right: String) -> Bool {
        left.utf8.lexicographicallyPrecedes(right.utf8)
    }

    func entry(_ path: String) -> ReviewFileEntry? { files.first { $0.path == path } }

    /// The files with changes.
    var activeFiles: [ReviewFileEntry] { files.filter { !struckOut.contains($0.path) } }

    func load(_ path: String) -> Load { loads[path] ?? .notLoaded }

    /// Applies a read. A manual refresh removes the struck-out files; any other keeps them, struck, until one.
    @discardableResult
    mutating func apply(_ entries: [ReviewFileEntry], manual: Bool) -> Refresh {
        var refresh = Refresh()
        let before = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var merged: [ReviewFileEntry] = []
        for var entry in entries {
            if let known = kinds[entry.path] {
                if known.token == Self.token(entry) { entry.kind = known.kind } else { kinds[entry.path] = nil }
            }
            if let old = before[entry.path] {
                // A struck-out file that comes back (an undo of its staging, say) lost its patch when it left, whatever
                // its entry says now: it is read again.
                if struckOut.contains(entry.path) || old.signature != entry.signature || old.contentHash != entry.contentHash
                    || old.kind != entry.kind {
                    loads[entry.path] = nil
                    refresh.invalidated.append(entry.path)
                }
            } else {
                refresh.added.append(entry.path)
            }
            struckOut.remove(entry.path)
            merged.append(entry)
        }
        for old in files where now[old.path] == nil {
            if manual {
                loads[old.path] = nil
                collapsed.remove(old.path)
                if !struckOut.contains(old.path) { refresh.gone.append(old.path) }
            } else {
                if !struckOut.contains(old.path) { refresh.gone.append(old.path) }
                struckOut.insert(old.path)
                merged.append(old)
            }
        }
        // A manual refresh drops the files struck out before it.
        if manual { struckOut = struckOut.filter { now[$0] != nil } }
        files = merged.sorted { Self.precedes($0.path, $1.path) }
        refresh.added.sort(by: Self.precedes)
        refresh.invalidated.sort(by: Self.precedes)
        refresh.gone.sort(by: Self.precedes)
        return refresh
    }

    private static func token(_ entry: ReviewFileEntry) -> String { entry.signature + "|" + entry.contentHash }

    /// A loaded patch showed that the file is not text to review; the kind stays until the file changes.
    mutating func markKind(_ kind: ReviewFileKind, of path: String) {
        guard let index = files.firstIndex(where: { $0.path == path }) else { return }
        files[index].kind = kind
        kinds[path] = KnownKind(kind: kind, token: Self.token(files[index]))
    }

    /// The files whose patch to fetch now: shown, not folded, with hunks and not loaded or loading.
    func needingPatch(visible: Set<String>) -> [String] {
        files.filter {
            visible.contains($0.path) && !collapsed.contains($0.path) && !struckOut.contains($0.path)
                && $0.kind.hasHunks && load($0.path) == .notLoaded
        }.map(\.path)
    }

    /// Every patch must be read again (the diff options changed).
    mutating func resetLoads() { loads = [:] }

    mutating func begin(_ paths: [String]) { paths.forEach { loads[$0] = .loading } }

    /// Puts back the paths of a batch that was begun and then not read: they are asked for again when wanted.
    mutating func cancel(_ paths: [String]) {
        for path in paths where loads[path] == .loading { loads[path] = nil }
    }

    /// Whether a batch is being read.
    var isReading: Bool { loads.values.contains(.loading) }

    mutating func finish(_ path: String, error: String?) {
        guard files.contains(where: { $0.path == path }) else { return }
        loads[path] = error.map(Load.failed) ?? .loaded
    }

    /// The next active file after `path` (the first with none given), or nil at the end.
    func file(after path: String?, forward: Bool = true) -> String? {
        let active = activeFiles.map(\.path)
        guard let path, let index = active.firstIndex(of: path) else { return forward ? active.first : active.last }
        let next = forward ? index + 1 : index - 1
        return active.indices.contains(next) ? active[next] : nil
    }

    /// The next active file after `path` for which `include` holds, or nil at the end.
    func file(after path: String?, matching include: (String) -> Bool) -> String? {
        var current = path
        while let next = file(after: current) {
            if include(next) { return next }
            current = next
        }
        return nil
    }

    func viewedKeys(root: String) -> [ReviewViewedKey] { activeFiles.compactMap { $0.viewedKey(root: root) } }

    /// "N of M viewed".
    func viewedSummary(_ store: ReviewViewedStore, root: String) -> (viewed: Int, total: Int) {
        (store.viewedCount(in: viewedKeys(root: root)), activeFiles.count)
    }
}

/// Which hunks of the All scope are also in the index (a drawing aid, design 3): a hunk is `full` when every
/// changed line of it also appears in the Staged patch of the file (same kind and text, in a hunk whose old
/// range overlaps), `partial` when some do.
enum ReviewStagedMatch {
    static func state(of hunk: DiffHunk, in staged: DiffFile?) -> DiffStagedState {
        let changed = hunk.lines.filter { $0.kind != .context }
        guard let staged, !changed.isEmpty else { return .none }
        var available: [(kind: DiffLine.Kind, text: String)] = []
        for other in staged.hunks where overlaps(hunk, other) {
            available += other.lines.filter { $0.kind != .context }.map { ($0.kind, $0.text) }
        }
        var matched = 0
        for line in changed {
            if let index = available.firstIndex(where: { $0.kind == line.kind && $0.text == line.text }) {
                available.remove(at: index)
                matched += 1
            }
        }
        if matched == 0 { return .none }
        return matched == changed.count ? .full : .partial
    }

    /// Whether two hunks' old ranges touch or overlap.
    private static func overlaps(_ left: DiffHunk, _ right: DiffHunk) -> Bool {
        left.oldFirst <= right.oldNext && right.oldFirst <= left.oldNext
    }
}
