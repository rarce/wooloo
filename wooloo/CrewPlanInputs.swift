import Foundation

/// What a plan needs from the project's files: the worktrees that exist, the board and its schema,
/// wooloo's skill and the recorded sessions. Read as herdr-crew reads them (`git::existing_worktrees`,
/// `main::env`), and kept apart from `CrewPlanner` so that the planner itself does no I/O.
enum CrewPlanInputs {
    static let skillPath = ".claude/skills/wooloo-crew/SKILL.md"

    /// The planner's environment for `manifest`; `place` is where its roles go. `fresh` asks for
    /// new conversations over the recorded ones, and `freshRoles` for those of some roles only.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func environment(for manifest: CrewManifest, host: CrewBoardHost, place: String = "",
                            fresh: Bool = false, freshRoles: Set<String> = []) throws -> CrewPlanner.Environment {
        var environment = CrewPlanner.Environment(place: place)
        environment.worktrees = try existingWorktrees(manifest, host: host)
        environment.fresh = fresh
        environment.freshRoles = freshRoles
        environment.statusExists = exists(CrewBoardPath.join(manifest.root, manifest.board.file))
        environment.currentSchema = readText(CrewBoardPath.join(manifest.root, CrewPlanner.schemaFile))
        environment.skillInstalled = skillInstalled(root: manifest.root, host: host)
        environment.claude = try CrewClaudeOptions.load(root: manifest.root, manifest: manifest, autoMode: host.autoMode())
        environment.recorded = CrewPlanSessions.recorded(CrewPlanSessions.read(root: manifest.root, host: host))
        environment.nativeConversations = CrewConversationNames.read(root: manifest.root, host: host)
        environment.promptDigests = CrewConversationNames.promptDigests(root: manifest.root, host: host)
        return environment
    }

    /// `Path::exists`: follows links.
    private static func exists(_ path: String) -> Bool {
        var status = stat()
        return stat(path, &status) == 0
    }

    /// `fs::read_to_string(path).ok()`.
    private static func readText(_ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return CrewJSON.isValidUTF8(Array(data)) ? String(decoding: data, as: UTF8.self) : nil
    }

    /// wooloo's skill is a regular file of the project (`skill::installed`).
    static func skillInstalled(root: String, host: CrewBoardHost) -> Bool {
        guard case .success(let path) = host.validate(root, skillPath, .file) else { return false }
        var status = stat()
        return stat(path, &status) == 0 && status.st_mode & S_IFMT == S_IFREG
    }

    // MARK: Worktrees

    struct Failure: LocalizedError, Equatable, Sendable, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
        var errorDescription: String? { description }
    }

    private static func canonical(_ path: String) -> String? {
        guard let pointer = realpath(path, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }

    /// The role directories that exist, each checked to be a worktree of this repository, without
    /// creating or fetching anything. A stale registration of a missing directory refuses the plan.
    @available(*, noasync, message: "Blocks its thread: call it inside WorkspaceFiles.blocking")
    static func existingWorktrees(_ manifest: CrewManifest, host: CrewBoardHost) throws -> Set<String> {
        guard let worktrees = manifest.worktrees else { return [] }
        let root = manifest.root
        let directory: String
        switch host.validate(root, worktrees.dir, .directory) {
        case .success(let path): directory = path
        case .failure(let failure): throw Failure(failure.message)
        }
        func wantsWorktree(_ name: String) -> Bool { manifest.sessionRole(name)?.worktree ?? false }
        func relative(_ name: String) -> String { CrewBoardPath.join(worktrees.dir, name) }
        // A missing directory can still have a stale Git registration. Reject it before creating a
        // workspace or asking Git to add the same path again.
        for registered in try registeredWorktrees(root, host: host) {
            let parent = (registered as NSString).deletingLastPathComponent
            let name = (registered as NSString).lastPathComponent
            if CrewBoardPath.same(parent, directory), wantsWorktree(name) {
                try validateWorktree(root, relative(name), host: host)
            }
        }
        var status = stat()
        if stat(directory, &status) != 0, errno == ENOENT { return [] }
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: directory)
        } catch {
            throw Failure("could not read \(directory): \(error.localizedDescription)")
        }
        var existing: Set<String> = []
        for name in entries.sorted() where wantsWorktree(name) {
            try validateWorktree(root, relative(name), host: host)
            existing.insert(name)
        }
        return existing
    }

    static func registeredWorktrees(_ root: String, host: CrewBoardHost) throws -> [String] {
        do {
            return try host.git(root, ["worktree", "list", "--porcelain", "-z"]).split(separator: "\0", omittingEmptySubsequences: false)
                .compactMap { $0.hasPrefix("worktree ") ? String($0.dropFirst("worktree ".count)) : nil }
        } catch let failure as CrewBoardReader.Failure {
            throw Failure(failure.message)
        }
    }

    /// An existing role directory must be an exact registered worktree of this repository, not
    /// merely a directory inside a checkout (`git::validate_worktree`).
    static func validateWorktree(_ root: String, _ relative: String, host: CrewBoardHost) throws {
        let path: String
        switch host.validate(root, relative, .directory) {
        case .success(let value): path = value
        case .failure(let failure): throw Failure(failure.message)
        }
        let fail = Failure("\(path) is not a registered worktree of this project")
        func git(_ directory: String, _ arguments: [String]) throws -> String {
            do { return try host.git(directory, arguments) } catch let failure as CrewBoardReader.Failure { throw Failure(failure.message) }
        }
        guard let resolved = canonical(path) else { throw fail }
        var marker = stat()
        guard lstat(path + "/.git", &marker) == 0, marker.st_mode & S_IFMT == S_IFREG else { throw fail }
        let registrations = try registeredWorktrees(root, host: host).filter { canonical($0) == resolved }.count
        let top = (try? git(path, ["rev-parse", "--show-toplevel"])).flatMap(canonical)
        func common(_ directory: String) throws -> String {
            guard let value = canonical(try git(directory, ["rev-parse", "--path-format=absolute", "--git-common-dir"])) else {
                throw Failure("could not resolve the Git directory of \(directory)")
            }
            return value
        }
        guard registrations == 1, top == resolved, try common(path) == common(root) else { throw fail }
        // A registered path alone does not prove private metadata ownership: a modified .git file can
        // point at the main checkout or a sibling's index while sharing the same common directory.
        // Its metadata must point back to this exact .git file (absolute or relative).
        let metadata = try git(path, ["rev-parse", "--path-format=absolute", "--git-dir"])
        guard let backlinkData = FileManager.default.contents(atPath: CrewBoardPath.join(metadata, "gitdir")),
              CrewJSON.isValidUTF8(Array(backlinkData)) else { throw fail }
        var backlink = String(decoding: backlinkData, as: UTF8.self)
        // Only a `\n`: a `\r\n` is one Character in Swift.
        if backlink.utf8.last == 0x0A { backlink.unicodeScalars.removeLast() }
        let target = backlink.hasPrefix("/") ? backlink : CrewBoardPath.join(metadata, backlink)
        guard let linked = canonical(target), let markerPath = canonical(path + "/.git"), linked == markerPath else { throw fail }
    }
}
