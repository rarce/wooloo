import XCTest
@testable import wooloo

/// `claude` as the native crew sees it, against fake `claude` scripts in a sandbox: missing, old, signed
/// out, lacking a flag, hanging and printing junk. No real Claude Code is run.
final class CrewClaudeAvailabilityTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Crew")

    private var sandbox: WorkspaceGitSandbox!
    private var bin: String { sandbox.path("bin") }
    private var calls: String { sandbox.path("calls") }

    /// Short limits, so a hang costs a moment.
    private let quick = CrewClaudeAvailability.Limits(version: 1, help: 1, login: 1, shell: 1, output: 4_000)

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
    }

    override func tearDown() { sandbox.tearDown() }

    // MARK: Support

    private static let allFlags = """
    Usage: claude [options] [command] [prompt]
      -n, --name <name>          Set a display name
      --session-id <uuid>        Use a specific session ID
      -r, --resume [value]       Resume a conversation
      --append-system-prompt-file <file>
      --model <model>
      --effort <level>
      --fallback-model <model>
      --permission-mode <mode>
      --allowed-tools <tools...>
      --disallowed-tools <tools...>
      --tools <tools...>
      --add-dir <directories...>
      --agent <agent>
    """

    /// Writes a `claude` in `directory` that answers `--version`, `--help` and `auth status --json` with the
    /// given shell commands, and records each call and its working directory.
    @discardableResult
    private func fake(in directory: String? = nil, version: String = "echo '2.1.69 (Claude Code)'",
                      help: String? = nil, auth: String = #"echo '{"loggedIn": true}'"#) throws -> String {
        let directory = directory ?? bin
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        // `cat` by its path: the fake runs with a PATH that holds nothing but its own folder.
        try Self.allFlags.write(toFile: sandbox.path("help.txt"), atomically: true, encoding: .utf8)
        let helpText = help ?? "/bin/cat '\(sandbox.path("help.txt"))'"
        let script = """
        #!/bin/sh
        echo "$* @ $(pwd)" >> '\(calls)'
        case "$1" in
          --version) \(version) ;;
          --help) \(helpText) ;;
          auth) \(auth) ;;
        esac
        """
        let path = directory + "/claude"
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    private func callLog() -> [String] {
        ((try? String(contentsOfFile: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func probe(login: Bool = true, required: Set<String> = CrewClaudeAvailability.baseFlags,
                       path: String? = nil, shell: String? = nil, extra: [String] = []) -> CrewClaudeAvailability.Report {
        var environment = ["PATH": path ?? bin, "HOME": sandbox.path("home")]
        if let shell { environment["SHELL"] = shell }
        return CrewClaudeAvailability.probe(environment: environment, extraDirectories: extra, login: login,
                                            required: required, limits: quick)
    }

    // MARK: Versions

    func testVersionsAreTheLeadingSemverOfTheFirstLine() {
        let parse = { CrewClaudeAvailability.Version(parsing: $0) }
        XCTAssertEqual(parse("2.1.69 (Claude Code)"), .init(2, 1, 69))
        XCTAssertEqual(parse("\n  v2.1.70\n"), .init(2, 1, 70))
        XCTAssertEqual(parse("2.1.69-beta.1"), .init(2, 1, 69))
        XCTAssertEqual(parse("10.20.300+build\nsecond line"), .init(10, 20, 300))
        for junk in ["", "  \n", "claude", "2.1", "2.1.x", "v.1.2", "1.2.3.4", "9999999.1.1", "Error: 2.1.69"] {
            XCTAssertNil(parse(junk), junk)
        }
        XCTAssertLessThan(CrewClaudeAvailability.Version(2, 1, 68), CrewClaudeAvailability.minimumVersion)
        XCTAssertLessThan(CrewClaudeAvailability.minimumVersion, .init(2, 1, 70))
        XCTAssertLessThan(CrewClaudeAvailability.Version(2, 9, 0), .init(10, 0, 0), "Numbers, not text")
        XCTAssertEqual(CrewClaudeAvailability.minimumVersion.description, "2.1.69")
    }

    func testOptionNamesAreWholeWords() {
        let names = CrewClaudeAvailability.optionNames(in: """
          -n, --name <name>   Set it
          --effort-level <x>  A longer name
          see --add-dir, or (--tools) but not foo--agent
        """)
        XCTAssertTrue(names.isSuperset(of: ["-n", "--name", "--effort-level", "--add-dir", "--tools"]), "\(names)")
        XCTAssertFalse(names.contains("--effort"), "A longer name is not its prefix")
        XCTAssertFalse(names.contains("--agent"), "A word that merely contains dashes is no option")
        XCTAssertTrue(CrewClaudeAvailability.lists("--name", in: ["-n"]), "`-n` is `--name`")
        XCTAssertFalse(CrewClaudeAvailability.lists("--resume", in: ["-n"]))
    }

    // MARK: Finding claude

    func testWithoutClaudeTheCrewIsToldSoAndNothingElseIsAsked() {
        let report = probe()
        XCTAssertNil(report.path)
        XCTAssertEqual(report.problems, [.missing])
        XCTAssertEqual(report.login, .notChecked)
        XCTAssertFalse(report.isReady)
        XCTAssertEqual(CrewClaudeAvailability.warnings(report), [CrewClaudeAvailability.Problem.missing.message])
        XCTAssertEqual(callLog(), [])
    }

    func testAFolderThatIsNotExecutableOrIsNotAFileIsNotClaude() throws {
        try "x".write(toFile: bin + "/claude", atomically: true, encoding: .utf8)
        XCTAssertNil(probe().path, "Not executable")
        try FileManager.default.removeItem(atPath: bin + "/claude")
        try FileManager.default.createDirectory(atPath: bin + "/claude", withIntermediateDirectories: true)
        XCTAssertNil(probe().path, "A folder")
    }

    func testThePathComesBeforeTheUsualFoldersAndOnlyAbsoluteFoldersCount() throws {
        let first = try fake(in: sandbox.path("first"))
        let second = try fake(in: sandbox.path("second"))
        XCTAssertEqual(probe(path: "relative/dir:\(sandbox.path("first"))", extra: [sandbox.path("second")]).path, first)
        XCTAssertEqual(probe(path: sandbox.path("nothing"), extra: [sandbox.path("second")]).path, second)
        XCTAssertEqual(probe(path: sandbox.path("nothing"), extra: ["second"]).path, nil)
    }

    func testTheUsualFoldersAreTheInstallersAndThePackageManagersBins() {
        let directories = CrewClaudeAvailability.standardDirectories(environment: ["HOME": "/Users/x", "NPM_CONFIG_PREFIX": "/opt/npm"])
        XCTAssertEqual(directories, ["/Users/x/.local/bin", "/Users/x/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
                                     "/opt/npm/bin", "/Users/x/.npm-global/bin"])
    }

    // MARK: The login shell

    /// A shell script that is run as `shell -i -l -c <script>`, with the path of the answer file in
    /// `$WOOLOO_CLAUDE_ANSWER`.
    private func makeShell(_ body: String) throws -> String {
        let path = sandbox.path("shell-\(UUID().uuidString.prefix(6))")
        try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    /// A shell whose profile prints noise on both outputs and whose answer to `command -v claude` is `answer`.
    private func shellAnswering(_ answer: String) throws -> String {
        try makeShell("echo 'Welcome back'; echo 'a warning' >&2\nprintf '%s\\n' '\(answer)' > \"$WOOLOO_CLAUDE_ANSWER\"\necho 'Saving history...'")
    }

    func testAClaudeOnlyALoginShellKnowsIsFoundThroughIt() throws {
        let elsewhere = try fake(in: sandbox.path("profile-bin"))
        // Noise on both outputs before and after the answer, which goes to the file named in the environment.
        let shell = try makeShell("echo 'Welcome back'; echo \"$@\" > '\(sandbox.path("shell-args"))'\n"
                              + "echo \"$WOOLOO_CLAUDE_ANSWER\" > '\(sandbox.path("shell-answer"))'\n"
                              + "/bin/ls -ld \"$(/usr/bin/dirname \"$WOOLOO_CLAUDE_ANSWER\")\" > '\(sandbox.path("shell-folder"))'\n"
                              + "printf '%s\\n' '\(elsewhere)' > \"$WOOLOO_CLAUDE_ANSWER\"\necho '/bin/sh'; echo 'logout noise' >&2")
        let report = probe(shell: shell)
        XCTAssertEqual(report.path, elsewhere)
        XCTAssertEqual(report.version, .init(2, 1, 69))
        // An interactive login shell, given the command and nothing else: the answer's place is in the environment.
        XCTAssertEqual(try String(contentsOfFile: sandbox.path("shell-args"), encoding: .utf8),
                       "-i -l -c command -v claude > \"$WOOLOO_CLAUDE_ANSWER\"\n")
        // In a private folder of its own, which is gone with the answer.
        let answer = try String(contentsOfFile: sandbox.path("shell-answer"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(answer.hasSuffix("/answer"), answer)
        let folder = (answer as NSString).deletingLastPathComponent
        XCTAssertTrue((folder as NSString).lastPathComponent.hasPrefix("wooloo-claude-"), folder)
        XCTAssertTrue(try String(contentsOfFile: sandbox.path("shell-folder"), encoding: .utf8).hasPrefix("drwx------"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: answer))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder))
    }

    func testAShellWithNoclobberStillAnswers() throws {
        let elsewhere = try fake(in: sandbox.path("profile-bin"))
        // `setopt noclobber` in .zshrc: redirecting onto a file that exists is refused.
        let shell = try makeShell("set -C\nprintf '%s\\n' '\(elsewhere)' > \"$WOOLOO_CLAUDE_ANSWER\"")
        XCTAssertEqual(probe(shell: shell).path, elsewhere)
        // The same shell, run on a file that was made for it, shows what that did.
        let existing = sandbox.path("existing")
        FileManager.default.createFile(atPath: existing, contents: Data())
        let refused = try makeShell("set -C\nprintf 'x\\n' > '\(existing)' 2>/dev/null; echo $? > '\(sandbox.path("noclobber-status"))'")
        _ = probe(shell: refused)
        XCTAssertNotEqual(try String(contentsOfFile: sandbox.path("noclobber-status"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "0",
                          "Noclobber does refuse an existing file, so the file must not be there before the shell runs")
    }

    func testAFifoInThePlaceOfTheAnswerDoesNotHoldTheCheck() throws {
        // The shell leaves a FIFO and returns: opening or reading it would wait for a writer that never comes.
        let shell = try makeShell("mkfifo \"$WOOLOO_CLAUDE_ANSWER\"")
        let started = Date()
        XCTAssertNil(probe(shell: shell).path)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        // And one the shell leaves while it writes nothing and hangs: the timeout ends it, the FIFO is rejected.
        let hanging = try makeShell("mkfifo \"$WOOLOO_CLAUDE_ANSWER\"\nexec sleep 30")
        let begun = Date()
        XCTAssertNil(probe(shell: hanging).path)
        XCTAssertLessThan(Date().timeIntervalSince(begun), 10)
    }

    func testTheAnswerIsNotTakenFromALink() throws {
        let elsewhere = try fake(in: sandbox.path("profile-bin"))
        let target = sandbox.path("target")
        try "\(elsewhere)\n".write(toFile: target, atomically: true, encoding: .utf8)
        // A shell that makes the answer a link to a file that holds a good path.
        let shell = try makeShell("ln -s '\(target)' \"$WOOLOO_CLAUDE_ANSWER\"")
        XCTAssertNil(probe(shell: shell).path)
    }

    func testTheLoginShellIsOnlyAskedWhenTheSearchCameUpEmptyAndItsAnswerIsChecked() throws {
        let found = try fake()
        let asked = try makeShell("echo called >> '\(sandbox.path("shell-calls"))'\nprintf '/bin/sh\\n' > \"$WOOLOO_CLAUDE_ANSWER\"")
        XCTAssertEqual(probe(shell: asked).path, found)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("shell-calls")), "Found without it")
        try FileManager.default.removeItem(atPath: found)
        let other = try fake(in: sandbox.path("elsewhere")).replacingOccurrences(of: "/claude", with: "/other")
        try FileManager.default.moveItem(atPath: sandbox.path("elsewhere/claude"), toPath: other)
        for (answer, why) in [("claude", "a relative path"), ("alias claude='/x/claude'", "an alias"),
                              ("/does/not/exist/claude", "a missing file"), ("", "nothing"),
                              ("/private/tmp", "a folder"), ("/bin/sh", "an executable that is not claude"),
                              (other, "an executable of another name")] {
            XCTAssertNil(probe(shell: try shellAnswering(answer)).path, why)
        }
        // What the shell prints is not its answer.
        XCTAssertNil(probe(shell: try makeShell("echo '/bin/claude'; echo '/usr/bin/claude' >&2")).path)
        XCTAssertNil(probe(shell: sandbox.path("no-such-shell")).path, "A shell that is not there")
    }

    func testAShellThatHangsEndsWithItsTimeout() throws {
        let started = Date()
        XCTAssertNil(probe(shell: try makeShell("exec sleep 30")).path)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testAProfileThatLeavesABackgroundProcessDoesNotHoldTheCheck() throws {
        let elsewhere = try fake(in: sandbox.path("profile-bin"))
        // `(sleep 600) &` in a profile: the sleeper holds on to what the shell was given long after the shell is
        // gone. The check reads a file instead of waiting for the shell's output to end. On Linux, Foundation's
        // `Process` itself reports a child's exit only when the sleeper is gone, so there the sleeper is short and
        // only the answer is checked; the time is checked where the app runs.
        #if canImport(Darwin)
        let sleeper = 20
        #else
        let sleeper = 2
        #endif
        let held = try makeShell("(sleep \(sleeper) &)\nprintf '%s\\n' '\(elsewhere)' > \"$WOOLOO_CLAUDE_ANSWER\"")
        let started = Date()
        let report = probe(shell: held)
        XCTAssertEqual(report.path, elsewhere)
        #if canImport(Darwin)
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "Not held for the sleeper's twenty seconds")
        #endif
        // Also when the shell itself does not return in time: what it wrote is still read.
        let slow = try makeShell("(sleep \(sleeper) &)\nprintf '%s\\n' '\(elsewhere)' > \"$WOOLOO_CLAUDE_ANSWER\"\nexec sleep 30")
        let begun = Date()
        XCTAssertEqual(probe(shell: slow).path, elsewhere)
        XCTAssertLessThan(Date().timeIntervalSince(begun), 10)
    }

    // MARK: Versions and flags

    func testAClaudeThatIsReadyHasNothingToFix() throws {
        try fake(auth: #"echo '{"loggedIn": true, "email": "someone@example.invalid", "orgName": "Acme", "subscriptionType": "max"}'"#)
        let report = probe(required: CrewClaudeAvailability.knownFlags)
        XCTAssertEqual(report.version, .init(2, 1, 69))
        XCTAssertEqual(report.login, .signedIn)
        XCTAssertEqual(report.problems, [])
        XCTAssertTrue(report.isReady)
        XCTAssertEqual(CrewClaudeAvailability.warnings(report), [])
        // Nothing of the account is held anywhere in the report.
        let described = String(describing: report)
        for secret in ["someone@example.invalid", "Acme", "max"] { XCTAssertFalse(described.contains(secret), secret) }
        // Each check ran from `/`.
        let log = callLog()
        XCTAssertEqual(log.count, 3, "\(log)")
        XCTAssertTrue(log.allSatisfy { $0.hasSuffix("@ /") }, "\(log)")
        XCTAssertEqual(log.map { $0.components(separatedBy: " @").first }, ["--version", "--help", "auth status --json"])
    }

    func testAVersionBelowTheFloorIsAProblemAndTheFloorItselfIsNot() throws {
        try fake(version: "echo '2.1.68 (Claude Code)'")
        let old = probe()
        XCTAssertEqual(old.problems, [.tooOld(found: .init(2, 1, 68), minimum: .init(2, 1, 69))])
        XCTAssertEqual(CrewClaudeAvailability.warnings(old).count, 1)
        XCTAssertTrue(CrewClaudeAvailability.warnings(old)[0].contains("2.1.68 is older than 2.1.69"), "\(CrewClaudeAvailability.warnings(old))")
        try fake(version: "echo '2.1.69'")
        XCTAssertEqual(probe().problems, [])
        try fake(version: "echo '3.0.0'")
        XCTAssertEqual(probe().problems, [])
    }

    func testAVersionThatCannotBeReadIsUnknownNotAnError() throws {
        for version in ["echo 'claude'", "echo", "exit 3", "echo 'Error: nope' >&2; exit 1"] {
            try fake(version: version)
            let report = probe()
            XCTAssertNil(report.version, version)
            XCTAssertEqual(report.problems, [.versionUnknown], version)
            XCTAssertEqual(CrewClaudeAvailability.warnings(report), [], "An unknown is not a plan warning: \(version)")
        }
    }

    func testOnlyTheFlagsThisCrewUsesCount() throws {
        let without = Self.allFlags.split(separator: "\n").filter { !$0.contains("--effort") && !$0.contains("--add-dir") }
            .joined(separator: "\n")
        try without.write(toFile: sandbox.path("help-short.txt"), atomically: true, encoding: .utf8)
        try fake(help: "/bin/cat '\(sandbox.path("help-short.txt"))'")
        XCTAssertEqual(probe().problems, [], "The base flags are all there")
        XCTAssertEqual(probe(required: CrewClaudeAvailability.baseFlags.union(["--effort"])).problems, [.missingFlags(["--effort"])])
        XCTAssertEqual(probe(required: CrewClaudeAvailability.baseFlags.union(["--add-dir", "--effort", "--model"])).problems,
                       [.missingFlags(["--add-dir", "--effort"])])
        let message = CrewClaudeAvailability.warnings(probe(required: ["--effort"]))[0]
        XCTAssertTrue(message.contains("--effort"), message)
        // The short name stands for `--name`.
        try fake(help: "echo '  -n, --nope'; echo '  --session-id'; echo '  --resume'")
        XCTAssertEqual(probe().problems, [])
    }

    // MARK: The choices of --permission-mode (#505)

    /// The entry of `--permission-mode` as `claude --help` prints it (copied from Claude Code 2.1.353): the choices wrap
    /// over the next lines, the entry ends where `--permission-prompts` begins, and its own text names other options and
    /// choices.
    static let helpWithAuto = """
      --output-format <format>              Output format (only works with --print)
                                            (choices: "text", "json",
                                            "stream-json")
      --permission-mode <mode>              Permission mode to use for the session
                                            (choices: "acceptEdits", "auto",
                                            "bypassPermissions", "manual",
                                            "dontAsk", "plan")
      --permission-prompts <target>         Who answers permission prompts with
                                            --print: "host" (the SDK host or
                                            --permission-prompt-tool) or "none"
    """
    static let helpWithoutAuto = """
    Options:
      --permission-mode <mode>         Permission mode to use for the session (choices: "acceptEdits", "bypassPermissions", "default", "plan")
      -p, --print                      Print and exit
    """

    func testTheChoicesOfThePermissionModeAreReadFromTheHelp() {
        XCTAssertEqual(CrewClaudeAvailability.permissionModes(in: Self.helpWithAuto),
                       ["acceptEdits", "auto", "bypassPermissions", "manual", "dontAsk", "plan"])
        XCTAssertEqual(CrewClaudeAvailability.permissionModes(in: Self.helpWithoutAuto), ["acceptEdits", "bypassPermissions", "default", "plan"])
        // Wrapped onto the next line, and with the short spelling in front.
        let wrapped = """
          --permission-mode <mode>         Permission mode to use for the session
                                           (choices: "acceptEdits",
                                           "auto", "plan")
          --other                          Not this option ("auto")
        """
        XCTAssertEqual(CrewClaudeAvailability.permissionModes(in: wrapped), ["acceptEdits", "auto", "plan"])
        // Only the option's own entry counts: another option's choices, and a mention of the flag, are not it.
        let elsewhere = """
          --permission-mode <mode>         Permission mode
          --effort <level>                 Effort (choices: "auto", "low")
          --dangerously-skip-permissions   See --permission-mode (choices: "auto")
        """
        XCTAssertNil(CrewClaudeAvailability.permissionModes(in: elsewhere))
        XCTAssertNil(CrewClaudeAvailability.permissionModes(in: ""))
        XCTAssertNil(CrewClaudeAvailability.permissionModes(in: "  --permission-mode <mode>  Permission mode (choices:"), "No closing parenthesis")
        XCTAssertNil(CrewClaudeAvailability.permissionModes(in: "  --effort <level>  (choices: \"auto\")"), "No such option")
    }

    func testTheReportSaysWhetherAutoCanBePassed() throws {
        // The fixtures are excerpts: the flags every start needs are added, so only the auto answer is under test.
        let base = "\n  --session-id <uuid>  Session id\n  --resume [value]  Resume\n  --name <name>  Name\n"
        for (help, expected) in [(Self.helpWithAuto + base, CrewClaudeOptions.AutoMode.offered), (Self.helpWithoutAuto + base, .notOffered),
                                 (Self.allFlags, .unknown)] {
            try help.write(toFile: sandbox.path("help.txt"), atomically: true, encoding: .utf8)
            try fake(help: "/bin/cat '\(sandbox.path("help.txt"))'")
            // `fake` rewrites the file it was given the text of: write the fixture after it.
            try help.write(toFile: sandbox.path("help.txt"), atomically: true, encoding: .utf8)
            let report = probe()
            XCTAssertEqual(report.autoMode, expected, help)
            XCTAssertEqual(report.problems, [], "Whether auto is offered is not a problem of the flags")
        }
        XCTAssertEqual(CrewClaudeAvailability.Report(path: nil, version: nil, login: .notChecked, helpFlags: nil, checkedAt: Date()).autoMode,
                       .unknown, "No claude: nothing known, so auto is passed as it was")
    }

    func testHelpThatCannotBeReadIsUnknown() throws {
        for help in ["echo", "echo 'no options here'", "exit 2", "echo 'Error' >&2; exit 1"] {
            try fake(help: help)
            let report = probe()
            XCTAssertNil(report.helpFlags, help)
            XCTAssertEqual(report.problems, [.flagsUnknown], help)
        }
    }

    // MARK: Login

    func testOnlyLoggedInIsRead() throws {
        let cases: [(String, CrewClaudeAvailability.Login)] = [
            (#"echo '{"loggedIn": true}'"#, .signedIn),
            (#"echo '{"loggedIn": false}'; exit 1"#, .signedOut),
            (#"echo '{"loggedIn": false, "email": "x@example.invalid"}' ; echo oops >&2; exit 1"#, .signedOut),
            (#"echo 'Update available'; echo '{"loggedIn": true}'; echo 'done'"#, .signedIn),
            (#"echo '{"loggedIn": 1}'"#, .unknown),
            (#"echo '{"loggedIn": "yes"}'"#, .unknown),
            (#"echo '{"email": "x@example.invalid"}'"#, .unknown),
            (#"echo '{"loggedIn": null}'"#, .unknown),
            ("echo 'not json'", .unknown),
            ("echo '[true]'", .unknown),
            ("echo; exit 1", .unknown),
            ("exit 0", .unknown),
        ]
        for (auth, expected) in cases {
            try fake(auth: auth)
            let report = probe()
            XCTAssertEqual(report.login, expected, auth)
            XCTAssertFalse(String(describing: report).contains("example.invalid"), auth)
        }
    }

    func testASignedOutClaudeIsAPlanWarningButAnUnknownLoginIsNot() throws {
        try fake(auth: #"echo '{"loggedIn": false}'; exit 1"#)
        let out = probe()
        XCTAssertEqual(out.problems, [.signedOut])
        XCTAssertEqual(CrewClaudeAvailability.warnings(out), [CrewClaudeAvailability.Problem.signedOut.message])
        try fake(auth: "echo junk")
        XCTAssertEqual(CrewClaudeAvailability.warnings(probe()), [])
        // The login is not asked unless the caller wants it.
        try? FileManager.default.removeItem(atPath: calls)
        let report = probe(login: false)
        XCTAssertEqual(report.login, .notChecked)
        XCTAssertEqual(report.problems, [])
        XCTAssertFalse(callLog().contains { $0.hasPrefix("auth") }, "\(callLog())")
    }

    func testAllProblemsComeInTheOrderAPersonFixesThem() throws {
        try fake(version: "echo '2.0.0'", help: "echo '  --resume'", auth: #"echo '{"loggedIn": false}'"#)
        XCTAssertEqual(probe().problems, [.tooOld(found: .init(2, 0, 0), minimum: .init(2, 1, 69)),
                                          .missingFlags(["--name", "--session-id"]), .signedOut])
    }

    // MARK: Hangs, floods and the environment

    func testACheckThatHangsEndsWithItsTimeout() throws {
        try fake(version: "exec sleep 60", help: "exec sleep 60", auth: "exec sleep 60")
        let started = Date()
        let report = probe()
        XCTAssertLessThan(Date().timeIntervalSince(started), 15, "Three checks of one second each")
        XCTAssertNil(report.version)
        XCTAssertNil(report.helpFlags)
        XCTAssertEqual(report.login, .unknown)
        XCTAssertEqual(report.problems, [.versionUnknown, .flagsUnknown, .loginUnknown])
    }

    func testOutputBeyondTheCapIsUnreadNotTrusted() throws {
        try fake(version: "echo 2.1.80", help: "yes '  --session-id --resume --name' | head -c 100000")
        let report = probe()
        XCTAssertEqual(report.version, .init(2, 1, 80))
        XCTAssertNil(report.helpFlags, "Too much to be a help text")
    }

    func testClaudeIsRunWithAnEnvironmentThatKeepsItQuietAndWithItsOwnFolderOnThePath() throws {
        try fake(version: #"echo "2.1.69"; echo "$DISABLE_AUTOUPDATER $NO_COLOR $PATH" > '\#(sandbox.path("env"))'"#)
        _ = probe(login: false)
        let seen = try String(contentsOfFile: sandbox.path("env"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(seen.hasPrefix("1 1 \(bin)"), seen)
    }

    // MARK: Required flags of a crew

    private func crewManifest() throws -> CrewManifest {
        let text = try String(contentsOf: Self.fixtures.appendingPathComponent("manifests/base.toml"), encoding: .utf8)
        switch CrewManifest.parse(text: text, root: "/repo") {
        case .success(let manifest): return manifest
        case .failure(let errors): throw XCTSkip("manifest refused: \(errors)")
        }
    }

    func testTheFlagsACrewNeedsAreThoseOfItsLines() throws {
        let manifest = try crewManifest()
        XCTAssertEqual(CrewClaudeAvailability.requiredFlags(manifest: manifest, options: .none),
                       ["--session-id", "--resume", "--name", "--effort", "--model", "--fallback-model"])
        // With the options a crew really has, wooloo's default mode is a flag every role is started with.
        XCTAssertEqual(CrewClaudeAvailability.requiredFlags(manifest: manifest, options: CrewClaudeOptions.make(CrewClaudeOptions.Source(), manifest: manifest)),
                       ["--session-id", "--resume", "--name", "--effort", "--model", "--fallback-model", "--permission-mode"])
        let text = "[claude]\npermission_mode = \"plan\"\ndisallowed_tools = [\"WebFetch\"]\n[roles.fx-dev]\nallowed_tools = [\"Bash(git *)\"]\nadd_dir = [\"/repo/docs\"]\n"
        let parsed = CrewClaudeOptions.parse(text, roleNames: ["fx-lead", "fx-dev"])
        XCTAssertEqual(parsed.problems, [])
        let options = CrewClaudeOptions.make(parsed.source, manifest: manifest,
                                             canonical: { .init(path: CrewClaudeOptions.lexicalPath($0), complete: true) })
        let flags = CrewClaudeAvailability.requiredFlags(manifest: manifest, options: options)
        XCTAssertTrue(flags.isSuperset(of: ["--permission-mode", "--disallowed-tools", "--allowed-tools", "--add-dir"]), "\(flags)")
        XCTAssertFalse(flags.contains("--agent"))
        XCTAssertFalse(flags.contains("--tools"))
        XCTAssertTrue(flags.isSubset(of: CrewClaudeAvailability.knownFlags), "Every flag counted is one `--help` is asked about")
        // No project to read: the flags of every line.
        XCTAssertEqual(CrewClaudeAvailability.requiredFlags(root: sandbox.path("nowhere")), CrewClaudeAvailability.baseFlags)
    }

    // MARK: The cache

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [(known: Bool, login: Bool)] = []
        func note(_ known: Bool, _ login: Bool) { lock.withLock { calls.append((known, login)) } }
    }

    private final class MutableDate: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_000_000)
        var value: Date { get { lock.withLock { date } } set { lock.withLock { date = newValue } } }
    }

    private final class MutableVersion: @unchecked Sendable {
        private let lock = NSLock()
        private var version: CrewClaudeAvailability.Version?
        init(_ version: CrewClaudeAvailability.Version?) { self.version = version }
        var value: CrewClaudeAvailability.Version? { get { lock.withLock { version } } set { lock.withLock { version = newValue } } }
    }

    private func report(login: CrewClaudeAvailability.Login = .notChecked, path: String? = "/x/claude",
                        version: CrewClaudeAvailability.Version? = .init(2, 1, 70), age: TimeInterval = 0,
                        modes: Set<String>? = nil) -> CrewClaudeAvailability.Report {
        var report = CrewClaudeAvailability.Report(path: path, version: version, login: login,
                                                   helpFlags: ["--name", "--session-id", "--resume"],
                                                   checkedAt: Date(timeIntervalSinceNow: -age))
        report.permissionModes = modes
        return report
    }

    // MARK: What the cache believes of auto (#505)

    func testAnUpdatedClaudeIsFoundWithoutRelaunchingWhenAutoWasNotThere() {
        let counter = Counter()
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            // The first probe is old and has no auto; claude was updated since.
            return counter.calls.count == 1 ? self.report(age: 120, modes: ["default", "plan"]) : self.report(modes: ["default", "auto"])
        })
        XCTAssertEqual(store.autoMode(), .offered, "Looked at again: it is there now")
        XCTAssertEqual(counter.calls.count, 2)
        XCTAssertEqual(store.autoMode(), .offered)
        XCTAssertEqual(counter.calls.count, 2, "An offered auto is believed for the run")
    }

    func testAnUnknownAnswerIsLookedAtAgainOnceItIsOldAndAFreshOneIsBelieved() {
        let counter = Counter()
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            switch counter.calls.count {
            case 1: return self.report(path: nil, version: nil, age: 120)
            case 2: return self.report(age: 5, modes: ["plan"])
            default: return self.report(modes: ["auto"])
            }
        })
        XCTAssertEqual(store.autoMode(), .notOffered, "claude was not there; now it is, without auto")
        XCTAssertEqual(counter.calls.count, 2)
        XCTAssertEqual(store.autoMode(), .notOffered, "A result a few seconds old is believed")
        XCTAssertEqual(counter.calls.count, 2)
    }

    func testAHelpThatCannotBeReadStaysUnknownAndAFreshOneIsNotAskedAgain() {
        let counter = Counter()
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            return self.report()
        })
        XCTAssertEqual(store.autoMode(), .unknown)
        XCTAssertEqual(store.autoMode(), .unknown)
        XCTAssertEqual(counter.calls.count, 1)
    }

    func testTheResultIsCachedAndCallersTogetherShareOneProbe() async {
        let counter = Counter()
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            Thread.sleep(forTimeInterval: 0.2)
            return self.report(login: login ? .signedIn : .notChecked)
        })
        async let first = store.current(login: true, required: CrewClaudeAvailability.baseFlags)
        async let second = store.current(login: true, required: ["--effort"])
        let (one, two) = await (first, second)
        XCTAssertEqual(counter.calls.count, 1, "One probe served both")
        XCTAssertEqual(one.login, .signedIn)
        XCTAssertEqual(one.required, CrewClaudeAvailability.baseFlags)
        XCTAssertEqual(two.required, ["--effort"], "Each is judged against its own flags")
        _ = await store.current(login: true, required: [])
        XCTAssertEqual(counter.calls.count, 1, "Cached")
        XCTAssertEqual(store.known?.login, .signedIn)
    }

    func testTheInstalledVersionIsReadAgainOnlyWhenOldOrForced() async {
        let reads = Counter()
        let clock = MutableDate()
        let current = MutableVersion(.init(2, 1, 69))
        let store = CrewClaudeAvailability.Store(probe: { _, _ in self.report() }, versionProbe: {
            reads.note(false, false)
            return current.value
        }, now: { clock.value })
        let first = await store.installedVersion()
        XCTAssertEqual(first, .init(2, 1, 69))
        current.value = .init(2, 1, 70)
        clock.value = clock.value.addingTimeInterval(299)
        let cached = await store.installedVersion()
        XCTAssertEqual(cached, .init(2, 1, 69), "within five minutes it is not read again")
        clock.value = clock.value.addingTimeInterval(2)
        let aged = await store.installedVersion()
        XCTAssertEqual(aged, .init(2, 1, 70))
        current.value = .init(2, 1, 71)
        let forced = await store.installedVersion(force: true)
        XCTAssertEqual(forced, .init(2, 1, 71))
        XCTAssertEqual(reads.calls.count, 3)
        // A read that fails keeps the last version known.
        current.value = nil
        let failed = await store.installedVersion(force: true)
        XCTAssertEqual(failed, .init(2, 1, 71))
        XCTAssertEqual(store.knownInstalledVersion, .init(2, 1, 71))
    }

    func testCallersTogetherShareOneVersionRead() async {
        let reads = Counter()
        let store = CrewClaudeAvailability.Store(probe: { _, _ in self.report() }, versionProbe: {
            reads.note(false, false)
            Thread.sleep(forTimeInterval: 0.2)
            return .init(2, 1, 70)
        })
        async let one = store.installedVersion()
        async let two = store.installedVersion()
        let (a, b) = await (one, two)
        XCTAssertEqual([a, b], [.init(2, 1, 70), .init(2, 1, 70)])
        XCTAssertEqual(reads.calls.count, 1)
    }

    func testAskingForTheLoginAfterwardsRunsOnlyThatCheck() async {
        let counter = Counter()
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            return self.report(login: login ? .signedOut : .notChecked)
        })
        let before = await store.current(login: false, required: [])
        XCTAssertEqual(before.login, .notChecked)
        let after = await store.current(login: true, required: [])
        XCTAssertEqual(after.login, .signedOut)
        XCTAssertEqual(counter.calls.map(\.known), [false, true], "The second probe was given what the first found")
        XCTAssertEqual(counter.calls.map(\.login), [false, true])
        _ = await store.current(login: false, required: [])
        XCTAssertEqual(counter.calls.count, 2)
    }

    func testClaudeThatIsNotThereIsNotAskedForItsLoginAgain() async {
        let counter = Counter()
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            return self.report(path: nil, version: nil)
        })
        _ = await store.current(login: true, required: [])
        _ = await store.current(login: true, required: [])
        XCTAssertEqual(counter.calls.count, 1)
    }

    func testCheckAgainForgetsWhatWasKnown() async {
        let counter = Counter()
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            return self.report(login: .signedIn, version: counter.calls.count == 1 ? .init(2, 0, 0) : .init(2, 1, 80))
        })
        let old = await store.current(login: true, required: [])
        XCTAssertEqual(old.version, .init(2, 0, 0))
        let fresh = await store.checkAgain(login: true, required: [])
        XCTAssertEqual(fresh.version, .init(2, 1, 80))
        XCTAssertEqual(counter.calls.map(\.known), [false, false], "A new probe, from nothing")
        XCTAssertEqual(store.known?.version, .init(2, 1, 80))
    }

    func testAPreviewNeverWaitsForTheLoginCheckAndWarmsItForTheNextOne() {
        let counter = Counter()
        let release = DispatchSemaphore(value: 0)
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            if login { release.wait() }
            return self.report(login: login ? .signedOut : .notChecked)
        })
        let started = Date()
        let preview = store.forPreview(required: [])
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "The login probe is held, and the preview did not wait")
        XCTAssertEqual(preview.login, .notChecked, "No login warning yet")
        XCTAssertEqual(preview.problems, [])
        XCTAssertEqual(store.forPreview(required: []).login, .notChecked, "Still held")
        // The warm-up asked once, for the login only, and is waiting on the semaphore.
        for _ in 0..<100 where counter.calls.count < 2 { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertEqual(counter.calls.map(\.login), [false, true])
        release.signal()
        for _ in 0..<100 where store.known?.login == .notChecked { Thread.sleep(forTimeInterval: 0.02) }
        let next = store.forPreview(required: [])
        XCTAssertEqual(next.login, .signedOut, "The next preview has it")
        XCTAssertEqual(next.problems, [.signedOut])
        XCTAssertEqual(counter.calls.count, 2, "Never asked twice")
    }

    func testAPreviewLooksAgainAtAProblemThatHasStoodForAWhile() throws {
        let counter = Counter()
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            return counter.calls.count == 1 ? self.report(path: nil, version: nil, age: 120)
                : self.report(login: login ? .signedIn : .notChecked, version: .init(2, 1, 80))
        })
        XCTAssertEqual(store.forPreview(required: []).problems, [],
                       "The first probe is as old as it says, so the preview looked again, and claude is there now")
        XCTAssertEqual(store.known?.path, "/x/claude", "The installed claude is the one that is kept")
        XCTAssertEqual(counter.calls.filter { !$0.login }.count, 2)
        _ = store.forPreview(required: [])
        XCTAssertEqual(counter.calls.filter { !$0.login }.count, 2, "A fresh result is believed")
    }

    func testALoginFromAnOlderProbeNeverOverwritesFresherFacts() {
        let counter = Counter()
        let held = DispatchSemaphore(value: 0)
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            if login {
                // The first login check is of the `claude` at /b, and is slow.
                if known?.path == "/b" { held.wait(); return self.report(login: .signedIn, path: "/b", version: .init(2, 0, 0)) }
                return self.report(login: .signedOut, path: known?.path)
            }
            switch counter.calls.filter({ !$0.login }).count {
            case 1: return self.report(path: "/a", version: .init(2, 0, 0), age: 120)
            case 2: return self.report(path: "/b", version: .init(2, 0, 0), age: 120)
            default: return self.report(path: "/c", version: .init(2, 1, 80))
            }
        })
        // Looked at again at once, as the first result is old and has a problem: it is /b that is warmed.
        XCTAssertEqual(store.forPreview(required: []).path, "/b")
        for _ in 0..<100 where counter.calls.filter(\.login).isEmpty { Thread.sleep(forTimeInterval: 0.02) }
        // While that check is held, a preview finds /b's problem old and looks again: it is /c now.
        XCTAssertEqual(store.forPreview(required: []).path, "/c")
        held.signal()
        for _ in 0..<150 where store.known?.login == .notChecked { Thread.sleep(forTimeInterval: 0.02) }
        let known = store.known
        XCTAssertEqual(known?.path, "/c", "The late result of /b did not replace what was found since")
        XCTAssertEqual(known?.login, .signedOut, "Its own login was asked for, not /b's")
        XCTAssertEqual(known?.version, .init(2, 1, 80))
    }

    func testAWarmUpThatBroughtNoLoginIsTriedAgainByTheNextPreview() {
        let counter = Counter()
        let store = CrewClaudeAvailability.Store(probe: { known, login in
            counter.note(known != nil, login)
            return self.report(login: .notChecked)
        })
        _ = store.forPreview(required: [])
        for _ in 0..<150 where counter.calls.filter(\.login).count < 3 { Thread.sleep(forTimeInterval: 0.02) }
        let first = counter.calls.filter(\.login).count
        XCTAssertGreaterThanOrEqual(first, 3, "The warm-up tried and learned nothing")
        // The next previews warm it again, once the first warm-up ended.
        for _ in 0..<150 where counter.calls.filter(\.login).count == first {
            _ = store.forPreview(required: [])
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertGreaterThan(counter.calls.filter(\.login).count, first)
    }
}
