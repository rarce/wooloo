import XCTest
@testable import wooloo

/// Saving the crew with its Claude options: both files under the lock, one revision for the two,
/// and nothing written unless everything can be.
final class CrewOptionsSaveTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: String { sandbox.path("repo") }
    private var manifestPath: String { repo + "/.herdr/crew.toml" }
    private var siblingPath: String { repo + "/.herdr/wooloo-crew.toml" }
    private var sessions: URL { URL(fileURLWithPath: sandbox.path("state/herdr-core")) }

    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Crew")

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        try sandbox.sh("""
        git init -q -b main repo
        cd repo
        git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
        """)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: repo + "/.herdr", withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: Self.fixtures.appendingPathComponent("manifests/base.toml").path,
                                         toPath: manifestPath)
    }

    override func tearDown() { sandbox.tearDown() }

    private var content: String { (try? String(contentsOfFile: manifestPath, encoding: .utf8)) ?? "" }
    private var sibling: String? { try? String(contentsOfFile: siblingPath, encoding: .utf8) }

    private func snapshot() throws -> CrewManifestStore.Snapshot { try CrewManifestStore.read(root: repo) }

    /// The draft the editor opens for the project as it is on disk, and the revision it expects.
    private func open() throws -> (draft: CrewDraft, revision: String?) {
        let snapshot = try snapshot()
        let text = try XCTUnwrap(snapshot.text)
        guard case .success(let manifest) = CrewManifest.parse(text: text, root: repo) else { throw CrewSaveError.changed }
        return (CrewDraft(reply: .native(root: repo, manifest: manifest, exists: true, revision: snapshot.revision,
                                         sibling: snapshot.sibling)), snapshot.revision)
    }

    @discardableResult
    private func save(_ draft: CrewDraft, revision: String?, terminals: () throws -> [CoreTerminal] = { [] },
                      lockWait: TimeInterval = 10) throws -> CrewManifestStore.Saved {
        try CrewManifestStore.saveBlocking(draft, in: repo, revision: revision, session: "crew-fixtures", terminals: terminals,
                                           board: { _, _ in nil }, stateDirectory: sessions, lockWait: lockWait)
    }

    private func write(_ text: String, to path: String) throws {
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func parseSibling(roles: [String]) throws -> CrewClaudeOptions.Source {
        let parsed = CrewClaudeOptions.parse(try XCTUnwrap(sibling), roleNames: Set(roles))
        XCTAssertEqual(parsed.problems, [])
        return parsed.source
    }

    // MARK: Revision

    func testWithoutTheOptionsFileTheRevisionIsTheHelpers() throws {
        let snapshot = try snapshot()
        XCTAssertEqual(snapshot.sibling, .missing)
        XCTAssertEqual(snapshot.revision, CrewManifestStore.revision(of: content))
        XCTAssertEqual(CrewManifestStore.revision(of: content, root: repo), snapshot.revision)
    }

    func testTheOptionsFileJoinsTheRevision() throws {
        let before = try snapshot().revision
        try write("[claude]\npermission_mode = \"plan\"\n", to: siblingPath)
        let withFile = try snapshot().revision
        XCTAssertNotEqual(withFile, before)
        try write("[claude]\npermission_mode = \"auto\"\n", to: siblingPath)
        XCTAssertNotEqual(try snapshot().revision, withFile)
        try write("", to: siblingPath)
        XCTAssertNotEqual(try snapshot().revision, before, "An empty file is still a file")
        try FileManager.default.removeItem(atPath: siblingPath)
        XCTAssertEqual(try snapshot().revision, before)
    }

    func testAnUnreadableOptionsFileIsSeenNotFatal() throws {
        try write("[claude]\n", to: sandbox.path("elsewhere.toml"))
        try FileManager.default.createSymbolicLink(atPath: siblingPath, withDestinationPath: sandbox.path("elsewhere.toml"))
        guard case .unreadable(let why) = try snapshot().sibling else { return XCTFail("\(try snapshot())") }
        XCTAssertTrue(why.contains("symlink"), why)
        let editable = CrewReply.Editable(manifest: try XCTUnwrap(manifest()), sibling: try snapshot().sibling)
        XCTAssertTrue(editable.siblingProblem?.contains("wooloo-crew.toml") == true)
    }

    private func manifest() -> CrewManifest? {
        if case .success(let manifest) = CrewManifest.parse(text: content, root: repo) { return manifest }
        return nil
    }

    // MARK: Saving

    func testAnOptionCreatesTheFileAndTheRevisionCoversBoth() throws {
        var (draft, revision) = try open()
        draft.defaults.permissionMode = "plan"
        draft.defaults.model = "opus"
        draft.roles[0].claude.allowedTools = ["Read"]
        let saved = try save(draft, revision: revision)
        XCTAssertEqual(saved.sibling, sibling)
        XCTAssertEqual(saved.text, content)
        XCTAssertEqual(saved.revision, try snapshot().revision)
        XCTAssertNotEqual(saved.revision, CrewManifestStore.revision(of: content))
        // Where each option went: only keys herdr-crew accepts in crew.toml.
        XCTAssertTrue(content.contains("[claude]\neffort = \"high\"\nmodel = \"opus\"\n"), content)
        XCTAssertFalse(content.contains("permission_mode"))
        XCTAssertFalse(content.contains("allowed_tools"))
        let source = try parseSibling(roles: ["fx-lead", "fx-dev"])
        XCTAssertEqual(source.project.permissionMode, .plan)
        XCTAssertEqual(source.roles["fx-lead"]?.allowedTools, ["Read"])
        XCTAssertNil(source.project.agent)
        // The next time it is opened, the draft reads what was saved.
        let reopened = try open()
        XCTAssertEqual(reopened.draft.defaults, draft.defaults)
        XCTAssertEqual(reopened.draft.roles.map(\.claude), draft.roles.map(\.claude))
        XCTAssertEqual(reopened.revision, saved.revision)
    }

    func testNothingSetCreatesNoFile() throws {
        var (draft, revision) = try open()
        draft.roles[0].prompt = "Changed."
        let saved = try save(draft, revision: revision)
        XCTAssertNil(sibling)
        XCTAssertNil(saved.sibling)
        XCTAssertEqual(saved.revision, CrewManifestStore.revision(of: content), "Without the file it is the helper's revision")
    }

    func testARenameAndARemovalReachTheOptionsFile() throws {
        var (draft, revision) = try open()
        draft.roles[0].claude.tools = ["Bash"]
        draft.roles[1].claude.agent = "dev-agent"
        revision = try save(draft, revision: revision).revision
        (draft, revision) = (try open().draft, try snapshot().revision)
        draft.roles[0].name = "chief"
        draft.writer = draft.roles[0].id
        revision = try save(draft, revision: revision).revision
        var source = try parseSibling(roles: ["chief", "fx-dev"])
        XCTAssertEqual(source.roles["chief"]?.tools, ["Bash"])
        XCTAssertEqual(source.roles["fx-dev"]?.agent, "dev-agent")
        XCTAssertNil(source.roles["fx-lead"])
        // The roles as they are now: the file never names a role that is gone.
        (draft, revision) = (try open().draft, try snapshot().revision)
        draft.roles.remove(at: 1)
        let saved = try save(draft, revision: revision)
        source = try parseSibling(roles: ["chief"])
        XCTAssertEqual(source.roles.keys.sorted(), ["chief"])
        XCTAssertEqual(saved.revision, try snapshot().revision)
        XCTAssertEqual(CrewClaudeOptions.parse(try XCTUnwrap(sibling), roleNames: ["chief"]).problems, [])
    }

    func testAStartReadsWhatWasSaved() throws {
        var (draft, revision) = try open()
        draft.defaults.permissionMode = "acceptEdits"
        draft.roles[1].claude.addDir = ["../shared"]
        try save(draft, revision: revision)
        let manifest = try XCTUnwrap(manifest())
        let options = try CrewClaudeOptions.load(root: repo, manifest: manifest)
        XCTAssertEqual(options.arguments(role: "fx-lead"), ["--permission-mode", "acceptEdits"])
        XCTAssertTrue(options.hasSensitive)
    }

    // MARK: Conflicts and refusals

    func testAChangeToTheOptionsFileSinceTheDraftWasReadIsAConflict() throws {
        var (draft, revision) = try open()
        try write("[claude]\nagent = \"other\"\n", to: siblingPath)
        draft.defaults.permissionMode = "plan"
        let before = content
        XCTAssertThrowsError(try save(draft, revision: revision)) { XCTAssertEqual($0 as? CrewSaveError, .changed) }
        XCTAssertEqual(content, before)
        XCTAssertEqual(sibling, "[claude]\nagent = \"other\"\n")
    }

    func testAChangeToTheOptionsFileWhileSavingSavesTheManifestAndSaysSo() throws {
        var (draft, revision) = try open()
        draft.defaults.permissionMode = "plan"
        draft.roles[0].prompt = "Changed."
        XCTAssertThrowsError(try save(draft, revision: revision, terminals: {
            try write("[claude]\nagent = \"meanwhile\"\n", to: siblingPath)
            return []
        })) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("Saved .herdr/crew.toml, but not .herdr/wooloo-crew.toml"), message)
        }
        XCTAssertTrue(content.contains("Changed."))
        XCTAssertEqual(sibling, "[claude]\nagent = \"meanwhile\"\n", "Another writer's file is not overwritten")
    }

    func testARefusalWritesNeitherFile() throws {
        var (draft, revision) = try open()
        draft.defaults.permissionMode = "plan"
        draft.roles[0].prompt = "Changed."
        let before = content
        // A live terminal for the role: its instructions cannot change.
        let live = CoreTerminal(address: "t1", labels: ["crew.project": CrewManifestTransition.crewID(root: repo), "crew.tab": "fx-lead"], state: "live")
        XCTAssertThrowsError(try save(draft, revision: revision, terminals: { [live] })) { error in
            XCTAssertTrue(error.localizedDescription.contains("Close the terminal"), error.localizedDescription)
        }
        XCTAssertEqual(content, before)
        XCTAssertNil(sibling)
        // A value that cannot be written.
        draft.roles[0].prompt = (try open()).draft.roles[0].prompt
        draft.defaults.permissionMode = "bypassPermissions"
        XCTAssertThrowsError(try save(draft, revision: revision))
        XCTAssertEqual(content, before)
        XCTAssertNil(sibling)
    }

    func testAnOptionsFileThatIsALinkIsNeverFollowed() throws {
        let target = sandbox.path("elsewhere.toml")
        try write("[claude]\nagent = \"x\"\n", to: target)
        try FileManager.default.createSymbolicLink(atPath: siblingPath, withDestinationPath: target)
        var (draft, revision) = try open()
        draft.defaults.permissionMode = "plan"
        let before = content
        XCTAssertThrowsError(try save(draft, revision: revision)) { error in
            XCTAssertTrue(error.localizedDescription.contains("wooloo-crew.toml"), error.localizedDescription)
        }
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "[claude]\nagent = \"x\"\n")
        XCTAssertEqual(content, before)
        // A save that leaves the options alone still goes through.
        (draft, revision) = try open()
        draft.roles[0].prompt = "Changed."
        try save(draft, revision: revision)
        XCTAssertTrue(content.contains("Changed."))
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "[claude]\nagent = \"x\"\n")
    }

    func testAFileWithProblemsBlocksOptionEditsButNotTheRest() throws {
        try write("[claude]\nallowed-tools = [\"Read\"]\n", to: siblingPath)
        var (draft, revision) = try open()
        XCTAssertNotNil(CrewReply.Editable(manifest: try XCTUnwrap(manifest()), sibling: try snapshot().sibling).siblingProblem)
        draft.roles[0].prompt = "Changed."
        try save(draft, revision: revision)
        XCTAssertTrue(content.contains("Changed."))
        (draft, revision) = (try open().draft, try snapshot().revision)
        draft.defaults.permissionMode = "plan"
        let before = content
        XCTAssertThrowsError(try save(draft, revision: revision)) { error in
            XCTAssertTrue(error.localizedDescription.contains("wooloo-crew.toml:2:1"), error.localizedDescription)
        }
        XCTAssertEqual(content, before)
        XCTAssertEqual(sibling, "[claude]\nallowed-tools = [\"Read\"]\n")
    }

    func testWhileAnotherCommandHoldsTheLockNeitherFileChanges() throws {
        var (draft, revision) = try open()
        draft.defaults.permissionMode = "plan"
        let lock = try CrewProjectLock(root: repo, wait: 1)
        defer { lock.release() }
        let before = content
        XCTAssertThrowsError(try save(draft, revision: revision, lockWait: 0)) { error in
            XCTAssertTrue(error.localizedDescription.contains("still editing"), error.localizedDescription)
        }
        XCTAssertEqual(content, before)
        XCTAssertNil(sibling)
    }

    func testTheReplyAfterASaveDescribesWhatWasSaved() throws {
        var (draft, revision) = try open()
        draft.defaults.permissionMode = "plan"
        draft.roles[1].worktree = false
        draft.roles[1].claude.model = "haiku"
        let saved = try save(draft, revision: revision)
        let reply = CrewReply.native(root: saved.root, manifest: saved.manifest, exists: true, revision: saved.revision,
                                     sibling: saved.sibling.map { .text($0) } ?? .missing)
        let editable = try XCTUnwrap(reply.editable)
        XCTAssertEqual(editable.defaults.permissionMode, "plan")
        XCTAssertEqual(editable.roles[1].claude.model, "haiku")
        XCTAssertTrue(editable.siblingExists)
        XCTAssertNil(editable.siblingProblem)
        XCTAssertEqual(CrewDraft(reply: reply).defaults, draft.defaults)
    }
}
