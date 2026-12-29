import Foundation

/// What the person accepted about roles that run on another machine, kept on this Mac and outside the repository: one
/// file per crew holding, for each machine, the exact words of the confirmation (`CrewHostsConsent`) they accepted.
/// A start that would run a role there asks again unless the machine (its core's id, not only its name), the hub and the words are the same.
struct CrewHostsAcceptance: Sendable {
    /// What was accepted for the crew: nothing for none, or for a record that cannot be read.
    var accepted: @Sendable (_ crew: String) -> [CrewHostsConsent.Accepted]
    /// Adds `answers` to what is accepted for the crew; an answer for a machine replaces the earlier one.
    var record: @Sendable (_ crew: String, _ answers: [CrewHostsConsent.Accepted]) throws -> Void

    /// Where the records of the app are kept below the support root.
    static func directory(in supportRoot: URL) -> URL {
        supportRoot.appendingPathComponent("crew/accepted-remote-hosts", isDirectory: true)
    }

    static let maxBytes = 64 << 10

    /// A registry that remembers nothing and records nothing.
    static let none = CrewHostsAcceptance(accepted: { _ in [] }, record: { _, _ in })

    struct WriteFailure: LocalizedError, Equatable {
        let reason: String
        var errorDescription: String? { "Could not record that you accepted a role running on another machine: \(reason)" }
    }

    private struct Answer: Codable {
        let machine: String
        let hub: String
        let text: String
        let core: String?
    }

    private struct Record: Codable {
        let version: Int
        let accepted: [Answer]
    }

    private static func path(_ crew: String, in directory: URL) -> String? {
        CrewClaudeAcceptance.valid(crew: crew) ? directory.appendingPathComponent("\(crew).json").path : nil
    }

    /// A registry in `directory`, private to this user.
    static func files(in directory: URL) -> CrewHostsAcceptance {
        CrewHostsAcceptance(
            accepted: { crew in
                guard let path = path(crew, in: directory) else { return [] }
                var status = stat()
                guard lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= maxBytes,
                      let data = FileManager.default.contents(atPath: path),
                      let record = try? JSONDecoder().decode(Record.self, from: data), record.version == 1 else { return [] }
                return record.accepted.map { CrewHostsConsent.Accepted(machine: $0.machine, hub: $0.hub, text: $0.text, core: $0.core) }
            },
            record: { crew, answers in
                guard let path = path(crew, in: directory) else { throw WriteFailure(reason: "not a crew id") }
                var kept = files(in: directory).accepted(crew).filter { held in !answers.contains { $0.machine == held.machine } }
                kept += answers
                let record = Record(version: 1, accepted: kept.map { Answer(machine: $0.machine, hub: $0.hub, text: $0.text, core: $0.core) })
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    try encoder.encode(record).write(to: URL(fileURLWithPath: path), options: .atomic)
                    chmod(path, 0o600)
                } catch {
                    throw WriteFailure(reason: error.localizedDescription)
                }
            })
    }
}
