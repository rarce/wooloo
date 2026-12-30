import os
import SwiftUI
import XCTest
@testable import wooloo

/// What the Git bar's commit and sync buttons offer.
final class WorkspaceGitBarPlanTests: XCTestCase {
    private func change(_ path: String, _ index: Character, _ worktree: Character) -> WorkspaceFileChange {
        WorkspaceFileChange(path: path, indexStatus: index, worktreeStatus: worktree, originalPath: nil)
    }

    func testStagedChangesAreCommittedFirst() {
        let plan = WorkspaceCommitPlan(changes: [change("src/a.swift", "M", " "), change("b.txt", " ", "M")])
        XCTAssertEqual(plan.defaultMode, .staged)
        XCTAssertEqual(plan.suggestion, "Update a.swift", "The suggestion names the one staged file")

        let unstaged = WorkspaceCommitPlan(changes: [change("b.txt", " ", "M"), change("new.txt", "?", "?")])
        XCTAssertEqual(unstaged.defaultMode, .tracked)
        XCTAssertEqual(unstaged.suggestion, "Update b.txt", "Untracked files are not committed by default")
    }

    func testSuggestionDescribesTheChange() {
        XCTAssertEqual(WorkspaceCommitPlan(changes: [change("dir/new.txt", "A", " ")]).suggestion, "Create new.txt")
        XCTAssertEqual(WorkspaceCommitPlan(changes: [change("gone.txt", "D", " ")]).suggestion, "Delete gone.txt")
        XCTAssertEqual(WorkspaceCommitPlan(changes: [change("new.txt", "?", "?")]).suggestion, nil,
                       "Nothing tracked to commit by default")
        XCTAssertNil(WorkspaceCommitPlan(changes: [change("a", "M", " "), change("b", "M", " ")]).suggestion)
    }

    func testModesNeedChangesAndAMessage() {
        let two = WorkspaceCommitPlan(changes: [change("a", " ", "M"), change("b", " ", "M"), change("c", "?", "?")])
        XCTAssertFalse(two.isAvailable(.tracked, typed: "  \n"), "Two files have no suggested message")
        XCTAssertTrue(two.isAvailable(.tracked, typed: "Fix"))
        XCTAssertFalse(two.isAvailable(.staged, typed: "Fix"), "Nothing is staged")
        XCTAssertTrue(two.isAvailable(.all, typed: "Fix"))
        XCTAssertTrue(two.isAvailable(.amend, typed: ""))
        XCTAssertFalse(WorkspaceCommitPlan(changes: []).isAvailable(.all, typed: "Fix"))

        let one = WorkspaceCommitPlan(changes: [change("a", " ", "M")])
        XCTAssertTrue(one.isAvailable(.tracked, typed: ""), "The suggestion stands in for a message")
    }

    func testADisabledCommitSaysWhy() {
        XCTAssertEqual(WorkspaceCommitPlan(changes: []).disabledReason(typed: "Fix"), "No changes to commit")
        let untracked = WorkspaceCommitPlan(changes: [change("new.txt", "?", "?")])
        XCTAssertEqual(untracked.disabledReason(typed: "Fix"), "Stage changes to commit")
        let two = WorkspaceCommitPlan(changes: [change("a", " ", "M"), change("b", " ", "M")])
        XCTAssertEqual(two.disabledReason(typed: " \n"), "Write a commit message")
        XCTAssertNil(two.disabledReason(typed: "Fix"))
        let one = WorkspaceCommitPlan(changes: [change("a", " ", "M")])
        XCTAssertNil(one.disabledReason(typed: ""), "The suggestion stands in for a message")
    }

    func testSyncFailuresNameTheAction() {
        XCTAssertEqual(WorkspaceGitSync.pull.failureTitle, "Couldn't Pull")
        XCTAssertEqual(WorkspaceGitSync.forcePush.failureTitle, "Couldn't Force Push")
        XCTAssertEqual(WorkspaceGitSync.publish(remote: "origin", branch: "topic").failureTitle, "Couldn't Publish “topic”")
    }

    @MainActor
    func testTheWorktreePickerDoesNotRepeatTheRootRowsName() {
        XCTAssertNil(WorkspaceGitBarModel.pickerTitle(worktree: "repo", root: "/code/repo"))
        XCTAssertEqual(WorkspaceGitBarModel.pickerTitle(worktree: "repo", root: "/code/repo/docs"), "repo")
    }

    func testMessageFallsBackToTheSuggestionExceptForAmend() {
        let plan = WorkspaceCommitPlan(changes: [change("a.txt", " ", "M")])
        XCTAssertEqual(plan.message(for: .tracked, typed: "  Fix it \n"), "Fix it")
        XCTAssertEqual(plan.message(for: .tracked, typed: ""), "Update a.txt")
        XCTAssertEqual(plan.message(for: .amend, typed: ""), "", "An empty amend keeps the last message")
    }

