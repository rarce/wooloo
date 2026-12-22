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
/// lock, on another file, keeps the recorded sessions (`herdr-crew-sessions.lock`).
final class CrewProjectLock {
    static let fileName = "herdr-crew.lock"
    /// How long herdr-crew waits for another command.
    static let wait: TimeInterval = 120
    /// How long a write of the recorded sessions waits: a hook must never hang its agent.
    static let sessionsWait: TimeInterval = 2

    fileprivate var descriptor: Int32

    /// Takes the lock kept in `commonDirectory` under `fileName`, waiting up to `wait` seconds while it
    /// is held. `keepsNotes`: a file that this app alone writes in (mode 0600).
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    init(commonDirectory: String, fileName: String = CrewProjectLock.fileName, wait: TimeInterval = CrewProjectLock.wait,
         keepsNotes: Bool = false, isCancelled: () -> Bool = { false }) throws {
        let path = (commonDirectory as NSString).appendingPathComponent(fileName)
        // Non-blocking, so that a FIFO in the file's place cannot hang the open; `flock` ignores it.
        let file = open(path, (keepsNotes ? O_RDWR : O_WRONLY) | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, keepsNotes ? 0o600 : 0o666)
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

/// The lock of the sends to one role that the hosts file places on a machine (`openspec/changes/crew-remote-hosts/design.md`, H8), in
/// `wooloo-crew-send-<role>.lock` of the common Git directory: held for the whole send, while the project's lock is not. It is the role's and not
/// the machine's, so that a role that moves keeps it. **Order: the roles' locks, by name, then the project's, then the send record's**; nobody waits
/// for one of these while holding the project's.
///
/// The file also keeps the messages whose outcome is open. Only who holds the lock reads or writes them, so a note found with the lock in hand is of
/// a send that ended uncertain, or of a helper that died.
final class CrewSendLock {
    struct Note: Codable, Equatable, Sendable {
        /// The message's id (`[crew message ID …`).
        let id: String
        let machine: String
        let terminal: String
        /// Seconds since 1970.
        let at: UInt64
    }

    /// How long a note is told: later it says nothing useful, and is dropped.
    static let noteSeconds: UInt64 = 600

    private let path: String
    private let lock: CrewProjectLock

    /// The lock file of `role`, nil for a name that no role can have: it comes from files that a person edits.
    static func fileName(role: String) -> String? { CrewNames.validName(role) ? "wooloo-crew-send-\(role).lock" : nil }

    /// Takes the lock of `role`, waiting up to `wait` seconds while another send holds it (`CrewSaveError.busy`).
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    init(commonDirectory: String, role: String, wait: TimeInterval, isCancelled: () -> Bool = { false }) throws {
        guard let name = Self.fileName(role: role) else { throw CrewSaveError.refused("\(role) is not a valid role name") }
        path = (commonDirectory as NSString).appendingPathComponent(name)
        let deadline = ProcessInfo.processInfo.systemUptime + wait
        while true {
            let taken = try CrewProjectLock(commonDirectory: commonDirectory, fileName: name, wait: max(0, deadline - ProcessInfo.processInfo.systemUptime),
                                            keepsNotes: true, isCancelled: isCancelled)
            // Who held it may have removed the file: the lock of a file that is no longer there orders nobody.
            var held = stat(), there = stat()
            if fstat(taken.descriptor, &held) == 0, lstat(path, &there) == 0, held.st_ino == there.st_ino, held.st_dev == there.st_dev {
                lock = taken
                return
            }
            taken.release()
        }
    }

    /// The open messages. What cannot be understood counts as none.
    var notes: [Note] {
        guard lock.descriptor >= 0 else { return [] }
        let file = FileHandle(fileDescriptor: lock.descriptor, closeOnDealloc: false)
        try? file.seek(toOffset: 0)
        return (try? JSONDecoder().decode([Note].self, from: (try? file.readToEnd()) ?? Data())) ?? []
    }

    func write(_ notes: [Note]) throws {
        guard lock.descriptor >= 0 else { return }
        let file = FileHandle(fileDescriptor: lock.descriptor, closeOnDealloc: false)
        let data = notes.isEmpty ? Data() : try JSONEncoder().encode(notes)
        try file.truncate(atOffset: 0)
        try file.seek(toOffset: 0)
        try file.write(contentsOf: data)
    }

    /// Notes `note` before its message leaves, beside the ones still worth telling.
    func open(_ note: Note) throws {
        try write(notes.filter { $0.at + Self.noteSeconds > note.at } + [note])
    }

    /// The outcome of the message `id` is known.
    func settle(_ id: String) { try? write(notes.filter { $0.id != id }) }

    /// Removes the file, of a role that is no longer placed on a machine, and lets the lock go.
    func remove() {
        guard lock.descriptor >= 0 else { return }
        unlink(path)
        release()
    }

    func release() { lock.release() }
}
