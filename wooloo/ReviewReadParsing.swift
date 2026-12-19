import Foundation

/// Parsers and the assembly for the review's reads (epic #385, D7). Foundation-only: the commands that
/// produce these outputs live in `WorkspaceFiles+Review`.
enum ReviewReadParsing {
    /// A record of `git status --porcelain=v2 -z`, for the paths the review lists.
    struct StatusEntry: Equatable, Sendable {
        let path: String
        var originalPath: String?
        /// The index and working-tree letters, a space where git prints `.`; `?` for an untracked path.
        var index: Character
        var worktree: Character
        var isUntracked: Bool { index == "?" }
        var isUnmerged = false
        var isSubmodule = false
        /// A plain tracked entry changed only in its letters: the HEAD, index and working-tree modes are the same.
        /// With no line counts it is a stat-only change (a touched file, a CRLF file under `autocrlf`), not a change.
        var hasSameModes = false
    }

    /// A record of `git diff-files|diff-index --raw -z`.
    struct RawEntry: Equatable, Sendable {
        let oldMode: String
        let newMode: String
        let oldOID: String
        let newOID: String
        let status: Character
        let path: String
        var originalPath: String?
    }

    /// A record of `--numstat -z`; counts are nil for a binary file.
    struct NumstatEntry: Equatable, Sendable {
        let path: String
        var originalPath: String?
        let counts: ReviewLineCounts?
        var isBinary: Bool { counts == nil }
    }