    private func status(branch: String? = "main", upstream: String? = "origin/main", ahead: Int = 0, behind: Int = 0,
                        remotes: [String] = ["origin"], sameDestination: Bool = true) -> WorkspaceSyncPlan {
        WorkspaceSyncPlan(status: WorkspaceBranchStatus(branch: branch, shortHead: "abc1234", upstream: upstream,
                                                        ahead: ahead, behind: behind, remotes: remotes,
                                                        syncTarget: sameDestination && upstream != nil ? WorkspaceSyncTarget(branch: branch ?? "", remote: "origin", remoteRef: "refs/heads/main") : nil))
    }

    func testSyncDistinguishesDivergenceFromPullAndPush() {
        let publish = status(branch: "feature", upstream: nil, remotes: ["upstream", "origin"])
        guard case .publish(let remote, let branch) = publish.primaryAction else { return XCTFail("\(publish.primaryAction)") }
        XCTAssertEqual([remote, branch], ["origin", "feature"])
        XCTAssertEqual(publish.primaryTitle, "Publish")
        XCTAssertFalse(publish.tracksUpstream)

        let both = status(ahead: 1, behind: 2)
        XCTAssertEqual(both.primaryTitle, "Sync ↓2 ↑1")
        XCTAssertEqual(both.primaryHelp, "Pull 2 commits, then push to origin/main")

        let ahead = status(ahead: 3)
        XCTAssertEqual(ahead.primaryTitle, "Push ↑3")
        XCTAssertEqual(ahead.primaryHelp, "Push 3 commits to origin/main")

        XCTAssertEqual(status().primaryTitle, "Fetch")
        XCTAssertEqual(status(behind: 1).primaryHelp, "Pull 1 commit")
    }

    func testDifferentPushDestinationKeepsActionsSeparate() {
        let both = status(ahead: 3, behind: 2, sameDestination: false)
        guard case .pull = both.primaryAction else { return XCTFail("Expected separate Pull") }
        XCTAssertEqual(both.primaryTitle, "Pull ↓2 ↑3")
        XCTAssertEqual(status(ahead: 3, sameDestination: false).primaryTitle, "Push")
    }

    func testDetachedHeadOrNoRemotes() {
        XCTAssertEqual(status(branch: nil, upstream: nil).primaryTitle, "Fetch", "A detached HEAD cannot be published")
        let local = status(upstream: nil, remotes: [])
        XCTAssertFalse(local.hasRemote)
        XCTAssertEqual(local.primaryHelp, "This repository has no remotes")
    }
}

