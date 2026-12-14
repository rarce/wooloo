import XCTest
@testable import wooloo

/// The files a plan reads (`CrewPlanSessions`, `CrewPlanInputs`) against real directories and
/// Git repositories under the temporary directory, plus herdr-crew 0.17.0's `sessions.rs` cases.
final class CrewPlanInputsTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    private func makeDirectory() throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-inputs-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return try XCTUnwrap(realpath(url.path, nil).map { String(cString: $0) })
    }

    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    // MARK: sessions.rs

    func testSessionNamesAndIdsAreOnlyWhatIsSafeToTypeAfterAnOption() {
        for good in ["a", "abc-123_X", String(repeating: "a", count: 128), "11111111-1111-4111-8111-111111111111"] {
            XCTAssertTrue(CrewPlanSessions.validSession(good), good)
        }
        for bad in ["", "-a", "a b", "a;b", "a'b", "é", "a/b", "a\n", String(repeating: "a", count: 129)] {
            XCTAssertFalse(CrewPlanSessions.validSession(bad), bad)
        }
        XCTAssertTrue(CrewPlanSessions.validName(String(repeating: "a", count: 64)))
        XCTAssertFalse(CrewPlanSessions.validName(String(repeating: "a", count: 65)))
    }

    func testRecordsAreReadAsSessionsRsReadsThem() {
        func read(_ text: String) -> [String: CrewPlanSessions.Record] { CrewPlanSessions.decode(bytes(text)) }
        let lead = CrewPlanSessions.Record(agent: "claude", session: "s-1")
        XCTAssertEqual(read(#"{"version":1,"sessions":{"fx-lead":{"agent":"claude","session":"s-1"}}}"#), ["fx-lead": lead])
        XCTAssertEqual(read(#"{"version":1,"sessions":{"fx-lead":{"agent":"claude","session":"s-1","extra":[1]}},"more":true}"#),
                       ["fx-lead": lead], "Unknown fields are ignored")
        XCTAssertEqual(read(#"{"version":1}"#), [:], "No sessions is no records")
        XCTAssertEqual(read(#"{"sessions":{}}"#), [:], "A file without a version is not ours")
        XCTAssertEqual(read(#"{"version":2,"sessions":{"a":{"agent":"claude","session":"s"}}}"#), [:])
        XCTAssertEqual(read(#"{"version":1.0,"sessions":{"a":{"agent":"claude","session":"s"}}}"#), [:])
        XCTAssertEqual(read(#"{"version":"1"}"#), [:])
        XCTAssertEqual(read("not json"), [:])
        XCTAssertEqual(read(""), [:])
        XCTAssertEqual(read("[]"), [:])
        XCTAssertEqual(read("null"), [:])
        // A record that is not one fails the whole file, as the typed read does.
        XCTAssertEqual(read(#"{"version":1,"sessions":{"a":{"agent":"claude"},"b":{"agent":"claude","session":"s"}}}"#), [:])
        XCTAssertEqual(read(#"{"version":1,"sessions":{"a":{"agent":null,"session":"s"}}}"#), [:])
        XCTAssertEqual(read(#"{"version":1,"sessions":null}"#), [:])
        XCTAssertEqual(read(#"{"version":1,"sessions":[]}"#), [:])
        // A record that reads but is not safe is dropped, the rest kept.
        XCTAssertEqual(
            read(#"{"version":1,"sessions":{"a":{"agent":"gemini","session":"s"},"b b":{"agent":"claude","session":"s"},"-c":{"agent":"claude","session":"s"},"d":{"agent":"pi","session":"x y"},"e":{"agent":"agy","session":"conv_1"}}}"#),
            ["e": .init(agent: "agy", session: "conv_1")])
        // The same shapes as sequences, as a derived Deserialize accepts them.
        XCTAssertEqual(read(#"[1,{"fx-lead":["claude","s-1"]}]"#), ["fx-lead": lead])
        XCTAssertEqual(read(#"[1]"#), [:])
        XCTAssertEqual(read(#"[1,{},3]"#), [:])
        XCTAssertEqual(read(#"[2,{"fx-lead":["claude","s-1"]}]"#), [:])
        XCTAssertEqual(read(#"[1,{"fx-lead":["claude"]}]"#), [:])
        // A repeated key keeps its last value.
        XCTAssertEqual(read(#"{"version":1,"sessions":{"a":{"agent":"claude","session":"one"},"a":{"agent":"codex","session":"two"}}}"#),
                       ["a": .init(agent: "codex", session: "two")])
    }

    func testOnlyAKnownAgentIsPlannedWithItsKind() {
        let recorded = CrewPlanSessions.recorded(["a": .init(agent: "claude", session: "s"), "b": .init(agent: "codex", session: "t"),
                                                  "c": .init(agent: "gemini", session: "u")])
        XCTAssertEqual(recorded, ["a": .init(kind: .claude, session: "s"), "b": .init(kind: .codex, session: "t")])
    }

    func testTheRecordFileMustBeASmallRegularFile() throws {
        let directory = try makeDirectory()
        let file = directory + "/" + CrewPlanSessions.file
        let valid = #"{"version":1,"sessions":{"a":{"agent":"claude","session":"s"}}}"#
        XCTAssertEqual(CrewPlanSessions.read(path: file), [:], "Missing")
        try valid.write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(CrewPlanSessions.read(path: file), ["a": .init(agent: "claude", session: "s")])
        // A link is not followed.
        let link = directory + "/link.json"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: file)
        XCTAssertEqual(CrewPlanSessions.read(path: link), [:])
        // Not a file.
        let folder = directory + "/folder.json"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        XCTAssertEqual(CrewPlanSessions.read(path: folder), [:])
        // The largest file that is read, and one byte more.
        let padding = String(repeating: " ", count: CrewPlanSessions.maxFile - valid.utf8.count)
        try (valid + padding).write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(CrewPlanSessions.read(path: file).count, 1)
        try (valid + padding + " ").write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(CrewPlanSessions.read(path: file), [:])
    }

    // MARK: A real repository

    private func host() -> CrewBoardHost {
        CrewBoardHost(
            validate: { root, relative, kind in
                switch CrewManifest.validatePath(root: root, relative: relative, kind: kind == .file ? .file : .directory) {
                case .success(let path): .success(path)
                case .failure(let problem): .failure(CrewBoardReader.Failure(problem.message))
                }
            },
            git: { directory, arguments in try Self.git(directory, arguments) },
            parseManifest: { _, _ in .failure(CrewBoardReader.Failure("unused")) })
    }

    @discardableResult
    private static func git(_ directory: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", directory] + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"] { environment[key] = nil }
        process.environment = environment
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let problem = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw CrewBoardReader.Failure("git \(arguments.joined(separator: " ")) failed: \(String(decoding: problem, as: UTF8.self))")
        }
        return text.hasSuffix("\n") ? String(text.dropLast()) : text
    }

    private func repository() throws -> String {
        let root = try makeDirectory() + "/repo"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        try Self.git(root, ["init", "-q", "-b", "main"])
        try Self.git(root, ["config", "user.email", "t@example.com"])
        try Self.git(root, ["config", "user.name", "T"])
        try Self.git(root, ["commit", "-q", "--allow-empty", "-m", "first"])
        return try XCTUnwrap(realpath(root, nil).map { String(cString: $0) })
    }

    private func manifestText() -> String {
        """
        version = 1

        [workspace]
        label = "wt"

        [board]
        tab = "wt-status"
        writer = "wt-lead"

        [worktrees]
        dir = ".worktrees"
        base = "origin/main"

        [[roles]]
        name = "wt-lead"
        prompt = "Lead {{NAME}}."

        [[roles]]
        name = "wt-dev"
        prompt = "Dev {{NAME}} in its worktree."
        worktree = true
        """
    }

    private func manifest(root: String) throws -> CrewManifest {
        let text = manifestText()
        switch CrewManifest.parse(text: text, root: root) {
        case .success(let manifest): return manifest
        case .failure(let errors): throw CrewJSONError(message: "the manifest of this test is refused: \(errors)")
        }
    }

    func testAProjectWithNothingYetHasAnEmptyEnvironment() throws {
        let root = try repository()
        let environment = try CrewPlanInputs.environment(for: try manifest(root: root), host: host(), place: "space-1")
        XCTAssertEqual(environment.worktrees, [])
        XCTAssertFalse(environment.statusExists)
        XCTAssertNil(environment.currentSchema)
        XCTAssertFalse(environment.skillInstalled)
        XCTAssertEqual(environment.recorded, [:])
        XCTAssertEqual(environment.place, "space-1")
        XCTAssertFalse(environment.fresh)
        XCTAssertTrue(environment.resume)
    }

    func testTheBoardTheSchemaTheSkillAndTheRecordedSessionsAreRead() throws {
        let root = try repository()
        let manifest = try manifest(root: root)
        try FileManager.default.createDirectory(atPath: root + "/.herdr", withIntermediateDirectories: true)
        try "board".write(toFile: root + "/" + manifest.board.file, atomically: true, encoding: .utf8)
        try "{}".write(toFile: root + "/.herdr/status.schema.json", atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: root + "/.claude/skills/wooloo-crew", withIntermediateDirectories: true)
        try "skill".write(toFile: root + "/" + CrewPlanInputs.skillPath, atomically: true, encoding: .utf8)
        let common = try Self.git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
        try #"{"version":1,"sessions":{"wt-dev":{"agent":"claude","session":"abc"},"gone role":{"agent":"claude","session":"x"}}}"#
            .write(toFile: common + "/" + CrewPlanSessions.file, atomically: true, encoding: .utf8)
        let environment = try CrewPlanInputs.environment(for: manifest, host: host())
        XCTAssertTrue(environment.statusExists)
        XCTAssertEqual(environment.currentSchema, "{}")
        XCTAssertTrue(environment.skillInstalled)
        XCTAssertEqual(environment.recorded, ["wt-dev": .init(kind: .claude, session: "abc")])
    }

    func testASkillThatIsALinkIsNotInstalled() throws {
        let root = try repository()
        try FileManager.default.createDirectory(atPath: root + "/.claude/skills/wooloo-crew", withIntermediateDirectories: true)
        try "skill".write(toFile: root + "/elsewhere.md", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: root + "/" + CrewPlanInputs.skillPath, withDestinationPath: root + "/elsewhere.md")
        XCTAssertFalse(CrewPlanInputs.skillInstalled(root: root, host: host()))
    }

    func testARoleWorktreeThatExistsIsFoundAndOneThatIsNotAWorktreeRefusesThePlan() throws {
        let root = try repository()
        let manifest = try manifest(root: root)
        let host = host()
        try FileManager.default.createDirectory(atPath: root + "/.worktrees", withIntermediateDirectories: true)
        XCTAssertEqual(try CrewPlanInputs.existingWorktrees(manifest, host: host), [])
        // A directory of a role that is not a worktree.
        try FileManager.default.createDirectory(atPath: root + "/.worktrees/wt-dev", withIntermediateDirectories: true)
        XCTAssertThrowsError(try CrewPlanInputs.existingWorktrees(manifest, host: host)) { error in
            XCTAssertTrue("\(error)".contains("is not a registered worktree"), "\(error)")
        }
        try FileManager.default.removeItem(atPath: root + "/.worktrees/wt-dev")
        // A directory no role names is left alone.
        try FileManager.default.createDirectory(atPath: root + "/.worktrees/other", withIntermediateDirectories: true)
        XCTAssertEqual(try CrewPlanInputs.existingWorktrees(manifest, host: host), [])
        // A worktree of the role.
        try Self.git(root, ["worktree", "add", "-q", "--detach", root + "/.worktrees/wt-dev", "HEAD"])
        XCTAssertEqual(try CrewPlanInputs.existingWorktrees(manifest, host: host), ["wt-dev"])
        let planned = try CrewPlanInputs.environment(for: manifest, host: host)
        XCTAssertEqual(planned.worktrees, ["wt-dev"])
    }

    func testAStaleRegistrationOfAMissingWorktreeRefusesThePlan() throws {
        let root = try repository()
        let manifest = try manifest(root: root)
        try FileManager.default.createDirectory(atPath: root + "/.worktrees", withIntermediateDirectories: true)
        try Self.git(root, ["worktree", "add", "-q", "--detach", root + "/.worktrees/wt-dev", "HEAD"])
        try FileManager.default.removeItem(atPath: root + "/.worktrees/wt-dev")
        XCTAssertThrowsError(try CrewPlanInputs.existingWorktrees(manifest, host: host()))
    }

    func testAWorktreeOfAnotherRepositoryIsNotTheRolesOwn() throws {
        let root = try repository()
        let other = try repository()
        let manifest = try manifest(root: root)
        try FileManager.default.createDirectory(atPath: root + "/.worktrees", withIntermediateDirectories: true)
        try Self.git(other, ["worktree", "add", "-q", "--detach", root + "/.worktrees/wt-dev", "HEAD"])
        XCTAssertThrowsError(try CrewPlanInputs.existingWorktrees(manifest, host: host()))
    }

    func testAnUnsupportedManifestIsRefusedBeforeItsWorktreesAreLookedAt() throws {
        let root = try repository()
        try FileManager.default.createDirectory(atPath: root + "/.herdr", withIntermediateDirectories: true)
        // A directory of a role that is not a worktree: the plan of a supported manifest refuses it.
        try FileManager.default.createDirectory(atPath: root + "/.worktrees/wt-dev", withIntermediateDirectories: true)
        let supported = manifestText()
        try supported.write(toFile: root + "/.herdr/crew.toml", atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CrewPlanner.previewBlocking(root: root, terminals: [], appSpace: "space-1", fresh: false, host: host())) { error in
            XCTAssertTrue("\(error)".contains("is not a registered worktree"), "\(error)")
        }
        let unsupported = supported.replacingOccurrences(of: "worktree = true", with: "worktree = true\nkind = \"codex\"")
        try unsupported.write(toFile: root + "/.herdr/crew.toml", atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CrewPlanner.previewBlocking(root: root, terminals: [], appSpace: "space-1", fresh: false, host: host())) { error in
            XCTAssertEqual((error as? CrewPlanner.Failure)?.description, CrewPlanner.unsupported)
        }
    }
}
