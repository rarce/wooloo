import XCTest
@testable import wooloo

/// A review session over a disposable repository: what it lists, how it keeps the viewed marks and what it
/// does with a scope change. The table is not hosted; the session is what the surface shows.
@MainActor
final class ReviewSurfaceTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n"])
        try sandbox.write(["a.txt": "uno\n", "new.txt": "n\n"], in: "repo")
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: ReviewSession.viewedStorageKey)
        sandbox.tearDown()
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    func testASessionOpensOnTheFirstScopeWithChangesAndListsThem() async {
        let session = ReviewSession(location: repo)
        session.open()
        await waitUntil("listing") { !session.isLoading }
        XCTAssertEqual(session.scope, .unstaged)
        XCTAssertEqual(session.state.files.map(\.path), ["a.txt", "new.txt"])
        session.close()
    }

    func testAScopeWithNothingStaysEmptyAndAChangeOfScopeReloads() async throws {
        let session = ReviewSession(location: repo)
        session.open()
        await waitUntil("listing") { !session.isLoading }
        session.select(.staged)
        await waitUntil("staged is empty") { session.scope == .staged && session.state.files.isEmpty && !session.isLoading }
        session.select(.all)
        await waitUntil("all lists") { session.state.files.count == 2 }
        session.close()
    }

    func testViewedMarksSurviveANewSessionAndStopWhenTheFileChanges() async throws {
        let first = ReviewSession(location: repo)
        first.open()
        await waitUntil("listing") { !first.isLoading && !first.state.files.isEmpty }
        first.toggleViewed("a.txt")
        XCTAssertTrue(first.isViewed("a.txt"))
        XCTAssertEqual(first.summary.viewed, 1)
        first.close()

        let second = ReviewSession(location: repo)
        second.open()
        await waitUntil("listing") { !second.isLoading && !second.state.files.isEmpty }
        XCTAssertTrue(second.isViewed("a.txt"), "The mark is kept")
        XCTAssertFalse(second.isViewed("new.txt"))

        try sandbox.write(["a.txt": "dos\n"], in: "repo")
        second.refresh(manual: true)
        await waitUntil("edit seen") { !second.isViewed("a.txt") }
        second.close()
    }

    func testARefreshInAnEmptyRepositoryDirectoryReportsAnError() async throws {
        let plain = WorkspaceFileLocation(machine: nil, session: repo.session, workspaceID: repo.workspaceID,
                                          workspaceLabel: repo.workspaceLabel, root: NSTemporaryDirectory())
        let session = ReviewSession(location: plain)
        session.open()
        await waitUntil("error shown") { !session.isLoading }
        XCTAssertNotNil(session.error)
        session.close()
    }
}
