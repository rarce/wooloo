import Foundation

/// What a review compares (epic #385, D6).
enum ReviewScope: String, CaseIterable, Identifiable, Sendable {
    case unstaged, staged, all, branch

    var id: Self { self }

    var title: String {
        switch self {
        case .unstaged: "Unstaged"
        case .staged: "Staged"
        case .all: "All"
        case .branch: "Branch"
        }
    }

    /// All and Branch only show; stage, unstage and discard are offered in the other two.
    var isReadOnly: Bool { self == .all || self == .branch }

    /// Whether the diff's new side is the file in the work tree (not the index), so a note on the file has its
    /// line number there.
    var newSideIsWorkTree: Bool { self != .staged }

    /// Untracked files are additions of every scope but Staged (they are not in the index).
    var includesUntracked: Bool { self != .staged }

    /// The plumbing command that lists and diffs the scope, and the arguments before the revision. None
    /// of them writes the index (design 4).
    var command: (name: String, arguments: [String]) {
        switch self {
        case .unstaged: ("diff-files", [])
        case .staged: ("diff-index", ["--cached", "-M"])
        case .all, .branch: ("diff-index", ["-M"])
        }
    }

    /// The revision to compare with, where the command takes one: HEAD (or the empty tree), or the base's
    /// merge base.
    var needsRevision: Bool { self != .unstaged }

    /// The scope a tab opens on: the first of Unstaged, Staged and Branch that has changes, else Unstaged with its
    /// empty state. All is never first: it holds the first two, and Branch is what is left when they are empty.
    static func initial(counts: [ReviewScope: Int]) -> ReviewScope {
        [ReviewScope.unstaged, .staged, .branch].first { (counts[$0] ?? 0) > 0 } ?? .unstaged
    }
}

/// The branch the Branch scope compares with (D6).
enum ReviewBranchBase: Equatable, Sendable {
    case base(String)
    case unavailable(String)

    static let noBase = "No base branch: set origin/HEAD or init.defaultBranch, or create main or master"

    /// The crew role's base, else `origin/HEAD`, else `init.defaultBranch`, else `main`, else `master`; the
    /// first one that `exists` (it names a commit). Detached HEAD and a repository with no remote both work.
    static func resolve(crewBase: String?, originHead: String?, defaultBranch: String?,
                        exists: (String) -> Bool) -> ReviewBranchBase {
        let candidates = [crewBase, originHead, defaultBranch, "main", "master"].compactMap { $0 }.filter { !$0.isEmpty }
        for candidate in candidates where exists(candidate) { return .base(candidate) }
        return .unavailable(noBase)
    }
}
