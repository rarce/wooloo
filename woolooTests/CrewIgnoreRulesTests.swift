import XCTest
@testable import wooloo

/// The `.gitignore` rules setup adds, held to what the pinned helper appended in
/// woolooTests/Fixtures/CrewInit/init-*, with real Git deciding in a disposable repository.
final class CrewIgnoreRulesTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: String { sandbox.path("repo") }

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        try sandbox.sh("git init -q -b main repo")
    }

    override func tearDown() { sandbox.tearDown() }

    /// Git as the live host runs it: `check-ignore` may exit 1.
    static func git(at repo: String) -> CrewIgnoreGit {
        @Sendable func run(_ arguments: [String], input: Data?, accepting: Set<Int32>) throws -> Data {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git", "-C", repo] + arguments
            var environment = ProcessInfo.processInfo.environment
            environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
            environment["GIT_CONFIG_NOSYSTEM"] = "1"
            process.environment = environment
            let output = Pipe(), errors = Pipe(), source = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = source
            try process.run()
            if let input { try source.fileHandleForWriting.write(contentsOf: input) }
            try source.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard accepting.contains(process.terminationStatus) else {
                throw WorkspaceFileError.message(String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
            }
            return data
        }
        return CrewIgnoreGit(
            checkIgnore: { try run(["check-ignore", "--no-index", "--verbose", "--non-matching", "--stdin", "-z"], input: $0, accepting: [0, 1]) },
            listFiles: { try run(["ls-files", "-z", "--"] + $0, input: nil, accepting: [0]) })
    }

    /// Plain Git commands in `repo`, for the base: their output without the final newline.
    static func plainGit(at repo: String) -> CrewWorktreeBase.Git {
        { arguments in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git", "-C", repo] + arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw WorkspaceFileError.message("git \(arguments) failed") }
            let text = String(decoding: data, as: UTF8.self)
            return text.hasSuffix("\n") ? String(text.dropLast()) : text
        }
    }

    private func write(_ text: String, to path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    // MARK: The helper's answers

    func testEveryRecordedGitignoreComesOutAsTheHelperWroteIt() throws {
        var checked = 0
        for record in try CrewInitManifestTests.recorded() where record.exit == 0 {
            let manifest = try XCTUnwrap(record.manifest)
            let hasBase = manifest.contains("[worktrees]")
            try? FileManager.default.removeItem(atPath: repo + "/.gitignore")
            if let before = record.before { try write(before, to: repo + "/.gitignore") }
            if record.name == "init-gitignore-info-exclude" {
                try write("/.herdr/\n/.worktrees/\n", to: repo + "/.git/info/exclude")
            }
            let check = CrewIgnoreRules.check(contents: record.before ?? "", worktrees: hasBase,
                                              ignore: !record.args.contains("--no-ignore"), git: Self.git(at: repo))
            XCTAssertEqual((record.before ?? "") + check.addition, record.after ?? "", record.name)
            XCTAssertEqual(check.addition.isEmpty, (record.before ?? "") == (record.after ?? ""), record.name)
            let warning = record.stdout.split(separator: "\n").first { $0.hasPrefix("Warning:") && $0.contains("ignores .herdr/crew.toml") }.map(String.init)
            // The helper words its warning for `herdr-crew config`; ours is the same sentence.
            XCTAssertEqual(check.warning, warning, record.name)
            checked += 1
            try? FileManager.default.removeItem(atPath: repo + "/.git/info/exclude")
        }
        XCTAssertGreaterThanOrEqual(checked, 20)
    }

    func testWithoutAnAnswerFromGitOnlyExactLinesCount() {
        let all = CrewIgnoreRules.generated.map(\.rule) + [CrewIgnoreRules.worktrees.rule]
        XCTAssertEqual(CrewIgnoreRules.check(contents: all.joined(separator: "\n") + "\n", worktrees: true, ignore: true, git: nil).addition, "")
        let partial = CrewIgnoreRules.check(contents: "/.herdr/status.json\n.worktrees\n", worktrees: true, ignore: true, git: nil)
        XCTAssertFalse(partial.addition.contains("/.herdr/status.json\n"), "an exact line counts")
        XCTAssertFalse(partial.addition.contains("/.worktrees/"), "a rule without its slashes counts")
        XCTAssertTrue(partial.addition.contains("/.herdr/prompts/"))
        XCTAssertNil(partial.warning, "no warning without Git")
        // A directory covers nothing without Git's word for it.
        XCTAssertTrue(CrewIgnoreRules.check(contents: ".herdr/\n", worktrees: false, ignore: true, git: nil).addition.contains("/.herdr/status.json"))
    }

    func testGitThatFailsIsTheSameAsNoGit() {
        let failing = CrewIgnoreGit(checkIgnore: { _ in throw WorkspaceFileError.message("no git") }, listFiles: { _ in Data() })
        XCTAssertEqual(CrewIgnoreRules.check(contents: "x\n", worktrees: true, ignore: true, git: failing),
                       CrewIgnoreRules.check(contents: "x\n", worktrees: true, ignore: true, git: nil))
    }

    func testTheUsersLinesAreNeverChanged() throws {
        let own = "# mine\nnode_modules/\n\n*.log\n"
        try write(own, to: repo + "/.gitignore")
        let check = CrewIgnoreRules.check(contents: own, worktrees: true, ignore: true, git: Self.git(at: repo))
        XCTAssertEqual(own + check.addition, own + "\n# Generated crew files\n" + (CrewIgnoreRules.generated.map(\.rule) + ["/.worktrees/"]).joined(separator: "\n") + "\n")
        XCTAssertTrue(check.addition.hasPrefix("\n# Generated"))
    }

    func testNothingIsDuplicated() throws {
        let first = CrewIgnoreRules.check(contents: "", worktrees: true, ignore: true, git: Self.git(at: repo))
        try write(first.addition, to: repo + "/.gitignore")
        let again = CrewIgnoreRules.check(contents: first.addition, worktrees: true, ignore: true, git: Self.git(at: repo))
        XCTAssertEqual(again.addition, "")
    }

    func testAFileWithoutATrailingNewlineGetsOneFirst() {
        let check = CrewIgnoreRules.check(contents: "build", worktrees: false, ignore: true, git: nil)
        XCTAssertTrue(check.addition.hasPrefix("\n\n# Generated crew files\n"))
    }

    func testNotAskedToIgnoreAddsNothingButStillWarns() throws {
        try write("/*\n", to: repo + "/.gitignore")
        let check = CrewIgnoreRules.check(contents: "", worktrees: true, ignore: false, git: Self.git(at: repo))
        XCTAssertEqual(check.addition, "")
        XCTAssertEqual(check.warning, "Warning: .gitignore:1 ignores .herdr/crew.toml with \"/*\". Git will not version the crew until that rule changes.")
    }

    // MARK: Parts

    func testSamePathIgnoresNegationAndSlashes() {
        XCTAssertTrue(CrewIgnoreRules.samePath("!.herdr/prompts", "/.herdr/prompts/"))
        XCTAssertTrue(CrewIgnoreRules.samePath("  /.worktrees/  ", "/.worktrees/"))
        XCTAssertFalse(CrewIgnoreRules.samePath(".herdr/", "/.herdr/prompts/"))
    }

    func testRulesFromTheRepositoryAreThoseOfItsGitignoreFiles() {
        func rule(_ source: String) -> CrewIgnoreRules.Rule { .init(source: source, line: "1", pattern: "x") }
        XCTAssertTrue(rule(".gitignore").inRepository)
        XCTAssertTrue(rule("sub/.gitignore").inRepository)
        XCTAssertFalse(rule("/home/me/.config/git/ignore").inRepository)
        XCTAssertFalse(rule(".git/info/exclude").inRepository)
        XCTAssertFalse(rule("../.gitignore").inRepository)
        XCTAssertFalse(rule("/abs/.gitignore").inRepository)
        XCTAssertFalse(CrewIgnoreRules.Rule(source: ".gitignore", line: "2", pattern: "!x").ignores)
    }

    func testAnswersAreReadFromGitsNulSeparatedOutput() throws {
        let output = Data(".gitignore\0\("1")\0/.herdr/\0.herdr/x\0\0\0\0src/a\0".utf8)
        let git = CrewIgnoreGit(checkIgnore: { _ in output }, listFiles: { _ in Data() })
        let answers = try CrewIgnoreRules.answer(git, paths: [".herdr/x", "src/a"])
        XCTAssertEqual(answers[0], CrewIgnoreRules.Rule(source: ".gitignore", line: "1", pattern: "/.herdr/"))
        XCTAssertNil(answers[1])
        XCTAssertThrowsError(try CrewIgnoreRules.answer(git, paths: ["other"]))
    }

    func testRulesInNestedFilesCountOnlyWhenTracked() throws {
        try write("/.herdr/\n/.worktrees/\n", to: repo + "/sub/.gitignore")
        let git = Self.git(at: repo)
        // Not tracked: other clones do not have it.
        let alone = try CrewIgnoreRules.answer(git, paths: ["sub/.herdr/status.json"])
        XCTAssertEqual(CrewIgnoreRules.shared(git, rules: alone), [false])
        try sandbox.sh("""
        cd repo
        git add sub/.gitignore
        git -c user.name=t -c user.email=t@example.invalid commit -q -m ignore
        """)
        XCTAssertEqual(CrewIgnoreRules.shared(git, rules: try CrewIgnoreRules.answer(git, paths: ["sub/.herdr/status.json"])), [true])
    }

    func testRustDebugQuoting() {
        XCTAssertEqual(CrewIgnoreRules.debug("a\"b\\c\n"), "\"a\\\"b\\\\c\\n\"")
    }
}
