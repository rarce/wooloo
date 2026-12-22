import Darwin
import Foundation

/// Reads and writes `wooloo-crew-hosts.json` (`CrewHosts`).
///
/// **Reading creates nothing and takes no lock**: a crew with no remote roles has no such file, and looking for
/// it must not leave one (or `herdr-crew.lock`) behind. A file that is missing, a link, not a regular file,
/// larger than `CrewHosts.maxFile` or not exactly the format is **absent** for `read`: an empty `CrewHosts`. `readable`, for what may start a role, and an update
/// **refuses** to write over such a file instead (`CrewPlanSessions.WriteFailure`), so that nothing it says is lost.
/// Writing takes the project lock (`CrewProjectLock`, which the main checkout, its worktrees, herdr-crew and wooloo
/// share), replaces the file by rename so a reader never sees half of it, and removes the file when nothing is
/// placed any more.
enum CrewHostsStore {
    /// The file is there and cannot be read, which is not "no role runs on a machine": what would start here may be running there.
    struct Unreadable: LocalizedError, Equatable {
        /// Moving it aside is no equal choice: a role on a machine that does not answer now is in no list, and would start here too.
        static let advice = "Fix it. Move it aside only if no role runs on another machine: wooloo would start them all on this Mac."
        var errorDescription: String? { "\(CrewHosts.file) cannot be read, so wooloo doesn't know which roles run on other machines. \(Self.advice)" }
    }

    /// The hosts of the project at `root` for what may start a role: absent when there is no file, and refused (`Unreadable`) when it cannot be read.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func readable(root: String, host: CrewBoardHost) throws -> CrewHosts {
        guard let common = try? host.git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) else { return CrewHosts() }
        switch load(path: CrewBoardPath.join(common, CrewHosts.file)) {
        case .missing: return CrewHosts()
        case .hosts(let hosts): return hosts
        case .unreadable: throw Unreadable()
        }
    }

    /// The hosts of the project at `root`, absent when Git cannot say where its common directory is.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(root: String, host: CrewBoardHost) -> CrewHosts {
        guard let common = try? host.git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) else { return CrewHosts() }
        return read(path: CrewBoardPath.join(common, CrewHosts.file))
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(path: String) -> CrewHosts { CrewHostsFile.read(path: path) }

    typealias Loaded = CrewHostsFile.Loaded

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func load(path: String) -> Loaded { CrewHostsFile.load(path: path) }

    /// Changes the hosts of the project whose common Git directory is `commonDirectory` under the project's
    /// lock: `change` receives what is there (a missing file counts as empty, an unreadable one is refused) and returns the new value, or throws to
    /// refuse. Nothing is written when the value is the same. Returns what is there afterwards.
    ///
    /// Throws `CrewSaveError.busy` after `wait` seconds of another Crew command holding the lock, what `change`
    /// throws (`CrewHosts.Failure`), and `CrewPlanSessions.WriteFailure` when the file cannot be written.
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func update(commonDirectory: String, wait: TimeInterval = CrewProjectLock.wait, isCancelled: () -> Bool = { false },
                       holdingTheLock: Bool = false, _ change: (CrewHosts) throws -> CrewHosts) throws -> CrewHosts {
        let path = CrewBoardPath.join(commonDirectory, CrewHosts.file)
        // A start already holds the project's lock for the whole of it, and the lock is not re-entrant.
        let lock = holdingTheLock ? nil : try CrewProjectLock(commonDirectory: commonDirectory, wait: wait, isCancelled: isCancelled)
        defer { lock?.release() }
        // Reading treats a file it cannot read as absent, but writing over it would lose what it says: a machine in
        // it may still hold access to the hub's terminal (`afar`), and the warnings of Revoke depend on knowing it.
        let held: CrewHosts
        switch load(path: path) {
        case .missing: held = CrewHosts()
        case .hosts(let hosts): held = hosts
        case .unreadable:
            throw CrewPlanSessions.WriteFailure(message: "\(CrewHosts.file) cannot be read. \(Unreadable.advice)")
        }
        let next = try change(held)
        guard next != held else { return held }
        if next.isEmpty && next.hub == nil {
            var status = stat()
            if lstat(path, &status) == 0 {
                guard status.st_mode & S_IFMT == S_IFREG else {
                    throw CrewPlanSessions.WriteFailure(message: "\(path) is not a regular file")
                }
                guard unlink(path) == 0 else {
                    throw CrewPlanSessions.WriteFailure(message: "could not remove \(path): \(String(cString: strerror(errno)))")
                }
            }
        } else {
            try CrewPlanSessions.replace(path, with: next.encode())
        }
        return next
    }
}