/// `WorkspaceGitBarModel` against a disposable repository.
@MainActor
final class WorkspaceGitBarModelTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var model: WorkspaceGitBarModel!

    override func setUp() async throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.sh("git branch other", in: "repo")
        model = WorkspaceGitBarModel()
        await model.load(repo)
    }

    override func tearDown() async throws {
        // XCTest keeps each test until the last one ends, and the model would read after every Git operation of the others.
        model = nil
        sandbox.tearDown()
    }

    /// Waits until the running operation is done and `reloaded` holds after the reload that follows.
    private func settle(until reloaded: () -> Bool = { true }) async {
        await waitUntil("the operation ends") { model.running == nil }
        XCTAssertNil(model.running, "The operation did not finish")
        await waitUntil("the reload that follows") { reloaded() }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    /// Runs one operation and returns what it reported: nil inside for success, else the error.
    private func run(_ start: (@escaping (String?) -> Void) -> Void) async -> String?? {
        var outcome: String??
        start { outcome = .some($0) }
        await settle()
        return outcome
    }

    private func log() throws -> String {
        try sandbox.sh("git log --format=%s", in: "repo").trimmingCharacters(in: .newlines)
    }

    func testNavigationImmediatelyBlocksOldForcePushAndBranchCreation() async throws {
        let another = try sandbox.repository("another")
        let oldBranch = try XCTUnwrap(model.localBranches.first { $0.name == "other" })
        XCTAssertTrue(model.canMutate(at: repo.identity))
        model.select(another)
        XCTAssertNil(model.loadedLocationIdentity)
        XCTAssertFalse(model.canMutate(at: another.identity))
        var called = false
        model.perform(.forcePush) { _ in called = true }
        model.createBranch("must-not-exist") { _ in called = true }
        model.switchBranch(oldBranch) { _ in called = true }
        XCTAssertNil(model.running)
        XCTAssertFalse(called)
        await model.load(another)
        XCTAssertTrue(model.canMutate(at: another.identity))
        XCTAssertFalse(model.canMutate(at: repo.identity), "An old confirmation must stay invalid after B finishes loading")
        XCTAssertFalse(model.localBranches.contains { $0.name == "must-not-exist" })
    }

    func testCommitRequiresListingFromTheLoadedSpace() async throws {
        let another = try sandbox.repository("another")
        await model.load(another)
        XCTAssertTrue(model.canMutate(at: another.identity))
        let stale = WorkspaceCommitPlan(changes: [], locationIdentity: repo.identity)
        XCTAssertFalse(model.canCommit(stale))
        model.commit(.amend, plan: stale) { _ in XCTFail("A stale listing must not commit") }
        XCTAssertNil(model.running)
        XCTAssertTrue(model.canCommit(WorkspaceCommitPlan(changes: [], locationIdentity: another.identity)))
        XCTAssertFalse(model.canCommit(WorkspaceCommitPlan(changes: [])))
    }

    func testAFailedLoadSaysWhyAndCanBeTriedAgain() async throws {
        XCTAssertNil(model.loadError)
        XCTAssertNil(model.retryLoad(), "Nothing has failed")
        try sandbox.write(["plain/x.txt": "x\n"], in: ".")
        let plain = sandbox.location("plain")
        await model.load(plain)
        XCTAssertNil(model.status)
        XCTAssertNotNil(model.loadError)

        model.select(repo)
        XCTAssertNil(model.loadError, "Another Space has not failed")
        // Back on it, with its error again to retry.
        await model.load(plain)
        XCTAssertNotNil(model.loadError)

        let again = model.retryLoad()
        XCTAssertNil(model.loadError, "The retry shows")
        await again?.value
        XCTAssertNotNil(model.loadError, "It failed again")

        try sandbox.sh("git init -q -b main", in: "plain")
        try sandbox.configure("plain")
        try sandbox.sh("git add -A && git commit -q -m Initial", in: "plain")
        await model.retryLoad()?.value
        XCTAssertNil(model.loadError)
        XCTAssertEqual(model.status?.branch, "main")
    }

    /// Cause 3 of #606: the branch of the Space shown before stayed until the new one was read.
    func testAnotherSpaceNeverShowsTheBranchOfTheOneBefore() async throws {
        let another = try sandbox.repository("another")
        try sandbox.sh("git checkout -q -b feature", in: "repo")
        await model.load(repo)
        XCTAssertEqual(model.status?.branch, "feature")
        XCTAssertFalse(model.isShowing(another), "The view asks this before it is selected")
        model.select(another)
        XCTAssertNil(model.status)
        XCTAssertNil(model.repository)
        await waitUntil("its own branch") { model.status?.branch == "main" }
        // Back on the first, what is known of it shows at once, and nothing can be changed until it is read.
        model.select(repo)
        XCTAssertEqual(model.status?.branch, "feature")
        XCTAssertFalse(model.canMutate(at: repo.identity))
        await waitUntil("the first is read again") { model.canMutate(at: repo.identity) }
    }

    /// Two windows on one worktree: what one does shows in the other.
    func testAnotherWindowFollowsAnOperation() async throws {
        let window = WorkspaceGitBarModel()
        await window.load(repo)
        let other = try XCTUnwrap(model.localBranches.first { $0.name == "other" })
        model.switchBranch(other) { _ in }
        await settle { model.status?.branch == "other" }
        XCTAssertEqual(window.status, model.status)
        XCTAssertEqual(window.repository, model.repository)
    }

    func testAFailureKeepsTheBranchAndDisablesTheOperations() async throws {
        let index = try Data(contentsOf: URL(fileURLWithPath: sandbox.path("repo/.git/index")))
        try sandbox.write([".git/index": "invalid index"], in: "repo")
        await model.load(repo)
        XCTAssertEqual(model.status?.branch, "main")
        XCTAssertNotNil(model.loadError)
        XCTAssertNotNil(SpaceGitAge.text(model.freshness))
        XCTAssertFalse(model.canMutate(at: repo.identity))
        XCTAssertTrue(model.canWrite(at: repo.identity), "A message being typed goes on")
        try index.write(to: URL(fileURLWithPath: sandbox.path("repo/.git/index")))
        await model.retryLoad()?.value
        XCTAssertNil(model.loadError)
        XCTAssertNil(SpaceGitAge.text(model.freshness))
        XCTAssertTrue(model.canMutate(at: repo.identity))
    }

    /// The ↑↓ of the list are those of the bar while a window keeps them up to date.
    func testTheListAgreesWithTheBar() async throws {
        try sandbox.sh("git clone -q --bare repo origin.git")
        try sandbox.sh("git remote add origin ../origin.git && git fetch -q && git branch -qu origin/main", in: "repo")
        let row = SpaceGitWatch()
        row.follow(repo)
        try sandbox.sh("git commit -q --allow-empty -m Local", in: "repo")
        await waitUntil("the row follows") { row.live == SpaceGitDivergence(ahead: 1, behind: 0) }
        XCTAssertEqual(model.status?.ahead, 1)
        XCTAssertEqual(row.live?.text, "1 commit ahead of upstream")
        model.setVisible(false)
        XCTAssertNil(row.live, "Then Herdr's are shown")
        model.setVisible(true)
        await waitUntil("the row is back") { row.live != nil }
        row.follow(sandbox.location("elsewhere"))
        XCTAssertNil(row.live)
    }

    func testTheAgeSaysTheDayWhenItIsNotToday() throws {
        let now = Date()
        XCTAssertNil(SpaceGitAge.text(.current))
        XCTAssertNil(SpaceGitAge.text(.failed("No", since: nil)))
        let today = try XCTUnwrap(SpaceGitAge.text(.late(since: now), now: now))
        let before = try XCTUnwrap(SpaceGitAge.text(.failed("No", since: now.addingTimeInterval(-3 * 86_400)), now: now))
        XCTAssertTrue(today.hasPrefix("As of "))
        XCTAssertGreaterThan(before.count, today.count)
    }

    func testLoadReadsBranchesAndStatus() {
        XCTAssertEqual(model.status?.branch, "main")
        XCTAssertEqual(model.localBranches.map(\.name).sorted(), ["main", "other"])
        XCTAssertTrue(model.otherWorktrees.isEmpty)
        XCTAssertNotNil(model.currentWorktree)
    }

    func testCommitUsesTheSuggestionAndClearsTheMessage() async throws {
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        let plan = WorkspaceCommitPlan(changes: [WorkspaceFileChange(path: "a.txt", indexStatus: " ",
                                                                     worktreeStatus: "M", originalPath: nil)], locationIdentity: repo.identity)
        model.message = "   "
        let outcome = await run { model.commit(.tracked, plan: plan, finished: $0) }
        XCTAssertEqual(outcome, .some(nil))
        XCTAssertEqual(try log(), "Update a.txt\nInitial")
        XCTAssertEqual(model.message, "")
    }

    /// A failed commit reports Git's error and keeps the typed message.
    func testFailedCommitKeepsTheMessage() async throws {
        model.message = "Nothing to commit"
        let outcome = await run { model.commit(.tracked, plan: WorkspaceCommitPlan(changes: [], locationIdentity: repo.identity), finished: $0) }
        XCTAssertNotNil(outcome ?? nil)
        XCTAssertEqual(model.message, "Nothing to commit")
        XCTAssertEqual(try log(), "Initial")
    }

    func testSwitchingBranchReloadsTheStatus() async throws {
        let other = try XCTUnwrap(model.localBranches.first { $0.name == "other" })
        var outcome: String??
        model.switchBranch(other) { outcome = .some($0) }
        await settle { model.status?.branch == "other" }
        XCTAssertEqual(outcome, .some(nil))
        XCTAssertEqual(model.status?.branch, "other", "The bar reloads after switching")
    }

    /// A worktree whose folder was deleted without pruning cannot be opened.
    func testOtherWorktreesLeaveOutDeletedOnes() async throws {
        try sandbox.sh("git worktree add -q ../repo-kept -b kept && git worktree add -q ../repo-gone -b gone", in: "repo")
        try sandbox.sh("rm -rf repo-gone")
        await model.load(repo)
        XCTAssertEqual(model.otherWorktrees.map { ($0.path as NSString).lastPathComponent }, ["repo-kept"])
        XCTAssertEqual(Set(model.worktreesHoldingBranches.compactMap(\.branch)), ["gone", "kept"],
                       "The deleted one still holds its branch")
    }

    /// Herdr opens worktrees from the main checkout, which a linked worktree also names.
    func testRepositoryCheckoutIsTheMainOne() async throws {
        try sandbox.sh("git worktree add -q ../repo-linked -b linked", in: "repo")
        await model.load(sandbox.location("repo-linked"))
        let main = try XCTUnwrap(model.repositoryCheckout)
        XCTAssertEqual((main as NSString).lastPathComponent, "repo")
        XCTAssertEqual(model.otherWorktrees.map(\.path), [main])
    }

    /// The worktree menu tells which worktrees have a Space, and how its agents are doing.
    func testWorktreesWithASpace() {
        let tree = WorkspaceWorktree(path: "/r/feature", branch: "feature", isBare: false, isLocked: false,
                                     isPrunable: false)
        func space(_ path: String, _ label: String, _ status: String?) -> WoolooSpace {
            WoolooSpace(id: "w1", label: label, state: status.map { AgentState($0) }, activeTabID: nil,
                        worktreePath: path)
        }
        XCTAssertNil(WorkspaceGitBarModel.spaces(of: [tree], in: [space("/r", "r", nil)]).first?.space)
        let open = WorkspaceGitBarModel.spaces(of: [tree], in: [space("/r", "r", nil),
                                                                space("/r/feature", "feature", "working")]).first?.space
        XCTAssertEqual(open?.label, "feature")
        XCTAssertEqual(WorkspaceGitBarModel.spaceTitle("feature", space: open), "feature · working")
        XCTAssertEqual(WorkspaceGitBarModel.spaceTitle("feature", space: space("/r/feature", "Fix", "blocked")),
                       "feature — Fix · needs input")
        XCTAssertEqual(WorkspaceGitBarModel.spaceTitle("feature", space: space("/r/feature", "feature", "idle")), "feature")
    }

    func testCreatingABranchSwitchesToIt() async throws {
        var outcome: String??
        model.createBranch("topic") { outcome = .some($0) }
        await settle { model.status?.branch == "topic" }
        XCTAssertEqual(outcome, .some(nil))
        XCTAssertEqual(model.localBranches.map(\.name).sorted(), ["main", "other", "topic"])
    }

    func testOperationCompletionDoesNotClearAnotherSpacesMessageOrCallItsCallback() async throws {
        try sandbox.write([".git/hooks/pre-commit": "#!/bin/sh\nsleep 0.4\n"], in: "repo")
        try sandbox.sh("chmod +x .git/hooks/pre-commit && echo more >> a.txt", in: "repo")
        let another = try sandbox.repository("another")
        var called = false
        model.message = "Original message"
        model.commit(.tracked, plan: WorkspaceCommitPlan(changes: [], locationIdentity: repo.identity)) { _ in called = true }
        await model.load(another)
        model.message = "Other Space draft"
        await settle()
        XCTAssertFalse(called)
        XCTAssertEqual(model.message, "Other Space draft")
        XCTAssertEqual(model.currentWorktree?.path, another.root)
    }

    func testSyncOffersStrategyThenRefreshesBeforeCompletion() async throws {
        try sandbox.sh("git init -q --bare -b main origin.git")
        try sandbox.sh("git remote add origin ../origin.git && git push -qu origin main", in: "repo")
        try sandbox.sh("git clone -q origin.git other")
        try sandbox.configure("other")
        try sandbox.sh("echo remote > remote.txt && git add . && git commit -qm Remote && git push -q", in: "other")
        try sandbox.sh("echo local > local.txt && git add . && git commit -qm Local && git fetch -q", in: "repo")
        await model.load(repo)
        let target = try XCTUnwrap(model.status?.syncTarget)
        var callbacks = 0
        model.perform(.sync(target: target)) { _ in callbacks += 1 }
        await settle()
        XCTAssertEqual(model.pendingSyncStrategy, target)
        XCTAssertEqual(callbacks, 0)
        model.perform(.sync(target: target, strategy: .merge)) { error in
            XCTAssertNil(error)
            XCTAssertEqual(self.model.status?.ahead, 0)
            XCTAssertEqual(self.model.status?.behind, 0)
            callbacks += 1
        }
        // The second click must be ignored throughout pull, push and final refresh.
        model.perform(.sync(target: target, strategy: .merge)) { _ in callbacks += 1 }
        await settle()
        XCTAssertEqual(callbacks, 1)
        XCTAssertNil(model.pendingSyncStrategy)
    }

    /// One operation runs at a time; another started meanwhile is ignored.
    func testOperationsDoNotOverlap() async throws {
        let other = try XCTUnwrap(model.localBranches.first { $0.name == "other" })
        var second: String??
        model.perform(.fetch) { _ in }
        XCTAssertEqual(model.running, "Fetch…")
        model.switchBranch(other) { second = .some($0) }
        await settle()
        XCTAssertNil(second as Any?)
        XCTAssertEqual(model.status?.branch, "main")
    }
}

