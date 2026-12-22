import XCTest
@testable import wooloo

/// The native Crew engine behind `CoreSessionBackend.crew`: files of a real project, a fake core,
/// and a fake plan and start.
final class CrewNativeTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Crew")

    private var sandbox: WorkspaceGitSandbox!
    private var repo: String { sandbox.path("repo") }
    private var manifestPath: String { repo + "/.herdr/crew.toml" }
    private var boardPath: String { repo + "/.herdr/status.json" }
    private var crewCLI: URL { URL(fileURLWithPath: sandbox.path("Helpers/wooloo-crew")) }
    private var runtime: URL { URL(fileURLWithPath: sandbox.path("runtime")) }
    private var core: FakeCore!
    private var backend: CoreSessionBackend!
    private var savedState: String?

    private static let board = """
    {"$schema": "status.schema.json", "version": 1, "updatedAt": "2026-12-14T10:00:00Z", "updatedBy": "fx-lead",
     "sessions": [{"role": "fx-dev", "state": "working", "now": "Implement the parser", "next": ["Tests"],
                   "updatedAt": "2026-12-14T10:00:00Z"}],
     "owner": {"urgent": ["Choose the base branch"], "beforeMain": [], "optional": []}, "recent": []}
    """

    private var shell: CoreTerminal { CoreTerminal(address: "t9", cwd: "/private/tmp", labels: [:]) }

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        try sandbox.sh("""
        git init -q -b main repo
        cd repo
        git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
        mkdir .herdr
        """)
        try write(try baseManifest(), to: manifestPath)
        // A save looks for other sessions' terminals here, not among the user's own.
        savedState = ProcessInfo.processInfo.environment["XDG_STATE_HOME"]
        setenv("XDG_STATE_HOME", sandbox.path("state"), 1)
        try FileManager.default.createDirectory(atPath: sandbox.path("state/herdr-core"), withIntermediateDirectories: true)
        core = FakeCore()
        core.terminals = [shell]
        // With a terminal of its own, as a Space without one is dropped on reconciliation.
        let layout = CoreStructure(spaces: [.init(id: "s1", name: "api", folder: nil,
                                                  tabs: [.init(id: "a", name: nil, root: .terminal("t9"))])])
        core.documents["wooloo"] = (layout.encoded(over: nil), 1)
        backend = CoreSessionBackend(target: .local(hc: "/selected/hc", session: "second"),
                                     layoutStore: { .wooloo }, makeTransport: { [core] _ in core!.connect() })
    }

    override func tearDown() {
        backend.disconnect()
        if let savedState { setenv("XDG_STATE_HOME", savedState, 1) } else { unsetenv("XDG_STATE_HOME") }
        sandbox.tearDown()
    }

    // MARK: Inspecting

    func testInspectingAnswersAsTheHelperDid() async throws {
        let reply = try await native(.inspect)
        let recorded = try recorded("inspect/01-inspect.json")
        XCTAssertEqual(shape(reply), shape(recorded))
        XCTAssertEqual(reply.root, repo)
        XCTAssertEqual(reply.crew, CrewRoot.crewID(root: repo))
        XCTAssertEqual(reply.revision, CrewManifestStore.revision(of: try baseManifest()))
        XCTAssertNil(reply.readOnlyReason)
    }

    func testAProjectWithoutAManifestCanBeSetUp() async throws {
        try FileManager.default.removeItem(atPath: manifestPath)
        let reply = try await native(.inspect)
        XCTAssertEqual(shape(reply), shape(try recorded("new/01-inspect.json")))
        XCTAssertEqual(CrewDraft(reply: reply).roles.map(\.name), ["lead"])
    }

    func testALinkedWorktreeShowsTheMainCheckoutsCrew() async throws {
        try sandbox.sh("git -C repo worktree add -q --detach ../linked")
        let reply = try await native(.inspect, in: sandbox.path("linked"))
        XCTAssertEqual(reply.root, repo)
        XCTAssertEqual(reply.roles.map(\.name), ["fx-lead", "fx-dev"])
    }

    func testAnInvalidManifestSaysWhere() async throws {
        try write(try baseManifest() + "\n[surprise]\n", to: manifestPath)
        await assertRefused("herdr-crew: \(manifestPath):") { try await self.native(.inspect) }
    }

    // MARK: The board

    func testTheBoardIsReadNatively() async throws {
        var board = try await native(.board).board
        XCTAssertEqual(board?.state, .missing)
        XCTAssertEqual(board?.writer, "fx-lead")
        try write(Self.board, to: boardPath)
        board = try await native(.board).board
        XCTAssertEqual(board?.state, .ready)
        XCTAssertEqual(board?.content?.sessions.map(\.role), ["fx-dev"])
        XCTAssertEqual(board?.content?.owner.urgent, ["Choose the base branch"])
        try FileManager.default.removeItem(atPath: manifestPath)
        board = try await native(.board).board
        XCTAssertEqual(board?.state, .noManifest)
    }

    // MARK: Saving

    func testSavingWritesTheManifestAndRepliesAsInspectingDoes() async throws {
        _ = try backend.connection()
        let before = try await native(.inspect)
        var draft = CrewDraft(reply: before)
        draft.roles[1].prompt = "You are {{NAME}}, the developer."
        let saved = try await native(.save, draft: draft, revision: before.revision)
        XCTAssertEqual(saved.roles.map(\.prompt).last, "You are {{NAME}}, the developer.")
        XCTAssertNotEqual(saved.revision, before.revision)
        let after = try await native(.inspect)
        XCTAssertEqual(saved.revision, after.revision)
        XCTAssertEqual(shape(saved), shape(after))
        let stale = draft
        await assertRefused("The manifest changed. Reload before saving.") {
            try await self.native(.save, draft: stale, revision: before.revision)
        }
    }

    func testSavingChecksTheSessionsTerminalsAndTheBoard() async throws {
        core.terminals = [shell, CoreTerminal(address: "t1", cwd: repo, labels: [
            "crew.project": CrewRoot.crewID(root: repo), "crew.tab": "fx-dev"])]
        _ = try backend.connection()
        let before = try await native(.inspect)
        var changed = CrewDraft(reply: before)
        changed.roles[1].prompt = "Something else."
        let prompt = changed
        await assertRefused("Close the terminal for fx-dev in session second") {
            try await self.native(.save, draft: prompt, revision: before.revision)
        }
        core.terminals = [shell]
        try write(Self.board, to: boardPath)
        var smaller = CrewDraft(reply: before)
        smaller.roles.remove(at: 1)
        let removed = smaller
        await assertRefused("The current board would be invalid: ") {
            try await self.native(.save, draft: removed, revision: before.revision)
        }
        XCTAssertEqual(try String(contentsOfFile: manifestPath, encoding: .utf8), try baseManifest())
    }

    func testSavingAsksAboutARoleOnAMachineAndSaysWhatCouldNotBeChecked() async throws {
        core.terminals = [shell]
        core.machines = [["name": "build-box", "state": "unreachable"]]
        _ = try backend.connection()
        func declare(session: String?) throws {
            let hosts = try CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/wooloo", session: session)
            try hosts.encode().write(toFile: repo + "/.git/" + CrewHosts.file, atomically: true, encoding: .utf8)
        }
        let before = try await native(.inspect)
        var changed = CrewDraft(reply: before)
        changed.roles[1].prompt = "Something else."
        let draft = changed
        try declare(session: "second")
        await assertRefused("The crew places fx-dev on build-box, which cannot be checked") {
            try await self.native(.save, draft: draft, revision: before.revision)
        }
        try declare(session: nil)
        let saved = try await native(.save, draft: draft, revision: before.revision)
        XCTAssertEqual(saved.warnings, ["build-box could not be checked: if fx-dev runs there, it keeps its old instructions until it is brought up again"])
        let after = try await native(.inspect)
        XCTAssertEqual(after.revision, saved.revision)
        XCTAssertEqual(after.warnings, [])
    }

    // MARK: The skill

    func testTheSkillIsReviewedThenInstalledAndAReplacedCopyIsKept() async throws {
        let directory = repo + "/.claude/skills/wooloo-crew"
        var skill = try await native(.skill).skill
        XCTAssertNil(skill?.existing)
        XCTAssertEqual(skill?.revision, "missing")
        XCTAssertEqual(skill?.template, CrewNativeSkill.template)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory), "A review writes nothing")
        for command in ["wooloo-crew", "wooloo-peer ROLE", "wooloo-send ROLE TOKEN"] {
            XCTAssertTrue(CrewNativeSkill.template.contains(command), command)
        }
        // The text of before #439 (SendMessage "only when") is another revision: a project that has it is
        // shown the new copy as different, and may install it.
        let before = CrewNativeSkill.template.replacingOccurrences(of: "Prefer SendMessage", with: "Use SendMessage only when")
        XCTAssertNotEqual(CrewManifestStore.revision(of: before), CrewManifestStore.revision(of: CrewNativeSkill.template))

        skill = try await native(.installSkill, revision: "missing").skill
        XCTAssertEqual(skill?.existing, CrewNativeSkill.template)
        XCTAssertEqual(try String(contentsOfFile: directory + "/SKILL.md", encoding: .utf8), CrewNativeSkill.template)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory), ["SKILL.md"])

        try write("the project's own", to: directory + "/SKILL.md")
        await assertRefused("The skill changed.") { try await self.native(.installSkill, revision: skill?.revision) }
        let reviewed = try await native(.skill).skill
        XCTAssertEqual(reviewed?.existing, "the project's own")
        _ = try await native(.installSkill, revision: reviewed?.revision)
        XCTAssertEqual(try String(contentsOfFile: directory + "/SKILL.md", encoding: .utf8), CrewNativeSkill.template)
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory).filter { $0 != "SKILL.md" }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try kept.map { try String(contentsOfFile: directory + "/" + $0, encoding: .utf8) },
                       ["the project's own"])
    }

    func testASkillOver64KiBIsLeftForManualReview() async throws {
        let directory = repo + "/.claude/skills/wooloo-crew"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try write(String(repeating: "a", count: CrewNativeSkill.maxBytes), to: directory + "/SKILL.md")
        let largest = try await native(.skill).skill
        XCTAssertEqual(largest?.existing?.utf8.count, CrewNativeSkill.maxBytes)
        for size in [CrewNativeSkill.maxBytes + 1, (1 << 20) + 1] {
            let text = String(repeating: "a", count: size)
            try write(text, to: directory + "/SKILL.md")
            for operation in [CrewOperation.skill, .installSkill] {
                await assertRefused("Existing skill exceeds 64 KiB; review it manually.") {
                    try await self.native(operation, revision: "missing")
                }
            }
            XCTAssertEqual(try String(contentsOfFile: directory + "/SKILL.md", encoding: .utf8), text)
        }
    }

    func testASymlinkedSkillIsNeitherReadNorReplaced() async throws {
        let elsewhere = sandbox.path("elsewhere")
        try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: repo + "/.claude", withDestinationPath: elsewhere)
        for operation in [CrewOperation.skill, .installSkill] {
            do {
                _ = try await native(operation, revision: "missing")
                XCTFail("\(operation) followed a symlink")
            } catch {}
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere), [])
    }

    // MARK: Planning and starting

    func testPlanningAsksForTheMainCheckoutsPlanFromTheSelectedSession() async throws {
        _ = try backend.connection()
        try sandbox.sh("git -C repo worktree add -q --detach ../linked")
        var runs = unexpected()
        let asked = Asked()
        runs.plan = { root, space, appSpace, _, session, _ in
            asked.note([root, space, appSpace ?? "none", session])
            return .native(root: root, revision: "planned")
        }
        let reply = try await native(.plan, in: sandbox.path("linked"), runs: runs)
        XCTAssertEqual(reply.revision, "planned")
        XCTAssertEqual(asked.values, [[repo, "s1", "none", "second"]])
    }

    func testTheRolesChosenForANewConversationReachThePlanAndTheStart() async throws {
        _ = try backend.connection()
        var runs = unexpected()
        let asked = Asked()
        runs.plan = { root, _, _, fresh, _, _ in
            asked.note(["plan"] + fresh.sorted())
            return .native(root: root, revision: "planned")
        }
        runs.start = { run, _, _ in
            asked.note(["start"] + run.freshRoles.sorted())
            return .native(root: run.root)
        }
        _ = try await backend.crew(.plan, root: repo, space: "s1", crewCLI: crewCLI, freshRoles: ["lead"],
                                   runtimeRoot: runtime, runs: runs)
        _ = try await backend.crew(.start, root: repo, space: "s1", crewCLI: crewCLI, revision: "r", preview: "p",
                                   acceptedOptions: try confirmedOptions(), freshRoles: ["lead", "dev"], runtimeRoot: runtime, runs: runs)
        _ = try await native(.plan, runs: runs)
        XCTAssertEqual(asked.values, [["plan", "lead"], ["start", "dev", "lead"], ["plan"]])
    }

    func testStartingClaimsTheCrewAndGivesTheLauncherTheSelectedConnection() async throws {
        _ = try backend.connection()
        var runs = unexpected()
        let asked = Asked()
        runs.start = { run, _, _ in
            asked.note([run.root, run.space, run.appSpace ?? "none", run.preview ?? "", run.revision ?? "",
                        run.hc, run.session, run.crewCLI.path, run.runtimeRoot.path])
            return .native(root: run.root)
        }
        _ = try await native(.start, revision: "r1", preview: "p1", acceptedOptions: try confirmedOptions(), runs: runs)
        XCTAssertEqual(asked.values, [[repo, "s1", "none", "p1", "r1", "/selected/hc", "second",
                                       sandbox.path("Helpers/wooloo-crew"), runtime.path]])
        let owner = try await backend.crewOwner(of: CrewRoot.crewID(root: repo))
        XCTAssertEqual(owner, "s1")
    }

    /// The fingerprint of the Claude options a start of this crew presents as confirmed, as the Crew sheet would send it
    /// after previewing: every Claude crew has some (the default mode is Auto, #502), and a start refuses without it.
    private func confirmedOptions() throws -> String? {
        let (manifest, _) = try CrewPlanner.load(root: repo)
        return try CrewClaudeOptions.load(root: repo, manifest: manifest, autoMode: CrewClaudeAvailability.autoMode()).fingerprint
    }

    func testAFailedStartKeepsTheClaimAndACancelledOneMakesNone() async throws {
        _ = try backend.connection()
        let cancelled = ProcessCancellation()
        cancelled.cancel()
        do {
            _ = try await native(.start, preview: "p", acceptedOptions: try confirmedOptions(), cancellation: cancelled)
            XCTFail("A cancelled start does not run")
        } catch { XCTAssertTrue(error is CancellationError) }
        var owner = try await backend.crewOwner(of: CrewRoot.crewID(root: repo))
        XCTAssertNil(owner)

        var runs = unexpected()
        runs.start = { _, _, _ in throw WorkspaceFileError.message("Could not start fx-dev. Up now: fx-lead.") }
        let failing = runs
        await assertRefused("Could not start fx-dev. Up now: fx-lead.") {
            try await self.native(.start, preview: "p", acceptedOptions: try self.confirmedOptions(), runs: failing)
        }
        owner = try await backend.crewOwner(of: CrewRoot.crewID(root: repo))
        XCTAssertEqual(owner, "s1", "Starting again recovers the roles")
    }

    func testACrewWoolooCannotStartIsNotClaimed() async throws {
        _ = try backend.connection()
        try write(try baseManifest().replacingOccurrences(of: "name = \"fx-dev\"",
                                                          with: "name = \"fx-dev\"\nkind = \"codex\""), to: manifestPath)
        await assertRefused("Crew requires Claude roles") { try await self.native(.start) }
        let owner = try await backend.crewOwner(of: CrewRoot.crewID(root: repo))
        XCTAssertNil(owner)
    }

    func testPlanningNeedsAConnection() async {
        await assertRefused("Connect") { try await self.native(.plan) }
    }

    /// The whole native path, with the real planner and launcher against a fake core whose shells
    /// start a `claude` that reports its status.
    func testPlanningAndStartingThroughTheLiveRunsBringsTheCrewUp() async throws {
        try prepareLive()
        let roles = ["fx-lead", "fx-dev"]

        let plan = try await native(.plan, runs: .live)
        XCTAssertEqual(plan.actions.map(\.role), roles)
        XCTAssertEqual(plan.actions.map(\.action), ["create", "create"])
        XCTAssertEqual(plan.revision, CrewManifestStore.revision(of: try baseManifest()))
        let token = try XCTUnwrap(plan.preview)
        XCTAssertEqual(core.callsTo("terminal.run").count, 0, "A plan starts nothing")
        var owner = try await backend.crewOwner(of: CrewRoot.crewID(root: repo))
        XCTAssertNil(owner, "A plan claims nothing")

        await assertRefused("The crew plan changed. Preview again before starting.") {
            try await self.native(.start, revision: plan.revision, preview: "stale", acceptedOptions: plan.claude?.fingerprint, runs: .live)
        }
        XCTAssertEqual(core.callsTo("terminal.run").count, 0, "A stale plan starts nothing")

        // No file sets a mode, so both roles start in wooloo's Auto, which is confirmed once like any option that relaxes asking.
        let claude = try XCTUnwrap(plan.claude)
        XCTAssertTrue(claude.needsConfirmation)
        await assertRefused("need your confirmation") {
            try await self.native(.start, revision: plan.revision, preview: token, runs: .live)
        }
        XCTAssertEqual(core.callsTo("terminal.run").count, 0, "An unconfirmed start starts nothing")
        let started = try await native(.start, revision: plan.revision, preview: token, acceptedOptions: claude.fingerprint, runs: .live)
        XCTAssertEqual(started.actions.map(\.action), ["create", "create"])
        owner = try await backend.crewOwner(of: CrewRoot.crewID(root: repo))
        XCTAssertEqual(owner, "s1")

        let runs = core.callsTo("terminal.run")
        XCTAssertEqual(runs.count, 2)
        for run in runs {
            let argv = try XCTUnwrap(run.params["argv"] as? [String])
            XCTAssertTrue(argv.contains("CREW_HC_BIN=/selected/hc"), "\(argv)")
            XCTAssertTrue(argv.contains("HC_SESSION=second"), "\(argv)")
        }
        let terminals = core.lock.withLock { core.terminals }.filter { $0.labels["crew.tab"] != nil }
        XCTAssertEqual(terminals.compactMap { $0.labels["crew.tab"] }, roles)
        XCTAssertEqual(started.instances.map(\.role).sorted(), roles.sorted())
        XCTAssertEqual(started.instances.map(\.address).sorted(), terminals.map(\.address).sorted())
        for terminal in terminals {
            let typed = core.lock.withLock { core.sent[terminal.address] ?? [] }.joined()
            XCTAssertTrue(typed.hasPrefix("claude --session-id "), typed)
            XCTAssertTrue(typed.contains(" --permission-mode auto "), typed)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: boardPath), "The board is seeded")
        let installed = FileManager.default.subpaths(atPath: runtime.path) ?? []
        XCTAssertTrue(installed.contains { $0.hasSuffix("wooloo-crew") }, "\(installed)")

        // The reconciliation after the start files the new terminals in the Space that asked.
        let document = core.lock.withLock { core.documents["wooloo"]?.value }
        let space = try XCTUnwrap(CoreStructure.decode(document)?.spaces.first { $0.id == "s1" })
        XCTAssertTrue(Set(terminals.map(\.address)).isSubset(of: space.tabs.flatMap(\.root.terminals)))

        // Starting again duplicates nothing.
        let again = try await native(.plan, runs: .live)
        XCTAssertEqual(again.actions.map(\.action), ["running", "running"])
        _ = try await native(.start, revision: again.revision, preview: try XCTUnwrap(again.preview), runs: .live)
        XCTAssertEqual(core.callsTo("terminal.run").count, 2)
    }

    // MARK: Claude options

    private var optionsPath: String { repo + "/" + CrewClaudeOptions.file }
    private var acceptancePath: String {
        CrewClaudeAcceptance.directory(in: runtime).appendingPathComponent(CrewRoot.crewID(root: repo) + ".json").path
    }

    /// What a role's terminal was typed.
    private func typed(_ role: String) throws -> String {
        let terminal = try XCTUnwrap(core.lock.withLock { core.terminals }.first { $0.labels["crew.tab"] == role })
        return core.lock.withLock { core.sent[terminal.address] ?? [] }.joined()
    }

    func testSensitiveClaudeOptionsStartOnlyOnceTheyAreConfirmed() async throws {
        try prepareLive()
        try write(#"[roles.fx-dev]\#npermission_mode = "acceptEdits"\#nallowed_tools = ["Bash(git *)"]\#n"#, to: optionsPath)

        let plan = try await native(.plan, runs: .live)
        let claude = try XCTUnwrap(plan.claude)
        XCTAssertEqual(claude.roles.map(\.name), ["fx-lead", "fx-dev"])
        XCTAssertTrue(claude.needsConfirmation)
        XCTAssertFalse(claude.accepted)
        XCTAssertEqual(claude.roles[1].options.map(\.key), ["permission_mode", "allowed_tools"])
        XCTAssertEqual(claude.roles[1].options.map { $0.sensitive != nil }, [true, true])
        XCTAssertEqual(claude.roles[0].options.map(\.key), ["permission_mode"], "The lead has only wooloo's default mode")
        XCTAssertEqual(claude.roles[0].options.first?.origin, "wooloo")
        let token = try XCTUnwrap(plan.preview)

        func refused(_ message: String, accepted: String?, preview: String?) async {
            await assertRefused(message) {
                try await self.native(.start, revision: plan.revision, preview: preview, acceptedOptions: accepted, runs: .live)
            }
            XCTAssertEqual(self.core.callsTo("terminal.run").count, 0, "Nothing started: \(message)")
        }
        await refused("need your confirmation", accepted: nil, preview: token)
        await refused("need your confirmation", accepted: "another fingerprint", preview: token)
        await refused("Preview the crew before starting it", accepted: claude.fingerprint, preview: nil)
        var owner = try await backend.crewOwner(of: CrewRoot.crewID(root: repo))
        XCTAssertNil(owner, "A refused start claims nothing")
        XCTAssertFalse(FileManager.default.fileExists(atPath: acceptancePath))

        _ = try await native(.start, revision: plan.revision, preview: token, acceptedOptions: claude.fingerprint, runs: .live)
        owner = try await backend.crewOwner(of: CrewRoot.crewID(root: repo))
        XCTAssertEqual(owner, "s1")
        XCTAssertEqual(core.callsTo("terminal.run").count, 2)
        let devLine = try typed("fx-dev")
        XCTAssertTrue(devLine.contains(" --permission-mode acceptEdits --allowed-tools 'Bash(git *)'"), devLine)
        XCTAssertTrue(try typed("fx-lead").contains(" --permission-mode auto "), "Another role's options are not this one's: it has the default")
        XCTAssertFalse(try typed("fx-lead").contains("acceptEdits"))
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: acceptancePath))) as? [String: Any])
        XCTAssertEqual(record["fingerprint"] as? String, claude.fingerprint)
        XCTAssertEqual(record["root"] as? String, repo)

        // The next plan knows this Mac accepted them, and a start needs no new confirmation.
        let again = try await native(.plan, runs: .live)
        XCTAssertTrue(try XCTUnwrap(again.claude).accepted)
        XCTAssertFalse(try XCTUnwrap(again.claude).needsConfirmation)
        _ = try await native(.start, revision: again.revision, preview: try XCTUnwrap(again.preview), runs: .live)

        // Changing an option asks again, and the token is of the new plan.
        try write(#"[roles.fx-dev]\#npermission_mode = "auto"\#nallowed_tools = ["Bash(git *)"]\#n"#, to: optionsPath)
        let changed = try await native(.plan, runs: .live)
        XCTAssertTrue(try XCTUnwrap(changed.claude).needsConfirmation)
        XCTAssertNotEqual(changed.preview, again.preview)
        await assertRefused("need your confirmation") {
            try await self.native(.start, revision: changed.revision, preview: try XCTUnwrap(changed.preview), runs: .live)
        }
        await assertRefused("The crew plan changed") {
            try await self.native(.start, revision: changed.revision, preview: token, acceptedOptions: changed.claude?.fingerprint, runs: .live)
        }
    }

    func testClaudeOptionsThatRelaxNothingStartWithoutAConfirmation() async throws {
        try prepareLive()
        try write(#"[claude]\#npermission_mode = "default"\#ndisallowed_tools = ["WebFetch"]\#n[roles.fx-lead]\#npermission_mode = "plan"\#n"#, to: optionsPath)
        let plan = try await native(.plan, runs: .live)
        XCTAssertNotNil(plan.claude)
        XCTAssertFalse(try XCTUnwrap(plan.claude).needsConfirmation)
        _ = try await native(.start, revision: plan.revision, preview: try XCTUnwrap(plan.preview), runs: .live)
        XCTAssertEqual(core.callsTo("terminal.run").count, 2)
        let leadLine = try typed("fx-lead")
        XCTAssertTrue(leadLine.contains(" --permission-mode plan --disallowed-tools WebFetch"), leadLine)
        XCTAssertTrue(try typed("fx-dev").contains(" --permission-mode default --disallowed-tools WebFetch"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: acceptancePath), "Nothing was asked, so nothing is kept")
    }

    func testAnOptionTheCrewMayNotSetStopsThePlanAndTheStart() async throws {
        try prepareLive()
        try write(#"[claude]\#n\#nsettings = "hooks.json"\#n"#, to: optionsPath)
        await assertRefused("\(optionsPath):3:1: claude.settings: not supported") { try await self.native(.plan, runs: .live) }
        await assertRefused("claude.settings: not supported") { try await self.native(.start, preview: "token", runs: .live) }
        XCTAssertEqual(core.callsTo("terminal.run").count, 0)
        // A crew with no sibling file plans with the default options only.
        try FileManager.default.removeItem(atPath: optionsPath)
        let plan = try await native(.plan, runs: .live)
        XCTAssertEqual(plan.claude?.needsConfirmation, true, "No file still means the default mode, which is confirmed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: acceptancePath), "Nothing is kept until a start is confirmed")
    }

    func testInspectingReadsTheManifestAndNotTheSiblingFile() async throws {
        try write(#"[claude]\#nsettings = "x"\#n"#, to: optionsPath)
        let reply = try await backend.crew(.inspect, root: repo, space: "s1", crewCLI: crewCLI, runtimeRoot: runtime, runs: unexpected())
        XCTAssertNil(reply.claude, "Inspecting reads the manifest only")
    }

    // MARK: Claude availability in the plan

    func testThePlanWarnsOfAClaudeThatIsNotReadyWithoutChangingItsToken() async throws {
        try prepareLive()
        let asked = Asked()
        let state = CrewClaudeAvailabilityState()
        var runs = CrewNativeRuns.live
        runs.availability = { required in
            asked.note(required.sorted())
            return state.report.requiring(required)
        }
        let ready = try await native(.plan, runs: runs)
        XCTAssertEqual(asked.values, [["--effort", "--fallback-model", "--model", "--name", "--permission-mode", "--resume", "--session-id"]],
                       "The flags this crew's lines use")

        state.report = .init(path: nil, version: nil, login: .notChecked, helpFlags: nil, checkedAt: Date())
        let missing = try await native(.plan, runs: runs)
        XCTAssertEqual(missing.warnings, ready.warnings + [CrewClaudeAvailability.Problem.missing.message])

        state.report = .init(path: "/x/claude", version: .init(2, 1, 60), login: .signedOut,
                             helpFlags: ["--name", "--resume"], checkedAt: Date())
        let several = try await native(.plan, runs: runs)
        XCTAssertEqual(several.warnings.count, ready.warnings.count + 3, "\(several.warnings)")
        XCTAssertTrue(several.warnings.contains(CrewClaudeAvailability.Problem.signedOut.message))

        // An unknown is not a warning.
        state.report = .init(path: "/x/claude", version: nil, login: .unknown, helpFlags: nil, checkedAt: Date())
        let unknown = try await native(.plan, runs: runs)
        XCTAssertEqual(unknown.warnings, ready.warnings)

        // Not part of the token: the same plan has the same one whatever `claude` is.
        XCTAssertEqual(missing.preview, ready.preview)
        XCTAssertEqual(several.preview, ready.preview)
        // And Start is not held back by them: it neither reads nor checks the result.
        let started = try await native(.start, revision: several.revision, preview: try XCTUnwrap(several.preview),
                                       acceptedOptions: several.claude?.fingerprint, runs: runs)
        XCTAssertEqual(started.actions.map(\.action), ["create", "create"])
        XCTAssertEqual(core.callsTo("terminal.run").count, 2)
        XCTAssertEqual(asked.values.count, 4, "Start did not ask")
    }

    func testAPlanOfAnotherCrewHasItsOwnFlags() async throws {
        try prepareLive()
        try write("[roles.fx-lead]\npermission_mode = \"plan\"\nadd_dir = [\"\(repo)/docs\"]\n", to: optionsPath)
        try FileManager.default.createDirectory(atPath: repo + "/docs", withIntermediateDirectories: true)
        let asked = Asked()
        var runs = CrewNativeRuns.live
        runs.availability = { required in
            asked.note(required.sorted())
            return CrewClaudeAvailabilityState().report.requiring(required)
        }
        _ = try await native(.plan, runs: runs)
        XCTAssertEqual(asked.values.first?.contains("--permission-mode"), true, "\(asked.values)")
        XCTAssertEqual(asked.values.first?.contains("--add-dir"), true)
    }

    // MARK: Words

    /// What a plan still needs is said in the words of the tick that gives it, and a plan that needs nothing says nothing.
    func testAPlanSaysWhatIsMissingInTheWordsOfItsTick() {
        XCTAssertEqual(CrewPlanWords.missing(asksOptions: false, options: false, machines: [], access: false), [])
        XCTAssertEqual(CrewPlanWords.missing(asksOptions: true, options: true, machines: ["build-box"], access: true), [])
        XCTAssertEqual(CrewPlanWords.missing(asksOptions: true, options: false, machines: ["build-box", "studio"], access: false),
                       ["To start, tick “\(CrewPlanWords.allowsOptions)” below.", "To start, tick “I allow build-box and studio to have this access” below."])
    }

    func testAPlanThatStartsANewConversationSaysSo() {
        let actions = [CrewReply.Action(role: "lead", action: "new")]
        XCTAssertEqual(CrewPlanWords.effect("new"), .start)
        XCTAssertEqual(CrewPlanWords.verb("new"), "Starts a new conversation in its idle terminal")
        XCTAssertEqual(CrewPlanWords.summary(actions, roles: ["lead"]), "Will start a new conversation for lead.")
        XCTAssertEqual(CrewPlanWords.startTitle(actions, roles: ["lead"]), "Start 1 Role")
        XCTAssertEqual(CrewPlanWords.result(actions, roles: ["lead"]), "Crew started: 1 started.")
    }

    // MARK: Revoke

    private func hub(_ address: String = "t1", state: String = "live") -> CoreTerminal {
        CoreTerminal(address: address, cwd: repo, labels: ["crew.project": CrewRoot.crewID(root: repo), "crew.tab": "fx-lead", "crew.remote": "1"], state: state)
    }

    private func place(_ hosts: CrewHosts) throws { try write(hosts.encode(), to: repo + "/.git/" + CrewHosts.file) }

    func testRevokeIsOfferedFromTheFilesTheListAndTheNote() async throws {
        func offered() async throws -> Bool { try await backend.crewGivesAccess(root: repo, runtimeRoot: runtime) }
        func calls() -> Int { core.lock.withLock { core.calls.count } }
        var gives = try await offered()
        XCTAssertFalse(gives, "a crew of this Mac only")
        try place(CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/x"))
        gives = try await offered()
        XCTAssertTrue(gives)
        try write("{", to: repo + "/.git/" + CrewHosts.file)
        gives = try await offered()
        XCTAssertTrue(gives, "it may place a role")
        try place(CrewHosts())
        gives = try await offered()
        XCTAssertFalse(gives)

        // With a connection a crew of this Mac only still costs core nothing.
        _ = try backend.connection()
        let before = calls()
        gives = try await offered()
        XCTAssertFalse(gives)
        XCTAssertEqual(calls(), before)

        // A crew that had a hub: the list is what core has, with the ended ones, and without it the note counts.
        try CrewHubNotes.files(in: CrewHubNotes.directory(in: runtime)).record(.init(address: "t1", createdMs: nil, role: "fx-lead"), CrewRoot.crewID(root: repo), "core-1")
        gives = try await offered()
        XCTAssertFalse(gives)
        core.lock.withLock { core.terminals.append(hub()) }
        gives = try await offered()
        XCTAssertTrue(gives, "the last role was taken off its machine, which still reaches the hub")
        core.lock.withLock { core.terminals.removeAll { $0.address == "t1" } }
        backend.disconnect()
        gives = try await offered()
        XCTAssertTrue(gives)
    }

    /// The roster asks this of every crew, so it runs no Git: a worktree's checkout is found from its files.
    func testLookingForARevokeRunsNoProcess() throws {
        try sandbox.sh("cd repo && git worktree add -q ../wt -b other")
        try place(CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/x"))
        let (gives, processes) = WorkspaceProcessLog.collect {
            [repo, sandbox.path("wt"), "/private/tmp"].map { backend.crewGivesAccessNow(root: $0, crew: nil, runtimeRoot: runtime) }
        }
        XCTAssertEqual(gives, [true, true, false], "the last is no repository")
        XCTAssertEqual(processes.map(\.label), [])
        XCTAssertEqual(core.lock.withLock { core.calls.count }, 0)
    }

    func testARevokeOpensAConnectionWhenThereIsNoneAndLeavesTheCrewStoppedWhenAsked() async throws {
        core.lock.withLock { core.terminals.append(hub()) }
        let seen = try await backend.crewRevocation(root: repo, space: "s1", asksMachines: false, runtimeRoot: runtime)
        XCTAssertEqual(seen.hubs, ["t1"])
        XCTAssertNil(seen.lead)
        let whole = try await backend.crewRevocation(root: repo, space: "s1", asksMachines: true, runtimeRoot: runtime)
        XCTAssertEqual(whole.ends, seen.ends)
        XCTAssertEqual(core.callsTo("terminal.kill").count, 0, "looking ends nothing")

        let reply = try await backend.revokeCrewAccess(root: repo, space: "s1", confirmed: whole.ends.confirmation, expected: nil, startsAgain: false,
                                                       crewCLI: crewCLI, runtimeRoot: runtime, cancellation: nil, progress: { _ in })
        XCTAssertTrue(reply.warnings.first?.contains("The crew was not started again") == true, "\(reply.warnings)")
        XCTAssertEqual(core.callsTo("terminal.kill").count, 1)
        XCTAssertNil(core.lock.withLock { core.terminals }.first { $0.address == "t1" && $0.state == "live" })
        XCTAssertEqual(core.callsTo("terminal.run").count, 0)
        await assertRefused("needs your confirmation of what it will do") {
            try await self.backend.revokeCrewAccess(root: self.repo, space: "s1", confirmed: "{}", expected: nil, startsAgain: false, crewCLI: self.crewCLI,
                                                    runtimeRoot: self.runtime, cancellation: nil, progress: { _ in })
        }
    }

    // MARK: The roster

    /// A crew of this Mac asks core for its list only, as before; one with a role on a machine asks for the machines too, and no machine for anything.
    func testTheRosterShowsARoleOnItsMachineAndAsksNoMachine() throws {
        let crew = CrewRoot.crewID(root: repo)
        func far(_ address: String, _ role: String) -> CoreTerminal {
            CoreTerminal(address: address, cwd: "/home/ci/x", labels: ["crew.project": crew, "crew.tab": role, "crew.hub": "t1"], state: "live")
        }
        core.lock.withLock {
            core.terminals += [hub(), far("build-box/t2", "fx-dev"), far("build-box/t3", "fx-qa"), far("other/t1", "fx-dev")]
            core.machines = [["name": "build-box", "state": "connected", "id": "box-1"]]
        }
        _ = try backend.connection()
        func methods(_ work: () throws -> Void) throws -> [String] {
            let before = core.lock.withLock { core.calls.count }
            try work()
            return core.lock.withLock { core.calls.dropFirst(before).map(\.method) }
        }
        XCTAssertEqual(try methods {
            let (terminals, star) = try backend.crewRosterNow(root: repo, crew: crew, roles: ["fx-lead"], writer: "fx-lead")
            XCTAssertEqual(terminals.map(\.address), ["t1"])
            XCTAssertEqual(star, CrewRosterStar())
        }, ["terminal.list"])
        try place(CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/x"))
        XCTAssertEqual(try methods {
            let (terminals, star) = try backend.crewRosterNow(root: repo, crew: crew, roles: ["fx-lead", "fx-dev", "fx-qa"], writer: "fx-lead")
            XCTAssertEqual(terminals.map(\.address), ["t1", "build-box/t2"])
            XCTAssertEqual(star.places.mapValues(\.address), ["fx-dev": "build-box/t2"])
            XCTAssertEqual(star.copies.mapValues(\.address), ["fx-dev": "other/t1", "fx-qa": "build-box/t3"])
            XCTAssertEqual(star.places["fx-dev"]?.openCommand, "env -u HC_SOCKET HC_SESSION=\(backend.target.arguments[2]) hc attach build-box/t2")
        }, ["terminal.list", "machine.list"])
    }

    /// Until the first list arrives, or while it fails, the rows of the roles on machines say so.
    func testTheRosterKnowsThePlacesWithoutCore() async throws {
        let none = try await backend.crewRosterPlaces(root: repo, roles: ["fx-dev"])
        XCTAssertEqual(none, CrewRosterStar())
        try place(CrewHosts().placing(role: "fx-dev", on: "build-box", root: "/home/ci/x"))
        let star = try await backend.crewRosterPlaces(root: repo, roles: ["fx-lead", "fx-dev"])
        XCTAssertEqual(star.places, ["fx-dev": .init(machine: "build-box")])
        XCTAssertEqual(core.lock.withLock { core.calls.filter { $0.method.hasSuffix(".list") }.count }, 0, "core is not asked")
        let rows = { CrewRoster.rows(roles: ["fx-dev"], writer: nil, terminals: [], board: nil, star: $0) }
        XCTAssertEqual(rows(star).first?.notRunningLine, "Checking build-box…")
        XCTAssertEqual(rows(star.unread).first?.spokenState, "Could not be checked")
    }

    // MARK: The machine picker

    func testThePickerReadsTheCrewAndCoreOnly() async throws {
        core.lock.withLock { core.machines = [["name": "build-box", "state": "connected", "version": "0.1.23", "id": "box-1"]] }
        _ = try backend.connection()
        let before = core.lock.withLock { core.calls.count }
        var facts = try await backend.crewPlacements(root: repo)
        XCTAssertEqual(core.lock.withLock { core.calls.dropFirst(before).map(\.method) }, ["machine.list"])
        XCTAssertTrue(facts.isOffered)
        XCTAssertEqual(facts.roles, try CrewPlanner.load(root: repo).0.roles.map(\.name))
        XCTAssertNotNil(facts.staysHere(facts.hub))

        let role = try XCTUnwrap(facts.roles.first { facts.staysHere($0) == nil }), place = CrewPlacementChange.Place(machine: "build-box", root: "/srv/app")
        let outcome = try await backend.placeCrewRole(role, from: nil, to: place, root: repo)
        guard case .saved = outcome else { return XCTFail("\(outcome)") }
        facts = try await backend.crewPlacements(root: repo)
        XCTAssertEqual(facts.place(of: role), place)
        core.lock.withLock { core.machines = [] }
        facts = try await backend.crewPlacements(root: repo)
        XCTAssertTrue(facts.isOffered, "the role can be taken off")
        try write("{", to: repo + "/.git/" + CrewHosts.file)
        facts = try await backend.crewPlacements(root: repo)
        XCTAssertNotNil(facts.problem)
    }

    // MARK: Support

    /// What the plan's availability closure answers; tests change it between plans.
    private final class CrewClaudeAvailabilityState: @unchecked Sendable {
        private let lock = NSLock()
        private var value = CrewClaudeAvailability.Report(
            path: "/x/claude", version: .init(2, 1, 80), login: .signedIn,
            helpFlags: CrewClaudeAvailability.knownFlags.union(["-n"]), checkedAt: Date())
        var report: CrewClaudeAvailability.Report {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var noted: [[String]] = []
        var values: [[String]] { lock.withLock { noted } }
        func note(_ value: [String]) { lock.withLock { noted.append(value) } }
    }

    private func unexpected() -> CrewNativeRuns {
        CrewNativeRuns(plan: { _, _, _, _, _, _ in
            XCTFail("No plan was asked for")
            throw CoreProtocolError.closed
        }, start: { _, _, _ in
            XCTFail("Nothing was to start")
            throw CoreProtocolError.closed
        })
    }

    /// A core that runs shells and a bundled `wooloo-crew`, for starts through the live runs.
    private func prepareLive() throws {
        core.tracksShells = true
        try FileManager.default.createDirectory(atPath: sandbox.path("Helpers"), withIntermediateDirectories: true)
        let cli = sandbox.path("Helpers/wooloo-crew")
        try write("#!/bin/sh\nexit 0\n", to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli)
        _ = try backend.connection()
    }

    private func native(_ operation: CrewOperation, in directory: String? = nil, draft: CrewDraft? = nil,
                        revision: String? = nil, preview: String? = nil, acceptedOptions: String? = nil,
                        cancellation: ProcessCancellation? = nil, runs: CrewNativeRuns? = nil) async throws -> CrewReply {
        try await backend.crew(operation, root: directory ?? repo, space: "s1", crewCLI: crewCLI, draft: draft,
                               revision: revision, preview: preview, acceptedOptions: acceptedOptions, runtimeRoot: runtime,
                               cancellation: cancellation, runs: runs ?? unexpected())
    }

    private func assertRefused(_ message: String, file: StaticString = #filePath, line: UInt = #line,
                               _ work: () async throws -> CrewReply) async {
        do {
            _ = try await work()
            XCTFail("Not refused: \(message)", file: file, line: line)
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(message), error.localizedDescription,
                          file: file, line: line)
        }
    }

    private func baseManifest() throws -> String {
        try String(contentsOf: Self.fixtures.appendingPathComponent("manifests/base.toml"), encoding: .utf8)
    }

    private func write(_ text: String, to path: String) throws {
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    /// The helper's recorded reply, with this checkout for its placeholder.
    private func recorded(_ name: String) throws -> CrewReply {
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent(name))
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let stdout = try JSONSerialization.data(withJSONObject: XCTUnwrap(record["stdout"]))
        let text = String(decoding: stdout, as: UTF8.self)
            .replacingOccurrences(of: "{ROOT}", with: repo.replacingOccurrences(of: "/", with: "\\/"))
        return try JSONDecoder().decode(CrewReply.self, from: Data(text.utf8))
    }

    /// What a reply says, apart from the ids that differ between runs.
    private func shape(_ reply: CrewReply) -> [String] {
        var lines = ["supported \(reply.supported)", "exists \(String(describing: reply.exists))",
                     "writer \(reply.writer ?? "-")", "topology \(reply.topology ?? "-")", "memory \(reply.memory ?? "-")",
                     "workers \(reply.workers ?? [])", "actions \(reply.actions.count)", "warnings \(reply.warnings)",
                     "instances \(reply.instances.count)", "revision \(reply.revision == nil ? "none" : "one")"]
        for role in reply.roles {
            lines.append([role.name, role.agent, role.model ?? "-", role.effort ?? "-", role.checkout ?? "-",
                          role.prompt ?? "-"].joined(separator: " | "))
        }
        return lines
    }
}
