import Foundation

/// The last conversation of each crew session, kept beyond its terminal: herdr-crew 0.17.0's
/// `sessions.rs`: read by a plan, written by a start. One file in the repository's common Git
/// directory, shared with the CLI that writes it. A writer holds `herdr-crew-sessions.lock`
/// exclusively and replaces the file by rename, so a reader needs no lock: it sees the whole old
/// file or the whole new one.
enum CrewPlanSessions {
    static let file = "herdr-crew-sessions.json"
    static let lockFile = "herdr-crew-sessions.lock"
    static let format: UInt64 = 1
    /// A larger file is not ours (or is broken): it is ignored.
    static let maxFile = 256 * 1024

    struct Record: Equatable, Sendable {
        let agent: String
        let session: String
    }

    /// A value a start may type after an agent's resume option: letters, digits, `-` and `_`.
    static func validSession(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        return !bytes.isEmpty && bytes.count <= 128 && bytes[0] != UInt8(ascii: "-")
            && bytes.allSatisfy {
                ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
                    || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")
            }
    }

    static func validName(_ name: String) -> Bool { validSession(name) && name.utf8.count <= 64 }

    /// The recorded sessions of the project at `root`; empty when there are none or the file is
    /// unreadable (a missing file, a symlink, an irregular or oversized file, malformed JSON, another
    /// version). Entries that are not safe to type are dropped.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(root: String, host: CrewBoardHost) -> [String: Record] {
        guard let common = try? host.git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) else { return [:] }
        return read(path: CrewBoardPath.join(common, file))
    }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(path: String) -> [String: Record] {
        var status = stat()
        guard lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG, Int(status.st_size) <= maxFile,
              let data = FileManager.default.contents(atPath: path) else { return [:] }
        return decode(Array(data))
    }

    /// `serde_json::from_slice::<Records>` and the filtering of `read_file`.
    static func decode(_ bytes: [UInt8]) -> [String: Record] {
        guard let value = try? CrewJSON.parse(bytes) else { return [:] }
        // `Records` derives its reading: an object, or its fields in order as an array.
        let version: CrewJSON, sessions: CrewJSON?
        switch value {
        case .object(let object):
            guard let found = object["version"] else { return [:] }
            version = found
            sessions = object["sessions"]
        case .array(let items):
            guard (1...2).contains(items.count) else { return [:] }
            version = items[0]
            sessions = items.count == 2 ? items[1] : nil
        default: return [:]
        }
        guard case .number(.unsigned(format)) = version else { return [:] }
        var records: [String: Record] = [:]
        if let sessions {
            guard case .object(let map) = sessions else { return [:] }
            for entry in map.entries {
                guard let record = record(entry.value) else { return [:] }
                if validName(entry.key), CrewManifest.Kind(rawValue: record.agent) != nil, validSession(record.session) {
                    records[entry.key] = record
                }
            }
        }
        return records
    }

    /// A `Record`: an object with an `agent` and a `session` text, or those two as an array.
    private static func record(_ value: CrewJSON) -> Record? {
        switch value {
        case .object(let object):
            guard case .string(let agent)? = object["agent"], case .string(let session)? = object["session"] else { return nil }
            return Record(agent: agent, session: session)
        case .array(let items):
            guard items.count == 2, case .string(let agent) = items[0], case .string(let session) = items[1] else { return nil }
            return Record(agent: agent, session: session)
        default: return nil
        }
    }

    /// The records a plan resumes: those of a known agent, by session name.
    static func recorded(_ records: [String: Record]) -> [String: CrewPlanner.Recorded] {
        records.compactMapValues { record in
            CrewManifest.Kind(rawValue: record.agent).map { CrewPlanner.Recorded(kind: $0, session: record.session) }
        }
    }
}

// MARK: Writing

extension CrewPlanSessions {
    /// Why a record was not kept, in the words of `sessions.rs`.
    struct WriteFailure: LocalizedError, Equatable, Sendable {
        let message: String
        var errorDescription: String? { message }
    }

