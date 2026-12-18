import XCTest
@testable import wooloo

/// The review's actions end to end over a disposable repository (issue #392): the patch the table shows, a
/// session's actions and its one undo stack, and the one busy state of actions and undo steps.
@MainActor
final class ReviewActionsFlowTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var viewedDirectory: URL!
    private var viewedFile: ReviewViewedFile!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n", "c.txt": "three\n"])
        try sandbox.write(["a.txt": "uno\n", "b.txt": "dos\n", "c.txt": "tres\n"], in: "repo")
        viewedDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("review-flow-\(UUID().uuidString)")
        viewedFile = ReviewViewedFile(url: viewedDirectory.appendingPathComponent("review-viewed.json"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: viewedDirectory)
        sandbox.tearDown()
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    private func openedSession() async -> ReviewSession {
        let session = ReviewSession(location: repo, viewedFile: viewedFile)
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.files.count == 3 }
        return session
    }

    private func staged() throws -> [String] {
        try sandbox.sh("git diff --cached --name-only", in: "repo").split(separator: "\n").map(String.init).sorted()
    }

    // MARK: 5.1 The patch the table shows

    func testAReviewPatchIndexLineHasFullObjectIdsInEveryScope() throws {
        try sandbox.sh("git add c.txt", in: "repo")
        for (scope, path) in [(ReviewScope.unstaged, "a.txt"), (.staged, "c.txt"), (.all, "c.txt")] {
            let head = try WorkspaceFiles.reviewHead(at: repo)
            let listing = try WorkspaceFiles.reviewListing(scope: scope, revision: head, head: head, cache: ReviewHashCache(), at: repo)
            let entry = try XCTUnwrap(listing.entries.first { $0.path == path })
            let text = try XCTUnwrap(try WorkspaceFiles.reviewPatches([entry], scope: scope, revision: head, options: DiffOptions(), at: repo)[path]?.get())
            let line = try XCTUnwrap(text.split(separator: "\n").first { $0.hasPrefix("index ") }, text)
            let ids = line.dropFirst(6).split(separator: " ")[0].split(separator: ".", omittingEmptySubsequences: true)
            XCTAssertEqual(ids.count, 2, String(line))
            for id in ids { XCTAssertTrue([40, 64].contains(id.count), "\(scope): \(line)") }
        }
    }

    // MARK: 5.5 and 5.9 Stage all viewed

    func testStageAllViewedStagesOnlyViewedFilesAndOneUndoRestoresExactlyThose() async throws {
        let session = await openedSession()
        session.toggleViewed("a.txt")
        session.toggleViewed("c.txt")
        XCTAssertTrue(session.canStageAllViewed)
        session.stageAllViewed()
        await waitUntil("staged") { !session.isActing && (try? self.staged()) == ["a.txt", "c.txt"] }
        XCTAssertEqual(try staged(), ["a.txt", "c.txt"], "b.txt was not viewed")
        XCTAssertEqual(session.undoManager.undoMenuItemTitle, "Undo Stage All Viewed")
        session.undoManager.undo()
        await waitUntil("one undo unstages both") { !session.isActing && ((try? self.staged()) ?? ["x"]).isEmpty }
        XCTAssertEqual(try staged(), [])
        XCTAssertEqual(session.undoManager.redoMenuItemTitle, "Redo Stage All Viewed")
        session.undoManager.redo()
        await waitUntil("redo stages both again") { !session.isActing && (try? self.staged()) == ["a.txt", "c.txt"] }
        session.close()
    }

    func testAnActionStopsAtTheFirstRefusalWithOneEntryForTheFilesDone() async throws {
        let requests = ["a.txt", "b.txt", "c.txt"].map { ReviewActionFileRequest(path: $0, originalPath: nil, isUntracked: false, selection: nil) }
        let location = repo!
        let plans = try ReviewActionRunner.plans(requests, at: location)
        // The second file changes after its plan was read: its stage is refused and the third is not tried.
        try sandbox.write(["b.txt": "an agent wrote this\n"], in: "repo")
        let outcome = ReviewActionRunner.run(.stage, name: "Stage All Viewed", files: requests, plans: plans, at: location)
        XCTAssertEqual(outcome.done, ["a.txt"])
        XCTAssertEqual(outcome.failure?.path, "b.txt")
        XCTAssertEqual(outcome.failure?.error as? GitStagingError, .changed)
        XCTAssertEqual(try staged(), ["a.txt"])
        XCTAssertEqual(outcome.entry?.pathCount, 1)
    }

    // MARK: Busy state shared by actions and undo steps

    func testAnUndoStepIsRefusedWhileAnActionRunsAndAnActionWhileAnUndoStepRuns() async throws {
        let session = await openedSession()
        let entry = ReviewUndoEntry(name: "Stage File", changes: [])
        session.undoManager.record(entry)
        XCTAssertTrue(session.undoManager.canUndo)

        // An action is running: nothing undoes.
        session.isActing = true
        XCTAssertFalse(session.undoManager.canUndo)
        var ran = false
        session.undoManager.perform = { entry, _ in ran = true; return entry }
        session.undoManager.undo()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(ran, "the undo waits for the action")
        session.isActing = false

        // An undo step is running: no action starts.
        let gate = AsyncStream<Void>.makeStream()
        session.undoManager.perform = { entry, _ in
            for await _ in gate.stream { break }
            return entry
        }
        session.undoManager.undo()
        XCTAssertTrue(session.isActing, "the step marks the session busy")
        session.perform(.stage, on: .file(try XCTUnwrap(session.diff.files.first?.key)))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try staged(), [], "nothing ran while the step did")
        gate.continuation.yield()
        await waitUntil("the step ends") { !session.isActing }
        session.close()
    }

    // MARK: Stale

    func testAFileNamedByAnEventIsStaleUntilAReadHasAnswered() async throws {
        let session = await openedSession()
        let key = try XCTUnwrap(session.diff.files.first { $0.path == "a.txt" }?.key)
        XCTAssertTrue(session.actions.availability(of: .stage, for: .file(key)).isAvailable)
        session.refresh(manual: false, paths: ["a.txt"])
        XCTAssertTrue(session.isStale("a.txt"))
        XCTAssertEqual(session.actions.availability(of: .stage, for: .file(key)),
                       .unavailable(reason: "The file changed; review the update first"))
        await waitUntil("read answered") { !session.isStale("a.txt") }
        XCTAssertTrue(session.actions.availability(of: .stage, for: .file(key)).isAvailable)
        session.close()
    }
}