/// The branch picker's rows for what was typed.
final class WorkspaceBranchPickerTests: XCTestCase {
    private func branch(_ name: String, remote: Bool = false, current: Bool = false,
                        upstream: String = "") -> WorkspaceBranch {
        WorkspaceBranch(id: (remote ? "refs/remotes/" : "refs/heads/") + name, name: name, isRemote: remote,
                        isCurrent: current, upstream: upstream)
    }

    private var branches: [WorkspaceBranch] {
        [branch("bugfix"), branch("main", current: true, upstream: "origin/main"), branch("topic/feature"),
         branch("origin/bugfix", remote: true), branch("origin/main", remote: true), branch("origin/release", remote: true)]
    }

    private func rows(_ query: String, branches: [WorkspaceBranch]? = nil, otherWorktrees: [WorkspaceWorktree] = [],
                      remotes: [String] = ["origin"]) -> [WorkspaceBranchPickerRow] {
        WorkspaceBranchPicker(branches: branches ?? self.branches, otherWorktrees: otherWorktrees, remotes: remotes)
            .rows(query: query)
    }

    private func creates(_ rows: [WorkspaceBranchPickerRow]) -> Bool {
        rows.contains { if case .create = $0.choice { true } else { false } }
    }

    /// The current branch first, then local branches, then remote ones that no local branch
    /// tracks or has the name of: `git switch --track origin/bugfix` would fail beside `bugfix`.
    func testListsTheCurrentBranchThenLocalThenOtherRemoteBranches() {
        XCTAssertEqual(rows("").map(\.title), ["main", "bugfix", "topic/feature", "origin/release"])
    }