    /// Records `session` as the last conversation of the crew session `name` (`sessions::record`):
    /// under `herdr-crew-sessions.lock`, waiting two seconds, written to a temporary file that
    /// replaces the record by rename. Nothing is written when the record already says so.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func record(commonDirectory: String, name: String, agent: String, session: String,
                       isCancelled: () -> Bool = { false }) throws {
        guard validName(name), validSession(session), CrewManifest.Kind(rawValue: agent) != nil else {
            throw WriteFailure(message: "not a session to record: \(name) \(agent) \(session)")
        }
        let record = Record(agent: agent, session: session)
        try update(commonDirectory: commonDirectory, isCancelled: isCancelled) { sessions in
            guard sessions[name] != record else { return false }
            sessions[name] = record
            return true
        }
    }

    /// Forgets the recorded conversation of `name`, one that could not be resumed (`sessions::forget`).
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func forget(commonDirectory: String, name: String, isCancelled: () -> Bool = { false }) throws {
        try update(commonDirectory: commonDirectory, isCancelled: isCancelled) { $0.removeValue(forKey: name) != nil }
    }

    /// The file as `serde_json::to_string_pretty` writes it: `version`, then the sessions by name.
    static func encode(_ sessions: [String: Record]) -> String {
        var map = CrewJSON.Object()
        for name in sessions.keys.sorted(by: { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }) {
            guard let record = sessions[name] else { continue }
            map.insert(name, .object(CrewJSON.Object(pairs: [("agent", .string(record.agent)), ("session", .string(record.session))])))
        }
        // The record is a struct, written in its field order (`version` first), around a sorted map.
        let body = CrewJSON.object(map).pretty.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init).enumerated().map { $0.offset == 0 ? $0.element : "  " + $0.element }.joined(separator: "\n")
        return "{\n  \"version\": \(format),\n  \"sessions\": \(body)\n}\n"
    }

    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    private static func update(commonDirectory: String, isCancelled: () -> Bool,
                               _ change: (inout [String: Record]) -> Bool) throws {
        let file = CrewBoardPath.join(commonDirectory, Self.file)
        try locked(commonDirectory: commonDirectory, isCancelled: isCancelled) {
            // A record that cannot be read is replaced, as `sessions.rs` does.
            var sessions = read(path: file)
            guard change(&sessions) else { return }
            try replace(file, with: encode(sessions))
        }
    }

    /// Runs `body` holding `herdr-crew-sessions.lock`, waiting two seconds for it. Whatever else is
    /// kept beside the sessions (`CrewConversationNames`) is written under the same lock.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func locked<Result>(commonDirectory: String, isCancelled: () -> Bool, _ body: () throws -> Result) throws -> Result {
        let lock: CrewProjectLock
        do {
            lock = try CrewProjectLock(commonDirectory: commonDirectory, fileName: lockFile,
                                       wait: CrewProjectLock.sessionsWait, isCancelled: isCancelled)
        } catch CrewSaveError.busy {
            throw WriteFailure(message: "the session record is busy")
        }
        defer { lock.release() }
        return try body()
    }

    /// Writes `text` to a fresh exclusive temporary that replaces `file` by rename: readers never
    /// see half a file. Not over something that is not a regular file.
    static func replace(_ file: String, with text: String) throws {
        var status = stat()
        if lstat(file, &status) == 0, status.st_mode & S_IFMT != S_IFREG {
            throw WriteFailure(message: "\(file) is not a regular file")
        }
        let temporary = "\(file).\(getpid()).tmp"
        unlink(temporary)
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o666)
        func failure(_ code: Int32) -> WriteFailure {
            WriteFailure(message: "could not write \(file): \(String(cString: strerror(code)))")
        }
        guard descriptor >= 0 else { throw failure(errno) }
        var code: Int32 = 0
        let bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let count = bytes[offset...].withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                code = errno
                break
            }
            offset += count
        }
        if close(descriptor) != 0, code == 0 { code = errno }
        if code == 0, rename(temporary, file) != 0 { code = errno }
        if code != 0 {
            unlink(temporary)
            throw failure(code)
        }
    }
}
