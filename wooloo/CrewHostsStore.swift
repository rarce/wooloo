import Darwin
import Foundation

/// Reads and writes `wooloo-crew-hosts.json` (`CrewHosts`).
///
/// **Reading creates nothing and takes no lock**: a crew with no remote roles has no such file, and looking for
/// it must not leave one (or `herdr-crew.lock`) behind. A file that is missing, a link, not a regular file,
/// larger than `CrewHosts.maxFile` or not exactly the format is **absent**: an empty `CrewHosts`.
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
    static func read(path: String) -> CrewHosts {
        var status = stat()
        guard lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG, Int(status.st_size) <= CrewHosts.maxFile,
              let data = FileManager.default.contents(atPath: path) else { return CrewHosts() }
        return CrewHosts.decode(Array(data)) ?? CrewHosts()
    }

    /// Changes the hosts of the project whose common Git directory is `commonDirectory` under the project's
    /// lock: `change` receives what is there (absent counts as empty) and returns the new value, or throws to
    /// refuse. Nothing is written when the value is the same. Returns what is there afterwards.
    ///
    /// Throws `CrewSaveError.busy` after `wait` seconds of another Crew command holding the lock, what `change`
    /// throws (`CrewHosts.Failure`), and `CrewPlanSessions.WriteFailure` when the file cannot be written.
    @discardableResult
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func update(commonDirectory: String, wait: TimeInterval = CrewProjectLock.wait, isCancelled: () -> Bool = { false },
                       _ change: (CrewHosts) throws -> CrewHosts) throws -> CrewHosts {
        let path = CrewBoardPath.join(commonDirectory, CrewHosts.file)
        let lock = try CrewProjectLock(commonDirectory: commonDirectory, wait: wait, isCancelled: isCancelled)
        defer { lock.release() }
        let held = read(path: path)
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
