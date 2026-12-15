import XCTest
@testable import wooloo

/// Creating a crew from the setup assistant's choices: under the project lock, nothing overwritten, no
/// symlink followed, and the `.gitignore` rules added as the helper adds them.
final class CrewSetupWriterTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: String { sandbox.path("repo") }
    private var manifestPath: String { repo + "/.herdr/crew.toml" }
    private var gitignorePath: String { repo + "/.gitignore" }
    private var realRepo: String { URL(fileURLWithPath: repo).resolvingSymlinksInPath().path }

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        try sandbox.sh("""
        git init -q -b main origin.git --bare
        git init -q -b main repo
        cd repo
        git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
        git remote add origin ../origin.git
        git push -q origin main
        git fetch -q origin
        """)
    }

    override func tearDown() { sandbox.tearDown() }

    private func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    private func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: repo + "/" + relative) }
    private func git(_ root: String) -> CrewSetupGit {
        CrewSetupGit(ignore: CrewIgnoreRulesTests.git(at: root), run: CrewIgnoreRulesTests.plainGit(at: root))
    }

    private func create(_ setup: CrewSetup, in directory: String? = nil, lockWait: TimeInterval = 10) throws -> CrewSetupWriter.Created {
        try CrewSetupWriter.createBlocking(setup, in: directory ?? repo, git: git, lockWait: lockWait)
    }

    private let review = CrewSetup(preset: .review, name: "fx", base: "origin/main")

    // MARK: Creating

    func testCreatesTheCrewAndTheGitignoreRules() throws {
        let created = try create(review)
        let rendering = try CrewInitManifest.render(review, root: realRepo)
        XCTAssertEqual(text(manifestPath), rendering.text)
        XCTAssertEqual(created.saved.text, rendering.text)
        XCTAssertEqual(created.saved.manifest.roles.map(\.name), ["fx-lead", "fx-dev", "fx-reviewer"])
        guard case .updated(let addition) = created.ignore else { return XCTFail("\(created.ignore)") }
        XCTAssertEqual(text(gitignorePath), addition)
        XCTAssertTrue(addition.contains("/.worktrees/"))
        XCTAssertFalse(exists(CrewClaudeOptions.file), "inherit models need no options file")
        XCTAssertFalse(exists(CrewManifestStore.unfinishedFile))
        // The new crew is what the native inspection finds.
        XCTAssertEqual(try CrewNative.inspect(repo).exists, true)
    }

    func testTheGitignoreIsAppendedToAndTheUsersLinesStay() throws {
        try "node_modules/\n*.log\n".write(toFile: gitignorePath, atomically: true, encoding: .utf8)
        let created = try create(CrewSetup(preset: .solo, name: "fx"))
        let result = try XCTUnwrap(text(gitignorePath))
        XCTAssertTrue(result.hasPrefix("node_modules/\n*.log\n\n# Generated crew files\n/.herdr/status.json\n"))
        XCTAssertFalse(result.contains("/.worktrees/"), "a crew without worktrees ignores none")
        guard case .updated = created.ignore else { return XCTFail("\(created.ignore)") }
    }

    func testAnExistingGitignoreKeepsItsMode() throws {
        for mode in [0o600, 0o664, 0o640] {
            try? FileManager.default.removeItem(atPath: repo + "/.herdr")
            try "node_modules/\n".write(toFile: gitignorePath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: gitignorePath)
            _ = try create(review)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: gitignorePath)[.posixPermissions] as? Int, mode)
            XCTAssertTrue(try XCTUnwrap(text(gitignorePath)).hasPrefix("node_modules/\n\n# Generated crew files\n"))
        }
    }

    func testRulesThatAreThereAreNotAddedAgain() throws {
        _ = try create(review)
        try FileManager.default.removeItem(atPath: manifestPath)
        let before = text(gitignorePath)
        let created = try create(review)
        XCTAssertEqual(created.ignore, .current)
        XCTAssertEqual(text(gitignorePath), before)
    }

    func testNotAskedToIgnoreLeavesTheGitignoreAlone() throws {
        try "node_modules/\n".write(toFile: gitignorePath, atomically: true, encoding: .utf8)
        var setup = review
        setup.ignore = false
        XCTAssertEqual(try create(setup).ignore, .skipped)
        XCTAssertEqual(text(gitignorePath), "node_modules/\n")
        XCTAssertTrue(exists(".herdr/crew.toml"))
    }

    func testAProfileIsWrittenIntoTheManifest() throws {
        var setup = review
        setup.models = .profile("balanced")
        let created = try create(setup)
        let rendering = try CrewInitManifest.render(setup, root: realRepo)
        XCTAssertEqual(text(manifestPath), rendering.text)
        XCTAssertEqual(created.saved.sibling, .missing)
        XCTAssertFalse(exists(CrewClaudeOptions.file), "nothing herdr-crew does not read is set")
        XCTAssertFalse(exists(CrewManifestStore.unfinishedFile))
        XCTAssertEqual(CrewModelProfile.matching(CrewDraft(reply: try CrewNative.inspect(repo)))?.id, "balanced")
    }

    func testCreatingFromAWorktreeCreatesTheCrewInTheMainCheckout() throws {
        try sandbox.sh("cd repo\ngit worktree add -q ../linked -b linked")
        _ = try create(review, in: sandbox.path("linked"))
        XCTAssertTrue(exists(".herdr/crew.toml"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sandbox.path("linked/.herdr/crew.toml")))
    }

    // MARK: Refusals

    func testAnExistingCrewIsNeverOverwritten() throws {
        try FileManager.default.createDirectory(atPath: repo + "/.herdr", withIntermediateDirectories: true)
        try "mine\n".write(toFile: manifestPath, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try create(review)) { error in
            XCTAssertTrue(error.localizedDescription.contains("already exists"), error.localizedDescription)
        }
        XCTAssertEqual(text(manifestPath), "mine\n")
        XCTAssertNil(text(gitignorePath), "nothing is written when the crew is refused")
    }

    func testAnOptionsFileWithoutACrewIsNotCarriedOver() throws {
        try FileManager.default.createDirectory(atPath: repo + "/.herdr", withIntermediateDirectories: true)
        try "[claude]\nmodel = \"opus\"\n".write(toFile: repo + "/" + CrewClaudeOptions.file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try create(review)) { error in
            XCTAssertTrue(error.localizedDescription.contains(CrewClaudeOptions.file), error.localizedDescription)
        }
        XCTAssertFalse(exists(".herdr/crew.toml"))
    }

    func testASymlinkedHerdrDirectoryIsRefused() throws {
        try FileManager.default.createDirectory(atPath: sandbox.path("elsewhere"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: repo + "/.herdr", withDestinationPath: sandbox.path("elsewhere"))
        XCTAssertThrowsError(try create(review)) { error in
            XCTAssertTrue(error.localizedDescription.contains("symlink"), error.localizedDescription)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: sandbox.path("elsewhere")), [])
    }

    func testASymlinkedGitignoreKeepsTheCrewAndSaysWhatToDo() throws {
        try "outside\n".write(toFile: sandbox.path("outside"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: gitignorePath, withDestinationPath: sandbox.path("outside"))
        let created = try create(review)
        XCTAssertTrue(exists(".herdr/crew.toml"), "the crew exists")
        guard case .failed(let message) = created.ignore else { return XCTFail("\(created.ignore)") }
        XCTAssertTrue(message.contains("Created .herdr/crew.toml, but could not update .gitignore"), message)
        XCTAssertTrue(message.contains("by hand"), message)
        XCTAssertEqual(text(sandbox.path("outside")), "outside\n", "the link's target is not written")
    }

    func testABusyProjectIsNotWrittenTo() throws {
        let lock = try CrewProjectLock(root: realRepo, wait: 1)
        defer { lock.release() }
        XCTAssertThrowsError(try create(review, lockWait: 0.2)) { XCTAssertEqual($0 as? CrewSaveError, .busy) }
        XCTAssertFalse(exists(".herdr/crew.toml"))
    }

    func testABaseGitDoesNotAcceptIsRefusedByTheWriterItself() throws {
        for base in ["origin/a b", "origin/a\nb", "nowhere/main", "origin/a..b"] {
            XCTAssertThrowsError(try create(CrewSetup(preset: .review, name: "fx", base: base)), base)
            XCTAssertFalse(exists(".herdr"), base)
            XCTAssertThrowsError(try CrewSetupWriter.preview(CrewSetup(preset: .review, name: "fx", base: base), in: repo, git: git), base)
        }
    }

    func testWorktreesNeedARemote() throws {
        try sandbox.sh("cd repo\ngit remote remove origin")
        XCTAssertThrowsError(try create(review)) { error in
            XCTAssertEqual(error.localizedDescription, CrewWorktreeBase.noRemote)
        }
        XCTAssertFalse(exists(".herdr"))
        // A crew that shares the checkout needs none.
        _ = try create(CrewSetup(preset: .review, name: "fx", base: nil))
        XCTAssertTrue(exists(".herdr/crew.toml"))
    }

    func testASetupTheAssistantShouldNotHaveSentIsRefusedBeforeWriting() {
        XCTAssertThrowsError(try create(CrewSetup(preset: .parallel, name: "fx")))
        XCTAssertFalse(exists(".herdr"))
    }

    // MARK: Preview

    func testThePreviewIsWhatCreatingWrites() throws {
        try "node_modules/\n".write(toFile: gitignorePath, atomically: true, encoding: .utf8)
        let preview = try CrewSetupWriter.preview(review, in: repo, git: git)
        XCTAssertNil(preview.gitignoreProblem)
        XCTAssertFalse(exists(".herdr"), "a preview writes nothing")
        let created = try create(review)
        XCTAssertEqual(text(manifestPath), preview.rendering.text)
        XCTAssertEqual(created.ignore, .updated(preview.gitignoreAddition))
        XCTAssertEqual(text(gitignorePath), "node_modules/\n" + preview.gitignoreAddition)
    }

    func testThePreviewSaysWhenTheGitignoreCannotBeUpdated() throws {
        try FileManager.default.createSymbolicLink(atPath: gitignorePath, withDestinationPath: sandbox.path("outside"))
        let preview = try CrewSetupWriter.preview(review, in: repo, git: git)
        XCTAssertNotNil(preview.gitignoreProblem)
        XCTAssertEqual(preview.gitignoreAddition, "")
    }

    func testThePreviewWarnsWhenCrewTomlIsIgnored() throws {
        try "/*\n!/src/\n".write(toFile: gitignorePath, atomically: true, encoding: .utf8)
        let preview = try CrewSetupWriter.preview(review, in: repo, git: git)
        XCTAssertTrue(preview.warning?.contains("ignores .herdr/crew.toml") == true, preview.warning ?? "nil")
    }
}
