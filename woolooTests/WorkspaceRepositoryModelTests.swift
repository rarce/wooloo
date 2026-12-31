import XCTest
@testable import wooloo

/// The Add Worktree sheet's suggested branch, path and new branch name.
final class AddWorktreeRequestTests: XCTestCase {
    private func branch(_ name: String, remote: Bool = false, current: Bool = false) -> WorkspaceBranch {
        WorkspaceBranch(id: (remote ? "refs/remotes/" : "refs/heads/") + name, name: name, isRemote: remote,
                        isCurrent: current, upstream: "")
    }

    private func listing(_ branches: [WorkspaceBranch]) -> WorkspaceRepositoryListing {
        WorkspaceRepositoryListing(branches: branches, worktrees: [], root: "/work/app")
    }

    func testFirstFreeLocalBranchIsCheckedOutBesideTheRepository() throws {
        let request = try XCTUnwrap(AddWorktreeRequest.suggested(for: listing([
            branch("main", current: true), branch("origin/main", remote: true), branch("feature/login"),
        ])))
        XCTAssertEqual(request.branchID, "refs/heads/feature/login")
        XCTAssertEqual(request.path, "/work/app-feature-login")
        XCTAssertEqual(request.newBranch, "", "A free local branch is checked out as it is")
    }

    /// The current branch or a remote one cannot be checked out twice, so a new branch is proposed.
    func testCheckedOutOrRemoteBranchesNeedANewBranch() throws {
        let current = try XCTUnwrap(AddWorktreeRequest.suggested(for: listing([branch("main", current: true)])))
        XCTAssertEqual(current.newBranch, "main-worktree")
        XCTAssertEqual(current.path, "/work/app-main")

        let remote = branch("origin/fix", remote: true)
        let fromRemote = try XCTUnwrap(AddWorktreeRequest.suggested(for: listing([branch("main", current: true), remote]),
                                                                   from: remote))
        XCTAssertEqual(fromRemote.branchID, "refs/remotes/origin/fix")
        XCTAssertEqual(fromRemote.newBranch, "fix-worktree")
        XCTAssertEqual(fromRemote.path, "/work/app-origin-fix")
    }

    func testNoBranchesNoRequest() {
        XCTAssertNil(AddWorktreeRequest.suggested(for: listing([])))
    }
}

