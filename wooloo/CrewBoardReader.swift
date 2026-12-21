import Foundation

/// What the board reader needs of a parsed manifest.
protocol CrewBoardManifest: CrewBoardPolicy {
    var boardFile: String { get }
    var usesWikiMemory: Bool { get }
}

/// The reader's view of the machine, so that tests can run it anywhere: the app uses
/// `CrewManifest`'s own parsing and path checks and the shared Git runner.
struct CrewBoardHost: Sendable {
    enum PathKind: Sendable { case file, directory }

    /// `files::validate`: the canonical path of `relative` below `root`, or why it is refused.
    var validate: @Sendable (_ root: String, _ relative: String, _ kind: PathKind) -> Result<String, CrewBoardReader.Failure>
    /// Runs `git -C directory <arguments>` and returns its output without the final newline.
    var git: @Sendable (_ directory: String, _ arguments: [String]) throws -> String
    /// `Config::parse` of the manifest text, with all its errors joined as the helper prints them.
    var parseManifest: @Sendable (_ text: String, _ root: String) -> Result<any CrewBoardManifest, CrewBoardReader.Failure>
    var environment: CrewBoardMemory.Environment
    var timeZone: TimeZone
    /// Whether the `claude` that starts the roles offers `auto`; unknown unless the host looks at it.
    var autoMode: @Sendable () -> CrewClaudeOptions.AutoMode

    init(
        validate: @escaping @Sendable (String, String, PathKind) -> Result<String, CrewBoardReader.Failure>,
        git: @escaping @Sendable (String, [String]) throws -> String,
        parseManifest: @escaping @Sendable (String, String) -> Result<any CrewBoardManifest, CrewBoardReader.Failure>,
        environment: CrewBoardMemory.Environment = .process,
        timeZone: TimeZone = .current,
        autoMode: @escaping @Sendable () -> CrewClaudeOptions.AutoMode = { .unknown }
    ) {
        self.validate = validate
        self.git = git
        self.parseManifest = parseManifest
        self.environment = environment
        self.timeZone = timeZone
        self.autoMode = autoMode
    }
}

/// herdr-crew's `board` operation, natively: what the Crew board shows for a checkout, as the
/// JSON object the helper answers with (`wooloo.rs`' `read_board`), so the same model decodes it.
enum CrewBoardReader {
    struct Failure: Error, Equatable, Sendable {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static let maxBoardBytes = 4 * 1024 * 1024

    /// The board of `root`, the main checkout. Blocks on files and Git: call it off the main thread.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func read(root: String, host: CrewBoardHost) -> CrewJSON {
        do { return try readBoard(root: root, host: host) } catch let failure as Failure {
            return object([("state", .string("invalid")), ("error", .string(failure.message))])
        } catch let failure as CrewBoardMemory.Failure {
            return object([("state", .string("invalid")), ("error", .string(failure.message))])
        } catch {
            return object([("state", .string("invalid")), ("error", .string("\(error)"))])
        }
    }