    private static func tokens(_ data: Data) -> [String] {
        data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func dot(_ letter: Character) -> Character { letter == "." ? " " : letter }

    static func status(_ data: Data) -> [StatusEntry] {
        var result: [StatusEntry] = []
        var records = tokens(data)[...]
        while let record = records.popFirst() {
            guard let kind = record.first else { continue }
            switch kind {
            case "1":
                let parts = record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                guard parts.count == 9, parts[1].count == 2 else { continue }
                let letters = Array(parts[1])
                result.append(StatusEntry(path: String(parts[8]), index: dot(letters[0]), worktree: dot(letters[1]),
                                          isSubmodule: parts[2].hasPrefix("S"),
                                          hasSameModes: parts[3] == parts[4] && parts[4] == parts[5]))
            case "2":
                let parts = record.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                let original = records.popFirst()
                guard parts.count == 10, parts[1].count == 2 else { continue }
                let letters = Array(parts[1])
                result.append(StatusEntry(path: String(parts[9]), originalPath: original, index: dot(letters[0]),
                                          worktree: dot(letters[1]), isSubmodule: parts[2].hasPrefix("S")))
            case "u":
                let parts = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard parts.count == 11 else { continue }
                result.append(StatusEntry(path: String(parts[10]), index: "U", worktree: "U", isUnmerged: true))
            case "?":
                guard record.count > 2 else { continue }
                result.append(StatusEntry(path: String(record.dropFirst(2)), index: "?", worktree: "?"))
            default:
                continue   // `!` ignored paths and the `#` headers
            }
        }
        return result
    }

    static func raw(_ data: Data) -> [RawEntry] {
        var result: [RawEntry] = []
        var records = tokens(data)[...]
        while let record = records.popFirst() {
            guard record.hasPrefix(":") else { continue }
            let fields = record.dropFirst().split(separator: " ", omittingEmptySubsequences: false)
            guard fields.count == 5, let letter = fields[4].first else { continue }
            if letter == "R" || letter == "C" {
                guard let old = records.popFirst(), let new = records.popFirst() else { break }
                result.append(RawEntry(oldMode: String(fields[0]), newMode: String(fields[1]), oldOID: String(fields[2]),
                                       newOID: String(fields[3]), status: letter, path: new, originalPath: old))
            } else {
                guard let path = records.popFirst() else { break }
                result.append(RawEntry(oldMode: String(fields[0]), newMode: String(fields[1]), oldOID: String(fields[2]),
                                       newOID: String(fields[3]), status: letter, path: path))
            }
        }
        return result
    }

    static func numstat(_ data: Data) -> [NumstatEntry] {
        var result: [NumstatEntry] = []
        var records = tokens(data)[...]
        while let record = records.popFirst() {
            let parts = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            var path = String(parts[2])
            var original: String?
            if path.isEmpty {
                guard let old = records.popFirst(), let new = records.popFirst() else { break }
                original = old
                path = new
            }
            let counts = Int(parts[0]).flatMap { added in Int(parts[1]).map { ReviewLineCounts(additions: added, deletions: $0) } }
            result.append(NumstatEntry(path: path, originalPath: original, counts: counts))
        }
        return result
    }

    /// Whether a patch is of a Git LFS pointer (the pointer file's text is what git diffs).
    /// The version line as added, removed or kept: an update of a pointer changes only its oid and size, so the line
    /// is context there (#397), as `DiffFilePlaceholder.banner(for:)` already reads it.
    static func isLFSPointer(_ patch: String) -> Bool {
        ["+", "-", " "].contains { patch.contains("\n\($0)\(DiffFilePlaceholder.lfsVersionLine)\n") }
    }

    static func isZero(_ oid: String) -> Bool { !oid.isEmpty && oid.allSatisfy { $0 == "0" } }

    /// The files a scope lists, without their working-tree hashes: those named by the scope's numstat, plus the
    /// status entries that belong to the scope (so a mode-only change or an empty new file stays, with 0/0).
    struct Assembly {
        var entries: [ReviewFileEntry]
        /// Paths whose HEAD blob no `diff-index --raw` record gave; ask `cat-file --batch-check`.
        var needsHeadBlob: [String]
    }

    static func assemble(scope: ReviewScope, status: [StatusEntry], numstat: [NumstatEntry],
                         untrackedCounts: [String: ReviewLineCounts], raws: [RawEntry], emptyBlob: String) -> Assembly {
        func inScope(_ entry: StatusEntry) -> Bool {
            if entry.isUnmerged { return scope != .staged }
            switch scope {
            case .unstaged: return entry.worktree != " "
            case .staged: return entry.index != " " && !entry.isUntracked
            case .all, .branch: return true
            }
        }
        var order: [String] = []
        var seen = Set<String>()
        func note(_ path: String) { if seen.insert(path).inserted { order.append(path) } }
        let counted = Dictionary(numstat.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let statusByPath = Dictionary(status.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let rawByPath = Dictionary(raws.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        numstat.forEach { note($0.path) }
        // A status entry with no counts stays only if something other than content changed: a mode, a type, an
        // addition or deletion (an empty file has no counts either), a rename. Otherwise it is stat-dirty, which
        // `status` reports because the index is never refreshed (`GIT_OPTIONAL_LOCKS=0`), and it has no change.
        func isStatOnly(_ entry: StatusEntry) -> Bool {
            counted[entry.path] == nil && entry.hasSameModes && !entry.isSubmodule
                && "M ".contains(entry.index) && "M ".contains(entry.worktree)
        }
        status.filter { inScope($0) && !isStatOnly($0) }.forEach { note($0.path) }
        var needs: [String] = []
        let entries = order.map { path -> ReviewFileEntry in
            let state = statusByPath[path]
            let count = counted[path]
            var entry = ReviewFileEntry(path: path)
            entry.originalPath = count?.originalPath ?? state?.originalPath
            entry.isUntracked = state?.isUntracked == true
            entry.indexStatus = state?.isUntracked == true ? "?" : (state?.index ?? " ")
            entry.worktreeStatus = state?.isUntracked == true ? "?" : (state?.worktree ?? " ")
            if state == nil, let letter = rawByPath[path]?.status { entry.worktreeStatus = letter }
            if let count {
                entry.counts = count.counts
                if count.isBinary { entry.kind = .binary }
            } else if let untracked = untrackedCounts[path] {
                entry.counts = untracked
            } else {
                entry.counts = ReviewLineCounts(additions: 0, deletions: 0)
            }
            if state?.isSubmodule == true { entry.kind = .submodule }
            if let raw = rawByPath[path] {
                if raw.oldMode == "160000" || raw.newMode == "160000" { entry.kind = .submodule }
                if raw.newMode == "120000" || raw.oldMode == "120000" { if entry.kind == .text { entry.kind = .symlink } }
                entry.headBlob = isZero(raw.oldOID) ? emptyBlob : raw.oldOID
            } else if entry.isUntracked {
                entry.headBlob = emptyBlob
            } else {
                needs.append(path)
            }
            return entry
        }
        return Assembly(entries: entries, needsHeadBlob: needs)
    }
}
