import XCTest
@testable import wooloo

/// "Changed on disk" (editor epic #441, issue #444): the pure rules first; the baseline's life in the store is in
/// the macOS section.
final class EditorUnseenBaselineTests: XCTestCase {
    private func decide(isFile: Bool = true, isFirstRead: Bool = false, hasBaseline: Bool = false, previous: String = "a\n",
                        next: String = "b\n", path: String = "a.txt", limit: Int = EditorUnseenBaseline.maximumBytes)
        -> EditorUnseenBaseline.Decision {
        EditorUnseenBaseline.decision(isFile: isFile, isFirstRead: isFirstRead, hasBaseline: hasBaseline, previous: previous,
                                      next: next, path: path, limit: limit)
    }

    func testAReloadStartsABaselineAndTheNextOneKeepsIt() {
        XCTAssertEqual(decide(), .start)
        XCTAssertEqual(decide(hasBaseline: true), .keep)
    }

    func testTheFirstReadAndATabThatIsNotAFileStartNothing() {
        XCTAssertEqual(decide(isFirstRead: true), .none)
        XCTAssertEqual(decide(isFile: false), .none)
    }

    func testTheSameTextStartsNothing() {
        XCTAssertEqual(decide(previous: "a\n", next: "a\n"), .none)
    }

    func testTheLimitAndNotebooksStartNothing() {
        XCTAssertEqual(decide(previous: "abcd", next: "abcde", limit: 4), .none, "the new text is over the limit")
        XCTAssertEqual(decide(previous: "abcde", next: "abcd", limit: 4), .none, "the old text is over the limit")
        XCTAssertEqual(decide(previous: "abcd", next: "abce", limit: 4), .start, "at the limit")
        XCTAssertEqual(decide(path: "notes/Analysis.IPYNB"), .none)
        XCTAssertEqual(EditorUnseenBaseline.maximumBytes, 1_000_000)
    }

    func testTheLimitCountsBytesNotCharacters() {
        XCTAssertEqual(decide(previous: "é", next: "ée", limit: 2), .none, "two bytes and then three")
        XCTAssertEqual(decide(previous: "é", next: "ée", limit: 3), .start)
    }
}

final class EditorDiskChangeNoticeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private func time(_ date: Date) -> String { "12:03" }

    func testChangingLastsFiveSecondsFromTheLatestReload() {
        XCTAssertTrue(EditorDiskChangeNotice.isChanging(changedAt: t0, now: t0))
        XCTAssertTrue(EditorDiskChangeNotice.isChanging(changedAt: t0, now: t0.addingTimeInterval(4.9)))
        XCTAssertFalse(EditorDiskChangeNotice.isChanging(changedAt: t0, now: t0.addingTimeInterval(5)))
        XCTAssertFalse(EditorDiskChangeNotice.isChanging(changedAt: t0, now: t0.addingTimeInterval(-1)), "a clock that went back")
        // An agent that keeps writing moves the start.
        XCTAssertTrue(EditorDiskChangeNotice.isChanging(changedAt: t0.addingTimeInterval(3), now: t0.addingTimeInterval(7)))
    }

    func testTheRemainingTimeIsWhatIsLeftOfTheWindow() throws {
        XCTAssertEqual(try XCTUnwrap(EditorDiskChangeNotice.changingRemaining(changedAt: t0, now: t0.addingTimeInterval(2))), 3, accuracy: 0.001)
        XCTAssertNil(EditorDiskChangeNotice.changingRemaining(changedAt: t0, now: t0.addingTimeInterval(6)))
    }

    func testTheTextsFollowTheWindow() {
        XCTAssertEqual(EditorDiskChangeNotice.text(changedAt: t0, now: t0.addingTimeInterval(1), time: time), "Changing…")
        XCTAssertEqual(EditorDiskChangeNotice.text(changedAt: t0, now: t0.addingTimeInterval(9), time: time), "Changed on disk · 12:03")
        XCTAssertEqual(EditorDiskChangeNotice.shortText(changedAt: t0, now: t0.addingTimeInterval(9), time: time), "Changed · 12:03")
        XCTAssertEqual(EditorDiskChangeNotice.shortText(changedAt: t0, now: t0, time: time), "Changing…")
    }

    func testTheAccessibilityTexts() {
        XCTAssertEqual(EditorDiskChangeNotice.accessibilityLabel(changedAt: t0, changes: 3, time: time), "Changed on disk at 12:03, 3 changes")
        XCTAssertEqual(EditorDiskChangeNotice.accessibilityLabel(changedAt: t0, changes: 1, time: time), "Changed on disk at 12:03, 1 change")
        XCTAssertEqual(EditorDiskChangeNotice.accessibilityLabel(changedAt: t0, changes: 0, time: time), "Changed on disk at 12:03")
        XCTAssertEqual(EditorDiskChangeNotice.announcement(changes: 2), "Changed on disk, 2 changes")
    }
}