    func testFiltersFuzzilyAndOffersToCreateTheTypedName() throws {
        let found = rows("feat")
        XCTAssertEqual(found.map(\.title), ["topic/feature", "feat"])
        XCTAssertEqual(found[0].positions, [6, 7, 8, 9])
        XCTAssertEqual(found[1].choice, .create("feat"))
    }

    /// Typed letters that only loosely match a branch name a new branch: ↩ creates it.
    func testCreatingComesFirstWhenNoBranchContainsTheName() {
        let found = rows("tf")
        XCTAssertEqual(found.map(\.choice), [.create("tf"), .branch(branch("topic/feature"), worktree: nil)])
        XCTAssertEqual(found[1].positions, [0, 6])

        XCTAssertEqual(rows(" release ").first?.title, "origin/release")
        XCTAssertEqual(rows("release").last?.choice, .create("release"),
                       "A remote branch of that name does not stop creating a local one")
    }

    func testDoesNotOfferExistingOrInvalidNames() {
        XCTAssertFalse(creates(rows("bugfix")))
        XCTAssertFalse(creates(rows("MAIN")), "Branch names differing only in case clash on a case-insensitive disk")
        XCTAssertFalse(creates(rows("origin/release")), "A remote branch's name would become ambiguous")
        XCTAssertFalse(creates(rows("origin/new")), "So would any name under a remote's")
        for name in ["has space", "-x", "a..b", "end/", "x.lock", "a:b", "wip~1", "@"] {
            XCTAssertFalse(WorkspaceFiles.isValidNewBranchName(name), name)
            XCTAssertFalse(creates(rows(name)), name)
        }
        for name in ["feature/login", "fix-123", "v2.0", "UPPER_case"] {
            XCTAssertTrue(WorkspaceFiles.isValidNewBranchName(name), name)
        }
    }

