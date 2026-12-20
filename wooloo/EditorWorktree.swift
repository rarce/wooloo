import Foundation

/// The worktree a file of a Space belongs to, the way Review keys it: the key of the review notes' inbox, of
/// the viewed marks and of `openReview(root:)` is the worktree's root as the Space spells it, so the editor
/// must give the same string for the same worktree, however Git spells the path.
enum EditorWorktree {
    struct Resolved: Equatable, Sendable {
        /// The worktree root, without a trailing slash, in the Space's own spelling.
        let root: String
        /// The file's path relative to `root`.
        let path: String
    }

    /// The root for Git's `toplevel`: the first of `known` (the Space's own checkout, then the listed
    /// worktrees) that is the same place once `canonical` has resolved both, in that entry's own spelling,
    /// which is what `ContentCommands.reviewWorktreeEntries` gives. Nothing known matches: the toplevel.
    static func root(forToplevel toplevel: String, known: [String], canonical: (String) -> String) -> String {
        let key = ReviewWorktrees.normalized(canonical(ReviewWorktrees.normalized(toplevel)))
        for spelled in known where ReviewWorktrees.normalized(canonical(ReviewWorktrees.normalized(spelled))) == key {
            return ReviewWorktrees.normalized(spelled)
        }
        return ReviewWorktrees.normalized(toplevel)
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
    /// are one place; over SSH they are compared as they are.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func resolve(path: String, in space: WorkspaceFileLocation) -> Resolved? {
        let absolute = space.absolutePath(path)
        let directory = (absolute as NSString).deletingLastPathComponent
        let name = (absolute as NSString).lastPathComponent
        guard let found = location(of: directory, in: space) else { return nil }
        let known = worktrees(of: space)
        let canonical: (String) -> String = { space.isLocal ? WorkspaceFileWatcher.canonicalPath($0) : $0 }
        return Resolved(root: root(forToplevel: found.toplevel, known: known, canonical: canonical),
                        path: found.prefix + name)
    }

    /// `resolve(path:in:)` on the Space's machine's blocking queue, for callers that are not already on it.
    static func worktree(ofFile path: String, at space: WorkspaceFileLocation) async -> Resolved? {
        (try? await WorkspaceFiles.blocking(at: space, priority: .userInitiated) { resolve(path: path, in: space) }) ?? nil
    }

    /// The Space's checkout and its listed worktrees (not bare, not prunable), in the order Review registers them.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    private static func worktrees(of space: WorkspaceFileLocation) -> [String] {
        if let cached = cache.worktrees(space.identity) { return cached }
        let generation = cache.generation
        let listed = (try? WorkspaceFiles.repository(at: space))?.worktrees ?? []
        let known = [space.root] + listed.filter { !$0.isBare && !$0.isPrunable }.map(\.path)
        cache.store(worktrees: known, for: space.identity, ifGeneration: generation)
        return known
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
