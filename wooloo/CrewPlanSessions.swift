import Foundation

/// The last conversation of each crew session, kept beyond its terminal: herdr-crew 0.17.0's
/// `sessions.rs`, read only (a start records them). One file in the repository's common Git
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