    /// A branch checked out in another worktree opens that worktree instead of switching.
    func testBranchesCheckedOutElsewhereOpenTheirWorktree() {
        let worktrees = [
            WorkspaceWorktree(path: "/repo-feature", branch: "topic/feature", isBare: false, isLocked: false, isPrunable: false)
        ]
        let found = rows("", otherWorktrees: worktrees)
        XCTAssertEqual(found.first { $0.title == "topic/feature" }?.choice,
                       .branch(branch("topic/feature"), worktree: worktrees[0]))
        XCTAssertEqual(found.first { $0.title == "main" }?.choice,
                       .branch(branch("main", current: true, upstream: "origin/main"), worktree: nil))
        XCTAssertEqual(found.first { $0.title == "bugfix" }?.choice, .branch(branch("bugfix"), worktree: nil))

        // A worktree deleted without pruning still holds its branch, so the row keeps saying so.
        let gone = WorkspaceWorktree(path: "/gone", branch: "bugfix", isBare: false, isLocked: false, isPrunable: true)
        XCTAssertEqual(rows("", otherWorktrees: [gone]).first { $0.title == "bugfix" }?.choice,
                       .branch(branch("bugfix"), worktree: gone))
    }

    /// A local branch named like a remote one does not hide it, and both rows stay distinct.
    func testALocalAndARemoteBranchCanShareAName() {
        let both = [branch("main", current: true), branch("origin/x"), branch("origin/x", remote: true)]
        let found = rows("x", branches: both)
        XCTAssertEqual(found.map(\.id), ["refs/heads/origin/x", "refs/remotes/origin/x", "create:x"])
    }

