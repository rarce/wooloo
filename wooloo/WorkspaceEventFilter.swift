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
}
