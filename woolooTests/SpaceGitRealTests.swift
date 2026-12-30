import XCTest
@testable import wooloo

/// `SpaceGitStore` with real Git.
@MainActor
final class SpaceGitRealTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!

    override func setUp() async throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo")
    }

    override func tearDown() async throws { sandbox.tearDown() }

    /// Cause 2 of #606: with refreshes that cancelled the read before, this never showed the new branch.
    func testACheckoutShowsWhileFilesNeverStopChangingAndGitIsSlow() async throws {
        let store = SpaceGitStore(read: { location, reusingRecent in
            try? await Task.sleep(for: .milliseconds(500))
            return await SpaceGitStore.readGit(at: location, reusingRecent: reusingRecent)
        })
        let lease = store.lease(repo)
        await waitUntil("the first read") { lease.value?.status?.branch == "main" }
        let location = repo!
        let writer = Task {
            while !Task.isCancelled {
                store.changed(at: location, .files)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer { writer.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        try sandbox.sh("git checkout -q -b topic", in: "repo")
        store.changed(at: repo, .repository)
        let start = ContinuousClock.now
        await waitUntil("the branch") { lease.value?.status?.branch == "topic" }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }

    func testCommitFetchAndPushChangeTheCounts() async throws {
        try sandbox.sh("git clone -q --bare repo origin.git")
        try sandbox.sh("git remote add origin ../origin.git && git fetch -q && git branch -qu origin/main", in: "repo")
        try sandbox.sh("git clone -q origin.git other")
        try sandbox.configure("other")
        let store = SpaceGitStore()
        let lease = store.lease(repo)
        await lease.refresh()
        XCTAssertEqual(lease.value?.status.map { [$0.ahead, $0.behind] }, [0, 0])
        try sandbox.sh("git commit -q --allow-empty -m Local", in: "repo")
        await lease.refresh()
        XCTAssertEqual(lease.value?.status.map { [$0.ahead, $0.behind] }, [1, 0])
        try sandbox.sh("git push -q", in: "repo")
        await lease.refresh()
        XCTAssertEqual(lease.value?.status.map { [$0.ahead, $0.behind] }, [0, 0])
        try sandbox.sh("git pull -q && git commit -q --allow-empty -m Theirs && git push -q", in: "other")
        try sandbox.sh("git fetch -q", in: "repo")
        await lease.refresh()
        XCTAssertEqual(lease.value?.status.map { [$0.ahead, $0.behind] }, [0, 1])
    }

    func testASubfolderIsItsWorktreeAndALinkedWorktreeIsNot() async throws {
        try sandbox.write(["docs/a.md": "a\n"], in: "repo")
        try sandbox.sh("git worktree add -q ../linked -b linked && ln -s repo ../link", in: "repo")
        let store = SpaceGitStore()
        let leases = ["repo", "repo/docs", "link", "linked"].map { store.lease(sandbox.location($0)) }
        for lease in leases { await lease.refresh() }
        XCTAssertEqual(leases.map { $0.value?.status?.branch }, ["main", "main", "main", "linked"])
        try sandbox.sh("git checkout -q -b topic", in: "repo")
        await leases[0].refresh()
        XCTAssertEqual(leases.map { $0.value?.status?.branch }, ["topic", "topic", "topic", "linked"])
    }

    /// The top folder found a moment ago is no longer the one of a folder that became a repository.
    func testARepositoryMadeInASubfolderNeverShowsInItsParent() async throws {
        try sandbox.write(["docs/a.md": "a\n"], in: "repo")
        let store = SpaceGitStore()
        let top = store.lease(repo), folder = store.lease(sandbox.location("repo/docs"))
        await top.refresh()
        await folder.refresh()
        XCTAssertEqual(folder.value?.status?.branch, "main")
        // Not by the sandbox, which forgets the results that wooloo keeps.
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["init", "-q", "-b", "nested", sandbox.path("repo/docs")]
        _ = try git.runAndWait()
        await folder.refresh()
        XCTAssertEqual(folder.value?.status?.branch, "nested")
        XCTAssertEqual(top.value?.status?.branch, "main")
    }

    /// An operation of wooloo in one worktree reaches those that hold its branches.
    func testAnOperationHereIsReadInTheOtherWorktrees() async throws {
        try sandbox.sh("git worktree add -q ../linked -b linked", in: "repo")
        let store = SpaceGitStore()
        let lease = store.lease(sandbox.location("linked"))
        await lease.refresh()
        let location = repo!
        try await WorkspaceFiles.blocking(at: location) { try WorkspaceFiles.createBranch("made-here", at: location) }
        await waitUntil("the new branch") { lease.value?.repository?.branches.contains { $0.name == "made-here" } == true }
    }

    func testAFolderThatStopsBeingARepositoryKeepsItsBranchWithTheReason() async throws {
        let store = SpaceGitStore()
        let lease = store.lease(repo)
        await lease.refresh()
        try sandbox.sh("mv .git gone", in: "repo")
        await lease.refresh()
        XCTAssertEqual(lease.value?.status?.branch, "main")
        guard case .failed(_, since: .some) = lease.freshness else { return XCTFail("\(lease.freshness)") }
        try sandbox.sh("mv gone .git", in: "repo")
        await lease.refresh()
        XCTAssertEqual(lease.freshness, .current)
    }
}