    /// Remote names can contain slashes; the local name drops the whole remote name.
    func testRemoteBranchesOfRemotesWithSlashes() {
        let fork = branch("team/fork/feature", remote: true)
        XCTAssertEqual(WorkspaceBranchPicker.localName(of: fork, remotes: ["origin", "team/fork"]), "feature")
        XCTAssertEqual(WorkspaceBranchPicker.localName(of: fork, remotes: []), "fork/feature",
                       "Without the remote names, the first component is taken as the remote")
        let listed = [branch("main", current: true), branch("feature"), fork]
        XCTAssertEqual(rows("", branches: listed, remotes: ["team/fork"]).map(\.title), ["main", "feature"],
                       "git switch --track would fail beside the local feature")
        XCTAssertFalse(WorkspaceBranchPicker.canCheckOut(fork, among: listed, remotes: ["team/fork"]))
        XCTAssertTrue(WorkspaceBranchPicker.canCheckOut(branch("origin/release", remote: true), among: branches,
                                                        remotes: ["origin"]))
        XCTAssertFalse(WorkspaceBranchPicker.canCheckOut(branch("origin/main", remote: true), among: branches,
                                                         remotes: ["origin"]), "main tracks it")
    }
}

/// The commit box goes with the Changes tab and comes back with what was typed (#585).
@MainActor
final class WorkspaceCommitBoxTests: XCTestCase {
    /// Explorer in a window of its own, on Changes, with one changed file.
    @MainActor
    private final class Column {
        let explorer = WorkspaceExplorerModel()
        let host: NSView
        private let window: NSWindow

        init(_ repo: WorkspaceFileLocation, github: WorkspaceGitHubModel) {
            let explorer = explorer
            explorer.showsChanges = true
            // Whatever other windows cover it, or a display that sleeps.
            explorer.pausesWhileInactive = false
            host = NSHostingView(rootView: WorkspaceBrowserView(
                location: repo, machine: nil, refreshVersion: 0, onOpenFile: { _, _, _ in }, onOpenDiff: { _, _, _, _ in }, onNewTab: { _ in },
                onNewSpace: { _, _ in }, onFindInFolder: { _, _ in }, onOpenWorktree: { _, _ in }, onOpenCommitFile: { _, _, _ in },
                model: explorer, explorerTab: "changes", githubModel: github).frame(width: 300, height: 700))
            host.frame = NSRect(x: 0, y: 0, width: 300, height: 700)
            window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
        }

        func close() { window.close() }

        /// The commit box's text view, the only one of the column.
        var box: NSTextView? { Self.box(in: host) }

        private static func box(in view: NSView) -> NSTextView? {
            (view as? NSTextView) ?? view.subviews.lazy.compactMap(box).first
        }