final class EditorChangeAnnouncerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)

    func testSeveralRewritesInTenSecondsAreAnnouncedOnce() {
        var announcer = EditorChangeAnnouncer()
        let announced = (0..<5).map { announcer.shouldAnnounce(at: t0.addingTimeInterval(Double($0) * 2), isFocused: true) }
        XCTAssertEqual(announced, [true, false, false, false, false], "five rewrites in 8 s")
        XCTAssertTrue(announcer.shouldAnnounce(at: t0.addingTimeInterval(10), isFocused: true))
    }

    func testOnlyTheFocusedTabOfTheKeyWindowOfTheActiveAppIsTold() {
        XCTAssertTrue(EditorChangeAnnouncer.hears(tabIsFocused: true, appIsActive: true, windowIsKey: true))
        XCTAssertFalse(EditorChangeAnnouncer.hears(tabIsFocused: true, appIsActive: true, windowIsKey: false),
                       "the focused tab of a window at the back, while another window of the app is key")
        XCTAssertFalse(EditorChangeAnnouncer.hears(tabIsFocused: true, appIsActive: false, windowIsKey: true))
        XCTAssertFalse(EditorChangeAnnouncer.hears(tabIsFocused: false, appIsActive: true, windowIsKey: true))
    }

    func testATabThatIsNotFocusedAnnouncesNothingAndKeepsTheWindowFree() {
        var announcer = EditorChangeAnnouncer()
        XCTAssertFalse(announcer.shouldAnnounce(at: t0, isFocused: false))
        XCTAssertTrue(announcer.shouldAnnounce(at: t0.addingTimeInterval(1), isFocused: true), "the background one used no window")
    }
}

