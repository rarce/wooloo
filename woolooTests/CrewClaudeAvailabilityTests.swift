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

    private func shellPrinting(_ output: String) throws -> String {
        let path = sandbox.path("shell-\(UUID().uuidString.prefix(6))")
        try "#!/bin/sh\n\(output)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    func testAClaudeOnlyALoginShellKnowsIsFoundThroughIt() throws {
        let elsewhere = try fake(in: sandbox.path("profile-bin"))
        // A profile that prints before the command does, and ignores what it is asked.
        let shell = try shellPrinting("echo 'Welcome back'\necho \"$@\" > '\(sandbox.path("shell-args"))'\necho '\(elsewhere)'")
        let report = probe(shell: shell)
        XCTAssertEqual(report.path, elsewhere)
        XCTAssertEqual(report.version, .init(2, 1, 69))
        XCTAssertEqual(try String(contentsOfFile: sandbox.path("shell-args"), encoding: .utf8), "-l -c command -v claude\n")
    }

    func testTheLoginShellIsOnlyAskedWhenTheSearchCameUpEmptyAndItsAnswerIsChecked() throws {
        let found = try fake()
        let shell = try shellPrinting("echo called >> '\(sandbox.path("shell-calls"))'\necho /bin/sh")
        XCTAssertEqual(probe(shell: shell).path, found)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("shell-calls")), "Found without it")
        try FileManager.default.removeItem(atPath: found)
        for (answer, why) in [("claude", "a relative path"), ("alias claude='/x/claude'", "an alias"),
                              ("/does/not/exist/claude", "a missing file"), ("", "nothing"),
                              ("/private/tmp", "a folder")] {
            let shell = try shellPrinting("echo '\(answer)'")
            XCTAssertNil(probe(shell: shell).path, why)
        }
        XCTAssertNil(probe(shell: sandbox.path("no-such-shell")).path, "A shell that is not there")
        XCTAssertNil(probe(shell: try shellPrinting("exec sleep 30")).path, "A shell that hangs ends with its timeout")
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

    private func report(login: CrewClaudeAvailability.Login = .notChecked, path: String? = "/x/claude",
                        version: CrewClaudeAvailability.Version? = .init(2, 1, 70), age: TimeInterval = 0) -> CrewClaudeAvailability.Report {
        .init(path: path, version: version, login: login, helpFlags: ["--name", "--session-id", "--resume"],
              checkedAt: Date(timeIntervalSinceNow: -age))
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

    func testAPreviewNeverWaitsForTheLoginCheckAndWarmsItForTheNextOne() async throws {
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
        for _ in 0..<100 where counter.calls.count < 2 { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(counter.calls.map(\.login), [false, true])
        release.signal()
        for _ in 0..<100 where store.known?.login == .notChecked { try await Task.sleep(nanoseconds: 20_000_000) }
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
}
