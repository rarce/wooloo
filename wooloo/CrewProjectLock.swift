import Darwin
import Foundation

/// Why a crew definition was not saved, or its lock not taken.
enum CrewSaveError: LocalizedError, Equatable, Sendable {
    /// The manifest is not the one the draft was made from.
    case changed
    /// herdr-crew or another save holds the project's lock.
    case busy
    case refused(String)

    var errorDescription: String? {
        switch self {
        case .changed: "The manifest changed. Reload before saving."
        case .busy: "Another Crew command is still editing this project."
        case .refused(let message): message
        }
    }
}

/// herdr-crew's project lock (`lock.rs`): an exclusive `flock` on `herdr-crew.lock` in the repository's
/// common Git directory, so the main checkout, its worktrees, the CLI and
/// wooloo change a project one at a time. The system drops it when the process exits. The same
/// lock, on another file, keeps the recorded sessions (`herdr-crew-sessions.lock`) and says that a Revoke runs (`CrewRevokeLock`).
final class CrewProjectLock {
    static let fileName = "herdr-crew.lock"
    /// How long herdr-crew waits for another command.
    static let wait: TimeInterval = 120
    /// How long a write of the recorded sessions waits: a hook must never hang its agent.
    static let sessionsWait: TimeInterval = 2

    private var descriptor: Int32

    /// Takes the lock kept in `commonDirectory` under `fileName`, waiting up to `wait` seconds while it
    /// is held.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    init(commonDirectory: String, fileName: String = CrewProjectLock.fileName, wait: TimeInterval = CrewProjectLock.wait, mode: mode_t = 0o666,
         isCancelled: () -> Bool = { false }) throws {
        let path = (commonDirectory as NSString).appendingPathComponent(fileName)
        // Non-blocking, so that a FIFO in the file's place cannot hang the open; `flock` ignores it.
        let file = open(path, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, mode)
        let notRegular = CrewSaveError.refused("\(path) is not a regular file, so the crew’s lock cannot be taken. "
            + "Remove it and try again.")
        var status = stat()
        guard file >= 0 else {
            let code = errno
            // A symlink, a directory or a FIFO nobody reads cannot even be opened.
            if lstat(path, &status) == 0 && status.st_mode & S_IFMT != S_IFREG { throw notRegular }
            throw CrewSaveError.refused("cannot open \(path): \(String(cString: strerror(code)))")
        }
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            _ = close(file)
            throw notRegular
        }
        let deadline = ProcessInfo.processInfo.systemUptime + wait
        while flock(file, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code != EWOULDBLOCK && code != EINTR {
                _ = close(file)
                throw CrewSaveError.refused("cannot lock \(path): \(String(cString: strerror(code)))")
            }
            if isCancelled() {
                _ = close(file)
                throw CancellationError()
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                _ = close(file)
                throw CrewSaveError.busy
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        descriptor = file
    }

    func release() {
        if descriptor >= 0 { _ = close(descriptor) }
        descriptor = -1
    }

    deinit { release() }
}

/// Says to the starts of a crew that a Revoke runs, so that one stops instead of giving a machine access again: a start can hold the project's
/// lock for minutes, and a Revoke does not wait for it to end the hub (`openspec/changes/crew-remote-hosts/design.md`, "Phase 4", H9). It decides
/// nothing: a Revoke goes on without it, and looks again with the project's lock in hand.
enum CrewRevokeLock {
    static let fileName = "wooloo-crew-revoke.lock"

    /// Why a start stopped. Right after its own Revoke, which has let the lock go, only another program can hold it; otherwise nothing tells which.
    static func stopped(in commonDirectory: String, afterRevoke: Bool) -> String {
        let path = (commonDirectory as NSString).appendingPathComponent(fileName)
        return afterRevoke ? "Another program holds \(path), so the start stopped. Close that program first."
            : "A Revoke is running, or another program holds \(path), so the start stopped."
    }

    /// Nil when it cannot be made or something else keeps it. A start that looks at it holds it for a moment, hence the short wait.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func take(in commonDirectory: String) -> CrewProjectLock? {
        try? CrewProjectLock(commonDirectory: commonDirectory, fileName: fileName, wait: 0.5, mode: 0o600)
    }

    /// Whether a Revoke runs now. Looks without waiting and creates nothing; what cannot be opened stops no start.
    static func isTaken(in commonDirectory: String) -> Bool {
        let file = open((commonDirectory as NSString).appendingPathComponent(fileName), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else { return false }
        defer { _ = close(file) }
        return flock(file, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }
}
