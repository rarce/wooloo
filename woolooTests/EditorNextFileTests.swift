import XCTest
@testable import wooloo

/// ⌥⌘V in the editor goes on to the next file (#481 N11): the choice is Review's, the wait ignores a second press and a
/// stale answer, and a tab lands on its first change.
@MainActor
final class EditorNextFileTests: XCTestCase {
    private func entry(_ path: String, content: String = "c", kind: ReviewFileKind = .text) -> ReviewFileEntry {
        ReviewFileEntry(path: path, indexStatus: " ", worktreeStatus: "M", counts: .init(additions: 1, deletions: 0),
                        kind: kind, headBlob: "h", contentHash: content)
    }

    private func state(_ entries: [ReviewFileEntry]) -> ReviewState {
        var state = ReviewState()
        state.apply(entries, manual: true)
        return state
    }

    private func makeSession(_ location: WorkspaceFileLocation, in directory: URL) -> ReviewSession {
        ReviewSession(location: location,
                      viewedFile: ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")),
                      notesFile: ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json")),
                      inboxes: ReviewNoteInboxes())
    }

    // MARK: The choice

    func testItIsTheFileReviewsOwnCommandSelects() {
        let list = state([entry("a.txt"), entry("b.txt"), entry("c.txt")])
        let viewed: Set<String> = ["b.txt"]
        let review = list.file(after: "a.txt", matching: { !viewed.contains($0) })
        XCTAssertEqual(EditorNextFile.next(after: "a.txt", in: list, isViewed: { viewed.contains($0) }), review)
        XCTAssertEqual(review, "c.txt", "the viewed file between is passed over")
    }

    func testADeletedFileAndASubmoduleAreSkipped() {
        let list = state([entry("a.txt"), entry("gone.txt", content: ReviewViewedKey.deleted), entry("mod", kind: .submodule),
                          entry("d.txt")])
        XCTAssertEqual(EditorNextFile.next(after: "a.txt", in: list, isViewed: { _ in false }), "d.txt")
    }

    func testAtTheLastFileThereIsNowhereToGo() {
        let list = state([entry("a.txt"), entry("b.txt")])
        XCTAssertNil(EditorNextFile.next(after: "b.txt", in: list, isViewed: { _ in false }))
        XCTAssertNil(EditorNextFile.next(after: "a.txt", in: list, isViewed: { $0 == "b.txt" }), "the rest is viewed")
    }

    func testAFileOfAnEmptyListHasNoNext() {
        XCTAssertNil(EditorNextFile.next(after: "a.txt", in: state([]), isViewed: { _ in false }), "a session that has read nothing")
    }

    // MARK: The wait

    func testASecondPressDuringTheWaitIsIgnored() {
        let wait = EditorNextFileWait()
        let first = wait.begin()
        XCTAssertNotNil(first)
        XCTAssertNil(wait.begin(), "the walk under way answers both")
        XCTAssertTrue(wait.finish(first!))
        XCTAssertNotNil(wait.begin(), "a press after the wait starts a new walk")
    }

    func testAnEventThatOutdatesTheAnswerDropsTheOpenAndFreesTheKey() {
        let wait = EditorNextFileWait()
        let first = wait.begin()!
        wait.invalidate()
        XCTAssertFalse(wait.finish(first), "the caret, the file or the tab moved: the open is dropped")
        let second = wait.begin()
        XCTAssertNotNil(second, "a press after the person moved starts its own walk")
        XCTAssertNotEqual(second, first)
        XCTAssertTrue(wait.finish(second!))
    }

    func testAnOldWalkEndingDoesNotEndTheNewOnesWait() {
        let wait = EditorNextFileWait()
        let old = wait.begin()!
        wait.invalidate()
        let new = wait.begin()!
        XCTAssertFalse(wait.finish(old))
        XCTAssertNil(wait.begin(), "the new walk is still under way")
        XCTAssertTrue(wait.finish(new))
    }

    // MARK: The first change

    func testATabOpenedByTheWalkGoesToItsFirstChangeOnceTheChangesAreRead() {
        let now = Date(timeIntervalSince1970: 1000)
        let until = now.addingTimeInterval(EditorFirstChange.window)
        XCTAssertEqual(EditorFirstChange.decide(until: nil, now: now, hasChanges: true), .none, "an ordinary tab")
        XCTAssertEqual(EditorFirstChange.decide(until: until, now: now, hasChanges: false), .wait)
        XCTAssertEqual(EditorFirstChange.decide(until: until, now: now, hasChanges: true), .go)
        XCTAssertEqual(EditorFirstChange.decide(until: until, now: until.addingTimeInterval(1), hasChanges: true), .drop,
                       "changes that arrive after the deadline do not move the caret out of the blue")
    }

    // MARK: A session of a Space inside the repository

    func testTheNextFileOfASubfolderSpaceOpensThroughTheRepositoryPaths() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        _ = try sandbox.repository("repo", files: ["top.txt": "top\n", "app/a.swift": "a\n", "app/b.swift": "b\n"])
        try sandbox.write(["app/a.swift": "a\nmore\n", "app/b.swift": "b\nmore\n", "top.txt": "top\nmore\n"], in: "repo")
        let space = sandbox.location("repo/app")
        let directory = NoteFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(space, in: directory)
        await session.readForEditor()
        XCTAssertEqual(session.state.activeFiles.map(\.path), ["app/a.swift", "app/b.swift", "top.txt"], "the listing is from the top")

        let inside = try XCTUnwrap(EditorNextFile.next(after: "app/a.swift", in: session.state, isViewed: session.isViewed))
        let repository = try XCTUnwrap(session.repository)
        let opened = repository.opening(inside, in: space)
        XCTAssertEqual(opened.path, "b.swift", "a Space inside the worktree opens it by its own path")
        XCTAssertEqual(opened.location, space)

        let outside = try XCTUnwrap(EditorNextFile.next(after: "app/b.swift", in: session.state, isViewed: session.isViewed))
        let away = repository.opening(outside, in: space)
        XCTAssertEqual(away.path, "top.txt", "a listed file outside the Space opens as Review opens it, at the top (#489 limit)")
        XCTAssertEqual(away.location, repository.topLocation(in: space))
        session.close()
    }

    func testTwoReadsForTheEditorBothReturn() async throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        _ = try sandbox.repository("repo", files: ["a.txt": "a\n"])
        try sandbox.write(["a.txt": "a\nmore\n"], in: "repo")
        let directory = NoteFixture.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = makeSession(sandbox.location("repo"), in: directory)
        async let first: Void = session.readForEditor()
        async let second: Void = session.readForEditor()
        _ = await (first, second)
        XCTAssertEqual(session.state.activeFiles.map(\.path), ["a.txt"])
        session.close()
    }
}
