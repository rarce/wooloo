import Foundation

/// The worktree a file of a Space belongs to, the way Review keys it: the key of the review notes' inbox, of
/// the viewed marks and of `openReview(root:)` is the worktree's root as the Space spells it, so the editor
/// must give the same string for the same worktree, however Git spells the path, and the same path for the file.
///
/// Review names a file by its path from the repository's top level (it reads with `:(top,literal)` pathspecs
/// and plumbing commands whose output is top-level relative), whatever its `location.root` is. So `path` is
/// from the top level, which is the worktree root unless the Space's checkout is a subfolder of its repository:
/// then the root is that subfolder (what Review offers as the checkout) and the path still starts at the top.
enum EditorWorktree {
    struct Resolved: Equatable, Sendable {
        /// The worktree root, without a trailing slash, in the Space's own spelling.
        let root: String
        /// The file's path relative to `root`.
        let path: String
    }

    /// The root Review keys for a file in `directory` whose Git top level is `toplevel`: the deepest of `known` (the
    /// Space's own checkout, which may be a subfolder of its repository, then the listed worktrees) that holds
    /// `directory` and is the top level or inside it, in that entry's own spelling, which is what
    /// `ContentCommands.reviewWorktreeEntries` gives. Places are compared after `canonical` has resolved them.
    /// Nil when no known place does.
    static func match(toplevel: String, directory: String, known: [String], canonical: (String) -> String) -> String? {
        func key(_ path: String) -> String { ReviewWorktrees.normalized(canonical(ReviewWorktrees.normalized(path))) }
        let (top, place) = (key(toplevel), key(directory))
        var best: (spelled: String, length: Int)?
        for spelled in known {
            let candidate = key(spelled)
            guard ReviewWorktrees.contains(top, candidate), ReviewWorktrees.contains(candidate, place) else { continue }
            if candidate.count > (best?.length ?? -1) { best = (spelled, candidate.count) }
        }
        return best.map { ReviewWorktrees.normalized($0.spelled) }
    }

    /// The root of the Review a tab was opened from (#489), when it is the worktree of the file: the top level Git gave for
    /// `reviewRoot`'s folder is the one it gave for the file's. That answer already says the root is inside its top level, so
    /// the rule compares the two tops and never the root's text: a root spelled through a symbolic link is not "inside" the
    /// physical top level `--show-toplevel` returns. In `reviewRoot`'s own spelling, normalized; nil when the tops differ, which
    /// is a file in a nested repository or a submodule, a root that is itself a nested repository, and another linked worktree.
    static func ownedRoot(reviewRoot: String, reviewToplevel: String, fileToplevel: String, canonical: (String) -> String) -> String? {
        func key(_ path: String) -> String { ReviewWorktrees.normalized(canonical(ReviewWorktrees.normalized(path))) }
        guard key(reviewToplevel) == key(fileToplevel) else { return nil }
        return ReviewWorktrees.normalized(reviewRoot)
    }

    /// The root a saved tab can keep (#489): what `openReviewFile` makes, an absolute path that is already normalized, with no
    /// empty, `.` or `..` component and no NUL byte, and not the tab's own location root (then it is inside the Review's folder
    /// and has none). Nil for anything else.
    static func restoredRoot(_ root: String, locationRoot: String) -> String? {
        guard root.hasPrefix("/"), !root.contains("\0"), ReviewWorktrees.normalized(root) == root,
              ReviewWorktrees.normalized(locationRoot) != root else { return nil }
        let components = root.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return root
    }

    /// `match`, or Git's own top level when nothing known holds the file.
    static func root(forToplevel toplevel: String, directory: String, known: [String], canonical: (String) -> String) -> String {
        match(toplevel: toplevel, directory: directory, known: known, canonical: canonical) ?? ReviewWorktrees.normalized(toplevel)
    }

