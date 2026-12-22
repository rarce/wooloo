import XCTest
@testable import wooloo

/// What the setup assistant asks, the defaults of each workflow, and what blocks Create.
final class CrewSetupFormTests: XCTestCase {
    private let remote = CrewSetupContext(folder: "My Project", hasRemote: true, defaultBase: "origin/main")
    private let offline = CrewSetupContext(folder: "My Project", hasRemote: false, defaultBase: nil)

    private func known(_ base: String = "origin/main") -> CrewSetupBaseStatus {
        CrewSetupBaseStatus(base: base, problem: nil, known: true)
    }

    // MARK: Defaults

    func testDefaultsAreTheHelpersWithYes() {
        let form = CrewSetupForm(context: remote)
        XCTAssertEqual(form.preset, .solo, "start here if unsure")
        XCTAssertEqual(form.name, "my-project")
        XCTAssertEqual(form.models, .profile("balanced"), "the helper's default models are the balanced ones")
        XCTAssertTrue(form.ignore)
        XCTAssertEqual(form.base, "origin/main")
        XCTAssertTrue(form.separateWorktrees)
    }

    func testWithoutARemoteBranchWorktreesAreOffByDefault() {
        let form = CrewSetupForm(context: offline)
        XCTAssertFalse(form.separateWorktrees)
        XCTAssertEqual(form.base, "")
        var noBranch = CrewSetupForm(context: CrewSetupContext(folder: "x", hasRemote: true, defaultBase: nil))
        noBranch.preset = .review
        XCTAssertFalse(noBranch.usesWorktrees(CrewSetupContext(folder: "x", hasRemote: true, defaultBase: nil)) && noBranch.separateWorktrees)
    }

    func testEachWorkflowDecidesItsCheckout() {
        var form = CrewSetupForm(context: remote)
        for (preset, uses, chooses) in [(CrewPreset.solo, false, false), (.review, true, true), (.parallel, true, false), (.research, false, false)] {
            form.preset = preset
            XCTAssertEqual(form.usesWorktrees(remote), uses, "\(preset)")
            XCTAssertEqual(form.choosesCheckout(remote), chooses, "\(preset)")
            XCTAssertEqual(form.setup(remote).base != nil, uses, "\(preset)")
        }
        form.preset = .review
        form.separateWorktrees = false
        XCTAssertFalse(form.usesWorktrees(remote))
        XCTAssertNil(form.setup(remote).base)
    }

    func testWithoutARemoteOnlyTheSharedCheckoutIsOffered() {
        var form = CrewSetupForm(context: offline)
        form.preset = .review
        form.separateWorktrees = true
        XCTAssertFalse(form.usesWorktrees(offline))
        XCTAssertFalse(form.choosesCheckout(offline))
        XCTAssertNil(form.blocker(offline, baseStatus: nil), "a review crew can share the checkout")
        form.preset = .parallel
        XCTAssertEqual(form.blocker(offline, baseStatus: nil),
                       "Worktrees require a configured Git remote; configure one first, or use solo, research, or review --shared-checkout.")
    }

    func testTheSetupIsWhatTheWriterTakes() {
        var form = CrewSetupForm(context: remote)
        form.preset = .parallel
        form.base = "  origin/develop \n"
        form.models = .inherit
        form.ignore = false
        let setup = form.setup(remote)
        XCTAssertEqual(setup, CrewSetup(preset: .parallel, name: "my-project", base: "origin/develop", models: .inherit, ignore: false))
        XCTAssertNil(setup.problem)
    }

    // MARK: Blockers

    func testNothingIsAskedBeforeTheProjectIsRead() {
        XCTAssertEqual(CrewSetupForm().blocker(nil, baseStatus: nil), "Reading the project…")
    }

    func testTheNameMustBeAnAgentName() {
        var form = CrewSetupForm(context: remote)
        for name in ["", "Bad Name", "1abc", String(repeating: "a", count: 22)] {
            form.name = name
            XCTAssertNotNil(form.blocker(remote, baseStatus: nil), name)
        }
        form.name = "ok_name-1"
        XCTAssertNil(form.blocker(remote, baseStatus: nil))
    }

