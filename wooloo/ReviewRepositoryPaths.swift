import Foundation

/// Where a Space's folder sits in its Git repository, and the translation of paths between the two (#458).
///
/// A Space can be a folder of its repository (`<repo>/app`). Review's `location.root` and the viewed keys' root are
/// the Space's, but every path a Git listing names (`status`, `diff-index`, `diff-files`, a note's path, a
/// `EditorWorktree.Resolved.path`) is relative to the repository **top level**, whatever the directory a command
/// runs in: `app/x.swift`. Everything else that works with such a path is relative to the Space's folder (`x.swift`):
/// the file watcher's events, the editor tabs' `absolutePath`, `WorkspaceFiles.readData`, the explorer. This type
/// is the one place that converts, so a caller that crosses the line does not add or drop the prefix by hand.
///
/// - `listed(_:)`: a path from the Space's folder → the listing's path.
/// - `inSpace(_:)`: the listing's path → the Space's folder's path, nil for a file outside the folder.
/// - `topLocation(in:)`: the Space's location moved to the top level, to read or write a listed path with the
///   `WorkspaceFiles` file functions, which are relative to a location's root.
/// - `opening(_:in:)`: where a listed path is opened in an editor tab without making a second tab of a file the
///   explorer opens from the Space.
///
/// At the top level the prefix is empty and each of them is the identity.
struct ReviewRepositoryPaths: Equatable, Sendable {
    /// The repository's top level, as Git spells it (symlinks resolved).
    let toplevel: String
    /// The Space's folder within it: empty at the top, otherwise with a trailing slash (`app/`).
    let prefix: String

    init(toplevel: String, prefix: String) {
        self.toplevel = toplevel
        self.prefix = prefix.isEmpty || prefix.hasSuffix("/") ? prefix : prefix + "/"
    }

    /// The Space is the top level itself.
    var isAtTop: Bool { prefix.isEmpty }

    /// `path`, relative to the Space's folder, as the listing names it.
    func listed(_ path: String) -> String { prefix + path }

    /// The listing's `path` relative to the Space's folder; nil when the file is in the repository but outside the folder.
    func inSpace(_ listed: String) -> String? {
        guard listed.hasPrefix(prefix), listed.count > prefix.count else { return nil }
        return String(listed.dropFirst(prefix.count))
    }

    /// `space` with its root at the repository's top level. `space` itself at the top.
    func topLocation(in space: WorkspaceFileLocation) -> WorkspaceFileLocation {
        guard !isAtTop else { return space }
        return WorkspaceFileLocation(machine: space.machine, session: space.session, workspaceID: space.workspaceID,
                                     workspaceLabel: space.workspaceLabel, root: toplevel, backend: space.backend)
    }

    /// The location and the path to open the listed `path` with: the Space's own location with its folder's path when
    /// the file is inside the folder (the tab the explorer would open), the top level's otherwise.
    func opening(_ listed: String, in space: WorkspaceFileLocation) -> (location: WorkspaceFileLocation, path: String) {
        if let inside = inSpace(listed) { return (space, inside) }
        return (topLocation(in: space), listed)
    }

    /// The root of the Review that lists `listed`, for a tab that `opening` places outside that Review's root: the file is in
    /// the repository but outside the Space's folder (#489). Nil for a file inside the folder, and at the top level, where
    /// the tab's own location is the Review's root. `EditorWorktree` takes it as the tab's worktree, so the tab's mark, notes
    /// and Open in Review are the Review's.
    func reviewRoot(for listed: String, in space: WorkspaceFileLocation) -> String? {
        inSpace(listed) == nil ? ReviewWorktrees.normalized(space.root) : nil
    }

    /// Parses `git rev-parse --show-toplevel --show-prefix`: the top level, then the folder's path in it with its
    /// trailing slash (empty at the top). Nil for anything else.
    static func parse(_ output: Data) -> ReviewRepositoryPaths? {
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 2, !lines[0].isEmpty else { return nil }
        return ReviewRepositoryPaths(toplevel: lines[0], prefix: lines[1])
    }
}
