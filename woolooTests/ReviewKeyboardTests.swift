import AppKit
import XCTest
@testable import wooloo

/// The diff table's side of the review keyboard (#394): who has the keyboard, and what the movement commands select.
@MainActor
final class ReviewKeyboardTests: XCTestCase {
    /// A window that is the key window whenever `isKey` says so, since a test run has no active application.
    private final class SwitchableWindow: NSWindow {
        var isKey = true
        override var isKeyWindow: Bool { isKey }
    }

    private let patch = """
    diff --git a/a b/a
    --- a/a
    +++ b/a
    @@ -1,2 +1,2 @@
    -one
    +ONE
     two
    @@ -9,2 +9,2 @@
     nine
    -ten
    +TEN
    diff --git a/b b/b
    --- a/b
    +++ b/b
    @@ -1 +1 @@
    -x
    +y

    """

    private var windows: [NSWindow] = []

    private func makeTable(_ controller: DiffTableController) throws -> (DiffTableView, SwitchableWindow) {
        let diff = ParsedDiff(patch)
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let content = DiffTableContent(diff: diff, items: DiffRows.build(diff, mode: .unified), mode: .unified, wraps: false,
                                       typography: WoolooTypography(), palette: DiffPalette(theme: theme))
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        let window = SwitchableWindow(contentRect: table.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = table
        windows.append(window)
        table.bind(controller)
        table.apply(content)
        table.layoutSubtreeIfNeeded()
        table.waitForPass()
        return (table, window)
    }

    func testTheKeyboardIsTheTablesOnlyWhileItIsFirstResponderOfTheKeyWindow() throws {
        let controller = DiffTableController()
        var reports: [Bool] = []
        controller.onKeyboardChange = { reports.append($0) }
        let (table, window) = try makeTable(controller)
        XCTAssertFalse(controller.hasKeyboard)
        XCTAssertTrue(window.makeFirstResponder(table.table))
        XCTAssertTrue(controller.hasKeyboard)
        // The window stops being key: no key reaches the table any more.
        window.isKey = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(controller.hasKeyboard)
        window.isKey = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertTrue(controller.hasKeyboard)
        // Another view takes it.
        let field = NSTextField()
        window.contentView?.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertFalse(controller.hasKeyboard)
        XCTAssertEqual(reports, [true, false, true, false])
    }

    func testTheKeyboardIsGoneWhenTheTableLeavesItsWindow() throws {
        let controller = DiffTableController()
        let (table, window) = try makeTable(controller)
        XCTAssertTrue(window.makeFirstResponder(table.table))
        XCTAssertTrue(controller.hasKeyboard)
        table.removeFromSuperview()
        XCTAssertFalse(controller.hasKeyboard, "a table that is not shown has no keys")
    }

    func testNextAndPreviousChangeSelectTheChangedLinesAcrossFiles() throws {
        let controller = DiffTableController()
        let (table, _) = try makeTable(controller)
        let diff = try XCTUnwrap(table.content?.diff)
        XCTAssertTrue(controller.selectChange(forward: true))
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[0].id)
        XCTAssertEqual(controller.selectedLines.count, 2, "the removed and the added line, not the context")
        XCTAssertTrue(controller.selectChange(forward: true))
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[1].id)
        XCTAssertTrue(controller.selectChange(forward: true))
        XCTAssertEqual(controller.selectedHunk, diff.files[1].hunks[0].id, "into the next file")
        XCTAssertFalse(controller.selectChange(forward: true), "at the end the selection stays")
        XCTAssertEqual(controller.selectedHunk, diff.files[1].hunks[0].id)
        XCTAssertTrue(controller.selectChange(forward: false))
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[1].id)
        XCTAssertTrue(controller.selectFile(forward: false))
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[0].id, "the first change of the previous file")
    }

    /// The review's own selection of the next change (after "and Go to Next") is not the person moving on.
    func testASelectionTheReviewMakesIsNotAPersonMovingTheSelection() throws {
        let controller = DiffTableController()
        var kinds: [Bool] = []
        controller.onSelectionChanged = { kinds.append($0) }
        let (table, _) = try makeTable(controller)
        let diff = try XCTUnwrap(table.content?.diff)
        XCTAssertTrue(controller.select(hunk: diff.files[0].hunks[0].id, byPerson: false))
        XCTAssertTrue(controller.select(hunk: diff.files[0].hunks[1].id, byPerson: true))
        XCTAssertEqual(kinds, [false, true])
    }

    func testReturnOpensTheFileAtTheSelectedLine() throws {
        let controller = DiffTableController()
        var opened: [(DiffFileKey, Int)] = []
        controller.onOpenAtLine = { opened.append(($0, $1)) }
        let (table, _) = try makeTable(controller)
        XCTAssertFalse(controller.openAtSelection(), "nothing selected")
        let diff = try XCTUnwrap(table.content?.diff)
        controller.select(.hunkLine(diff.files[0].hunks[1].id, ordinal: 2))
        XCTAssertTrue(controller.openAtSelection())
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(opened.first?.1, 10, "the added line TEN is line 10 of the new file")
    }
}