    /// `git rev-parse --show-toplevel --show-prefix`: the top level, then the folder's path in it with its
    /// trailing slash (empty at the top). Nil for anything else, such as a path with a newline.
    static func parse(_ output: Data) -> (toplevel: String, prefix: String)? {
        var text = String(decoding: output, as: UTF8.self)
        if text.hasSuffix("\n") { text.removeLast() }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count == 2, !lines[0].isEmpty else { return nil }
        return (String(lines[0]), String(lines[1]))
    }

    /// The worktree of `path`, a path of `space`, or nil when its folder is in no repository (or Git cannot
    /// run). Local paths are compared after `realpath`, so `/tmp` and `/private/tmp`, and a symlinked checkout,
    /// are one place; over SSH they are compared as they are, so a Space whose root is a symbolic link there
    /// matches only if Git reports the link's spelling.
    ///
    /// When no known worktree holds the file, the worktree list is read once more, without the cache: an agent
    /// can add a worktree from a terminal without anything telling the repository to reload.
    ///
    /// `reviewRoot` is the root of the Review the tab was opened from, for a file outside that Review's folder (#489): the
    /// worktree is that root, with the path from the top level as the Review lists it, as long as the root is in the
    /// file's repository (`ownedRoot`). When Git answers that it is not, or the folder is gone, or none is given, the answer is the
    /// one above; when Git does not answer for the root, nil: unknown, as when it does not answer for the file.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func resolve(path: String, in space: WorkspaceFileLocation, reviewRoot: String? = nil) -> Resolved? {
        let absolute = space.absolutePath(path)
        let directory = (absolute as NSString).deletingLastPathComponent
        let name = (absolute as NSString).lastPathComponent
        guard let found = location(of: directory, in: space) else { return nil }
        let canonical: (String) -> String = { space.isLocal ? WorkspaceFileWatcher.canonicalPath($0) : $0 }
        if let reviewRoot {
            if let review = location(of: reviewRoot, in: space) {
                // Git answered: the root is the file's worktree when the two top levels are one, else the file is another's.
                if let root = ownedRoot(reviewRoot: reviewRoot, reviewToplevel: review.toplevel, fileToplevel: found.toplevel, canonical: canonical) {
                    return Resolved(root: root, path: found.prefix + name)
                }
            } else if !(space.isLocal && !FileManager.default.fileExists(atPath: reviewRoot)) {
                // Git did not answer for a folder that may be there (a dropped connection, a timeout, no repository any more): the
                // worktree is not known, and the top level is not an answer. Only a local folder that is gone is a definite no.
                return nil
            }
        }
        var matched = match(toplevel: found.toplevel, directory: directory, known: worktrees(of: space), canonical: canonical)
        if matched == nil, !cache.hasRefreshed(found.toplevel, in: space.identity), let fresh = freshWorktrees(of: space) {
            cache.markRefreshed(found.toplevel, in: space.identity)
            matched = match(toplevel: found.toplevel, directory: directory, known: fresh, canonical: canonical)
        }
        return Resolved(root: matched ?? ReviewWorktrees.normalized(found.toplevel), path: found.prefix + name)
    }

    /// The host's `worktreeOfFile` for a tab at `location` that was opened from the Review at `reviewRoot` (nil for most
    /// tabs): the one place `ContentView` builds it, so a test can assert that a tab with a root resolves to the Review's.
    static func worktreeOfFile(location: WorkspaceFileLocation, reviewRoot: String?) -> (String) async -> Resolved? {
        { path in await worktree(ofFile: path, at: location, reviewRoot: reviewRoot) }
    }

    /// `resolve(path:in:)` on the Space's machine's blocking queue, for callers that are not already on it.
    static func worktree(ofFile path: String, at space: WorkspaceFileLocation, reviewRoot: String? = nil) async -> Resolved? {
        (try? await WorkspaceFiles.blocking(at: space, priority: .userInitiated) {
            resolve(path: path, in: space, reviewRoot: reviewRoot)
        }) ?? nil
    }

    /// The Space's checkout and its listed worktrees (not bare, not prunable), in the order Review registers them.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    private static func worktrees(of space: WorkspaceFileLocation) -> [String] {
        if let cached = cache.worktrees(space.identity) { return cached }
        let generation = cache.generation
        let listed = (try? WorkspaceFiles.repository(at: space))?.worktrees ?? []
        let places = candidates(space, listed)
        cache.store(worktrees: places, for: space.identity, ifGeneration: generation)
        return places
    }

    /// The worktree list read now, not from `repository(at:)`'s shared load, and kept in place of the cached one.
    /// Nil when Git fails: the cached list stays, and the read can be tried again.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    private static func freshWorktrees(of space: WorkspaceFileLocation) -> [String]? {
        let generation = cache.generation
        guard let output = try? WorkspaceFiles.git(space, ["worktree", "list", "--porcelain", "-z"], limit: 200_000) else { return nil }
        let result = candidates(space, WorkspaceFiles.parseWorktrees(output))
        cache.store(worktrees: result, for: space.identity, ifGeneration: generation)
        return result
    }

    private static func candidates(_ space: WorkspaceFileLocation, _ listed: [WorkspaceWorktree]) -> [String] {
        [space.root] + listed.filter { !$0.isBare && !$0.isPrunable }.map(\.path)
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    private static func location(of directory: String, in space: WorkspaceFileLocation) -> (toplevel: String, prefix: String)? {
        if let cached = cache.directory(directory, in: space.identity) { return cached }
        let generation = cache.generation
        let here = WorkspaceFileLocation(machine: space.machine, session: space.session, workspaceID: space.workspaceID,
                                         workspaceLabel: space.workspaceLabel, root: directory, backend: space.backend)
        guard let output = try? WorkspaceFiles.git(here, ["rev-parse", "--show-toplevel", "--show-prefix"], limit: 16_000),
              let found = parse(output) else { return nil }
        cache.store(directory: found, for: directory, in: space.identity, ifGeneration: generation)
        return found
    }

    /// Forgets what was read of one Space (`identity`), or of all of them, as the repository reloads.
    static func forget(_ identity: String?) { cache.forget(identity) }

    private static let cache = Cache()

    /// What was read, until the repository is reloaded (`WorkspaceFiles.repositoryDidChange`). A read that
    /// started before a reload is not kept: its answer may be of the repository as it was.
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var known: [String: [String]] = [:]
        private var directories: [String: [String: (toplevel: String, prefix: String)]] = [:]
        private var refreshed: Set<String> = []
        private var changes = 0
        private var observer: NSObjectProtocol?

        init() {
            observer = NotificationCenter.default.addObserver(forName: WorkspaceFiles.repositoryDidChange, object: nil,
                                                              queue: nil) { [weak self] notification in
                self?.forget(notification.object as? String)
            }
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

        var generation: Int { lock.withLock { changes } }

        func worktrees(_ identity: String) -> [String]? { lock.withLock { known[identity] } }

        func directory(_ directory: String, in identity: String) -> (toplevel: String, prefix: String)? {
            lock.withLock { directories[identity]?[directory] }
        }

        /// Whether the list was already re-read for `toplevel` since the repository reloaded: it is read once for it,
        /// not on every resolution of a file in a repository that is not a worktree.
        func hasRefreshed(_ toplevel: String, in identity: String) -> Bool {
            lock.withLock { refreshed.contains(identity + "\u{0}" + toplevel) }
        }

        func markRefreshed(_ toplevel: String, in identity: String) {
            lock.withLock { _ = refreshed.insert(identity + "\u{0}" + toplevel) }
        }

        func store(worktrees: [String], for identity: String, ifGeneration generation: Int) {
            lock.withLock { if changes == generation { known[identity] = worktrees } }
        }

        func store(directory found: (toplevel: String, prefix: String), for directory: String, in identity: String,
                   ifGeneration generation: Int) {
            lock.withLock { if changes == generation { directories[identity, default: [:]][directory] = found } }
        }

        func forget(_ identity: String?) {
            lock.withLock {
                changes += 1
                refreshed = []
                if let identity {
                    known[identity] = nil
                    directories[identity] = nil
                } else {
                    known = [:]
                    directories = [:]
                }
            }
        }
    }
}
