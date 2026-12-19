import XCTest
@testable import wooloo

/// A reveal has a lifetime (design 5b of #415) against a real session over a disposable repository: it is dropped, with
/// its message, after the first complete listing without its file, and a scope the person chose cancels it.
@MainActor
final class ReviewEntryFlowTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var directory: URL!

    /// a.txt changed in the work tree, b.txt changed and staged: b.txt is in Staged and not in Unstaged.
    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n"])
        try sandbox.write(["a.txt": "uno\n", "b.txt": "dos\n"], in: "repo")
        _ = try sandbox.sh("git add b.txt", in: "repo")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-entry-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        sandbox.tearDown()
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    private func newSession() -> ReviewSession {
        ReviewSession(location: repo, viewedFile: ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")))
    }

    private func openListed() async -> ReviewSession {
        let session = newSession()
        session.open()
        await waitUntil("the listing") { !session.isLoading && session.state.files.count == 1 }
        return session
    }

    /// The tab is open and listed on Unstaged, the explorer says b.txt is unstaged and it is not: the entry does not
    /// switch scope, asks for one read, and the reveal is dropped with its message. A later edit to the file does not
    /// make the review jump.
    func testAWrongGuessIsDroppedAfterOneReadAndNeverFiresLater() async throws {
        let session = await openListed()
        XCTAssertEqual(session.scope, .unstaged)
        session.enter(revealing: "b.txt", in: nil)
        await waitUntil("the reveal is dropped with its message") { session.actionMessage == "b.txt has no changes in Unstaged" }
        XCTAssertNil(session.selectedPath, "nothing was scrolled to or selected")

        try sandbox.write(["b.txt": "tres\n"], in: "repo")
        session.refresh(manual: true)
        await waitUntil("b.txt is listed now") { !session.isLoading && session.state.files.count == 2 }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(session.selectedPath, "no later reveal")
        session.close()
    }

    /// Opens once and lets every later wait through: a read held between listing and applying.
    @MainActor private final class Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private(set) var waiting = 0
        private var isOpen = false

        func wait() async {
            if isOpen { return }
            waiting += 1
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
    }

    /// A read already running when the entry asks listed the scope before the file changed: it must not drop a correct
    /// reveal with a false "no changes". The next read lists the file and the reveal lands.
    func testAReadThatStartedBeforeTheRequestDoesNotSettleIt() async throws {
        let session = await openListed()
        let gate = Gate()
        session.readHook = { await gate.wait() }
        session.refresh(manual: true)
        await waitUntil("a read is held after listing the scope without b.txt") { gate.waiting >= 1 }

        // The file changes after that read listed, and the explorer, which is right, says b.txt is unstaged.
        try sandbox.write(["b.txt": "tres\n"], in: "repo")
        session.enter(revealing: "b.txt", in: nil)
        gate.open()

        await waitUntil("b.txt is listed and revealed") { session.state.files.count == 2 && session.selectedPath == "b.txt" }
        XCTAssertNil(session.actionMessage, "the first read could not tell")
        session.close()
    }

    /// The person chooses another scope while a reveal waits: it belonged to the scope it was asked in.
    func testAScopeThePersonChoosesCancelsAPendingReveal() async throws {
        let session = await openListed()
        session.requestReveal(path: "b.txt", line: 0)
        session.select(.staged)
        await waitUntil("Staged is listed") { !session.isLoading && session.scope == .staged && session.state.files.count == 1 }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(session.selectedPath, "b.txt is in Staged, and the cancelled reveal did not scroll to it")
        XCTAssertNil(session.actionMessage)
        session.close()
    }

    /// The happy path: a staged-only file, a tab that is not open yet. Its scope is set first, so its first read is the
    /// one in Staged, and the reveal lands.
    func testAStagedOnlyFileIsRevealedInAFirstReadOfStaged() async throws {
        let session = newSession()
        session.enter(revealing: "b.txt", in: .staged)
        XCTAssertEqual(session.scope, .staged)
        session.open()
        await waitUntil("the listing") { !session.isLoading && session.state.files.count == 1 }
        await waitUntil("b.txt is revealed") { session.selectedPath == "b.txt" }
        XCTAssertNil(session.actionMessage)
        session.close()
    }

    /// An open review on the wrong scope is switched, and the reveal asked after the switch survives it.
    func testAnOpenReviewIsSwitchedToTheScopeThatHoldsTheFile() async throws {
        let session = await openListed()
        session.enter(revealing: "b.txt", in: .staged)
        await waitUntil("Staged is listed") { !session.isLoading && session.scope == .staged && session.state.files.count == 1 }
        await waitUntil("b.txt is revealed") { session.selectedPath == "b.txt" }
        XCTAssertNil(session.actionMessage)
        session.close()
    }
}
