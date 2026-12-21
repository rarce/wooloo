import XCTest
@testable import wooloo

/// `.herdr/wooloo-crew.toml`: what it may set, which options need confirming, and the digest that
/// a confirmation is tied to.
final class CrewClaudeOptionsTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
    }

    private func temporary() throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-options-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return try XCTUnwrap(realpath(url.path, nil).map { String(cString: $0) })
    }

    private let manifestText = """
    version = 1
    [workspace]
    label = "fx"
    [board]
    tab = "fx-status"
    writer = "fx-lead"
    [worktrees]
    dir = ".worktrees"
    base = "origin/main"
    [[roles]]
    name = "fx-lead"
    prompt = "Lead."
    [[roles]]
    name = "fx-dev"
    prompt = "Dev."
    worktree = true
    extra = true
    """

    private func crew(root: String = "/repo") throws -> CrewManifest {
        switch CrewManifest.parse(text: manifestText, root: root) {
        case .success(let manifest): return manifest
        case .failure(let errors): throw XCTSkip("manifest refused: \(errors)")
        }
    }

    /// Paths taken as written, all of them there.
    private let same: (String) -> CrewClaudeOptions.Resolved? = { .init(path: CrewClaudeOptions.lexicalPath($0), complete: true) }

    /// The options `text` gives the roles of the test manifest, paths taken as written.
    private func options(_ text: String, root: String = "/repo", autoMode: CrewClaudeOptions.AutoMode = .unknown) throws -> CrewClaudeOptions {
        let parsed = CrewClaudeOptions.parse(text, roleNames: ["fx-lead", "fx-dev"])
        XCTAssertEqual(parsed.problems, [], "\(parsed.problems)")
        return CrewClaudeOptions.make(parsed.source, manifest: try crew(root: root), autoMode: autoMode, canonical: same)
    }

    private func problems(_ text: String) -> [String] {
        CrewClaudeOptions.parse(text, roleNames: ["fx-lead", "fx-dev"]).problems.map(\.message)
    }

    private func option(_ options: CrewClaudeOptions, _ role: String, _ key: CrewClaudeOptions.Key) throws -> CrewClaudeOptions.Option {
        try XCTUnwrap(options.roles.first { $0.name == role }?.options.first { $0.key == key }, "\(role) \(key)")
    }

    // MARK: Reading

    func testAFileThatSetsNothingStartsEveryRoleInAutoMode() throws {
        let made = try options("")
        XCTAssertEqual(try options("[claude]\n[roles.fx-dev]\n"), made, "A file with no keys sets what no file sets")
        XCTAssertNotEqual(made, .none)
        for role in ["fx-lead", "fx-dev"] {
            let mode = try option(made, role, .permissionMode)
            XCTAssertEqual(mode.values, ["auto"], role)
            XCTAssertEqual(mode.origin, .woolooDefault, role)
            XCTAssertEqual(mode.sensitive, CrewClaudeOptions.autoReason(defaulted: true), "Confirmed once, like a mode set in the file")
            XCTAssertTrue(try XCTUnwrap(mode.sensitive).contains("the repository's .claude/settings.json defaultMode does not apply"),
                          "The person is told that a repository's own mode no longer decides")
            XCTAssertEqual(made.arguments(role: role), ["--permission-mode", "auto"], role)
            XCTAssertEqual(made.roles.first { $0.name == role }?.options.count, 1, "Nothing else is set")
        }
        XCTAssertTrue(made.hasSensitive)
        XCTAssertNotNil(made.fingerprint)
        XCTAssertEqual(try XCTUnwrap(made.summary).needsConfirmation, true)
        // A crew with no Claude role has no options to start.
        XCTAssertNil(CrewClaudeOptions.none.fingerprint)
        XCTAssertNil(CrewClaudeOptions.none.fingerprint)
        XCTAssertNil(CrewClaudeOptions.none.summary)
        XCTAssertEqual(CrewClaudeOptions.none.arguments(role: "fx-dev"), [])
    }

    func testProjectDefaultsAndRoleKeysCarryTheirOrigin() throws {
        let made = try options("""
        [claude]
        permission_mode = "plan"
        disallowed_tools = ["WebFetch"]
        [roles.fx-dev]
        permission_mode = "acceptEdits"
        tools = ["Read", "Edit"]
        """)
        XCTAssertEqual(try option(made, "fx-lead", .permissionMode).origin, .project)
        XCTAssertEqual(try option(made, "fx-lead", .permissionMode).values, ["plan"])
        XCTAssertEqual(try option(made, "fx-dev", .permissionMode).origin, .role)
        XCTAssertEqual(try option(made, "fx-dev", .permissionMode).values, ["acceptEdits"])
        XCTAssertEqual(try option(made, "fx-dev", .disallowedTools).origin, .project)
        XCTAssertEqual(try option(made, "fx-dev", .tools).origin, .role)
        XCTAssertNil(made.roles.first { $0.name == "fx-lead" }?.options.first { $0.key == .tools })
    }

    func testARoleListReplacesTheProjectsAndNothingSetIsClaudesDefault() throws {
        let made = try options("""
        [claude]
        allowed_tools = ["Read", "Grep"]
        [roles.fx-dev]
        allowed_tools = ["Bash(git *)"]
        """)
        XCTAssertEqual(try option(made, "fx-lead", .allowedTools).values, ["Read", "Grep"])
        XCTAssertEqual(try option(made, "fx-dev", .allowedTools).values, ["Bash(git *)"])
        // Without a mode anywhere, wooloo's default is shown and passed.
        let mode = try option(made, "fx-dev", .permissionMode)
        XCTAssertEqual(mode.origin, .woolooDefault)
        XCTAssertEqual(mode.values, ["auto"])
        XCTAssertEqual(made.arguments(role: "fx-dev"), ["--permission-mode", "auto", "--allowed-tools", "Bash(git *)"])
    }

    func testTheFlagsComeInAFixedOrder() throws {
        let made = try options("""
        [roles.fx-lead]
        agent = "reviewer"
        add_dir = ["/shared"]
        tools = ["Read"]
        disallowed_tools = ["WebFetch"]
        allowed_tools = ["Edit"]
        permission_mode = "dontAsk"
        """)
        XCTAssertEqual(made.arguments(role: "fx-lead"), [
            "--permission-mode", "dontAsk", "--allowed-tools", "Edit", "--disallowed-tools", "WebFetch",
            "--tools", "Read", "--add-dir", "/shared", "--agent", "reviewer",
        ])
        XCTAssertEqual(made.arguments(role: "fx-dev"), ["--permission-mode", "auto"], "Another role's options are not this one's")
        XCTAssertEqual(made.arguments(role: "nobody"), [])
        // No tools at all is `--tools ""`.
        XCTAssertEqual(try options("[claude]\ntools = []").arguments(role: "fx-lead"), ["--permission-mode", "auto", "--tools", ""])
        // An empty list of the others sets no flag.
        XCTAssertEqual(try options("[claude]\nallowed_tools = []\ndisallowed_tools = []").arguments(role: "fx-lead"),
                       ["--permission-mode", "auto"])
    }

    // MARK: Classification

    func testOnlyAcceptEditsAndAutoRelaxTheModeAndEachSaysWhy() throws {
        for (mode, sensitive) in [("default", false), ("manual", false), ("acceptEdits", true), ("auto", true), ("plan", false), ("dontAsk", false)] {
            let made = try options("[claude]\npermission_mode = \"\(mode)\"")
            let found = try option(made, "fx-lead", .permissionMode)
            XCTAssertEqual(found.sensitive != nil, sensitive, mode)
            XCTAssertEqual(made.hasSensitive, sensitive, mode)
            if sensitive { XCTAssertFalse(found.sensitive?.isEmpty ?? true) }
        }
    }

    func testDefaultAndManualAreClaudesDefaultModeAndAreAskedForByName() throws {
        for spelling in ["default", "manual"] {
            let made = try options("[claude]\npermission_mode = \"\(spelling)\"")
            let mode = try option(made, "fx-lead", .permissionMode)
            XCTAssertEqual(mode.values, ["default"], spelling)
            XCTAssertEqual(mode.origin, .project)
            XCTAssertNil(mode.sensitive)
            // Without the flag Claude takes the mode of the repository's own settings, which can be acceptEdits.
            XCTAssertEqual(made.arguments(role: "fx-lead"), ["--permission-mode", "default"], spelling)
            XCTAssertNotNil(made.fingerprint, "It is still something the file sets")
        }
        XCTAssertEqual(try options("[claude]\npermission_mode = \"default\"").fingerprint,
                       try options("[claude]\npermission_mode = \"manual\"").fingerprint, "The same start")
        // A role that goes back to the default over a project that relaxes it is not relaxed.
        let made = try options("[claude]\npermission_mode = \"acceptEdits\"\n[roles.fx-dev]\npermission_mode = \"manual\"")
        XCTAssertNotNil(try option(made, "fx-lead", .permissionMode).sensitive)
        XCTAssertNil(try option(made, "fx-dev", .permissionMode).sensitive)
        XCTAssertEqual(made.arguments(role: "fx-dev"), ["--permission-mode", "default"])
        XCTAssertEqual(made.arguments(role: "fx-lead"), ["--permission-mode", "acceptEdits"])
    }

    func testAllowedToolsAreSensitiveAndTheRestrictingOptionsAreNot() throws {
        XCTAssertNotNil(try option(try options("[claude]\nallowed_tools = [\"Bash(git *)\"]"), "fx-lead", .allowedTools).sensitive)
        XCTAssertNil(try option(try options("[claude]\nallowed_tools = []"), "fx-lead", .allowedTools).sensitive)
        XCTAssertFalse(try options("[claude]\npermission_mode = \"plan\"\ndisallowed_tools = [\"Bash\"]\ntools = [\"Read\"]").hasSensitive)
    }

    func testAnAgentIsSensitiveAndSaysItsFileIsNotCovered() throws {
        let made = try options("[roles.fx-dev]\nagent = \"reviewer\"")
        XCTAssertEqual(try option(made, "fx-dev", .agent).sensitive,
                       "runs .claude/agents/reviewer.md from the repository; its tools and permissions are not shown here")
        XCTAssertTrue(made.hasSensitive)
    }

    func testADirectoryIsSensitiveOnlyOutsideTheRepository() throws {
        let made = try options("""
        [claude]
        add_dir = ["docs", "./a/../b", "/repo/vendor"]
        [roles.fx-dev]
        add_dir = ["../scratch", "../../../outside"]
        """)
        // The lead's checkout is the repository itself.
        let lead = try option(made, "fx-lead", .addDir)
        XCTAssertEqual(lead.values, ["/repo/docs", "/repo/b", "/repo/vendor"])
        XCTAssertNil(lead.sensitive)
        // The developer's is /repo/.worktrees/fx-dev: its sibling is inside, a level up is not.
        let dev = try option(made, "fx-dev", .addDir)
        XCTAssertEqual(dev.values, ["/repo/.worktrees/scratch", "/outside"])
        XCTAssertTrue(dev.sensitive?.contains("/outside") ?? false)
        XCTAssertFalse(dev.sensitive?.contains("scratch") ?? true, "Only the paths outside are named")
        XCTAssertTrue(made.hasSensitive)
        // A path that merely starts like the repository's is another directory.
        XCTAssertNotNil(try option(try options("[claude]\nadd_dir = [\"/repository\", \"/repo-two\"]"), "fx-lead", .addDir).sensitive)
        XCTAssertNotNil(try option(try options("[claude]\nadd_dir = [\"/\"]"), "fx-lead", .addDir).sensitive)
        XCTAssertNil(try option(try options("[claude]\nadd_dir = [\"/repo\"]"), "fx-lead", .addDir).sensitive)
    }

    func testADirectoryThatCannotBeResolvedCountsAsOutside() throws {
        let parsed = CrewClaudeOptions.parse("[claude]\nadd_dir = [\"docs\"]", roleNames: ["fx-lead"])
        let made = CrewClaudeOptions.make(parsed.source, manifest: try crew(), canonical: { _ in nil })
        XCTAssertNotNil(try option(made, "fx-lead", .addDir).sensitive)
    }

    func testADirectoryWithAPartThatIsNotThereYetIsSensitiveWhereverItPoints() throws {
        // The worktree of a role is made by the start, so its add_dir cannot be looked at yet.
        let missing = CrewClaudeOptions.Resolved(path: "/repo/.worktrees/fx-dev/escape", complete: false)
        let parsed = CrewClaudeOptions.parse("[roles.fx-dev]\nadd_dir = [\"escape\", \"/repo/docs\"]", roleNames: ["fx-dev"])
        let made = CrewClaudeOptions.make(parsed.source, manifest: try crew(), canonical: { path in
            path.hasSuffix("escape") ? missing : .init(path: path, complete: true)
        })
        let found = try option(made, "fx-dev", .addDir)
        XCTAssertEqual(found.sensitive, "/repo/.worktrees/fx-dev/escape does not exist yet; where it points is checked at start")
        XCTAssertEqual(found.values, ["/repo/.worktrees/fx-dev/escape", "/repo/docs"])
        XCTAssertTrue(try XCTUnwrap(made.summary).needsConfirmation)
        // Outside and missing say both.
        let both = CrewClaudeOptions.make(parsed.source, manifest: try crew(), canonical: { path in
            path.hasSuffix("escape") ? .init(path: "/elsewhere/escape", complete: false) : .init(path: path, complete: true)
        })
        XCTAssertTrue(try XCTUnwrap(try option(both, "fx-dev", .addDir).sensitive).contains("outside the repository"))
    }

    func testARelativeDirectoryOfARoleWhoseWorktreeDoesNotExistYetNeedsConfirmationWithRealPaths() throws {
        // `escape` may be a link committed on the base branch, which the start checks out.
        let base = try temporary()
        try FileManager.default.createDirectory(atPath: base + "/repo/.worktrees", withIntermediateDirectories: true)
        let parsed = CrewClaudeOptions.parse("[roles.fx-dev]\nadd_dir = [\"escape\"]", roleNames: ["fx-dev"])
        let made = CrewClaudeOptions.make(parsed.source, manifest: try crew(root: base + "/repo"))
        XCTAssertTrue(try XCTUnwrap(made.summary).needsConfirmation)
        let found = try option(made, "fx-dev", .addDir)
        XCTAssertEqual(found.values, [base + "/repo/.worktrees/fx-dev/escape"])
        XCTAssertTrue(found.sensitive?.contains("does not exist yet") ?? false, "\(String(describing: found.sensitive))")
        // The same entry of the lead, who works in the repository itself, is not sensitive once it exists.
        try FileManager.default.createDirectory(atPath: base + "/repo/docs", withIntermediateDirectories: true)
        let lead = CrewClaudeOptions.make(CrewClaudeOptions.parse("[roles.fx-lead]\nadd_dir = [\"docs\"]", roleNames: ["fx-lead"]).source,
                                          manifest: try crew(root: base + "/repo"))
        XCTAssertNil(try option(lead, "fx-lead", .addDir).sensitive)
    }

    func testRealPathsAreResolvedThroughLinksAndDotDot() throws {
        let base = try temporary()
        let fm = FileManager.default
        try fm.createDirectory(atPath: base + "/repo/docs", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: base + "/elsewhere/deep", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: base + "/repo/out", withDestinationPath: base + "/elsewhere/deep")
        try fm.createSymbolicLink(atPath: base + "/repo/in", withDestinationPath: base + "/repo/docs")
        try fm.createSymbolicLink(atPath: base + "/repo/dangling", withDestinationPath: base + "/missing")
        func resolved(_ path: String) -> [String]? {
            CrewClaudeOptions.canonicalPath(path).map { [$0.path, "\($0.complete)"] }
        }
        XCTAssertEqual(resolved(base + "/repo/docs/../docs"), [base + "/repo/docs", "true"])
        XCTAssertEqual(resolved(base + "/repo/in"), [base + "/repo/docs", "true"])
        XCTAssertEqual(resolved(base + "/repo/out"), [base + "/elsewhere/deep", "true"])
        // `..` after a link goes to the link's target, not to the repository.
        XCTAssertEqual(resolved(base + "/repo/out/.."), [base + "/elsewhere", "true"])
        // A part that is not there is kept as written, and said to be missing.
        XCTAssertEqual(resolved(base + "/repo/new/place"), [base + "/repo/new/place", "false"])
        XCTAssertNil(resolved(base + "/repo/dangling/x"))
        XCTAssertNil(resolved("relative"))
        XCTAssertEqual(resolved("/"), ["/", "true"])

        // A directory of the repository that is a link out of it is outside.
        let root = base + "/repo"
        let parsed = CrewClaudeOptions.parse("[claude]\nadd_dir = [\"docs\", \"in\", \"out\", \"out/../../repo\"]", roleNames: ["fx-lead"])
        let made = CrewClaudeOptions.make(parsed.source, manifest: try crew(root: root))
        let found = try option(made, "fx-lead", .addDir)
        XCTAssertEqual(found.values, [root + "/docs", root + "/docs", base + "/elsewhere/deep", root])
        XCTAssertEqual(found.sensitive, "gives access to \(base)/elsewhere/deep, outside the repository")
    }

    // MARK: Refused

    func testOptionsThatRunCodeOrSkipPermissionsAreRefused() {
        for key in ["settings", "mcp_config", "mcp-config", "agents", "plugin_dir", "plugin-dir", "--settings",
                    "dangerously_skip_permissions", "dangerously-skip-permissions", "--dangerously-skip-permissions"] {
            for table in ["claude", "roles.fx-dev"] {
                let found = problems("[\(table)]\n\"\(key)\" = \"x\"")
                XCTAssertEqual(found.count, 1, "\(table) \(key): \(found)")
                XCTAssertTrue(found.first?.contains("not supported") ?? false, "\(key): \(found)")
            }
        }
        XCTAssertTrue(problems("[claude]\nsettings = \"x\"")[0].hasPrefix("claude.settings: not supported"))
        XCTAssertTrue(problems("[claude]\npermission_mode = \"bypassPermissions\"")[0].contains("not supported"))
        XCTAssertTrue(problems("[claude]\npermission_mode = \"dangerously-skip-permissions\"")[0].contains("not supported"))
    }

    func testBadValuesAndKeysSayWhichAndWhere() {
        XCTAssertEqual(problems("[claude]\npermission_mode = \"yolo\"")[0],
                       "claude.permission_mode: expected one of default, manual, acceptEdits, auto, plan, dontAsk")
        XCTAssertEqual(problems("[claude]\npermission_mode = 3")[0], "claude.permission_mode: expected a string")
        XCTAssertEqual(problems("[claude]\nallowed-tools = []")[0], "claude.allowed-tools: unknown key; write allowed_tools")
        XCTAssertEqual(problems("[claude]\npermission-mode = \"plan\"")[0], "claude.permission-mode: unknown key; write permission_mode")
        XCTAssertTrue(problems("[claude]\nmodel = \"x\"")[0].hasPrefix("claude.model: unknown key (expected permission_mode"))
        XCTAssertEqual(problems("[roles.ghost]\nagent = \"a\"")[0], "roles.ghost: no such role in .herdr/crew.toml")
        XCTAssertEqual(problems("[extra]\n")[0], "extra: unknown table (expected claude or roles)")
        XCTAssertEqual(problems("claude = 3")[0], "claude: expected a table")
        XCTAssertEqual(problems("[[roles]]\nname = \"fx-dev\"")[0], "roles: expected tables named after roles, as [roles.<name>]")
        XCTAssertEqual(problems("[roles]\nfx-dev = 3")[0], "roles.fx-dev: expected a table")
        XCTAssertEqual(problems("[claude]\nallowed_tools = \"Edit\"")[0], "claude.allowed_tools: expected a list of strings")
        XCTAssertEqual(problems("[claude]\nallowed_tools = [1]")[0], "claude.allowed_tools: expected a list of strings")
        XCTAssertEqual(problems("[claude]\nagent = \"has space\"")[0],
                       "claude.agent: expected the name of an agent in .claude/agents (letters, digits, . _ : -)")
        XCTAssertTrue(problems("not toml [")[0].count > 0)
    }

    func testAnEntryThatClaudeCouldReadAsAFlagOrThatBreaksALineIsRefused() {
        for entry in ["--settings", "-x", "", "a\\nb", "a\\u0000b", "tab\\there", String(repeating: "x", count: 600)] {
            let found = problems("[claude]\nallowed_tools = [\"ok\", \"\(entry)\"]")
            XCTAssertEqual(found.count, 1, "\(entry.prefix(12)): \(found)")
        }
        XCTAssertTrue(problems("[claude]\ndisallowed_tools = [\"-a\"]")[0].contains("starts with -"))
        XCTAssertTrue(problems("[claude]\ntools = [\"--x\"]")[0].contains("flag"))
        XCTAssertTrue(problems("[claude]\nadd_dir = [\"~/work\"]")[0].contains("not with ~"))
        XCTAssertTrue(problems("[claude]\nadd_dir = [\"-x\"]")[0].contains("flag"))
        let many = (0...CrewClaudeOptions.maxEntries).map { "\"t\($0)\"" }.joined(separator: ", ")
        XCTAssertEqual(problems("[claude]\nallowed_tools = [\(many)]")[0], "claude.allowed_tools: at most 64 entries")
        for name in ["reviewer", "a", "x.y_z:1-2", "R2"] { XCTAssertTrue(CrewClaudeOptions.validAgent(name), name) }
        for name in ["", "-a", ".a", "a b", "a/b", "a\"b", String(repeating: "a", count: 65)] { XCTAssertFalse(CrewClaudeOptions.validAgent(name), name) }
    }

    func testEveryProblemIsReportedInFileOrder() {
        let found = problems("""
        [roles.ghost]
        [claude]
        permission_mode = "yolo"
        settings = "x"
        """)
        XCTAssertEqual(found.count, 3)
        XCTAssertTrue(found[0].hasPrefix("roles.ghost"))
        XCTAssertTrue(found[1].hasPrefix("claude.permission_mode"))
        XCTAssertTrue(found[2].hasPrefix("claude.settings"))
    }

    // MARK: Loading

    func testLoadingReadsTheSiblingFileOfTheCheckout() throws {
        let root = try temporary()
        let manifest = try crew(root: root)
        let unset = try CrewClaudeOptions.load(root: root, manifest: manifest)
        XCTAssertEqual(unset.arguments(role: "fx-dev"), ["--permission-mode", "auto"], "No file: the default mode")
        XCTAssertEqual(unset, CrewClaudeOptions.make(CrewClaudeOptions.Source(), manifest: manifest))
        XCTAssertNotNil(unset.fingerprint)
        try FileManager.default.createDirectory(atPath: root + "/.herdr", withIntermediateDirectories: true)
        try "[roles.fx-dev]\npermission_mode = \"auto\"\n".write(toFile: root + "/" + CrewClaudeOptions.file, atomically: true, encoding: .utf8)
        let loaded = try CrewClaudeOptions.load(root: root, manifest: manifest)
        XCTAssertEqual(loaded.arguments(role: "fx-dev"), ["--permission-mode", "auto"])
        XCTAssertNotNil(loaded.fingerprint)
    }

    func testAFileThatCannotBeUsedFailsWithItsPathLineAndColumn() throws {
        let root = try temporary()
        let manifest = try crew(root: root)
        try FileManager.default.createDirectory(atPath: root + "/.herdr", withIntermediateDirectories: true)
        let path = root + "/" + CrewClaudeOptions.file
        try "[claude]\n\n  settings = \"x\"\n".write(toFile: path, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CrewClaudeOptions.load(root: root, manifest: manifest)) { error in
            XCTAssertTrue("\(error)".hasPrefix("\(path):3:3: claude.settings: not supported"), "\(error)")
        }
        try Data([0xff, 0xfe]).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try CrewClaudeOptions.load(root: root, manifest: manifest)) { error in
            XCTAssertTrue("\(error)".contains("not valid UTF-8"), "\(error)")
        }
        try Data(repeating: 0x20, count: CrewClaudeOptions.maxBytes + 1).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try CrewClaudeOptions.load(root: root, manifest: manifest))
        // A link in its place is not followed.
        try FileManager.default.removeItem(atPath: path)
        try "[claude]\nagent = \"a\"\n".write(toFile: root + "/elsewhere.toml", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: root + "/elsewhere.toml")
        XCTAssertThrowsError(try CrewClaudeOptions.load(root: root, manifest: manifest))
    }

    // MARK: Fingerprint

    func testTheDigestIsSHA256() {
        XCTAssertEqual(CrewClaudeOptions.sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(CrewClaudeOptions.sha256(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testTheFingerprintCoversEveryOptionOfEveryRole() throws {
        let base = """
        [claude]
        permission_mode = "plan"
        [roles.fx-dev]
        allowed_tools = ["Edit"]
        add_dir = ["/shared"]
        """
        let fingerprint = try XCTUnwrap(try options(base).fingerprint)
        XCTAssertEqual(fingerprint.count, 64)
        XCTAssertEqual(try options(base).fingerprint, fingerprint, "Stable")
        for changed in [
            base.replacingOccurrences(of: "plan", with: "acceptEdits"),
            base.replacingOccurrences(of: "Edit\"", with: "Edit\", \"Bash\""),
            base.replacingOccurrences(of: "/shared", with: "/other"),
            base + "\ndisallowed_tools = [\"WebFetch\"]",
            base + "\n[roles.fx-lead]\nagent = \"a\"",
            base.replacingOccurrences(of: "[roles.fx-dev]", with: "[roles.fx-lead]"),
        ] {
            XCTAssertNotEqual(try options(changed).fingerprint, fingerprint, changed)
        }
    }

    func testTheFingerprintIgnoresWhereAValueIsWrittenAndHowTheFileIsOrdered() throws {
        let one = try options("""
        [roles.fx-dev]
        allowed_tools = ["Edit"]
        permission_mode = "auto"
        [roles.fx-lead]
        permission_mode = "auto"
        """)
        let other = try options("""
        [roles.fx-lead]
        permission_mode = "auto"
        [claude]
        permission_mode = "auto"
        [roles.fx-dev]
        permission_mode = "auto"
        allowed_tools = ["Edit"]
        """)
        XCTAssertEqual(one.fingerprint, other.fingerprint, "The same options for the same roles")
        // The order of a list is part of it.
        XCTAssertNotEqual(try options("[claude]\nallowed_tools = [\"a\", \"b\"]").fingerprint,
                          try options("[claude]\nallowed_tools = [\"b\", \"a\"]").fingerprint)
        // A path is what it resolves to.
        XCTAssertEqual(try options("[claude]\nadd_dir = [\"/x/../shared\"]").fingerprint,
                       try options("[claude]\nadd_dir = [\"/shared\"]").fingerprint)
    }

    // MARK: A claude without auto (#505)

    func testWithoutAutoTheDefaultModeIsLeftToClaudeAndTheCrewIsToldSo() throws {
        let made = try options("", autoMode: .notOffered)
        for role in ["fx-lead", "fx-dev"] {
            XCTAssertEqual(made.arguments(role: role), [], "No flag: Claude's configured default mode, as this claude would exit on auto")
            XCTAssertNil(made.roles.first { $0.name == role }?.options.first { $0.key == .permissionMode }, role)
        }
        XCTAssertEqual(made.notices, [CrewClaudeOptions.noAutoNotice])
        XCTAssertEqual(CrewClaudeOptions.noAutoNotice,
                       "this claude has no auto mode; roles start in Claude's default mode. Update claude to start them in auto.")
        XCTAssertFalse(made.hasSensitive, "Nothing relaxed is nothing to confirm")
        XCTAssertNil(made.fingerprint)
        XCTAssertNil(made.summary)
        XCTAssertEqual(made.roles.map(\.name), ["fx-lead", "fx-dev"], "Still the crew's Claude roles")
        // What is written still starts as written; only the default is dropped.
        let mixed = try options("[roles.fx-lead]\npermission_mode = \"plan\"\n[roles.fx-dev]\nallowed_tools = [\"Read\"]", autoMode: .notOffered)
        XCTAssertEqual(mixed.arguments(role: "fx-lead"), ["--permission-mode", "plan"])
        XCTAssertEqual(mixed.arguments(role: "fx-dev"), ["--allowed-tools", "Read"])
        XCTAssertEqual(mixed.notices, [CrewClaudeOptions.noAutoNotice], "fx-dev still got the default left out")
        let project = try options("[claude]\npermission_mode = \"default\"", autoMode: .notOffered)
        XCTAssertEqual(project.arguments(role: "fx-lead"), ["--permission-mode", "default"])
        XCTAssertEqual(project.notices, [], "Nothing was left out")
        // Offered or unknown is the default as ever.
        for mode in [CrewClaudeOptions.AutoMode.offered, .unknown] {
            let made = try options("", autoMode: mode)
            XCTAssertEqual(made.arguments(role: "fx-lead"), ["--permission-mode", "auto"], "\(mode)")
            XCTAssertEqual(made.notices, [])
        }
        XCTAssertEqual(CrewClaudeOptions.none.notices, [], "No Claude role: nothing to say")
        XCTAssertEqual(try options("", autoMode: .notOffered).fingerprint, nil)
    }

    func testAnAutoThatTheFileSetsIsAnErrorWithoutAutoAndNotALaunchThatExits() throws {
        let root = try temporary()
        try FileManager.default.createDirectory(atPath: root + "/.herdr", withIntermediateDirectories: true)
        let manifest = try crew(root: root)
        func load(_ text: String?, _ mode: CrewClaudeOptions.AutoMode) throws -> CrewClaudeOptions {
            let path = root + "/" + CrewClaudeOptions.file
            if let text { try text.write(toFile: path, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(atPath: path) }
            return try CrewClaudeOptions.load(root: root, manifest: manifest, autoMode: mode)
        }
        for text in ["[claude]\npermission_mode = \"auto\"", "[roles.fx-dev]\npermission_mode = \"auto\""] {
            XCTAssertThrowsError(try load(text, .notOffered), text) {
                XCTAssertTrue("\($0)".contains("this claude has no auto mode: update it, or set permission_mode"), "\($0)")
                XCTAssertTrue("\($0)".contains(CrewClaudeOptions.file), "\($0)")
            }
            XCTAssertNoThrow(try load(text, .offered))
            XCTAssertNoThrow(try load(text, .unknown), "An unreadable help passes auto, as before")
        }
        // An auto that another mode replaces is not used, so it is no error.
        XCTAssertNoThrow(try load("[claude]\npermission_mode = \"auto\"\n[roles.fx-lead]\npermission_mode = \"plan\"\n[roles.fx-dev]\npermission_mode = \"plan\"", .notOffered))
        // No file, or one that sets other things: the default is dropped, not refused.
        XCTAssertEqual(try load(nil, .notOffered).arguments(role: "fx-lead"), [])
        XCTAssertEqual(try load("[claude]\ntools = []", .notOffered).arguments(role: "fx-lead"), ["--tools", ""])
    }

    func testTheDefaultModeIsInTheFingerprintSoACrewIsAskedOnceWhenItArrives() throws {
        let unset = try XCTUnwrap(try options("").fingerprint)
        // The same start as asking for it by name: nothing else would differ.
        XCTAssertEqual(try options("[claude]\npermission_mode = \"auto\"").fingerprint, unset)
        XCTAssertNotEqual(try options("[claude]\npermission_mode = \"plan\"").fingerprint, unset)
        XCTAssertNotEqual(try options("[claude]\npermission_mode = \"default\"").fingerprint, unset)
        // A file that sets only tools has the default mode in its digest too, so what it confirmed before changes.
        XCTAssertEqual(try options("[claude]\nallowed_tools = [\"Read\"]").fingerprint,
                       try options("[claude]\nallowed_tools = [\"Read\"]\npermission_mode = \"auto\"").fingerprint)
        // And the digest is not what an old wooloo wrote for a crew with no options: there was none.
        XCTAssertEqual(unset.count, 64)
    }

    func testWhatThePersonWritesStillWinsOverTheDefaultMode() throws {
        // A project default of `default`: Claude's own mode, asked for by name, so the repository's settings do not decide.
        let project = try options("[claude]\npermission_mode = \"default\"")
        XCTAssertEqual(project.arguments(role: "fx-lead"), ["--permission-mode", "default"])
        XCTAssertEqual(project.arguments(role: "fx-dev"), ["--permission-mode", "default"])
        XCTAssertEqual(try option(project, "fx-lead", .permissionMode).origin, .project)
        XCTAssertFalse(project.hasSensitive, "Nothing relaxed is nothing to confirm")
        // `manual` is the same start.
        XCTAssertEqual(try options("[claude]\npermission_mode = \"manual\"").arguments(role: "fx-lead"), ["--permission-mode", "default"])
        // A role's own mode over the default, the other role keeping wooloo's.
        let role = try options("[roles.fx-lead]\npermission_mode = \"plan\"")
        XCTAssertEqual(role.arguments(role: "fx-lead"), ["--permission-mode", "plan"])
        XCTAssertEqual(try option(role, "fx-lead", .permissionMode).origin, .role)
        XCTAssertEqual(role.arguments(role: "fx-dev"), ["--permission-mode", "auto"])
        XCTAssertEqual(try option(role, "fx-dev", .permissionMode).origin, .woolooDefault)
        XCTAssertTrue(role.hasSensitive, "fx-dev still has the default")
        // The other modes pass as they do today.
        for mode in ["acceptEdits", "dontAsk", "plan", "auto"] {
            XCTAssertEqual(try options("[claude]\npermission_mode = \"\(mode)\"").arguments(role: "fx-lead"), ["--permission-mode", mode], mode)
        }
        // bypassPermissions stays out.
        XCTAssertTrue(problems("[claude]\npermission_mode = \"bypassPermissions\"")[0].contains("not supported"))
    }

    func testTheSummaryListsWhatEachRoleStartsWith() throws {
        let made = try options("[roles.fx-dev]\npermission_mode = \"acceptEdits\"\nallowed_tools = [\"Read\", \"Edit\"]")
        let summary = try XCTUnwrap(made.summary)
        XCTAssertEqual(summary.fingerprint, made.fingerprint)
        XCTAssertEqual(summary.roles.map(\.name), ["fx-lead", "fx-dev"])
        XCTAssertEqual(summary.roles[0].options.map(\.key), ["permission_mode"])
        XCTAssertEqual(summary.roles[0].options[0].origin, "wooloo")
        XCTAssertEqual(summary.roles[1].options.map(\.key), ["permission_mode", "allowed_tools"])
        XCTAssertTrue(summary.hasSensitive)
        XCTAssertTrue(summary.needsConfirmation)
        var accepted = summary
        accepted.accepted = true
        XCTAssertFalse(accepted.needsConfirmation)
        XCTAssertFalse(try XCTUnwrap(try options("[claude]\npermission_mode = \"plan\"").summary).needsConfirmation)
        // It goes in the plan's reply and comes out unchanged.
        let data = try JSONEncoder().encode(summary)
        XCTAssertEqual(try JSONDecoder().decode(CrewClaudeSummary.self, from: data), summary)
        let option = summary.roles[1].options[1]
        XCTAssertEqual(option.title, "Allowed tools")
        XCTAssertEqual(option.valueText, "Read, Edit")
        XCTAssertEqual(option.originText, "set for this role")
        XCTAssertEqual(summary.roles[0].options[0].originText, "wooloo default")
        XCTAssertEqual(summary.roles[0].options[0].valueText, "auto")
        XCTAssertEqual(CrewClaudeSummary.Option(key: "tools", values: [], origin: "project", sensitive: nil).valueText, "none")
    }

    // MARK: In the plan

    func testThePlanGivesARoleItsOptionsAfterItsModelAndBeforeTheSkillsDirectory() throws {
        let text = manifestText + "\n[claude]\nmodel = \"opus\"\n"
        let root = "/repo"
        guard case .success(let parsed) = CrewManifest.parse(text: text, root: root) else { return XCTFail("manifest") }
        var environment = CrewPlanner.Environment()
        XCTAssertEqual(CrewPlanner.agentArguments(parsed, environment, "fx-dev"), ["--model", "opus"])
        environment.claude = try options("[roles.fx-dev]\npermission_mode = \"plan\"\nadd_dir = [\"/shared\"]")
        XCTAssertEqual(CrewPlanner.agentArguments(parsed, environment, "fx-dev"),
                       ["--model", "opus", "--permission-mode", "plan", "--add-dir", "/shared"])
        environment.skillInstalled = true
        XCTAssertEqual(CrewPlanner.agentArguments(parsed, environment, "fx-dev"),
                       ["--model", "opus", "--permission-mode", "plan", "--add-dir", "/shared", "--add-dir", "/repo"])
        // An extra instance has its role's options, and the lead, who has none set, the model and wooloo's default mode.
        XCTAssertEqual(Array(CrewPlanner.agentArguments(parsed, environment, "fx-dev-2").prefix(4)), ["--model", "opus", "--permission-mode", "plan"])
        XCTAssertEqual(CrewPlanner.agentArguments(parsed, environment, "fx-lead"), ["--model", "opus", "--permission-mode", "auto"])
    }

    func testTheTokenIsTheHelpersWithoutOptionsAndChangesWithThem() throws {
        let plan = CrewPlan()
        let state = CrewPlanState(workspace: nil, agents: [])
        let plain = CrewPlanner.token(revision: "abc", plan: plan, warnings: [], state: state)
        XCTAssertEqual(CrewPlanner.token(revision: "abc", plan: plan, warnings: [], state: state, claude: nil), plain)
        let first = CrewPlanner.token(revision: "abc", plan: plan, warnings: [], state: state, claude: "f1")
        XCTAssertNotEqual(first, plain)
        XCTAssertNotEqual(CrewPlanner.token(revision: "abc", plan: plan, warnings: [], state: state, claude: "f2"), first)
        XCTAssertEqual(CrewPlanner.token(revision: "abc", plan: plan, warnings: [], state: state, claude: "f1"), first)
    }
}
