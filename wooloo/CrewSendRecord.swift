import Darwin
import Foundation

/// The loop brake herdr-crew keeps in `herdr-crew-send.json`, in the repository's common Git
/// directory: what was sent in the last ten minutes. `herdr-crew` and `wooloo-crew` share it, and
/// it stays locked from the check to the reservation, so two sends cannot both pass.
final class CrewSendRecord {
    struct Sent: Codable, Equatable {
        /// The sender's and the recipient's tokens.
        let from: String
        let to: String
        /// FNV-1a of the body.
        let body: UInt64
        /// Seconds since 1970.
        let at: UInt64
    }

    static let fileName = "herdr-crew-send.json"
    static let sameBodySeconds: UInt64 = 60
    static let windowSeconds: UInt64 = 600
    static let windowMaximum = 10

    private let file: FileHandle

    /// Opens and locks the record, waiting while another send holds it; nil when that cannot be done.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    init?(commonDirectory: String) {
        let path = (commonDirectory as NSString).appendingPathComponent(Self.fileName)
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o666)
        guard descriptor >= 0 else { return nil }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            _ = close(descriptor)
            return nil
        }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno != EINTR {
                _ = close(descriptor)
                return nil
            }
        }
        // Closing releases the lock.
        file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// What is still within the window. A record that cannot be understood counts as empty.
    func recent(at now: UInt64) -> [Sent] {
        try? file.seek(toOffset: 0)
        let data = (try? file.readToEnd()) ?? Data()
        let sent = (try? JSONDecoder().decode([Sent].self, from: data)) ?? []
        return sent.filter { Self.age($0, at: now) < Self.windowSeconds }
    }

    /// Rewrites the file itself, since the lock belongs to it.
    func save(_ sent: [Sent]) throws {
        let data = try JSONEncoder().encode(sent)
        try file.truncate(atOffset: 0)
        try file.seek(toOffset: 0)
        try file.write(contentsOf: data)
    }

    /// Removes one reservation, by its values: other sends may have added theirs since. The same body to the same recipient is refused for
    /// `sameBodySeconds`, so no two are equal.
    func remove(_ sent: Sent, at now: UInt64) throws {
        var kept = recent(at: now)
        guard let index = kept.lastIndex(of: sent) else { return }
        kept.remove(at: index)
        try save(kept)
    }

    /// Counts a reservation from `now`: a message whose outcome took long to know, or is not known, must not be repeated for as long as any other.
    func renew(_ sent: Sent, at now: UInt64) throws {
        var kept = recent(at: now)
        kept.removeAll { $0 == sent }
        try save(kept + [Sent(from: sent.from, to: sent.to, body: sent.body, at: max(now, sent.at))])
    }

    /// Lets the record go before the object does: a send to a machine does not keep it while the machine is asked.
    func release() { try? file.close() }

    /// Why one more message would be a loop; nil when it may go.
    static func refusal(_ recent: [Sent], from: String, to: String, body: UInt64, at now: UInt64) -> String? {
        let pair = recent.filter { $0.from == from && $0.to == to }
        if pair.contains(where: { $0.body == body && age($0, at: now) < sameBodySeconds }) {
            return "the same message was already submitted to \(to) less than \(sameBodySeconds) s ago; don't repeat it"
        }
        if pair.filter({ age($0, at: now) < windowSeconds }).count >= windowMaximum {
            return "\(windowMaximum) messages to \(to) in the last \(windowSeconds / 60) minutes; "
                + "batch the rest into one message or wait"
        }
        return nil
    }

    private static func age(_ sent: Sent, at now: UInt64) -> UInt64 { now > sent.at ? now - sent.at : 0 }
}