/// `WorkspaceRepositoryModel` against disposable repositories.
@MainActor
final class WorkspaceRepositoryModelTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var model: WorkspaceRepositoryModel!

    override func setUp() async throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        try sandbox.write(["a.txt": "two\n", "b.txt": "new\n"], in: "repo")
        try sandbox.sh("git add -A && git commit -q -m Second && git branch other", in: "repo")
        model = WorkspaceRepositoryModel()
        await model.load(repo)
    }

    override func tearDown() async throws {
        // As in WorkspaceGitBarModelTests: kept, it would read after every Git operation of the tests that follow.
        model = nil
        sandbox.tearDown()
    }

    /// Waits for an operation to reload the repository or report an error.
    private func settle(from version: Int) async {
        await waitUntil("the operation reloads or reports an error") { model.reloadVersion != version || model.operationError != nil }
        await model.load(repo)
    }

    private var worktrees: [String] {
        (model.listing?.worktrees ?? []).map { ($0.path as NSString).lastPathComponent }.sorted()
    }

    func testLoadListsBranchesAndWorktrees() {
        XCTAssertNil(model.error)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.listing?.branches.filter { !$0.isRemote }.map(\.name).sorted(), ["main", "other"])
        XCTAssertEqual(worktrees, ["repo"])
    }

    /// Reloading the repository already shown, as after a save, keeps it instead of a spinner.
    func testReloadKeepsTheListingShown() async {
        let reload = Task { await model.load(repo) }
        await Task.yield()
        XCTAssertFalse(model.isLoading)
        XCTAssertNotNil(model.listing)
        await reload.value
    }

    func testFolderWithoutGitReportsAnError() async throws {
        try sandbox.write(["plain/x.txt": "x\n"], in: ".")
        await model.load(sandbox.location("plain"))
        XCTAssertNotNil(model.error)
        XCTAssertFalse(model.isLoading)

        await model.load(nil)
        XCTAssertNil(model.listing)
        XCTAssertNil(model.error)
    }

    func testCommitFilesAreLoadedForTheSelectedCommit() async throws {
        let head = try XCTUnwrap(sandbox.shownCommits(at: repo).first?.id)
        await model.loadCommitFiles(head, at: repo)
        XCTAssertEqual(model.commitFiles?.map(\.path).sorted(), ["a.txt", "b.txt"])
        XCTAssertEqual(model.commitFiles?.first { $0.path == "b.txt" }?.status, "A")

        await model.loadCommitFiles("0000000000000000000000000000000000000000", at: repo)
        XCTAssertNil(model.commitFiles)
        XCTAssertNotNil(model.commitFilesError)

        await model.loadCommitFiles(nil, at: repo)
        XCTAssertNil(model.commitFiles)
        XCTAssertNil(model.commitFilesError)
    }

    func testAddingAndRemovingWorktrees() async throws {
        let other = try XCTUnwrap(model.listing?.branches.first { $0.name == "other" })
        var version = model.reloadVersion
        model.addWorktree(at: repo, branch: other, path: "  \(sandbox.path("repo-other"))\n", newBranch: " ")
        await settle(from: version)
        XCTAssertNil(model.operationError)
        XCTAssertEqual(worktrees, ["repo", "repo-other"])
        XCTAssertEqual(model.listing?.worktrees.first { $0.path.hasSuffix("repo-other") }?.branch, "other")

        let main = try XCTUnwrap(model.listing?.branches.first { $0.name == "main" })
        version = model.reloadVersion
        model.addWorktree(at: repo, branch: main, path: sandbox.path("repo-main"), newBranch: "main-worktree")
        await settle(from: version)
        XCTAssertEqual(model.listing?.worktrees.first { $0.path.hasSuffix("repo-main") }?.branch, "main-worktree")

        let tree = try XCTUnwrap(model.listing?.worktrees.first { $0.path.hasSuffix("repo-other") })
        version = model.reloadVersion
        model.removeWorktree(tree, at: repo)
        await settle(from: version)
        XCTAssertEqual(worktrees, ["repo", "repo-main"])
    }

    /// Removing a worktree with uncommitted changes fails and leaves it in place.
    func testDirtyWorktreeIsNotRemoved() async throws {
        try sandbox.sh("git worktree add -q ../repo-dirty other", in: "repo")
        try sandbox.write(["a.txt": "unsaved work\n"], in: "repo-dirty")
        await model.load(repo)
        let tree = try XCTUnwrap(model.listing?.worktrees.first { $0.path.hasSuffix("repo-dirty") })
        let version = model.reloadVersion
        model.removeWorktree(tree, at: repo)
        await settle(from: version)
        XCTAssertNotNil(model.operationError)
        XCTAssertEqual(model.operationErrorTitle, "Couldn't Remove Worktree “repo-dirty”")
        XCTAssertEqual(try sandbox.read("a.txt", in: "repo-dirty"), "unsaved work\n")
        XCTAssertEqual(worktrees, ["repo", "repo-dirty"])
        model.clearOperationError()
        XCTAssertNil(model.operationError)
        XCTAssertNil(model.operationErrorTitle)
    }

    /// Git refuses a second checkout of the current branch.
    func testAFailedWorktreeAddNamesIt() async throws {
        let main = try XCTUnwrap(model.listing?.branches.first { $0.name == "main" })
        let version = model.reloadVersion
        model.addWorktree(at: repo, branch: main, path: sandbox.path("repo-again"), newBranch: "")
        await settle(from: version)
        XCTAssertNotNil(model.operationError)
        XCTAssertEqual(model.operationErrorTitle, "Couldn't Add Worktree “repo-again”")
    }

    func testAnUnmergedBranchIsDeletedAfterAWarning() async throws {
        try sandbox.sh("git switch -q other && git commit -q --allow-empty -m Work && git switch -q main", in: "repo")
        await model.load(repo)
        let other = try XCTUnwrap(model.listing?.branches.first { $0.name == "other" })
        model.askToDeleteUnmerged(other, at: repo)
        await waitUntil("the warning is shown") { model.removal != nil || model.operationError != nil }
        let removal = try XCTUnwrap(model.removal)
        XCTAssertTrue(removal.isWarning)
        XCTAssertNoThrow(try sandbox.sh("git show-ref --verify refs/heads/other", in: "repo"), "Asking deletes nothing")
        guard case .branch(let deletion) = removal else { return XCTFail("Not a branch") }

        let version = model.reloadVersion
        model.deleteBranch(deletion, at: repo) {}
        await settle(from: version)
        XCTAssertNil(model.operationError)
        XCTAssertEqual(model.listing?.branches.map(\.name), ["main"])
    }

    /// Another Space chosen while the commits are counted must not get the question.
    func testACancelledCheckAsksNothing() async throws {
        try sandbox.sh("git worktree add -q ../linked other", in: "repo")
        await model.load(repo)
        let tree = try XCTUnwrap(model.listing?.worktrees.first { $0.branch == "other" })
        model.askToRemove(tree, at: repo)
        model.cancelRemoval()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertNil(model.removal)

        model.askToRemove(tree, at: repo)
        await waitUntil("the question is shown") { model.removal != nil }
        XCTAssertEqual(model.removal?.isWarning, false)
    }

    func testWarningsSayWhatIsLost() {
        func branch(_ count: Int, _ unique: Int, remote: String? = nil) -> WorkspaceRemoval {
            .branch(WorkspaceBranchDeletion(ref: remote.map { "refs/remotes/\($0)/topic" } ?? "refs/heads/topic", tip: "abcd",
                                            base: "refs/remotes/origin/main", remote: remote, remoteURL: nil,
                                            unmerged: WorkspaceUnmergedCommits(count: count, unique: unique)))
        }
        XCTAssertEqual(branch(3, 1).title, "Delete unmerged local branch?")
        XCTAssertEqual(branch(3, 1).message, """
            topic has 3 commits not in origin/main. A branch merged by squash or rebase also looks like this.

            1 commit is in no other branch or tag and will be lost.

            This will delete the local branch topic.
            """)
        XCTAssertEqual(branch(1, 0, remote: "origin").message, """
            origin/topic has 1 commit not in origin/main. A branch merged by squash or rebase also looks like this.

            Other branches or tags also have them.

            This will delete origin/topic from the remote repository origin, for everyone who uses it.
            """)

        func worktree(_ branch: String?, _ commits: WorkspaceUnmergedCommits?) -> WorkspaceRemoval {
            .worktree(WorkspaceWorktreeRemoval(
                tree: WorkspaceWorktree(path: "/r", branch: branch, isBare: false, isLocked: false, isPrunable: false),
                base: "refs/heads/main", commits: commits))
        }
        let plain = "Git will remove this worktree only if it has no uncommitted changes."
        XCTAssertEqual(worktree("topic", WorkspaceUnmergedCommits(count: 0, unique: 0)).message, plain)
        XCTAssertEqual(worktree("topic", WorkspaceUnmergedCommits(count: 2, unique: 2)).message,
                       "Its branch topic has 2 commits not in main. The branch and its commits are kept.\n\n" + plain)
        XCTAssertEqual(worktree(nil, WorkspaceUnmergedCommits(count: 2, unique: 2)).message,
                       "This worktree is on no branch and has 2 commits in no branch or tag, which will be lost.\n\n" + plain)
        XCTAssertTrue(worktree(nil, nil).isWarning, "A check that failed is not taken as nothing to lose")
        XCTAssertFalse(worktree("topic", nil).isWarning, "The branch keeps them")
    }

    func testSwitchingBranchNotifiesTheExplorer() async throws {
        let other = try XCTUnwrap(model.listing?.branches.first { $0.name == "other" })
        var switched = false
        let version = model.reloadVersion
        model.switchBranch(other, at: repo) { switched = true }
        await settle(from: version)
        XCTAssertTrue(switched)
        XCTAssertEqual(try sandbox.sh("git branch --show-current", in: "repo"), "other\n")
    }

    /// The branches stay after a failed read, but nothing is switched, deleted or added from them.
    @MainActor
    func testOldBranchesCannotBeChanged() async {
        struct Failure: Error {}
        let fails = Locked(false)
        let status = WorkspaceBranchStatus(branch: "main", shortHead: "1234567", upstream: nil, ahead: 0, behind: 0, remotes: [])
        let model = WorkspaceRepositoryModel(store: SpaceGitStore(read: { _, _ in
            if fails.withLock({ $0 }) { return SpaceGitReading(status: .failure(Failure()), repository: .failure(Failure())) }
            return SpaceGitReading(status: .success(status),
                                   repository: .success(WorkspaceRepositoryListing(branches: [], worktrees: [], root: "/repo")))
        }))
        let location = WorkspaceFileLocation(machine: nil, session: "test", workspaceID: "w1", workspaceLabel: "repo", root: "/repo")
        XCTAssertFalse(model.canMutate)
        await model.load(location)
        XCTAssertTrue(model.canMutate)
        fails.withLock { $0 = true }
        await model.load(location)
        XCTAssertNotNil(model.listing)
        XCTAssertFalse(model.canMutate)
        fails.withLock { $0 = false }
        await model.load(location)
        XCTAssertTrue(model.canMutate)
    }
}