#if os(macOS)
/// The baseline's life in the store: a disposable repository, a store and the disk check, as the editor has them.
@MainActor
final class EditorUnseenChangesStoreTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var store: WorkspaceDocumentStore!
    private var now = Date(timeIntervalSince1970: 5_000)

    override func setUp() async throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\ntwo\nthree\n", "b.txt": "bee\n"])
        store = WorkspaceDocumentStore()
        store.clock = { [unowned self] in now }
    }

    override func tearDown() async throws {
        store = nil
        sandbox.tearDown()
    }

    private func wait(_ message: String, until condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), message)
    }

    private func open(_ path: String) async throws -> WorkspaceDocument {
        store.open(.file, path: path, at: repo)
        await wait("\(path) is read") { self.store.documents.first { $0.path == path }?.version != nil }
        return try XCTUnwrap(store.documents.first { $0.path == path })
    }

    private func document(_ path: String = "a.txt") throws -> WorkspaceDocument {
        try XCTUnwrap(store.documents.first { $0.path == path })
    }

    /// The file is rewritten and the disk check reloads the clean tab.
    private func rewrite(_ path: String = "a.txt", _ text: String, expecting: String? = nil) async throws {
        try sandbox.write([path: text], in: "repo")
        await store.checkDisk(at: repo.identity).value
        await wait("\(path) reloaded") { self.store.documents.first { $0.path == path }?.savedText == (expecting ?? text) }
    }

    func testTheFirstReadHasNoBaselineAndACleanReloadStartsOne() async throws {
        let opened = try await open("a.txt")
        XCTAssertNil(opened.unseen, "the first read")
        try await rewrite("one\nTWO\nthree\n")
        await wait("hunks") { (try? self.document())?.unseen?.hunks.isEmpty == false }
        let unseen = try XCTUnwrap(try document().unseen)
        XCTAssertEqual(unseen.baseline, "one\ntwo\nthree\n")
        XCTAssertEqual(unseen.changedAt, now)
        XCTAssertEqual(unseen.hunks.map(\.line), [1])
        XCTAssertNotNil(unseen.tint, "a reload's hunks are tinted once")
    }

    func testReloadsInARowKeepTheFirstBaselineAndRecomputeTheHunks() async throws {
        _ = try await open("a.txt")
        try await rewrite("one\nTWO\nthree\n")
        await wait("first hunks") { (try? self.document())?.unseen?.hunks.isEmpty == false }
        now = now.addingTimeInterval(3)
        try await rewrite("ONE\nTWO\nthree\n")
        await wait("both lines in one hunk") { (try? self.document())?.unseen?.hunks.first?.count == 2 }
        let unseen = try XCTUnwrap(try document().unseen)
        XCTAssertEqual(unseen.baseline, "one\ntwo\nthree\n", "the first baseline")
        XCTAssertEqual(unseen.changedAt, now, "the latest detection")
    }

    func testTheFileGoingBackDropsTheBaseline() async throws {
        _ = try await open("a.txt")
        try await rewrite("one\nTWO\nthree\n")
        await wait("hunks") { (try? self.document())?.unseen?.hunks.isEmpty == false }
        try await rewrite("one\ntwo\nthree\n")
        await wait("nothing unseen") { (try? self.document())?.unseen == nil }
    }

    func testClearingTheNoticeDropsTheBaselineAndShowingOrTypingDoesNot() async throws {
        let opened = try await open("a.txt")
        try await rewrite("one\nTWO\nthree\n")
        await wait("hunks") { (try? self.document())?.unseen?.hunks.isEmpty == false }
        store.activeID = opened.id
        let index = try XCTUnwrap(store.documents.firstIndex { $0.path == "a.txt" })
        store.documents[index].text += "typed"
        XCTAssertNotNil(try document().unseen, "showing and editing do not end it")
        store.clearUnseen(opened.id)
        XCTAssertNil(try document().unseen)
    }

    func testUndoingTheReloadKeepsTheBaseline() async throws {
        let opened = try await open("a.txt")
        try await rewrite("one\nTWO\nthree\n")
        await wait("hunks") { (try? self.document())?.unseen?.hunks.isEmpty == false }
        // ⌘Z in the editor puts the old text back in the buffer: it differs from the disk now.
        let index = try XCTUnwrap(store.documents.firstIndex { $0.id == opened.id })
        store.documents[index].text = "one\ntwo\nthree\n"
        XCTAssertNotNil(try document().unseen)
    }

    func testASaveEndsTheBaseline() async throws {
        let opened = try await open("a.txt")
        try await rewrite("one\nTWO\nthree\n")
        await wait("hunks") { (try? self.document())?.unseen?.hunks.isEmpty == false }
        let index = try XCTUnwrap(store.documents.firstIndex { $0.id == opened.id })
        store.documents[index].text = "mine\n"
        store.save(opened.id)
        await wait("saved") { (try? self.document())?.isDirty == false }
        XCTAssertNil(try document().unseen)
    }

    func testClosingTheTabDropsItAndAReplacedPreviewHasNone() async throws {
        let opened = try await open("a.txt")
        try await rewrite("one\nTWO\nthree\n")
        await wait("hunks") { (try? self.document())?.unseen?.hunks.isEmpty == false }
        store.close(opened.id, force: true)
        XCTAssertNil(store.documents.first { $0.path == "a.txt" })
        store.open(.file, path: "b.txt", at: repo, preview: true)
        store.open(.file, path: "a.txt", at: repo, preview: true)
        await wait("a.txt reads") { self.store.documents.first { $0.path == "a.txt" }?.version != nil }
        XCTAssertNil(try document().unseen)
    }

    func testDiscardingMineAndReloadingStartsABaseline() async throws {
        let opened = try await open("a.txt")
        let index = try XCTUnwrap(store.documents.firstIndex { $0.id == opened.id })
        store.documents[index].text = "my edits\n"
        try sandbox.write(["a.txt": "elsewhere\n"], in: "repo")
        store.revert(opened.id)
        await wait("reloaded") { (try? self.document())?.savedText == "elsewhere\n" }
        XCTAssertEqual(try document().unseen?.baseline, "one\ntwo\nthree\n")
    }

    func testViewChangesComparesTheBaselineWithTheDiskAndNotTheBuffer() async throws {
        let opened = try await open("a.txt")
        try await rewrite("one\nTWO\nthree\n")
        await wait("hunks") { (try? self.document())?.unseen?.hunks.isEmpty == false }
        let index = try XCTUnwrap(store.documents.firstIndex { $0.id == opened.id })
        store.documents[index].text = "unsaved edit that is not on disk\n"
        store.compareUnseen(opened.id)
        await wait("patch") { self.store.diskComparison?.isLoading == false }
        let comparison = try XCTUnwrap(store.diskComparison)
        XCTAssertEqual(comparison.mode, .sinceLastSeen)
        XCTAssertEqual(comparison.disk, "one\ntwo\nthree\n", "Before is the baseline")
        XCTAssertEqual(comparison.buffer, "one\nTWO\nthree\n", "Now is the file on disk")
        XCTAssertTrue(comparison.patch.contains("-two"))
        XCTAssertTrue(comparison.patch.contains("+TWO"))
        XCTAssertFalse(comparison.patch.contains("unsaved edit"))
        // Closing it is seeing the change.
        store.diskComparison = nil
        XCTAssertNil(try document().unseen)
    }

    func testClosingViewChangesAfterAnotherReloadKeepsTheBaseline() async throws {
        let opened = try await open("a.txt")
        try await rewrite("one\nTWO\nthree\n")
        await wait("hunks") { (try? self.document())?.unseen?.hunks.isEmpty == false }
        store.compareUnseen(opened.id)
        await wait("patch") { self.store.diskComparison?.isLoading == false }
        try await rewrite("ONE\nTWO\nthree\n")
        store.diskComparison = nil
        XCTAssertNotNil(try document().unseen, "the new text was not shown")
    }

    func testTheHunksOfACRLFFileAreItsChangedLine() async throws {
        let crlf = "one\r\ntwo\r\nthree\r\n"
        try sandbox.write(["a.txt": crlf], in: "repo")
        _ = try await open("a.txt")
        try await rewrite("one\r\nTWO\r\nthree\r\n")
        await wait("hunks") { (try? self.document())?.unseen?.hunks.isEmpty == false }
        XCTAssertEqual(try document().unseen?.hunks.map(\.line), [1])
        XCTAssertEqual(try document().unseen?.hunks.map(\.count), [1])
    }

    func testReplacingTextOutsideTheEditorStartsNothing() async throws {
        let opened = try await open("a.txt")
        store.replaceText(opened.id, in: NSRange(location: 0, length: 3), with: "ONE", ifRevision: try document().textRevision)
        XCTAssertNil(try document().unseen, "replaceText changes diskReload but is not a reload")
    }
}
#endif
