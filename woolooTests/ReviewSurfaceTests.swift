import XCTest
@testable import wooloo

/// A review session over a disposable repository: what it lists, how it keeps the viewed marks and what it
/// does with a scope change. The table is not hosted; the session is what the surface shows.
@MainActor
final class ReviewSurfaceTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var viewedFile: ReviewViewedFile!
    private var viewedDirectory: URL!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n"])
        try sandbox.write(["a.txt": "uno\n", "new.txt": "n\n"], in: "repo")
        viewedDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("review-viewed-\(UUID().uuidString)")
        viewedFile = ReviewViewedFile(url: viewedDirectory.appendingPathComponent("review-viewed.json"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: viewedDirectory)
        sandbox.tearDown()
    }

    private func session() -> ReviewSession { ReviewSession(location: repo, viewedFile: viewedFile) }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    /// The over-limit read is the typed outcome, so the file is a placeholder from the case and not from its message.
    func testAPatchOverTheReadLimitMarksTheFileTooLarge() async throws {
        try sandbox.write(["a.txt": String(repeating: "0123456789abcdef\n", count: 130_000)], in: "repo")
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
        await waitUntil("marked") { session.state.entry("a.txt")?.kind == .tooLarge }
        XCTAssertEqual(session.state.load("a.txt"), .loaded, "it is a placeholder, not a failed read")
        session.close()
    }

    /// #397 (Mac pass): a deleted file's key names /dev/null on its new side; the session reads it by its own path.
    func testADeletedFileOnScreenIsKnownByItsPath() async throws {
        _ = try sandbox.sh("rm b.txt", in: "repo")
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.entry("b.txt") != nil }
        session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
        await waitUntil("read") { session.state.load("b.txt") == .loaded }
        let deleted = try XCTUnwrap(session.diff.files.first { $0.path == "b.txt" })
        XCTAssertFalse(deleted.hunks.isEmpty)
        session.visibleFilesChanged([deleted.key])
        XCTAssertEqual(session.visiblePaths, ["b.txt"])
        session.close()
    }

    func testASessionOpensOnTheFirstScopeWithChangesAndListsThem() async {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading }
        XCTAssertEqual(session.scope, .unstaged)
        XCTAssertEqual(session.state.files.map(\.path), ["a.txt", "new.txt"])
        session.close()
    }

    func testAScopeWithNothingStaysEmptyAndAChangeOfScopeReloads() async throws {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading }
        session.select(.staged)
        await waitUntil("staged is empty") { session.scope == .staged && session.state.files.isEmpty && !session.isLoading }
        session.select(.all)
        await waitUntil("all lists") { session.state.files.count == 2 }
        session.close()
    }

    func testViewedMarksSurviveANewSessionAndStopWhenTheFileChanges() async throws {
        let first = session()
        first.open()
        await waitUntil("listing") { !first.isLoading && !first.state.files.isEmpty }
        first.toggleViewed("a.txt")
        XCTAssertTrue(first.isViewed("a.txt"))
        XCTAssertEqual(first.summary.viewed, 1)
        first.close()

        let second = session()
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

    /// A change of scope, and back, forgets nothing that was reviewed.
    func testSwitchingScopeKeepsTheViewedMarks() async {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        session.toggleViewed("a.txt")
        session.select(.staged)
        await waitUntil("staged is empty") { session.scope == .staged && !session.isLoading && session.state.files.isEmpty }
        session.select(.unstaged)
        await waitUntil("unstaged lists again") { session.state.files.count == 2 }
        XCTAssertTrue(session.isViewed("a.txt"))
        ReviewViewedFile.flush()
        XCTAssertTrue(viewedFile.load().marks[session.root] != nil, "The marks are saved beside the session files")
        session.close()
    }

    /// A viewed toggle redraws marks only: the table keeps its revealed gaps and sides.
    func testAViewedToggleChangesTheInputsAndNotTheDiff() async {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        let (identity, revision, inputs) = (session.diffIdentity, session.diffRevision, session.inputsRevision)
        session.toggleViewed("a.txt")
        XCTAssertEqual(session.diffIdentity, identity)
        XCTAssertEqual(session.diffRevision, revision)
        XCTAssertEqual(session.inputsRevision, inputs + 1)
        session.close()
    }

    /// Ignore Whitespace reads every patch again with `-w`, and every file of such a patch carries the mark that
    /// turns the hunk and line actions off; turning it off reads them without.
    func testIgnoringWhitespaceReadsThePatchesAgainMarked() async {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        func loaded(_ path: String) -> DiffFile? { session.diff.files.first { $0.path == path && !$0.hunks.isEmpty } }
        session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
        await waitUntil("patches") { loaded("a.txt") != nil && loaded("new.txt") != nil }
        XCTAssertEqual(session.diff.files.map(\.ignoresWhitespace), [false, false])

        session.toggleIgnoreWhitespace()
        XCTAssertTrue(session.options.ignoresWhitespace)
        await waitUntil("patches again, marked") { loaded("a.txt")?.ignoresWhitespace == true && loaded("new.txt")?.ignoresWhitespace == true }

        session.toggleIgnoreWhitespace()
        await waitUntil("patches again, unmarked") { loaded("a.txt")?.ignoresWhitespace == false && loaded("new.txt") != nil }
        XCTAssertFalse(session.options.ignoresWhitespace)
        session.close()
    }

    /// With Ignore Whitespace on, the notice says what `-w` hides: the summary counts it, the file that changed only
    /// in indentation is named, and its banner is on its header row; turning it off clears all three.
    func testIgnoringWhitespaceCountsWhatItHidesAndBannersTheFile() async throws {
        try sandbox.write(["b.txt": "  two\n"], in: "repo")
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.files.map(\.path).contains("b.txt") }
        XCTAssertNil(session.whitespace.summary, "nothing is counted while whitespace is shown")
        func banner(_ path: String) -> String? {
            session.diff.files.first { $0.path == path }.flatMap { session.decorations.files[$0.key]?.banner }
        }
        XCTAssertNil(banner("b.txt"))

        session.toggleIgnoreWhitespace()
        await waitUntil("the count") { session.whitespace.summary == "1 whitespace-only change hidden" }
        XCTAssertTrue(session.whitespace.onlyWhitespace("b.txt"))
        XCTAssertFalse(session.whitespace.onlyWhitespace("a.txt"))
        XCTAssertEqual(banner("b.txt"), "1 whitespace-only change hidden")
        XCTAssertNil(banner("a.txt"))

        session.toggleIgnoreWhitespace()
        XCTAssertNil(session.whitespace.summary)
        await waitUntil("the banner goes") { banner("b.txt") == nil }
        session.close()
    }

    /// Two requests that arrive together make two reads in sequence, not two at once, and neither is lost.
    func testARefreshDuringARefreshIsQueuedNotStartedTwice() async {
        let session = session()
        session.open()
        session.refresh(manual: true)
        session.refresh(manual: true, paths: ["a.txt"])
        await waitUntil("listing") { !session.isLoading && session.state.files.count == 2 }
        session.close()
    }
}