        /// Clicks a tab of the strip under the title, found where `PanelTabStrip` lays it out.
        func click(_ tab: String) throws {
            let tabs = [("Files", nil), ("Changes", explorer.listing?.changes.count), ("History", nil), ("Branches", nil)]
                .map { PanelTab(id: $0.0, title: $0.0, icon: "circle", count: $0.1) }
            let typography = WoolooTypography()
            let padding = try XCTUnwrap(PanelTabStrip(tabs: tabs, selection: .constant("Changes"), keepsTitles: true)
                .titlePadding(in: host.bounds.width), "the strip shows its titles alone")
            var x: CGFloat = 0
            for item in tabs {
                let font = NSFont.systemFont(ofSize: typography.secondary, weight: .semibold)
                let width = ceil((item.shortTitle as NSString).size(withAttributes: [.font: font]).width) + padding
                if item.id == tab { x += width / 2; break }
                x += width
            }
            let point = NSPoint(x: x, y: host.bounds.height - typography.metric(35) - 1 - typography.metric(16))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
            }
        }
    }

    /// The commit box in the whole column: GitHub's section growing or shrinking when it knows its answer, and folding away,
    /// leaves Explorer as it is, so the message in progress stays.
    func testATypedMessageSurvivesGitHubChangingItsHeight() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        let answer = OSAllocatedUnfairLock(initialState: "auth login")
        let github = WorkspaceGitHubModel(loadRepository: { _ in
            let text = answer.withLock { $0 }
            guard text.isEmpty else { throw WorkspaceFileError.message(text) }
            return WorkspaceGitHubRepository(nameWithOwner: "a/b", url: "https://github.com/a/b", hasIssuesEnabled: true)
        }, loadItems: { _, _, _ in
            [WorkspaceGitHubItem(number: 1, title: "One", url: "https://github.com/a/b/issues/1", author: nil)]
        })
        let column = Column(repo, github: github)
        defer { column.close() }
        await waitUntil("the commit box is ready and GitHub answered") { column.box?.isEditable == true && github.error != nil }
        let box = try XCTUnwrap(column.box)
        box.insertText("Half a message", replacementRange: NSRange(location: 0, length: 0))
        for (text, settled) in [("", { github.needsRoom }), ("WOOL_GH_NO_REMOTE", { github.unavailableReason != nil }),
                                ("auth login", { github.unavailableReason == nil && github.error != nil })] as [(String, () -> Bool)] {
            answer.withLock { $0 = text }
            await github.load(repo, kind: .issues, refresh: true)
            await waitUntil(text) { settled() }
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertTrue(column.box === box, "the same box after “\(text)”")
            XCTAssertEqual(column.box?.string, "Half a message", text)
        }
    }

    /// A read that fails while someone types a message must not take the keyboard from them.
    func testTypingGoesOnWhenAReadFails() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        let column = Column(repo, github: WorkspaceGitHubModel(loadRepository: { _ in throw WorkspaceFileError.message("auth login") },
                                                               loadItems: { _, _, _ in [] }))
        defer { column.close() }
        let watch = SpaceGitStore.shared.lease(repo, onlyWatches: true)
        await waitUntil("the commit box is ready") { watch.isConfirmed && column.explorer.listing != nil && column.box?.isEditable == true }
        try await Task.sleep(for: .milliseconds(300))
        let box = try XCTUnwrap(column.box)
        XCTAssertTrue(try XCTUnwrap(box.window).makeFirstResponder(box))
        box.insertText("Half a", replacementRange: NSRange(location: 0, length: 0))
        let index = URL(fileURLWithPath: sandbox.path("repo/.git/index"))
        let good = try Data(contentsOf: index)
        try Data("invalid index".utf8).write(to: index)
        SpaceGitStore.shared.changed(at: repo, .now)
        await waitUntil("the read fails") { watch.freshness != .current }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(column.box === box)
        XCTAssertTrue(box.isEditable)
        XCTAssertTrue(box.window?.firstResponder === box)
        box.insertText(" message", replacementRange: NSRange(location: 6, length: 0))
        try good.write(to: index)
        SpaceGitStore.shared.changed(at: repo, .now)
        await waitUntil("the read works again") { watch.freshness == .current }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(column.box?.string, "Half a message")
        XCTAssertTrue(box.window?.firstResponder === box)
    }

    /// GitHub's section puts the pull request of the checked out branch first, so the bar says which one it is.
    func testTheBarSaysWhichBranchIsCheckedOut() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.sh("git checkout -q -b topic/one", in: "repo")
        var branches: [String?] = []
        let bar =
            WorkspaceGitBar(location: repo, changes: nil, onChange: {}, onOpenWorktree: nil, onError: { _, _ in },
                            onBranch: { branches.append($0) }).frame(width: 300, height: 40)
        let host = NSHostingView(rootView: bar)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        await waitUntil("the first branch") { branches.last == "topic/one" }
        try sandbox.sh("git checkout -q -b topic/two", in: "repo")
        await waitUntil("the next branch") { branches.last == "topic/two" }
        try sandbox.sh("git checkout -q --detach", in: "repo")
        await waitUntil("no branch") { branches.last == .some(nil) && branches.count > 3 }
        XCTAssertEqual(branches, [nil, "topic/one", "topic/two", nil])
    }

    /// History and Branches list no changes, so they have no commit box, and Changes gives it back as it was. Through Explorer
    /// itself: which tab is open is its own state, and its listing's `showsChanges` stays on over both.
    func testATypedMessageSurvivesLeavingChanges() async throws {
        try XCTSkipIf(CGDisplayIsAsleep(CGMainDisplayID()) != 0, "SwiftUI buttons need an awake display")
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.write(["a.txt": "two\n"], in: "repo")
        let column = Column(repo, github: WorkspaceGitHubModel(loadRepository: { _ in throw WorkspaceFileError.message("auth login") },
                                                               loadItems: { _, _, _ in [] }))
        defer { column.close() }
        await waitUntil("the commit box is ready") { column.box?.isEditable == true }
        try XCTUnwrap(column.box).insertText("Half a message", replacementRange: NSRange(location: 0, length: 0))
        for tab in ["History", "Branches", "Files"] {
            try column.click(tab)
            await waitUntil("\(tab) shows no commit box") { column.box == nil }
            XCTAssertEqual(column.explorer.showsChanges, tab != "Files", tab)
            try column.click("Changes")
            await waitUntil("the commit box is back after \(tab)") { column.box?.string == "Half a message" }
        }
    }
}
