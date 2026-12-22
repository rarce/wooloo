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

    fileprivate var descriptor: Int32

    /// Takes the lock kept in `commonDirectory` under `fileName`, waiting up to `wait` seconds while it
    /// is held. `keepsNotes`: a file that this app alone writes in (mode 0600).
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    init(commonDirectory: String, fileName: String = CrewProjectLock.fileName, wait: TimeInterval = CrewProjectLock.wait, mode: mode_t = 0o666,
         keepsNotes: Bool = false, isCancelled: () -> Bool = { false }) throws {
        let path = (commonDirectory as NSString).appendingPathComponent(fileName)
        // Non-blocking, so that a FIFO in the file's place cannot hang the open; `flock` ignores it.
        let file = open(path, (keepsNotes ? O_RDWR : O_WRONLY) | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, keepsNotes ? 0o600 : mode)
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

    /// The role whose lock file is called `name`, nil for any other file.
    static func role(ofFile name: String) -> String? {
        let prefix = "wooloo-crew-send-", suffix = ".lock"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else { return nil }
        let role = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        return fileName(role: role) == name ? role : nil
    }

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
            if Self.isFile(taken.descriptor, at: path) {
                lock = taken
                return
            }
            taken.release()
        }
    }

    private static func isFile(_ descriptor: Int32, at path: String) -> Bool {
        var held = stat(), there = stat()
        return fstat(descriptor, &held) == 0 && lstat(path, &there) == 0 && held.st_ino == there.st_ino && held.st_dev == there.st_dev
    }

    /// Whether this is the lock of `role` too: on a volume that does not tell upper from lower case, two names are one file.
    func isLock(of role: String) -> Bool {
        guard let name = Self.fileName(role: role) else { return false }
        return Self.isFile(lock.descriptor, at: ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name))
    }

    /// The open messages. What cannot be understood counts as none.
    var notes: [Note] {
        guard lock.descriptor >= 0 else { return [] }
        let file = FileHandle(fileDescriptor: lock.descriptor, closeOnDealloc: false)
        try? file.seek(toOffset: 0)
        return (try? JSONDecoder().decode([Note].self, from: (try? file.readToEnd()) ?? Data())) ?? []
    }

    /// The ones still worth telling.
    func openNotes(at now: Date) -> [Note] { notes.filter { $0.at + Self.noteSeconds > UInt64(max(0, now.timeIntervalSince1970)) } }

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

/// The locks of the sends to a crew's roles on machines, as a Revoke takes them before the project's: it lets a send that is about to end do so, but a
/// machine must not be able to delay its own Revoke, by hanging or by keeping sends coming, so it waits `wait` seconds in all and goes on without the rest.
struct CrewSendLocks {
    static let wait: TimeInterval = 5

    /// What the person should know of the messages that may still arrive.
    private(set) var warnings: [String] = []
    private var held: [(role: String, lock: CrewSendLock)] = []

    /// The roles that `hosts` places, and those that left a lock file, by name. `progress` is told what is waited for.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    init(commonDirectory: String, hosts: CrewHosts, wait: TimeInterval = CrewSendLocks.wait, now: Date = Date(), timeZone: TimeZone = .current,
         isCancelled: () -> Bool = { false }, progress: (String) -> Void = { _ in }) throws {
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: commonDirectory)) ?? []).compactMap(CrewSendLock.role(ofFile:))
        let names = Set(hosts.machines.values.map(\.role).filter { CrewSendLock.fileName(role: $0) != nil } + files)
        let deadline = ProcessInfo.processInfo.systemUptime + wait
        do {
            for role in names.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) where !held.contains(where: { $0.lock.isLock(of: role) }) {
                let place = hosts.machine(of: role).map { "\(role) on \($0)" } ?? role
                func take(_ wait: TimeInterval) throws -> CrewSendLock {
                    try CrewSendLock(commonDirectory: commonDirectory, role: role, wait: wait, isCancelled: isCancelled)
                }
                do {
                    let lock: CrewSendLock
                    do { lock = try take(0) } catch CrewSaveError.busy {
                        progress("Waiting for a message to \(place) to end")
                        lock = try take(max(0, deadline - ProcessInfo.processInfo.systemUptime))
                    }
                    held.append((role, lock))
                    for note in lock.openNotes(at: now) {
                        let time = DateFormatter()
                        time.locale = Locale(identifier: "en_US_POSIX")
                        time.timeZone = timeZone
                        time.dateFormat = "HH:mm"
                        let machine = CrewHosts.validMachine(note.machine) ? " on \(note.machine)" : ""
                        warnings.append("A message to \(role)\(machine), sent at \(time.string(from: Date(timeIntervalSince1970: TimeInterval(note.at)))), "
                            + "may still be typed there: its outcome was never known")
                    }
                } catch CrewSaveError.busy {
                    warnings.append("A message to \(place) is still being sent: it may be typed there after this")
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Cutting the access is worth more than a lock file that cannot be read.
                    warnings.append("Whether a message to \(place) is being sent is not known: \(error.localizedDescription)")
                }
            }
        } catch {
            release()
            throw error
        }
    }

    /// The Revoke went through and tells its warnings: the notes it found are told once, and the files of roles that `hosts` no longer places go. With no
    /// `hosts` nothing says which those are, so every file stays.
    func settle(hosts: CrewHosts?) {
        for (role, lock) in held {
            if let hosts, hosts.machine(of: role) == nil { lock.remove() } else if !lock.notes.isEmpty { try? lock.write([]) }
        }
    }

    func release() { held.forEach { $0.lock.release() } }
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
