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

/// herdr-crew's project lock (`lock.rs`): an `flock` on `herdr-crew.lock` in the repository's
/// common Git directory, exclusive by default, so the main checkout, its worktrees, the CLI and
/// wooloo change a project one at a time. The system drops it when the process exits. The same
/// lock, on another file, keeps the recorded sessions (`herdr-crew-sessions.lock`).
final class CrewProjectLock {
    static let fileName = "herdr-crew.lock"
    /// How long herdr-crew waits for another command.
    static let wait: TimeInterval = 120
    /// How long a write of the recorded sessions waits: a hook must never hang its agent.
    static let sessionsWait: TimeInterval = 2

    private var descriptor: Int32

    /// Takes the lock kept in `commonDirectory` under `fileName`, waiting up to `wait` seconds while it
    /// is held. `shared` lets other shared holders in, and keeps an exclusive one out.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    init(commonDirectory: String, fileName: String = CrewProjectLock.fileName, wait: TimeInterval = CrewProjectLock.wait,
         shared: Bool = false, isCancelled: () -> Bool = { false }) throws {
        let path = (commonDirectory as NSString).appendingPathComponent(fileName)
        // Non-blocking, so that a FIFO in the file's place cannot hang the open; `flock` ignores it.
        let file = open(path, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o666)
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
        while flock(file, (shared ? LOCK_SH : LOCK_EX) | LOCK_NB) != 0 {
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
