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
                      lockWait: TimeInterval = 10, afterManifest: () -> Void = {}) throws -> CrewManifestStore.Saved {
        try CrewManifestStore.saveBlocking(draft, in: repo, revision: revision, session: "crew-fixtures", terminals: terminals,
                                           board: { _, _ in nil }, stateDirectory: sessions, lockWait: lockWait,
                                           afterManifest: afterManifest)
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
        XCTAssertEqual(saved.sibling.text, sibling)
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
        XCTAssertEqual(saved.sibling, .missing)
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

    func testAChangeToTheOptionsFileWhileSavingSavesNothing() throws {
        var (draft, revision) = try open()
        draft.defaults.permissionMode = "plan"
        draft.roles[0].prompt = "Changed."
        let before = content
        XCTAssertThrowsError(try save(draft, revision: revision, terminals: {
            try write("[claude]\nagent = \"meanwhile\"\n", to: siblingPath)
            return []
        })) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("Nothing was saved"), message)
            XCTAssertTrue(message.contains(".herdr/wooloo-crew.toml"), message)
        }
        XCTAssertEqual(content, before, "crew.toml is put back")
        XCTAssertEqual(sibling, "[claude]\nagent = \"meanwhile\"\n", "Another writer's file is not overwritten")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo + "/" + CrewManifestStore.unfinishedFile))
    }

    private func roles() throws -> [String] { try XCTUnwrap(manifest()).roles.map(\.name) }

    /// The options file as it was, which a failed write leaves, for the roles of `names` swapped or replaced.
    private func failingSave(_ draft: CrewDraft, revision: String?) {
        XCTAssertThrowsError(try save(draft, revision: revision, terminals: {
            try write(optionsBefore + "\n# changed meanwhile\n", to: siblingPath)
            return []
        })) { XCTAssertTrue($0.localizedDescription.contains("Nothing was saved"), $0.localizedDescription) }
    }

    private let optionsBefore = "[roles.fx-lead]\npermission_mode = \"plan\"\n\n[roles.fx-dev]\nagent = \"d\"\n"

    func testSwappedRolesAreNeverStartedWithEachOthersOptionsAfterAFailedWrite() throws {
        try write(optionsBefore, to: siblingPath)
        var (draft, revision) = try open()
        draft.roles[0].name = "fx-dev"
        draft.roles[1].name = "fx-lead"
        let before = content
        failingSave(draft, revision: revision)
        XCTAssertEqual(content, before, "The manifest is back as it was, so the names still match the file")
        XCTAssertEqual(try roles(), ["fx-lead", "fx-dev"])
        let options = try CrewClaudeOptions.load(root: repo, manifest: try XCTUnwrap(manifest()))
        XCTAssertEqual(options.arguments(role: "fx-lead"), ["--permission-mode", "plan"])
        // fx-dev keeps its own `agent` and wooloo's default mode, not fx-lead's `plan`: the options did not move with the names.
        XCTAssertEqual(options.arguments(role: "fx-dev"), ["--permission-mode", "auto", "--agent", "d"])
    }

    func testARemovedRoleWhoseNameIsReusedKeepsNoOneElsesOptionsAfterAFailedWrite() throws {
        try write(optionsBefore, to: siblingPath)
        var (draft, revision) = try open()
        draft.roles.removeAll { $0.name == "fx-dev" }
        draft.roles.append(CrewDraft.Role(name: "fx-dev", prompt: "A different role."))
        let before = content
        failingSave(draft, revision: revision)
        XCTAssertEqual(content, before)
        XCTAssertEqual(try CrewClaudeOptions.load(root: repo, manifest: try XCTUnwrap(manifest())).arguments(role: "fx-dev"),
                       ["--permission-mode", "auto", "--agent", "d"], "Its own options and the default mode, not the `plan` of whoever had the name")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo + "/" + CrewManifestStore.unfinishedFile))
    }

    func testIfTheManifestCannotBePutBackNothingStartsUntilASaveSucceeds() throws {
        try write(optionsBefore, to: siblingPath)
        var (draft, revision) = try open()
        draft.roles[0].name = "fx-dev"
        draft.roles[1].name = "fx-lead"
        XCTAssertThrowsError(try save(draft, revision: revision, terminals: {
            try write(optionsBefore + "\n# changed meanwhile\n", to: siblingPath)
            return []
        }, afterManifest: {
            // Somebody else saves crew.toml too, so that it can no longer be put back.
            try? write(content + "\n# somebody else\n", to: manifestPath)
        })) { error in
            XCTAssertTrue(error.localizedDescription.contains("could not put"), error.localizedDescription)
        }
        let manifest = try XCTUnwrap(manifest())
        XCTAssertThrowsError(try CrewClaudeOptions.load(root: repo, manifest: manifest)) { error in
            XCTAssertTrue("\(error)".contains("did not finish") || "\(error.localizedDescription)".contains("did not finish"), "\(error)")
        }
        XCTAssertTrue(CrewManifestStore.isUnfinished(root: repo))
        // A save that completes clears it.
        var again = try open()
        again.draft.roles[0].claude.tools = ["Read"]
        try save(again.draft, revision: again.revision)
        XCTAssertFalse(CrewManifestStore.isUnfinished(root: repo))
        XCTAssertNoThrow(try CrewClaudeOptions.load(root: repo, manifest: try XCTUnwrap(self.manifest())))
    }

    private var markerPath: String { repo + "/" + CrewManifestStore.unfinishedFile }

    func testAMarkerLeftBehindCanBeClearedBySavingWithNothingChanged() throws {
        try write(CrewManifestStore.unfinishedNote, to: markerPath)
        let reply = try CrewNative.inspect(repo)
        XCTAssertEqual(reply.editable?.unfinished, true, "The editor offers Save, even with nothing changed")
        XCTAssertThrowsError(try CrewClaudeOptions.load(root: repo, manifest: try XCTUnwrap(manifest()))) { error in
            let message = "\(error)"
            XCTAssertTrue(message.contains("save the crew again"), message)
            XCTAssertTrue(message.contains("delete \(repo)/.herdr/wooloo-crew.saving"), message)
        }
        XCTAssertTrue(CrewManifestStore.unfinishedNote.contains("delete this file"))
        let (draft, revision) = try open()
        let reopened = CrewDraft(reply: reply)
        XCTAssertEqual(reopened.roles.map(\.name), draft.roles.map(\.name))
        XCTAssertEqual(reopened.defaults, draft.defaults)
        try save(draft, revision: revision)
        XCTAssertFalse(CrewManifestStore.isUnfinished(root: repo))
        XCTAssertEqual(try CrewNative.inspect(repo).editable?.unfinished, false)
        XCTAssertNoThrow(try CrewClaudeOptions.load(root: repo, manifest: try XCTUnwrap(manifest())))
    }

    func testAnythingAtTheMarkersNameCountsAsUnfinished() throws {
        XCTAssertFalse(CrewManifestStore.isUnfinished(root: repo))
        try FileManager.default.createDirectory(atPath: markerPath, withIntermediateDirectories: false)
        XCTAssertTrue(CrewManifestStore.isUnfinished(root: repo), "A directory")
        XCTAssertThrowsError(try CrewClaudeOptions.load(root: repo, manifest: try XCTUnwrap(manifest())))
        try FileManager.default.removeItem(atPath: markerPath)
        try FileManager.default.createSymbolicLink(atPath: markerPath, withDestinationPath: sandbox.path("nowhere"))
        XCTAssertTrue(CrewManifestStore.isUnfinished(root: repo), "A link, even a dangling one")
        try FileManager.default.removeItem(atPath: markerPath)
        try Data(count: 1 << 20).write(to: URL(fileURLWithPath: markerPath))
        XCTAssertTrue(CrewManifestStore.isUnfinished(root: repo), "A file too large to read")
        XCTAssertTrue(try CrewNative.inspect(repo).editable?.unfinished == true)
    }

    func testAFirstSaveThatCannotBeUndoneLeavesWhatSomebodyElseWroteAndTheMarker() throws {
        try removeManifest()
        let reply = try CrewNative.inspect(repo)
        var draft = CrewDraft(reply: reply)
        draft.defaults.permissionMode = "plan"
        XCTAssertThrowsError(try save(draft, revision: reply.revision, afterManifest: {
            // The options file appears, so that its write fails, and crew.toml is not what was written.
            try? write("[claude]\nagent = \"x\"\n", to: siblingPath)
            try? write("# somebody else's crew\n", to: manifestPath)
        })) { XCTAssertTrue($0.localizedDescription.contains("could not put"), $0.localizedDescription) }
        XCTAssertEqual(content, "# somebody else's crew\n", "Not removed")
        XCTAssertTrue(CrewManifestStore.isUnfinished(root: repo))
    }

    func testAFirstSaveThatFailsOnTheOptionsFileRemovesTheCrewItWrote() throws {
        try removeManifest()
        let reply = try CrewNative.inspect(repo)
        var draft = CrewDraft(reply: reply)
        draft.defaults.permissionMode = "plan"
        XCTAssertThrowsError(try save(draft, revision: reply.revision, afterManifest: {
            try? write("[claude]\nagent = \"x\"\n", to: siblingPath)
        })) { XCTAssertTrue($0.localizedDescription.contains("Nothing was saved"), $0.localizedDescription) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: manifestPath))
        XCTAssertFalse(CrewManifestStore.isUnfinished(root: repo))
    }

    func testASaveThatCompletesLeavesNoMarker() throws {
        var (draft, revision) = try open()
        draft.defaults.permissionMode = "plan"
        try save(draft, revision: revision)
        XCTAssertFalse(CrewManifestStore.isUnfinished(root: repo))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo + "/" + CrewManifestStore.unfinishedFile))
    }

    func testTheReplyAfterASaveKeepsAnOptionsFileThatCannotBeRead() throws {
        try FileManager.default.createSymbolicLink(atPath: siblingPath, withDestinationPath: sandbox.path("elsewhere.toml"))
        var (draft, revision) = try open()
        draft.roles[0].prompt = "Changed."
        let saved = try save(draft, revision: revision)
        guard case .unreadable = saved.sibling else { return XCTFail("\(saved.sibling)") }
        let reply = CrewReply.native(root: saved.root, manifest: saved.manifest, exists: true, revision: saved.revision,
                                     sibling: saved.sibling)
        XCTAssertTrue(reply.editable?.siblingProblem?.contains("wooloo-crew.toml") == true)
        XCTAssertEqual(saved.revision, try snapshot().revision)
    }

    // MARK: A crew that does not exist yet

    private func removeManifest() throws { try FileManager.default.removeItem(atPath: manifestPath) }

    func testANewCrewStartsFromTheOptionsFileTheProjectHas() throws {
        try removeManifest()
        try write("[claude]\npermission_mode = \"plan\"\n", to: siblingPath)
        let reply = try CrewNative.inspect(repo)
        XCTAssertEqual(reply.exists, false)
        XCTAssertEqual(reply.editable?.defaults.permissionMode, "plan")
        XCTAssertNotNil(reply.revision, "A change to the file since is detected")
        var draft = CrewDraft(reply: reply)
        XCTAssertEqual(draft.defaults.permissionMode, "plan")
        XCTAssertTrue(draft.editsFields)
        draft.defaults.model = "opus"
        try save(draft, revision: reply.revision)
        XCTAssertEqual(sibling, "[claude]\npermission_mode = \"plan\"\n", "Kept byte for byte")
        XCTAssertTrue(content.contains("model = \"opus\""))
    }

    func testANewCrewKeepsAnOptionsFileThatNamesRolesItHasNotGotYet() throws {
        try removeManifest()
        let file = "[claude]\nagent = \"a\"\n\n[roles.x]\npermission_mode = \"plan\"\n"
        try write(file, to: siblingPath)
        let reply = try CrewNative.inspect(repo)
        XCTAssertNotNil(reply.editable?.siblingProblem, "The file names a role that is not there")
        let draft = CrewDraft(reply: reply)
        XCTAssertNoThrow(try save(draft, revision: reply.revision))
        XCTAssertEqual(sibling, file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: manifestPath))
    }

    func testANewCrewNoticesTheOptionsFileChangingMeanwhile() throws {
        try removeManifest()
        try write("[claude]\nagent = \"a\"\n", to: siblingPath)
        let reply = try CrewNative.inspect(repo)
        try write("[claude]\nagent = \"b\"\n", to: siblingPath)
        XCTAssertThrowsError(try save(CrewDraft(reply: reply), revision: reply.revision)) { XCTAssertEqual($0 as? CrewSaveError, .changed) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: manifestPath))
        // Without the file there is no revision, as before.
        try FileManager.default.removeItem(atPath: siblingPath)
        XCTAssertNil(try CrewNative.inspect(repo).revision)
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
                                     sibling: saved.sibling)
        let editable = try XCTUnwrap(reply.editable)
        XCTAssertEqual(editable.defaults.permissionMode, "plan")
        XCTAssertEqual(editable.roles[1].claude.model, "haiku")
        XCTAssertTrue(editable.siblingExists)
        XCTAssertNil(editable.siblingProblem)
        XCTAssertEqual(CrewDraft(reply: reply).defaults, draft.defaults)
    }
}
