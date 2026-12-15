import XCTest
@testable import wooloo

/// Crews that the helper (herdr-crew with wooloo's patch) started, taken over by the native start:
/// what a conversation is named (`CrewConversationNames`), which crews keep the helper's names, and
/// the older label sets a plan still reads. The launcher end of it is in CrewLauncherTests.
final class CrewAdoptionTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories = []
        super.tearDown()
    }

    private func makeDirectory() throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-adopt-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        directories.append(url)
        return try XCTUnwrap(realpath(url.path, nil).map { String(cString: $0) })
    }

    // MARK: The names file

    private let one = "11111111-1111-4111-8111-111111111111"
    private let two = "22222222-2222-4222-8222-222222222222"

    func testTheNameOfAConversationIsItsRoleOnlyWhenWoolooStartedIt() {
        XCTAssertEqual(CrewConversationNames.name(role: "fx-dev", conversation: one, readable: true), "fx-dev")
        XCTAssertEqual(CrewConversationNames.name(role: "fx-dev", conversation: one, readable: false), "fx-dev-\(one)")
    }

    func testAConversationIsNotedUnderTheSessionsLockAndTheSessionsFileIsLeftAlone() throws {
        let common = try makeDirectory()
        try CrewPlanSessions.record(commonDirectory: common, name: "fx-lead", agent: "claude", session: one)
        let sessions = try Data(contentsOf: URL(fileURLWithPath: common + "/" + CrewPlanSessions.file))

        try CrewConversationNames.mark(commonDirectory: common, conversation: one)
        try CrewConversationNames.mark(commonDirectory: common, conversation: two)
        try CrewConversationNames.mark(commonDirectory: common, conversation: one)
        let path = common + "/" + CrewConversationNames.file
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), """
        {
          "version": 1,
          "native": [
            "\(one)",
            "\(two)"
          ]
        }

        """)
        XCTAssertEqual(CrewConversationNames.read(path: path), [one, two])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: common + "/" + CrewPlanSessions.file)), sessions,
                       "The helper's sessions file keeps its own format")
        XCTAssertTrue(FileManager.default.fileExists(atPath: common + "/" + CrewPlanSessions.lockFile))

        // Another writer holding the sessions lock makes it wait, and give up.
        let held = try CrewProjectLock(commonDirectory: common, fileName: CrewPlanSessions.lockFile, wait: 1)
        defer { held.release() }
        XCTAssertThrowsError(try CrewConversationNames.mark(commonDirectory: common, conversation: "33333333-3333-4333-8333-333333333333")) {
            XCTAssertEqual($0 as? CrewPlanSessions.WriteFailure, .init(message: "the session record is busy"))
        }
        XCTAssertEqual(CrewConversationNames.read(path: path), [one, two], "Nothing was written")
    }

    func testAFileThatCannotBeReadCountsAsAbsentSoEveryConversationKeepsTheHelpersName() throws {
        let common = try makeDirectory()
        let path = common + "/" + CrewConversationNames.file
        func make(_ text: String) throws { try text.write(toFile: path, atomically: true, encoding: .utf8) }
        let broken = [
            "", "{", "[]", "null",
            #"{"version":2,"native":["\#(one)"]}"#,
            #"{"native":["\#(one)"]}"#,
            #"{"version":1}"#,
            #"{"version":1,"native":"\#(one)"}"#,
            #"{"version":1,"native":[7]}"#,
            // One entry that is not safe to type spoils the file: half of it is not believed.
            #"{"version":1,"native":["\#(one)","x; touch /tmp/pwned"]}"#,
            #"{"version":1,"native":["\#(one)",""]}"#,
        ]
        for text in broken {
            try make(text)
            XCTAssertEqual(CrewConversationNames.read(path: path), [], "\(text)")
        }
        try make(#"{"version":1,"native":["\#(one)"]}"#)
        XCTAssertEqual(CrewConversationNames.read(path: path), [one])

        // Not a regular file, a link, or larger than any file it writes.
        try FileManager.default.removeItem(atPath: path)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        XCTAssertEqual(CrewConversationNames.read(path: path), [])
        try FileManager.default.removeItem(atPath: path)
        try make(#"{"version":1,"native":["\#(one)"]}"#)
        let link = common + "/link.json"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        XCTAssertEqual(CrewConversationNames.read(path: link), [])
        try make(String(repeating: " ", count: CrewConversationNames.maxFile + 1) + #"{"version":1,"native":[]}"#)
        XCTAssertEqual(CrewConversationNames.read(path: path), [])
        XCTAssertEqual(CrewConversationNames.read(path: common + "/missing.json"), [])

        // A corrupt file is replaced by the next note, not extended: what it said is gone.
        try make("{")
        try CrewConversationNames.mark(commonDirectory: common, conversation: two)
        XCTAssertEqual(CrewConversationNames.read(path: path), [two])
        // Something that is no file in its place is not overwritten.
        try FileManager.default.removeItem(atPath: path)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
        XCTAssertThrowsError(try CrewConversationNames.mark(commonDirectory: common, conversation: one))
        XCTAssertThrowsError(try CrewConversationNames.mark(commonDirectory: common, conversation: "x; rm -rf ~"))
    }

    func testOnlyTheNewestConversationsAreKept() throws {
        let common = try makeDirectory()
        let ids = (0..<(CrewConversationNames.keep + 3)).map { String(format: "00000000-0000-4000-8000-%012d", $0) }
        for id in ids { try CrewConversationNames.mark(commonDirectory: common, conversation: id) }
        let kept = CrewConversationNames.read(path: common + "/" + CrewConversationNames.file)
        XCTAssertEqual(kept, Array(ids.suffix(CrewConversationNames.keep)))
    }

    // MARK: Which crews keep the helper's names

    private let manifestText = """
    version = 1
    start_message = "Hello."

    [workspace]
    label = "fx"

    [board]
    tab = "fx-status"
    writer = "fx-lead"

    [[roles]]
    name = "fx-lead"
    prompt = "Lead."

    [[roles]]
    name = "fx-dev"
    prompt = "Dev."
    """

    private func manifest(_ root: String) throws -> CrewManifest {
        switch CrewManifest.parse(text: manifestText, root: root) {
        case .success(let manifest): return manifest
        case .failure(let errors): throw XCTSkip("manifest refused: \(errors)")
        }
    }

    /// A role's terminal as the planner reads it. A live agent has a foreground program that is not its shell.
    private func terminal(_ address: String, role: String, crew: String, session: String? = nil, kind: String? = "claude",
                          agent: String? = nil, core: String? = "core", live: Bool = false, name: String? = nil,
                          created: UInt64 = 1, wooloo: String? = nil) -> CrewPlanTerminal {
        var labels = ["herdr.space": "space-1", "herdr.tab": "tab-\(address)", "crew.project": crew, "crew.tab": role]
        labels["crew.agent"] = agent ?? role
        if let kind { labels["crew.kind"] = kind }
        if let session { labels["crew.session"] = session }
        if let core { labels["crew.core"] = core }
        if let wooloo { labels["wooloo.space"] = wooloo }
        var foreground: CrewPlanTerminal.Foreground?
        if live {
            foreground = .init(pid: 9, name: "claude",
                               argv: ["claude", "--resume", session ?? "-"] + (name.map { ["-n", $0] } ?? []))
        } else {
            foreground = .init(pid: 1, name: "zsh", argv: ["zsh", "-l"])
        }
        return CrewPlanTerminal(address: address, state: "live", labels: labels, pid: 1, createdMs: created, cwd: nil,
                                foreground: foreground, statusApp: live ? "claude-code" : nil)
    }

    private func preview(_ terminals: [CrewPlanTerminal], root: String, environment: CrewPlanner.Environment = .init()) throws
        -> CrewPlanner.Preview {
        try CrewPlanner.preview(try manifest(root), manifestText: manifestText, terminals: terminals, appSpace: "space-1",
                                environment: environment)
    }

    func testANewCrewNamesItsConversationsAfterTheirRoles() throws {
        let root = try makeDirectory()
        let result = try preview([], root: root)
        XCTAssertEqual(result.plan.readableNames, ["fx-lead", "fx-dev"])
    }

    func testAConversationWoolooStartedResumesUnderItsRoleAndOneTheHelperStartedUnderItsOldName() throws {
        let root = try makeDirectory()
        var environment = CrewPlanner.Environment()
        environment.recorded = ["fx-lead": .init(kind: .claude, session: one), "fx-dev": .init(kind: .claude, session: two)]
        environment.nativeConversations = [one]
        let result = try preview([], root: root, environment: environment)
        XCTAssertEqual(result.actions.map { "\($0.role):\($0.action)" }, ["fx-lead:resume", "fx-dev:resume"])
        XCTAssertEqual(result.plan.readableNames, ["fx-lead"], "fx-dev's conversation is the helper's")
    }

    func testACrewHoldingAConversationTheHelperStartedNamesItsNewConversationsInTheHelpersWay() throws {
        let root = try makeDirectory()
        let crew = CrewPlanner.crewID(root: root)
        // The lead runs its helper-started conversation; the dev has none: its new one must be found by
        // the lead's prompt, which cites the helper's `wooloo-peer`.
        let running = [terminal("t1", role: "fx-lead", crew: crew, session: one, live: true, name: "fx-lead-\(one)")]
        let result = try preview(running, root: root)
        XCTAssertEqual(result.actions.map { "\($0.role):\($0.action)" }, ["fx-lead:running", "fx-dev:create"])
        XCTAssertEqual(result.plan.readableNames, [])
        // No name is shared with anything: nothing to warn of.
        var rival = terminal("t7", role: "x", crew: "", live: true, name: "fx-dev")
        rival.labels = [:]
        XCTAssertEqual(try preview(running + [rival], root: root).warnings, [])

        // The same conversation, started by wooloo, leaves the crew's names readable.
        var environment = CrewPlanner.Environment()
        environment.nativeConversations = [one]
        let native = try preview([terminal("t1", role: "fx-lead", crew: crew, session: one, live: true, name: "fx-lead")],
                                 root: root, environment: environment)
        XCTAssertEqual(native.plan.readableNames, ["fx-dev"])
        XCTAssertEqual(try preview([terminal("t1", role: "fx-lead", crew: crew, session: one, live: true, name: "fx-lead"), rival],
                                   root: root, environment: environment).warnings.count, 1,
                       "A readable name can be shared: SendMessage would not tell the two apart")
    }

    func testAConversationOnlyThePaneOrTheRecordKnowsStillMakesTheCrewHelperNamed() throws {
        let root = try makeDirectory()
        let crew = CrewPlanner.crewID(root: root)
        // A stopped tab whose label holds the helper's conversation.
        let stopped = [terminal("t1", role: "fx-lead", crew: crew, session: one)]
        let first = try preview(stopped, root: root)
        XCTAssertEqual(first.actions.map(\.action), ["resume", "create"])
        XCTAssertEqual(first.plan.readableNames, [])
        // A recorded session of a role whose tab is gone.
        var environment = CrewPlanner.Environment()
        environment.recorded = ["fx-lead": .init(kind: .claude, session: one)]
        XCTAssertEqual(try preview([], root: root, environment: environment).plan.readableNames, [])
        // A record of another agent is no conversation that gets a name.
        environment.recorded = ["fx-lead": .init(kind: .codex, session: one)]
        XCTAssertEqual(try preview([], root: root, environment: environment).plan.readableNames, ["fx-lead", "fx-dev"])
    }

    func testARecordedSessionOfARoleOutsideTheManifestDoesNotKeepTheCrewHelperNamed() throws {
        let root = try makeDirectory()
        var environment = CrewPlanner.Environment()
        environment.recorded = ["fx-gone": .init(kind: .claude, session: one)]
        XCTAssertEqual(try preview([], root: root, environment: environment).plan.readableNames, ["fx-lead", "fx-dev"])
    }

    func testTheConversationATerminalRunsComesFromItsOptionsAlone() {
        func conversation(_ argv: [String]) -> String? {
            CrewPlanner.claudeConversation(of: CrewPlanTerminal(address: "t1", foreground: .init(pid: 9, name: "claude", argv: argv)))
        }
        XCTAssertEqual(conversation(["claude", "--resume", one, "-n", "x"]), one)
        XCTAssertEqual(conversation(["claude", "--session-id", two, "--add-dir", "/r", "--", "go"]), two)
        XCTAssertEqual(conversation(["node", "/x/bin/claude", "--resume", one]), one)
        XCTAssertNil(conversation(["claude", "--add-dir", "/r", "--", "--resume", one]), "The message is not an option")
        XCTAssertNil(conversation(["claude", "--resume", one, "--fork-session"]), "A fork runs another conversation")
        XCTAssertNil(conversation(["zsh", "-l"]))
        XCTAssertNil(conversation(["claude", "--model", "sonnet"]))
    }

    func testAConversationThisPlanReplacesDoesNotKeepTheCrewHelperNamed() throws {
        let root = try makeDirectory()
        let crew = CrewPlanner.crewID(root: root)
        var environment = CrewPlanner.Environment()
        environment.fresh = true
        environment.recorded = ["fx-lead": .init(kind: .claude, session: one)]
        let stopped = [terminal("t1", role: "fx-lead", crew: crew, session: one), terminal("t2", role: "fx-dev", crew: crew, session: two)]
        let result = try preview(stopped, root: root, environment: environment)
        XCTAssertEqual(result.actions.map(\.action), ["new", "new"])
        XCTAssertEqual(result.plan.readableNames, ["fx-lead", "fx-dev"], "Their old prompts go with their old conversations")
    }

    // MARK: Older label sets

    func testATabWithoutItsKindResumesWhenAnAgentWasLaunchedInIt() throws {
        let root = try makeDirectory()
        let crew = CrewPlanner.crewID(root: root)
        // Before `crew.kind`, a launched role had `crew.agent` and `crew.session` alone.
        let older = [terminal("t1", role: "fx-lead", crew: crew, session: one, kind: nil),
                     terminal("t2", role: "fx-dev", crew: crew, session: two, kind: nil, agent: nil)]
        var tabless = older[1]
        tabless.labels["crew.agent"] = nil
        let result = try preview([older[0], tabless], root: root)
        // fx-dev never had an agent launched: nothing to resume; the helper warns and so does a start.
        XCTAssertEqual(result.actions.map { "\($0.role):\($0.action)" }, ["fx-lead:resume", "fx-dev:stopped"])
        XCTAssertEqual(result.plan.steps.compactMap { step -> String? in
            if case .resumeAgent(_, let name, let pane, _, let session) = step { "\(name) \(pane.text) \(session)" } else { nil }
        }, ["fx-lead t1 \(one)"])
        // A label that names another kind, or none we know, is not Claude's.
        var other = older[0]
        other.labels["crew.kind"] = "codex"
        XCTAssertEqual(try preview([other, tabless], root: root).actions.first?.action, "stopped")
        other.labels["crew.kind"] = ""
        XCTAssertEqual(try preview([other, tabless], root: root).actions.first?.action, "stopped")
    }

    func testATabBeforeItsCoreLabelResumesAndWarnsThatItCannotMessage() throws {
        let root = try makeDirectory()
        let crew = CrewPlanner.crewID(root: root)
        let bound = terminal("t1", role: "fx-lead", crew: crew, session: one)
        let unbound = terminal("t2", role: "fx-dev", crew: crew, session: two, core: nil)
        let result = try preview([bound, unbound], root: root)
        XCTAssertEqual(result.actions.map(\.action), ["resume", "resume"])
        XCTAssertEqual(result.warnings, ["tab fx-dev is not bound to this core (it has no crew.core label), so fx-dev cannot "
            + "message its peers; close the tab and start again to give fx-dev a new one"])
        // The tab is kept: nothing in the plan closes or replaces it.
        XCTAssertEqual(result.plan.actions.compactMap { step -> String? in
            if case .createTab(_, let label, _) = step { label } else { nil }
        }, [])
        // A running agent is not started again, so there is nothing to say about it.
        var running = unbound
        running.foreground = .init(pid: 9, name: "claude", argv: ["claude"])
        running.statusApp = "claude-code"
        XCTAssertEqual(try preview([bound, running], root: root).warnings, [])
    }

    func testNewTabsJoinTheWoolooSpaceOfTheCrewsOldestTerminal() {
        func at(_ address: String, created: UInt64?, space: String?) -> CrewPlanTerminal {
            var t = CrewPlanTerminal(address: address, labels: space.map { [CoreStructure.spaceLabel: $0] } ?? [:])
            t.createdMs = created
            return t
        }
        XCTAssertEqual(CrewPlanner.woolooSpace([at("t1", created: 9, space: "young"), at("t2", created: 3, space: "old"),
                                                at("t3", created: 1, space: nil)], wanted: "asked"), "old")
        XCTAssertEqual(CrewPlanner.woolooSpace([at("t1", created: nil, space: "undated"), at("t2", created: 5, space: "dated")],
                                               wanted: "asked"), "dated")
        XCTAssertEqual(CrewPlanner.woolooSpace([at("t1", created: 1, space: ""), at("t2", created: 2, space: nil)], wanted: "asked"),
                       "asked", "A crew of the helper without the label goes where it is asked")
        XCTAssertEqual(CrewPlanner.woolooSpace([], wanted: "asked"), "asked")
    }

    // MARK: The first message

    func testTheFirstMessageFollowsADoubleDashWhenAVariadicOptionComesBeforeIt() {
        func line(_ args: [String], resume: Bool = false, message: String? = "Go.") -> String {
            CrewLauncher.Run.launchLine(conversationName: "fx-dev", prompt: "/p", args: args, session: "s", resume: resume, message: message)
        }
        let head = "claude --session-id s -n fx-dev --append-system-prompt-file /p"
        XCTAssertEqual(line([]), "\(head) Go.")
        XCTAssertEqual(line(["--model", "sonnet"]), "\(head) --model sonnet Go.", "A line without one stays the helper's")
        for flag in ["--add-dir", "--allowed-tools", "--allowedTools", "--disallowed-tools", "--disallowedTools", "--tools"] {
            XCTAssertEqual(line(["--effort", "high", flag, "/r"]), "\(head) --effort high \(flag) /r -- Go.")
            XCTAssertEqual(line([flag, "/r", "--effort", "high"]), "\(head) \(flag) /r --effort high -- Go.")
        }
        // `--flag=value` takes no more words; a value that looks like the flag is separated too, which does no harm.
        XCTAssertEqual(line(["--model", "--add-dir"]), "\(head) --model --add-dir -- Go.")
        XCTAssertEqual(line(["--add-dir=/r"]), "\(head) '--add-dir=/r' Go.")
        // Nothing to separate: no message, or a resume, which has none.
        XCTAssertEqual(line(["--add-dir", "/r"], message: nil), "\(head) --add-dir /r")
        XCTAssertEqual(line(["--add-dir", "/r"], resume: true),
                       "claude --resume s -n fx-dev --append-system-prompt-file /p --add-dir /r")
    }
}
