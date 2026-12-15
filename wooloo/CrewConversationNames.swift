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
///
/// The same file keeps the digest of the prompt each of those conversations was started with
/// (`prompts`, oldest first). Claude records a conversation's system prompt and reuses it when the
/// conversation is resumed, so a role whose prompt was edited since keeps the old one until it gets a
/// new conversation; the plan compares the digests to say so. A conversation without a digest (one the
/// helper started, or one from before this was kept) is never compared.
enum CrewConversationNames {
    static let file = "wooloo-crew-names.json"
    static let format: UInt64 = 1
    /// A larger file is not ours (or is broken): it is ignored.
    static let maxFile = 256 * 1024
    /// The newest conversations kept: an older one is named in the helper's way when resumed.
    static let keep = 512

    /// One conversation's prompt, as `promptDigest` says it was when the conversation started.
    struct Prompt: Equatable, Sendable {
        let conversation: String
        let digest: String
    }

    /// What the file holds.
    struct Contents: Equatable, Sendable {
        var native: [String] = []
        var prompts: [Prompt] = []
    }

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

    /// The digest of the prompt each conversation of the project at `root` was started with.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func promptDigests(root: String, host: CrewBoardHost) -> [String: String] {
        guard let common = try? host.git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) else { return [:] }
        return Dictionary(contents(path: CrewBoardPath.join(common, file)).prompts.map { ($0.conversation, $0.digest) },
                          uniquingKeysWith: { _, last in last })
    }

    /// Empty when the file is missing, a link, not a regular file, too large or not what `encode`
    /// writes.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(path: String) -> [String] { contents(path: path).native }

    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func contents(path: String) -> Contents {
        var status = stat()
        guard lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG, Int(status.st_size) <= maxFile,
              let data = FileManager.default.contents(atPath: path) else { return Contents() }
        return decodeContents(Array(data))
    }

    /// The conversations of a file, in the order written; none for a file that is not exactly the
    /// format, so that half of one is never believed.
    static func decode(_ bytes: [UInt8]) -> [String] { decodeContents(bytes).native }

    /// The whole file. The conversations must be exactly the format; the prompts are an addition that a
    /// file without them, or with some that are not what `encode` writes, simply does not have.
    static func decodeContents(_ bytes: [UInt8]) -> Contents {
        guard let value = try? CrewJSON.parse(bytes), case .object(let object) = value,
              case .number(.unsigned(format))? = object["version"], case .array(let items)? = object["native"] else { return Contents() }
        var contents = Contents()
        for item in items {
            guard case .string(let id) = item, CrewPlanSessions.validSession(id) else { return Contents() }
            contents.native.append(id)
        }
        if case .array(let prompts)? = object["prompts"] {
            var found: [Prompt] = []
            for item in prompts {
                guard case .object(let entry) = item, case .string(let conversation)? = entry["conversation"],
                      case .string(let digest)? = entry["digest"], CrewPlanSessions.validSession(conversation),
                      validDigest(digest) else { found = []; break }
                found.append(Prompt(conversation: conversation, digest: digest))
            }
            contents.prompts = found
        }
        return contents
    }

    static func encode(_ conversations: [String]) -> String { encode(Contents(native: conversations)) }

    static func encode(_ contents: Contents) -> String {
        let items = contents.native.map { "    \(CrewJSON.string($0).compact)" }.joined(separator: ",\n")
        var text = "{\n  \"version\": \(format),\n  \"native\": [" + (items.isEmpty ? "]" : "\n\(items)\n  ]")
        if !contents.prompts.isEmpty {
            let entries = contents.prompts.map {
                "    {\"conversation\": \(CrewJSON.string($0.conversation).compact), \"digest\": \(CrewJSON.string($0.digest).compact)}"
            }.joined(separator: ",\n")
            text += ",\n  \"prompts\": [\n\(entries)\n  ]"
        }
        return text + "\n}\n"
    }

    // MARK: The prompt of a conversation

    /// What the prompt of `role` says, apart from where wooloo is installed and who else is in the
    /// crew: the role's text and the crew's common text, as written in the manifest.
    static func promptDigest(_ manifest: CrewManifest, role: CrewManifest.Role) -> String {
        CrewRoot.shortKey("role\n\(role.prompt)\ncommon\n\(manifest.commonPrompt ?? "")")
    }

    static func validDigest(_ text: String) -> Bool {
        text.utf8.count == 16 && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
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
            var held = contents(path: path)
            guard !held.native.contains(conversation) else { return }
            held.native.append(conversation)
            if held.native.count > keep { held.native.removeFirst(held.native.count - keep) }
            try CrewPlanSessions.replace(path, with: encode(held))
        }
    }

    /// Notes the digest of the prompt `conversation` is started with, replacing one it had: a conversation
    /// that is started again under its id (it held nothing to resume) has the prompt of now.
    @available(*, noasync, message: "Blocks its thread: call it inside BlockingWork")
    static func recordPrompt(commonDirectory: String, conversation: String, digest: String,
                             isCancelled: () -> Bool = { false }) throws {
        guard CrewPlanSessions.validSession(conversation), validDigest(digest) else {
            throw CrewPlanSessions.WriteFailure(message: "not a prompt to note: \(conversation)")
        }
        let path = CrewBoardPath.join(commonDirectory, file)
        try CrewPlanSessions.locked(commonDirectory: commonDirectory, isCancelled: isCancelled) {
            var held = contents(path: path)
            let entry = Prompt(conversation: conversation, digest: digest)
            guard held.prompts.last != entry else { return }
            held.prompts.removeAll { $0.conversation == conversation }
            held.prompts.append(entry)
            if held.prompts.count > keep { held.prompts.removeFirst(held.prompts.count - keep) }
            try CrewPlanSessions.replace(path, with: encode(held))
        }
    }
}
