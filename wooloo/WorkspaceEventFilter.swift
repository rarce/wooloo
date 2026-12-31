import Foundation

/// Which file events change what a Space shows (the explorer's listing, the review's changes): the rules
/// the explorer had, shared. Foundation-only.
enum WorkspaceEventFilter {
    struct Event: Equatable, Sendable {
        let path: String
        let requiresRescan: Bool
    }

    /// Whether any of `events` is worth a refresh.
    /// - Parameters:
    ///   - root: the Space's canonical path.
    ///   - gitPaths: the canonical git directories (`localGitWatchPaths`).
    ///   - isQuiet: whether a path relative to `root` lies in a folder whose churn does not count, such as a
    ///     collapsed ignored folder or nested repository. Events on the folder itself are not asked about.
    static func affects(_ events: [Event], root: String, gitPaths: [String], isQuiet: (String) -> Bool) -> Bool {
        events.contains { event in
            if event.requiresRescan { return true }
            let path = event.path
            if let gitPath = gitPaths.filter({ path == $0 || path.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
                let relative = String(path.dropFirst(gitPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                // Locks, object writes and logs do not affect the displayed status. Watching
                // index/HEAD's directory still catches their atomic replacement by Git.
                if relative.hasSuffix(".lock") { return false }
                let first = relative.split(separator: "/").first.map(String.init) ?? ""
                return !["objects", "logs", "hooks", "COMMIT_EDITMSG"].contains(first)
            }
            guard path == root || path.hasPrefix(root + "/") else { return false }
            let relative = path == root ? "" : String(path.dropFirst(root.count + 1))
            return !isQuiet(relative)
        }
    }

    /// How soon `events` call for a read of the Git state: at once for what moves HEAD, refs, the last fetch, the worktrees or
    /// the configuration, later for files and the index, and never for what `affects` ignores.
    static func gitTrigger(_ events: [Event], root: String, gitPaths: [String], isQuiet: (String) -> Bool) -> SpaceGitPace.Trigger? {
        var trigger: SpaceGitPace.Trigger?
        for event in events where affects([event], root: root, gitPaths: gitPaths, isQuiet: isQuiet) {
            if event.requiresRescan || isRepository(event.path, root: root, gitPaths: gitPaths) { return .repository }
            trigger = .files
        }
        return trigger
    }

    private static func isRepository(_ path: String, root: String, gitPaths: [String]) -> Bool {
        // A repository just made has no known Git directory yet.
        guard let git = (gitPaths + [root + "/.git"]).filter({ path == $0 || path.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count })
        else { return false }
        let names = path.dropFirst(git.count).split(separator: "/")
        // Any `git status` can write the index, and nothing shown depends on it.
        guard let first = names.first, names.last != "index" else { return names.isEmpty }
        return ["HEAD", "refs", "packed-refs", "reftable", "FETCH_HEAD", "config", "config.worktree", "worktrees",
                "rebase-merge", "rebase-apply", "BISECT_START"].contains(String(first))
    }
}
