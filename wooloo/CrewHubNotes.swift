import Foundation

/// The hub's terminal as a start last marked it, kept on this Mac and outside the repository, one file for each crew and core: who can type in the hub
/// can make core's list impossible to read, and a Revoke then has to know what to end (design.md, phase 5). It is read **only when the list can't be**:
/// the list is what core has, and this is what it had.
struct CrewHubNotes: Sendable {
    struct Note: Codable, Equatable, Sendable {
        let address: String
        /// Core never gives an address again, unless it lost its records: this tells such a terminal from the one that was marked.
        let createdMs: UInt64?
        let role: String?
    }

    var read: @Sendable (_ crew: String, _ core: String) -> Note?
    var record: @Sendable (_ note: Note, _ crew: String, _ core: String) throws -> Void
    /// Forgets the note when it is of one of `addresses`: a later start may have made another.
    var forget: @Sendable (_ addresses: [String], _ crew: String, _ core: String) -> Void

    /// Whether a hub of the crew is noted for any core: which core it is may not be known while the connection is lost.
    var isNoted: @Sendable (_ crew: String) -> Bool

    static let none = CrewHubNotes(read: { _, _ in nil }, record: { _, _, _ in }, forget: { _, _, _ in }, isNoted: { _ in false })
    static let maxBytes = 4 << 10

    static func directory(in supportRoot: URL) -> URL { supportRoot.appendingPathComponent("crew/hubs", isDirectory: true) }

    struct Unnamable: LocalizedError { var errorDescription: String? { "the crew or the core has no usable id" } }

    private struct Record: Codable {
        let version: Int
        let hub: Note
    }

    private static func path(_ crew: String, _ core: String, in directory: URL) -> String? {
        guard CrewClaudeAcceptance.valid(crew: crew), CrewHosts.validCore(core) else { return nil }
        return directory.appendingPathComponent("\(crew)-\(core).json").path
    }

    static func files(in directory: URL) -> CrewHubNotes {
        let read: @Sendable (String, String) -> Note? = { crew, core in
            guard let path = path(crew, core, in: directory) else { return nil }
            var status = stat()
            guard lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= maxBytes,
                  let data = FileManager.default.contents(atPath: path),
                  let record = try? JSONDecoder().decode(Record.self, from: data), record.version == 1,
                  // Only a terminal of this core: nothing else is ever a hub.
                  CrewRevokeEnds.number(of: record.hub.address) != nil else { return nil }
            return record.hub
        }
        return CrewHubNotes(
            read: read,
            record: { note, crew, core in
                guard let path = path(crew, core, in: directory) else { throw Unnamable() }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                try encoder.encode(Record(version: 1, hub: note)).write(to: URL(fileURLWithPath: path), options: .atomic)
                chmod(path, 0o600)
            },
            forget: { addresses, crew, core in
                guard let note = read(crew, core), addresses.contains(note.address), let path = path(crew, core, in: directory) else { return }
                try? FileManager.default.removeItem(atPath: path)
            },
            isNoted: { crew in
                guard CrewClaudeAcceptance.valid(crew: crew) else { return false }
                return ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).contains {
                    $0.hasPrefix(crew + "-") && $0.hasSuffix(".json") && read(crew, String($0.dropFirst(crew.count + 1).dropLast(5))) != nil
                }
            })
    }
}
