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
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[0].id, "inside a file it goes to the file's own first change first")
        XCTAssertFalse(controller.selectFile(forward: false), "and there is no file before the first")
        XCTAssertTrue(controller.selectChange(forward: true))
        XCTAssertTrue(controller.selectChange(forward: true))
        XCTAssertTrue(controller.selectFile(forward: false), "from the second file's first change: the previous file's first")
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[0].id)
    }

    /// The review's own selection of the next change (after "and Go to Next") is not the person moving on.
    func testASelectionTheReviewMakesIsNotAPersonMovingTheSelection() throws {
        let controller = DiffTableController()
        var origins: [DiffSelectionOrigin] = []
        controller.onSelectionChanged = { origins.append($0) }
        let (table, _) = try makeTable(controller)
        let diff = try XCTUnwrap(table.content?.diff)
        XCTAssertTrue(controller.select(hunk: diff.files[0].hunks[0].id, origin: .review))
        XCTAssertTrue(controller.select(hunk: diff.files[0].hunks[1].id, origin: .person))
        XCTAssertTrue(controller.select(hunk: diff.files[0].hunks[0].id, origin: .assistive))
        XCTAssertEqual(origins, [.review, .person, .assistive])
    }

    private func arrow(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        let character = String(UnicodeScalar(code == 125 ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)!)
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!
    }

    /// 2.3: ⌥↓ and ⌥↑ go by hunk; ↓ and ↑ stay by line.
    func testOptionArrowsMoveByHunkAndPlainArrowsByLine() throws {
        let controller = DiffTableController()
        let (table, _) = try makeTable(controller)
        let diff = try XCTUnwrap(table.content?.diff)
        table.table.keyDown(with: arrow(125, .option))
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[0].id)
        table.table.keyDown(with: arrow(125, .option))
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[1].id)
        table.table.keyDown(with: arrow(126, .option))
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[0].id)

        let before = controller.selection.head
        table.table.keyDown(with: arrow(125))
        XCTAssertNotEqual(controller.selection.head, before, "one line further")
        XCTAssertEqual(controller.selection.head?.hunk, diff.files[0].hunks[0].id)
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
    private var tables: [DiffTableView] = []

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
        tables.append(table)
        table.bind(session.controller)
        table.apply(content)
        table.layoutSubtreeIfNeeded()
        table.waitForPass()
        return session
    }

    private func pending(_ path: String, _ index: Int, in session: ReviewSession) -> (next: ReviewPendingNext, scope: ReviewScope, deadline: ContinuousClock.Instant) {
        (ReviewPendingNext(path: path, fileIndex: index, hunkIndex: 0), session.scope, .now.advanced(by: .seconds(60)))
    }

    private func staged() throws -> [String] {
        try sandbox.sh("git diff --cached --name-only", in: "repo").split(separator: "\n").map(String.init).sorted()
    }

    private func lineOf(_ path: String, ordinal: Int, in session: ReviewSession) throws -> DiffLineID {
        let hunk = try XCTUnwrap(session.diff.files.first { $0.path == path }?.hunks.first)
        return .hunkLine(hunk.id, ordinal: ordinal)
    }

    // MARK: 3.1 The target of a key is the line selection

    func testWithNothingSelectedTheActionKeysAreOffAndSayWhatToSelect() async throws {
        let session = try await session()
        session.tableHasKeyboard = true
        session.keyedCommandsMayHaveChanged()
        for command in [ReviewCommand.stageAndNext, .unstageAndNext, .discard, .openAtLine] {
            XCTAssertFalse(session.isKeyedCommandAvailable(command), "\(command)")
        }
        session.explainActionKey(.stage)
        XCTAssertEqual(session.actionMessage, "Select lines or go to a change first")

        session.controller.select(try lineOf("a.txt", ordinal: 1, in: session))
        XCTAssertTrue(session.isKeyedCommandAvailable(.stageAndNext))
        XCTAssertTrue(session.isKeyedCommandAvailable(.discard))
        XCTAssertFalse(session.isKeyedCommandAvailable(.unstageAndNext), "nothing of it is staged")
        session.close()
    }

    func testStageAndNextStagesTheSelectedLinesAndMovesToTheNextFile() async throws {
        let session = try await session()
        session.tableHasKeyboard = true
        let hunk = try XCTUnwrap(session.diff.files.first { $0.path == "a.txt" }?.hunks.first)
        XCTAssertTrue(session.controller.select(hunk: hunk.id, origin: .person))
        session.performKeyed(.stageAndNext)
        await waitUntil("staged") { !session.isActing && ((try? self.staged()) ?? []) == ["a.txt"] }
        await waitUntil("the next change is selected") { session.pendingNext == nil && session.controller.selectedHunk?.file != hunk.id.file }
        XCTAssertEqual(session.controller.selectedHunk?.file, session.diff.files.first { $0.path == "b.txt" }?.key)
        session.close()
    }

    // MARK: #396 task 3.5 A VoiceOver action is the button's path

    /// A hunk header's Stage custom action stages through `ReviewSession.perform` and is announced by the same path as a
    /// click: no second announcement, and the one #394 sets is the one said.
    func testAHunkHeadersStageCustomActionStagesThroughPerformAndAnnouncesOnce() async throws {
        let session = try await session()
        var said: [String] = []
        session.announcer = { said.append($0) }
        let table = try XCTUnwrap(tables.last)
        // What `ReviewSurfaceView` hands the host: the session's actions and its `perform`.
        table.actions = session.actions
        table.onAction = { session.perform($0, on: $1) }
        let hunk = try XCTUnwrap(session.diff.files.first { $0.path == "a.txt" }?.hunks.first)
        let row = try XCTUnwrap(table.items.indices.first { table.items[$0].id.kind == .hunkHeader && table.items[$0].id.hunk == hunk.id })
        table.layoutSubtreeIfNeeded()
        let header = try XCTUnwrap(table.table.rowView(atRow: row, makeIfNecessary: true) as? DiffTableRowView)
        let stage = try XCTUnwrap(header.accessibilityCustomActions()?.first { $0.name == "Stage Hunk" })
        XCTAssertTrue(stage.handler?() ?? false)
        XCTAssertEqual(session.pendingAnnouncement, "Staged hunk 1 of 1 in a.txt; ⌘Z to undo", "perform set #394's announcement")
        await waitUntil("staged") { !session.isActing && ((try? self.staged()) ?? []) == ["a.txt"] }
        XCTAssertEqual(said, ["Staged hunk 1 of 1 in a.txt; ⌘Z to undo"], "said once, by the review's own path")
        XCTAssertEqual(session.undoManager.undoMenuItemTitle, "Undo Stage Hunk")
        session.close()
    }

    /// M1 again: VoiceOver on a stand-in is on a file the table holds no lines of, so the hunk selected before must not stay the
    /// target of ⌘Y and ⌘⌫.
    func testLandingOnAStandInClearsTheSelectionAndTurnsTheKeyedCommandsOff() async throws {
        let session = try await session()
        var posted: [Any] = []
        let table = try XCTUnwrap(tables.last)
        table.isVoiceOverEnabled = { true }
        table.accessibilityPoster = { posted.append($0) }
        let b = try XCTUnwrap(session.diff.files.first { $0.path == "b.txt" }).key
        table.isNotLoaded = { $0 == b }
        table.fileCounts = { $0 == b ? (1, 1) : nil }
        session.tableHasKeyboard = true
        let a = try XCTUnwrap(session.diff.files.first { $0.path == "a.txt" }?.hunks.first)
        XCTAssertTrue(session.controller.select(hunk: a.id, origin: .person))
        posted.removeAll()
        XCTAssertTrue(session.isKeyedCommandAvailable(.stageAndNext))
        let parameters = NSAccessibilityCustomRotor.SearchParameters()
        parameters.searchDirection = .next
        let row = try XCTUnwrap(table.items.indices.first { table.items[$0].id.kind == .hunkHeader && table.items[$0].id.hunk == a.id })
        table.layoutSubtreeIfNeeded()
        let current = try XCTUnwrap(table.table.rowView(atRow: row, makeIfNecessary: true))
        parameters.currentItem = NSAccessibilityCustomRotor.ItemResult(targetElement: current)
        let result = try XCTUnwrap(table.rotorResult(for: table.rotorSearches[1], parameters))
        XCTAssertEqual(result.customLabel, "b.txt, changes not loaded yet, 1 added, 1 removed")
        // The landing is queued on the main queue, which this async test is running on: a nested run loop cannot drain it
        // (a block of the main queue is already executing), so the test suspends and lets it run.
        await waitUntil("the landing ran") { session.controller.selection.isEmpty }
        XCTAssertTrue(session.controller.selection.isEmpty, "the selection is cleared")
        XCTAssertTrue(posted.isEmpty)
        XCTAssertFalse(session.isKeyedCommandAvailable(.stageAndNext))
        XCTAssertFalse(session.isKeyedCommandAvailable(.discard))
        session.close()
    }

    // MARK: 3.2 All the changed lines of a hunk are the hunk

    func testSelectingAllTheChangedLinesOfAHunkStagesTheSamePatchAsTheHunk() async throws {
        let session = try await session()
        func hunkOfA() throws -> DiffHunk { try XCTUnwrap(session.diff.files.first { $0.path == "a.txt" }?.hunks.first) }
        let hunk = try hunkOfA()
        session.perform(.stage, on: .hunk(hunk.id))
        await waitUntil("the hunk is staged") { !session.isActing && ((try? self.staged()) ?? []) == ["a.txt"] }
        let byHunk = try sandbox.sh("git diff --cached", in: "repo")
        session.undoManager.undo()
        await waitUntil("undone") { !session.isActing && ((try? self.staged()) ?? ["x"]).isEmpty }
        // The undo is in the index at once, but the session shows it once the read after it has landed: act on the
        // hunk that is shown again, and only when nothing is stale.
        let back = { session.diff.files.first { $0.path == "a.txt" }?.hunks.isEmpty == false }
        await waitUntil("a.txt is back in the unstaged list with hunks. In state.files: \(session.state.files.contains { $0.path == "a.txt" }); load: \(session.state.load("a.txt")); struck out: \(session.state.struckOut.contains("a.txt")); stale: \(session.isStale("a.txt")); acting: \(session.isActing)") {
            !session.isActing && !session.isStale("a.txt") && back()
        }
        let again = try hunkOfA()
        let changed = again.lines.indices.filter { again.lines[$0].kind != .context }.map { DiffLineID.hunkLine(again.id, ordinal: $0) }
        XCTAssertEqual(changed.count, 2)
        session.perform(.stage, on: .lines(changed))
        await waitUntil("the lines are staged") { !session.isActing && ((try? self.staged()) ?? []) == ["a.txt"] }
        XCTAssertNil(session.actionMessage, "nothing refused the lines")
        XCTAssertEqual(try sandbox.sh("git diff --cached", in: "repo"), byHunk, "the same patch, not a line-by-line one")
        session.close()
    }

    // MARK: 3.4 File commands act on the file of the selection's head

    func testStageFileActsOnTheFileOfTheSelectionAndNeedsOne() async throws {
        let session = try await session()
        XCTAssertTrue(session.fileCommands.isEmpty, "nothing selected")
        session.controller.select(try lineOf("b.txt", ordinal: 1, in: session))
        XCTAssertEqual(session.fileCommands, [.stageFile, .discardFile], "unstaged: nothing to unstage")
        session.performFileCommand(.stageFile)
        await waitUntil("b.txt is staged") { !session.isActing && ((try? self.staged()) ?? []) == ["b.txt"] }
        XCTAssertEqual(try staged(), ["b.txt"], "and only the file of the selection")
        session.close()
    }

    // MARK: 3.5 Mark Viewed and Go to Next File

    func testMarkViewedMarksTheSelectedFileAndSelectsTheNextUnviewedOne() async throws {
        let session = try await session()
        session.tableHasKeyboard = true
        session.controller.select(try lineOf("a.txt", ordinal: 1, in: session))
        session.performKeyed(.markViewedAndNextFile)
        XCTAssertTrue(session.isViewed("a.txt"))
        XCTAssertEqual(session.controller.selectedHunk?.file, session.diff.files.first { $0.path == "b.txt" }?.key)
        // The last file: it only marks.
        session.performKeyed(.markViewedAndNextFile)
        XCTAssertTrue(session.isViewed("b.txt"))
        XCTAssertEqual(session.controller.selectedHunk?.file, session.diff.files.first { $0.path == "b.txt" }?.key, "nothing left to go to")
        session.close()
    }

    // MARK: #417 N5 and F9: where the reader is, and only the files not viewed

    func testThePositionSaysTheSelectedChangeElseTheTopRow() async throws {
        let session = try await session()
        let a = try XCTUnwrap(session.diff.files.first { $0.path == "a.txt" })
        let b = try XCTUnwrap(session.diff.files.first { $0.path == "b.txt" })
        XCTAssertEqual(session.position?.path, "a.txt", "the table's top row, before any selection")
        session.controller.select(try lineOf("b.txt", ordinal: 1, in: session))
        XCTAssertEqual(session.position?.text, "File 2 of 2 · Change 1 of \(b.hunks.count)")
        XCTAssertEqual(session.position?.accessibilityText, "File 2 of 2, change 1 of \(b.hunks.count)")
        session.controller.clearSelection()
        session.topRowChanged(file: a.key, hunk: nil)
        XCTAssertEqual(session.position?.text, "File 1 of 2", "a file header at the top: no change to name")
        session.close()
    }

    func testOnlyFilesNotViewedHidesViewedOnesFromTheListAndTheDiff() async throws {
        let session = try await session()
        session.toggleViewed("a.txt")
        XCTAssertEqual(session.diff.files.map(\.path), ["a.txt", "b.txt"], "the filter is off")
        session.toggleShowsOnlyNotViewed()
        XCTAssertEqual(session.listedFiles.map(\.path), ["b.txt"])
        XCTAssertEqual(session.diff.files.map(\.path), ["b.txt"])
        XCTAssertEqual(session.summary.viewed, 1, "the counter still counts every file")
        session.toggleViewed("b.txt")
        XCTAssertTrue(session.listedFiles.isEmpty, "a file marked while filtered leaves at once")
        XCTAssertTrue(session.diff.files.isEmpty)
        session.toggleShowsOnlyNotViewed()
        XCTAssertEqual(session.diff.files.map(\.path), ["a.txt", "b.txt"])
        session.close()
    }

    // MARK: 4.1 The find bar

    func testFindSelectsMatchesAndEscapeReturnsTheKeyboardToTheTable() async throws {
        let session = try await session()
        XCTAssertFalse(session.find.isOpen)
        let request = session.findFocusRequest
        session.openFind()
        XCTAssertTrue(session.find.isOpen)
        XCTAssertGreaterThan(session.findFocusRequest, request, "the field takes the cursor")
        session.setFindQuery("uno")
        XCTAssertEqual(session.find.status, "1 of 1")
        XCTAssertEqual(session.controller.selectedLines, [try lineOf("a.txt", ordinal: 1, in: session)], "the match is the selection")
        session.setFindQuery("o")
        XCTAssertEqual(session.find.result.matches.count, 4)
        XCTAssertEqual(session.find.status, "1 of 4")
        session.stepFind(-1)
        XCTAssertEqual(session.find.status, "4 of 4", "back from the first wraps to the last")
        session.stepFind(1)
        XCTAssertEqual(session.find.status, "1 of 4")
        session.setFindQuery("zzz")
        XCTAssertEqual(session.find.status, "No results")

        session.closeFind()
        XCTAssertFalse(session.find.isOpen)
        XCTAssertEqual(session.find.query, "")
        let window = try XCTUnwrap(windows.first)
        XCTAssertTrue(window.firstResponder === tables.first?.table, "the table has the keyboard back")
        session.close()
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

/// Add Note on ⌥⌘N (task 3.7 of #394): the key's availability is the note's own, and it opens the composer.
@MainActor
final class ReviewNoteCommandTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var directory: URL!
    private var window: NSWindow?
    private var table: DiffTableView?

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\ntwo\nthree\n"])
        try sandbox.write(["a.txt": "uno\ntwo\nthree\n"], in: "repo")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-note-command-\(UUID().uuidString)")
    }

    override func tearDown() {
        window?.close()
        try? FileManager.default.removeItem(at: directory)
        sandbox.tearDown()
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    /// A session with its patch read, a table showing it, and the keyboard in the table.
    private func session() async throws -> ReviewSession {
        let session = ReviewSession(location: repo, viewedFile: ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")),
                                    notesFile: ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json")))
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.files.count == 1 }
        session.updateVisible(["a.txt"])
        await waitUntil("patch") { session.diff.files.count == 1 && session.diff.files.allSatisfy { !$0.hunks.isEmpty } }
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let diff = session.diff
        let content = DiffTableContent(diff: diff, items: DiffRows.build(diff, mode: .unified), mode: .unified, wraps: false,
                                       typography: WoolooTypography(), palette: DiffPalette(theme: theme))
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        let window = NSWindow(contentRect: table.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = table
        self.window = window
        self.table = table
        table.bind(session.controller)
        table.apply(content)
        table.layoutSubtreeIfNeeded()
        table.waitForPass()
        session.tableHasKeyboard = true
        return session
    }

    private func changedLine(_ session: ReviewSession) throws -> DiffLineID {
        let hunk = try XCTUnwrap(session.diff.files.first?.hunks.first)
        let ordinal = try XCTUnwrap(hunk.lines.indices.first { hunk.lines[$0].kind == .added })
        return .hunkLine(hunk.id, ordinal: ordinal)
    }

    func testAddNoteIsAvailableWithALineSelectionAndNotWithoutOne() async throws {
        let session = try await session()
        session.keyedCommandsMayHaveChanged()
        XCTAssertFalse(session.isKeyedCommandAvailable(.addNote), "nothing selected")
        session.controller.select(try changedLine(session))
        XCTAssertTrue(session.isKeyedCommandAvailable(.addNote))
        session.tableHasKeyboard = false
        session.keyedCommandsMayHaveChanged()
        XCTAssertFalse(session.isKeyedCommandAvailable(.addNote), "the key is the table's only while it has the keyboard")
        session.close()
    }

    func testTheKeyOpensTheComposerOnTheSelectedLines() async throws {
        let session = try await session()
        session.controller.select(try changedLine(session))
        XCTAssertNil(session.composer)
        session.performKeyed(.addNote)
        let draft = try XCTUnwrap(session.composer)
        XCTAssertEqual(draft.note.path, "a.txt")
        session.close()
    }

    func testAddNoteIsRefusedWhileWhitespaceIsIgnored() async throws {
        let session = try await session()
        session.controller.select(try changedLine(session))
        XCTAssertTrue(session.canAddNote(for: session.selectedNoteTarget).isAvailable)
        session.toggleIgnoreWhitespace()
        await waitUntil("the patch is read again") { !session.diff.files.isEmpty && session.diff.files.allSatisfy { !$0.hunks.isEmpty } }
        let refused = session.canAddNote(for: .lines([try changedLine(session)]))
        XCTAssertFalse(refused.isAvailable)
        XCTAssertNotNil(DiffOptions(ignoresWhitespace: true).hunkActionsNote, "the reason is the whitespace one")
        session.beginNote(for: .lines([try changedLine(session)]))
        XCTAssertNil(session.composer, "the composer does not open")
        session.close()
    }

    func testAddNoteIsRefusedForLinesRevealedFromAGap() async throws {
        let session = try await session()
        let file = try XCTUnwrap(session.diff.files.first)
        let revealed = DiffLineID.revealed(file.key, old: 2, new: 2)
        XCTAssertFalse(session.canAddNote(for: .lines([revealed])).isAvailable)
        XCTAssertFalse(session.canAddNote(for: .lines([try changedLine(session), revealed])).isAvailable, "a mix is refused too")
        session.beginNote(for: .lines([revealed]))
        XCTAssertNil(session.composer)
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

    // MARK: #435: Collapse Context with nothing selected

    func testCollapseContextWithNothingSelectedFoldsEveryReveal() {
        let controller = DiffTableController()
        var revealed = true, foldedFile = false
        controller.expansion = DiffExpansionControl(canExpandAfter: { _ in false }, expandAfter: { _ in false },
                                                    canCollapse: { _ in true }, collapse: { _ in foldedFile = true; return true },
                                                    canCollapseAll: { revealed }, collapseAll: { revealed = false; return true })
        XCTAssertNil(controller.selection.head, "no table, no selection")
        XCTAssertTrue(controller.canCollapseContext, "context revealed with the mouse can be folded")
        XCTAssertTrue(controller.collapseContext())
        XCTAssertFalse(revealed)
        XCTAssertFalse(foldedFile, "with no selection it is every reveal, not one file's")
        XCTAssertFalse(controller.canCollapseContext, "nothing left to fold")
    }
}
