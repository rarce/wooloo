import Foundation

/// What Claude calls the conversations of a crew (`-n`).
///
/// herdr-crew with wooloo's patch names every conversation `<role>-<uuid>`, and the prompts it
/// recorded cite the helper's own `wooloo-peer`, which only trusts a terminal whose `claude` was
/// started with exactly that name (`wooloo_messaging.rs`, `identify`, in `Vendor/herdr-crew`). A
/// conversation that wooloo itself started is named after its role alone, which is what
/// `ListAgents` and `/resume` show best. The helper cannot find such a conversation, so one name
/// style per crew is not enough: every conversation is named `<role>-<uuid>` unless wooloo knows it
/// started it, and a new one gets the readable name only while the crew holds no conversation the
/// helper started (`CrewPlanner.readableNames`).
///
/// The conversations wooloo started are kept in `wooloo-crew-names.json` in the repository's common
/// Git directory, beside the helper's sessions file, which keeps its own format. The file is written
/// under the sessions lock, and **a file that cannot be read counts as absent**: every conversation
/// is then named in the helper's way, which never breaks an old prompt.
enum CrewConversationNames {
    static let file = "wooloo-crew-names.json"
    static let format: UInt64 = 1
    /// A larger file is not ours (or is broken): it is ignored.
    static let maxFile = 256 * 1024
    /// The newest conversations kept: an older one is named in the helper's way when resumed.
    static let keep = 512

    /// The name `claude` is given for `conversation` of `role`.
    static func name(role: String, conversation: String, readable: Bool) -> String {
        readable ? role : "\(role)-\(conversation)"
    }

    // MARK: Reading

    /// The conversations that wooloo started, of the project at `root`.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(root: String, host: CrewBoardHost) -> Set<String> {
        guard let common = try? host.git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) else { return [] }
        return Set(read(path: CrewBoardPath.join(common, file)))
    }

    /// Empty when the file is missing, a link, not a regular file, too large or not what `encode`
    /// writes.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(path: String) -> [String] {
        var status = stat()
        guard lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG, Int(status.st_size) <= maxFile,
              let data = FileManager.default.contents(atPath: path) else { return [] }
        return decode(Array(data))
    }

    /// The conversations of a file, in the order written; none for a file that is not exactly the
    /// format, so that half of one is never believed.
    static func decode(_ bytes: [UInt8]) -> [String] {
        guard let value = try? CrewJSON.parse(bytes), case .object(let object) = value,
              case .number(.unsigned(format))? = object["version"], case .array(let items)? = object["native"] else { return [] }
        var conversations: [String] = []
        for item in items {
            guard case .string(let id) = item, CrewPlanSessions.validSession(id) else { return [] }
            conversations.append(id)
        }
        return conversations
    }

    static func encode(_ conversations: [String]) -> String {
        let items = conversations.map { "    \(CrewJSON.string($0).compact)" }.joined(separator: ",\n")
        return "{\n  \"version\": \(format),\n  \"native\": [" + (items.isEmpty ? "]\n}\n" : "\n\(items)\n  ]\n}\n")
    }

    // MARK: Writing

    /// Notes that wooloo started `conversation`, before the line that starts it is typed: a crash
    /// in between leaves a conversation that is named in the helper's way, not one that is lost.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func mark(commonDirectory: String, conversation: String, isCancelled: () -> Bool = { false }) throws {
        guard CrewPlanSessions.validSession(conversation) else {
            throw CrewPlanSessions.WriteFailure(message: "not a conversation to note: \(conversation)")
        }
        let path = CrewBoardPath.join(commonDirectory, file)
        try CrewPlanSessions.locked(commonDirectory: commonDirectory, isCancelled: isCancelled) {
            var known = read(path: path)
            guard !known.contains(conversation) else { return }
            known.append(conversation)
            if known.count > keep { known.removeFirst(known.count - keep) }
            try CrewPlanSessions.replace(path, with: encode(known))
        }
    }
}