    private static func readBoard(root: String, host: CrewBoardHost) throws -> CrewJSON {
        // `edit::source`: the manifest, or nothing when there is none.
        let manifestPath: String
        switch host.validate(root, ".herdr/crew.toml", .file) {
        case .success(let path): manifestPath = path
        case .failure(let failure): throw failure
        }
        let manifestBytes: [UInt8]
        switch CrewBoardFile.contents(of: manifestPath, limit: nil) {
        case .success(let bytes): manifestBytes = bytes
        case .failure(let failure) where failure.isNotFound: return object([("state", .string("noManifest"))])
        case .failure(let failure): throw Failure(failure.text)
        }
        guard CrewJSON.isValidUTF8(manifestBytes) else { throw Failure("stream did not contain valid UTF-8") }
        let manifest: any CrewBoardManifest
        switch host.parseManifest(String(decoding: manifestBytes, as: UTF8.self), root) {
        case .success(let parsed): manifest = parsed
        case .failure(let failure): throw failure
        }

        let wiki = manifest.usesWikiMemory
        let directory = wiki
            ? try CrewBoardMemory.directory(root: root, environment: host.environment, git: host.git)
            : root
        let relative = wiki ? "now.md" : manifest.boardFile
        let configured = CrewBoardPath.join(directory, relative)
        if wiki, !exists(directory) {
            // First up pins the wiki in Git. Watch that file while its data directory is absent.
            let common = try host.git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
            return object([
                ("state", .string("wiki")), ("path", .string(configured)),
                ("watchPath", .string(CrewBoardPath.join(common, CrewBoardMemory.pinFile))),
            ])
        }

        let path: String
        switch host.validate(directory, relative, .file) {
        case .success(let validated): path = validated
        case .failure(let failure):
            // Observe the rejected entry from a safe parent. Never follow it to install a watcher.
            var entry = CrewBoardPath.components(relative)
            while !entry.isEmpty {
                let parent = entry.dropLast()
                if parent.isEmpty || isValid(host.validate(directory, parent.joined(separator: "/"), .directory)) {
                    return object([
                        ("state", .string("invalid")), ("path", .string(configured)),
                        ("watchPath", .string(CrewBoardPath.join(directory, entry.joined(separator: "/")))),
                        ("error", .string(failure.message)),
                    ])
                }
                entry.removeLast()
            }
            throw failure
        }

        var board = CrewJSON.Object()
        board.insert("path", .string(path))
        board.insert("writer", .string(manifest.boardWriter))
        let bytes: [UInt8]
        switch CrewBoardFile.contents(of: path, limit: maxBoardBytes) {
        case .success(let data): bytes = data
        case .failure(let failure):
            board.insert("state", .string(failure.isNotFound ? "missing" : "invalid"))
            board.insert("error", .string(failure.text))
            return .object(board)
        }

        var log: [UInt8]?
        if wiki {
            let logPath: String
            switch host.validate(directory, "log.md", .file) {
            case .success(let validated): logPath = validated
            case .failure(let failure): throw failure
            }
            switch CrewBoardFile.contents(of: logPath, limit: maxBoardBytes) {
            case .success(let data): log = data
            case .failure(let failure) where failure.isNotFound: log = nil
            case .failure(let failure): throw Failure(failure.text)
            }
            board.insert("activityPath", .string(logPath))
        }
        do {
            let status = wiki
                ? try CrewBoardStatus.loadMarkdown(now: bytes, log: log, policy: manifest, timeZone: host.timeZone)
                : try CrewBoardStatus.load(bytes, policy: manifest)
            board.insert("state", .string("ready"))
            board.insert("content", content(status))
        } catch let reason as CrewBoardStatus.Unavailable {
            board.insert("state", .string("invalid"))
            board.insert("error", .string(reason.message))
        }
        return .object(board)
    }

    private static func isValid(_ result: Result<String, Failure>) -> Bool {
        if case .success = result { return true }
        return false
    }

    private static func exists(_ path: String) -> Bool {
        var status = stat()
        return stat(path, &status) == 0
    }

    private static func content(_ status: CrewBoardStatus.Status) -> CrewJSON {
        func strings(_ values: [String]) -> CrewJSON { .array(values.map { .string($0) }) }
        return object([
            ("updatedAt", .string(status.updatedAt.description)),
            ("sessions", .array(status.sessions.map { session in
                object([
                    ("role", .string(session.role)), ("state", .string(session.state.rawValue)), ("now", .string(session.now)),
                    ("next", strings(session.next)), ("note", session.note.map { .string($0) } ?? .null),
                    ("updatedAt", session.updatedAt.map { .string($0.description) } ?? .null),
                ])
            })),
            ("owner", object([
                ("urgent", strings(status.owner.urgent)), ("beforeMain", strings(status.owner.beforeMain)),
                ("optional", strings(status.owner.optional)),
            ])),
            ("recent", .array(status.recent.map { object([("at", .string($0.at.description)), ("text", .string($0.text))]) })),
        ])
    }

    private static func object(_ entries: [(String, CrewJSON)]) -> CrewJSON {
        var object = CrewJSON.Object()
        for (key, value) in entries { object.insert(key, value) }
        return .object(object)
    }
}
