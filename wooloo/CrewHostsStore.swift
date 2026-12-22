import Darwin
import Foundation

/// Reads and writes `wooloo-crew-hosts.json` (`CrewHosts`).
///
/// **Reading creates nothing and takes no lock**: a crew with no remote roles has no such file, and looking for
/// it must not leave one (or `herdr-crew.lock`) behind. A file that is missing, a link, not a regular file,
/// larger than `CrewHosts.maxFile` or not exactly the format is **absent** when read: an empty `CrewHosts`. An update
/// **refuses** to write over such a file instead (`CrewPlanSessions.WriteFailure`), so that nothing it says is lost.
/// Writing takes the project lock (`CrewProjectLock`, which the main checkout, its worktrees, herdr-crew and wooloo
/// share), replaces the file by rename so a reader never sees half of it, and removes the file when nothing is
/// placed any more.
enum CrewHostsStore {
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

    /// Removes the send locks (`CrewSendLock`) of the roles that `held` placed and `next` does not. One that a send holds stays for the next Revoke,
    /// since the project's lock is held here and nothing waits, and so does one with a message that a Revoke still has to tell of.
    @available(*, noasync)
    private static func removeSendLocks(of held: CrewHosts, notIn next: CrewHosts, commonDirectory: String) {
        for (_, placement) in held.sorted where next.machine(of: placement.role) == nil {
            guard let name = CrewSendLock.fileName(role: placement.role),
                  FileManager.default.fileExists(atPath: CrewBoardPath.join(commonDirectory, name)) else { continue }
            guard let lock = try? CrewSendLock(commonDirectory: commonDirectory, role: placement.role, wait: 0) else { continue }
            if lock.openNotes(at: Date()).isEmpty { lock.remove() } else { lock.release() }
        }
    }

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
            throw CrewPlanSessions.WriteFailure(message: "\(CrewHosts.file) cannot be read; move it aside or fix it")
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
        removeSendLocks(of: held, notIn: next, commonDirectory: commonDirectory)
        return next
    }
}
