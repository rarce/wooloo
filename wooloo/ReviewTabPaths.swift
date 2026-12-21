import Foundation

/// Which editor tabs are the files of a review (epic #385, issue #392, design 6). A tab can be opened through
/// another root of the same worktree (the Space's folder, a symlink to it), so tabs and review files are compared
/// by canonical path, not by the location they were opened with.
enum ReviewTabPaths {
    /// The directory's real path for a local file, its standardized path otherwise (nothing to resolve over SSH).
    static func localResolver(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    static func standardized(_ path: String) -> String { (path as NSString).standardizingPath }

    /// The key of a file: its machine and its absolute path, with the symlinks of its folder resolved by `resolve`.
    static func key(machine: String?, absolute: String, resolve: (String) -> String) -> String {
        let path = standardized(absolute)
        let folder = (path as NSString).deletingLastPathComponent
        return "\(machine ?? "local")|\(resolve(folder))/\((path as NSString).lastPathComponent)"
    }

    /// The paths, relative to the worktree `root` on `machine`, of the tabs among `tabs` that are files of it.
    static func paths(in root: String, machine: String?, tabs: [(machine: String?, absolute: String)],
                      resolve: (String) -> String) -> Set<String> {
        let base = "\(machine ?? "local")|\(resolve(standardized(root)))/"
        var result: Set<String> = []
        for tab in tabs {
            let tabKey = key(machine: tab.machine, absolute: tab.absolute, resolve: resolve)
            if tabKey.hasPrefix(base) { result.insert(String(tabKey.dropFirst(base.count))) }
        }
        return result
    }

    /// The listing's paths of the tabs among `tabs` that are files of the repository `space` is in: relative to its top
    /// level, like the files Review lists (`app/x.swift`), also for a file outside the Space's folder. Before the
    /// repository's place is known (`repository` is nil) they are relative to the Space's root.
    static func unsavedPaths(tabs: [(machine: String?, absolute: String)], space: WorkspaceFileLocation,
                             repository: ReviewRepositoryPaths?) -> Set<String> {
        paths(in: repository?.toplevel ?? space.root, machine: space.machine?.id, tabs: tabs,
              resolve: space.isLocal ? localResolver : standardized)
    }

    /// Whether a tab's file is the file `path` of the worktree `root`.
    static func isSameFile(tab: (machine: String?, absolute: String), root: String, machine: String?, path: String,
                           resolve: (String) -> String) -> Bool {
        key(machine: tab.machine, absolute: tab.absolute, resolve: resolve)
            == key(machine: machine, absolute: (root as NSString).appendingPathComponent(path), resolve: resolve)
    }
}

/// A file an action wrote that an editor tab may show: `replaced` is what the file held before (the discard's
/// plan read), nil when it was too large to keep.
struct ReviewChangedFile: Equatable, Sendable {
    var path: String
    var replaced: Data?
}

/// The paths a read has not caught up with: named by an event (or all of them) since the last read began, and
/// those a read in flight is about to answer. A patch on screen for one of them may be out of date (design 1).
struct ReviewStaleness: Equatable, Sendable {
    private(set) var all = false
    private(set) var paths: Set<String> = []

    func contains(_ path: String) -> Bool { all || paths.contains(path) }
    var isEmpty: Bool { !all && paths.isEmpty }

    /// Adds what a request names (nil: every path). Returns whether anything new became stale.
    @discardableResult
    mutating func add(_ named: [String]?) -> Bool {
        guard let named else {
            defer { all = true }
            return !all
        }
        let before = paths.count
        paths.formUnion(named)
        return !all && paths.count != before
    }

    mutating func formUnion(_ other: ReviewStaleness) {
        all = all || other.all
        paths.formUnion(other.paths)
    }
}