/// "And Go to Next" against a real session over a disposable repository (R1 and m1 of #394).
@MainActor
final class ReviewNextFlowTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var directory: URL!
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n"])
        try sandbox.write(["a.txt": "uno\n", "b.txt": "dos\n"], in: "repo")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-next-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        sandbox.tearDown()
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    /// A session with both patches read and a table showing them.
    private func session() async throws -> ReviewSession {
        let session = ReviewSession(location: repo, viewedFile: ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")))
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.files.count == 2 }
        session.updateVisible(["a.txt", "b.txt"])
        await waitUntil("patches") { session.diff.files.count == 2 && session.diff.files.allSatisfy { !$0.hunks.isEmpty } }
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let diff = session.diff
        let content = DiffTableContent(diff: diff, items: DiffRows.build(diff, mode: .unified), mode: .unified, wraps: false,
                                       typography: WoolooTypography(), palette: DiffPalette(theme: theme))
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        let window = NSWindow(contentRect: table.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = table
        windows.append(window)
        table.bind(session.controller)
        table.apply(content)
        table.layoutSubtreeIfNeeded()
        table.waitForPass()
        return session
    }

    private func pending(_ path: String, _ index: Int, in session: ReviewSession) -> (next: ReviewPendingNext, scope: ReviewScope, deadline: ContinuousClock.Instant) {
        (ReviewPendingNext(path: path, fileIndex: index, hunkIndex: 0), session.scope, .now.advanced(by: .seconds(60)))
    }

    /// R1: while the action is still running, the patch on screen is the old one: the target waits, and moves on
    /// once the busy flag is released.
    func testThePendingTargetWaitsWhileTheActionIsStillRunning() async throws {
        let session = try await session()
        session.pendingNext = pending("a.txt", 0, in: session)
        session.isActing = true
        session.resolvePendingNext()
        XCTAssertNotNil(session.pendingNext, "the target is kept")
        XCTAssertTrue(session.controller.selectedLines.isEmpty, "and nothing is selected: the hunk shown is the old one")
        session.isActing = false
        session.resolvePendingNext()
        XCTAssertNil(session.pendingNext)
        XCTAssertFalse(session.controller.selectedLines.isEmpty)
        session.close()
    }

    /// m1: a discard that asks first records its target when the confirmed discard starts, and a cancelled one never.
    func testADiscardThatAsksRecordsItsTargetOnlyWhenItStarts() async throws {
        let session = try await session()
        let target = ReviewPendingNext(path: "a.txt", fileIndex: 0, hunkIndex: 0)
        session.pendingNextCandidate = target
        XCTAssertNil(session.pendingNext, "the sheet is not confirmed yet")
        session.discardPrompt = ReviewDiscardPrompt(plan: ReviewDiscardPlan(items: [.init(path: "a.txt", wholeFile: true, toTrash: false, size: 4)])) {}
        session.discardPrompt = nil
        XCTAssertNil(session.pendingNextCandidate, "cancelled: nothing moves on")
        XCTAssertNil(session.pendingNext)

        session.pendingNextCandidate = target
        session.beginPendingNext()
        XCTAssertEqual(session.pendingNext?.next, target, "confirmed: the write has started")
        XCTAssertNil(session.pendingNextCandidate)
        // The sheet closes after the confirmed action took its target.
        session.discardPrompt = nil
        XCTAssertNotNil(session.pendingNext)
        session.close()
    }
}

/// Find's reading of the files whose patch is not loaded (m3 of #394): one batch at a time.
@MainActor
final class ReviewFindLoadingTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var directory: URL!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        let names = (0..<(3 * ReviewSession.patchBatch)).map { String(format: "f%03d.txt", $0) }
        repo = try sandbox.repository("repo", files: Dictionary(uniqueKeysWithValues: names.map { ($0, "one\n") }))
        try sandbox.write(Dictionary(uniqueKeysWithValues: names.map { ($0, "needle\n") }), in: "repo")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-find-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        sandbox.tearDown()
    }

    func testFindOverThreeBatchesNeverHasMoreThanOneBatchInFlightAndReadsEverything() async throws {
        let session = ReviewSession(location: repo, viewedFile: ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")))
        session.open()
        for _ in 0..<300 where session.isLoading || session.state.files.count < 3 * ReviewSession.patchBatch {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(session.state.files.count, 3 * ReviewSession.patchBatch)
        session.openFind()
        session.setFindQuery("needle")
        var mostReading = 0
        for _ in 0..<600 {
            let reading = session.state.files.filter { session.state.load($0.path) == .loading }.count
            mostReading = max(mostReading, reading)
            if !session.find.isLoading, session.state.files.allSatisfy({ session.state.load($0.path) == .loaded }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertLessThanOrEqual(mostReading, ReviewSession.patchBatch, "one batch in flight, not two")
        XCTAssertTrue(session.state.files.allSatisfy { session.state.load($0.path) == .loaded }, "every file was read")
        XCTAssertEqual(session.find.result.matches.count, 3 * ReviewSession.patchBatch)
        session.closeFind()
        session.close()
    }
}