    func testTheBaseMustBeCheckedBeforeCreating() {
        var form = CrewSetupForm(context: remote)
        form.preset = .review
        XCTAssertEqual(form.blocker(remote, baseStatus: nil), "Checking the branch…")
        XCTAssertEqual(form.blocker(remote, baseStatus: known("origin/other")), "Checking the branch…", "an answer about another base")
        XCTAssertNil(form.blocker(remote, baseStatus: known()))
        form.base = " origin/main "
        XCTAssertNil(form.blocker(remote, baseStatus: known()), "spaces around the base are ignored")
        form.base = ""
        XCTAssertEqual(form.blocker(remote, baseStatus: nil), "Choose the remote branch the worktrees start from, such as origin/main.")
        form.base = "origin"
        XCTAssertEqual(form.blocker(remote, baseStatus: nil), "Use a configured remote and branch, such as origin/main.")
    }

    func testABaseGitRefusesBlocksAndAnUnfetchedOneNeedsConsent() {
        var form = CrewSetupForm(context: remote)
        form.preset = .review
        let refused = CrewSetupBaseStatus(base: "origin/main", problem: "remote \"origin\" is not configured in this repository", known: false)
        XCTAssertEqual(form.blocker(remote, baseStatus: refused), "Remote \"origin\" is not configured in this repository.")
        let unfetched = CrewSetupBaseStatus(base: "origin/main", problem: nil, known: false)
        XCTAssertEqual(form.blocker(remote, baseStatus: unfetched),
                       "origin/main is not among the fetched remote branches: fetch it, or choose Use it anyway.")
        form.useUnfetchedBase = true
        XCTAssertNil(form.blocker(remote, baseStatus: unfetched))
    }

    func testASharedCheckoutNeedsNoBase() {
        var form = CrewSetupForm(context: remote)
        form.preset = .review
        form.separateWorktrees = false
        form.base = "nonsense"
        XCTAssertNil(form.blocker(remote, baseStatus: nil))
    }

    // MARK: Claude

    func testTheFlagsRequiredFollowTheModels() {
        var form = CrewSetupForm(context: remote)
        XCTAssertEqual(form.requiredFlags, CrewClaudeAvailability.baseFlags.union(["--permission-mode", "--model", "--effort", "--fallback-model"]))
        form.models = .inherit
        XCTAssertEqual(form.requiredFlags, CrewClaudeAvailability.baseFlags.union(["--permission-mode"]),
                       "Every crew starts with a mode: wooloo's Auto when none is set")
    }

    func testTheClaudeRowSeparatesWhatToFixFromWhatCouldNotBeTold() {
        let ready = CrewClaudeAvailability.Report(path: "/bin/claude", version: .init(2, 1, 347), login: .signedIn,
                                                  helpFlags: ["--session-id", "--resume", "--name"], checkedAt: Date())
        XCTAssertEqual(CrewSetupClaudeRow.make(ready), CrewSetupClaudeRow(title: "claude 2.1.347", problems: [], unknowns: []))
        XCTAssertTrue(CrewSetupClaudeRow.make(ready).isReady)
        let missing = CrewClaudeAvailability.Report(path: nil, version: nil, login: .notChecked, helpFlags: nil, checkedAt: Date())
        XCTAssertEqual(CrewSetupClaudeRow.make(missing).title, "claude was not found")
        XCTAssertEqual(CrewSetupClaudeRow.make(missing).problems, [CrewClaudeAvailability.Problem.missing.message])
        var unsure = ready
        unsure.login = .unknown
        unsure.version = nil
        let row = CrewSetupClaudeRow.make(unsure)
        XCTAssertEqual(row.title, "claude, version unknown")
        XCTAssertEqual(row.problems, [])
        XCTAssertEqual(row.unknowns.count, 2)
        XCTAssertFalse(row.isReady)
        var old = ready
        old.version = .init(2, 0, 1)
        old.login = .signedOut
        XCTAssertEqual(CrewSetupClaudeRow.make(old).problems.count, 2)
    }

    func testTheAssistantSaysWhereOtherAgentsAreMade() {
        XCTAssertTrue(CrewSetupWords.otherAgents.contains("herdr-crew command-line tool, installed separately"))
        XCTAssertTrue(CrewSetupWords.otherAgents.contains("Codex"))
        XCTAssertTrue(CrewSetupWords.trustNote.contains("trust"))
    }
}
