import Darwin
import Foundation

/// Reads and writes `wooloo-crew-hosts.json` (`CrewHosts`).
///
/// **Reading creates nothing and takes no lock**: a crew with no remote roles has no such file, and looking for
/// it must not leave one (or `herdr-crew.lock`) behind. A file that is missing, a link, not a regular file,
/// larger than `CrewHosts.maxFile` or not exactly the format is **absent** for `read`: an empty `CrewHosts`. What may start a role (`readable`)
/// and an update **refuse** a file that is there and is not that, so that nothing it says is lost.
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

    /// The hosts of the project at `root` for what may start a role: absent when there is no file, and refused when it cannot be read (`Unreadable`)
    /// or Git does not say where it would be.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func readable(root: String, host: CrewBoardHost) throws -> CrewHosts {
        let common: String
        do { common = try host.git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) } catch {
            throw CrewPlanner.Failure("Git did not say where the project keeps \(CrewHosts.file), so wooloo doesn't know which roles run on other "
                + "machines: \((error as? CrewBoardReader.Failure)?.message ?? error.localizedDescription)")
        }
        switch load(path: CrewBoardPath.join(common, CrewHosts.file)) {
        case .missing: return CrewHosts()
        case .hosts(let hosts): return hosts
        case .unreadable: throw Unreadable()
        }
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
        removeSendLocks(of: held, notIn: next, commonDirectory: commonDirectory)
        return next
    }
}
