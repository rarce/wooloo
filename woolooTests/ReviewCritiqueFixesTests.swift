import AppKit
import XCTest
@testable import wooloo

/// The fixes of the final critique (#416): hunk titles in the table, the Review menu's commands, Branch with no base
/// and the visible result of an action.
@MainActor
final class ReviewCritiqueFixesTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var directory: URL!
    private var windows: [NSWindow] = []
    private var hosts: [(host: DiffTableHost, coordinator: DiffTableHost.Coordinator, table: DiffTableView)] = []

    private static func lines(_ changes: [Int: String] = [:]) -> String {
        (1...20).map { changes[$0] ?? "l\($0)" }.joined(separator: "\n") + "\n"
    }

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": Self.lines(), "b.txt": Self.lines()])
        // Two hunks in a.txt (lines 2 and 18), one in b.txt.
        try sandbox.write(["a.txt": Self.lines([2: "TWO", 18: "EIGHTEEN"]), "b.txt": Self.lines([10: "TEN"])], in: "repo")
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-critique-\(UUID().uuidString)")
    }

    override func tearDown() {
        for window in windows { window.close() }
        try? FileManager.default.removeItem(at: directory)
        sandbox.tearDown()
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    private func makeSession(_ location: WorkspaceFileLocation? = nil) -> ReviewSession {
        let session = ReviewSession(location: location ?? repo,
                                    viewedFile: ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")),
                                    notesFile: ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json")))
        session.isVoiceOverEnabled = { false }
        return session
    }

    /// A session with both patches read, shown by a hosted table (so the controller's folding and copying work).
    private func shownSession(copied: @escaping (String) -> Void = { _ in }) async throws -> ReviewSession {
        let session = makeSession()
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.files.count == 2 }
        session.updateVisible(["a.txt", "b.txt"])
        await waitUntil("patches") { session.diff.files.count == 2 && session.diff.files.allSatisfy { !$0.hunks.isEmpty } }
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        var host = DiffTableHost(identity: 1, diff: session.diff, mode: .unified, wraps: false, inputs: DiffRowInputs(),
                                 controller: session.controller)
        host.onCollapsedFiles = { [weak session] in session?.setCollapsed($0) }
        host.effects = DiffTableEffects(copyToPasteboard: copied)
        let coordinator = host.makeCoordinator()
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: table.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = table
        windows.append(window)
        host.wire(table, to: coordinator)
        host.update(table, coordinator: coordinator, theme: theme, typography: WoolooTypography())
        table.layoutSubtreeIfNeeded()
        table.waitForPass()
        hosts.append((host, coordinator, table))
        return session
    }

    /// A subscript past the end of the hunks traps and takes the test process down, so the index is checked.
    private func hunkOfA(_ session: ReviewSession, _ index: Int = 0) throws -> DiffHunk {
        let hunks = try XCTUnwrap(session.diff.files.first { $0.path == "a.txt" }).hunks
        return try XCTUnwrap(hunks.indices.contains(index) ? hunks[index] : nil, "a.txt has \(hunks.count) hunks")
    }

    // MARK: F7 and N13: hunk headers

    func testTheTableShowsTheReadableTitleAndGitsLineAsTheTooltip() async throws {
        let session = try await shownSession()
        let table = try XCTUnwrap(hosts.last?.table)
        let hunk = try hunkOfA(session)
        let row = try XCTUnwrap(table.items.indices.first { table.items[$0].id.kind == .hunkHeader && table.items[$0].id.hunk == hunk.id })
        let view = try XCTUnwrap(table.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? DiffHunkHeaderView)
        XCTAssertEqual(view.title, "Lines 1–5")
        XCTAssertEqual(view.toolTip, hunk.header)
        XCTAssertTrue(view.toolTip?.hasPrefix("@@ ") == true)
        session.close()
    }

    func testTheTooltipOfAHunkInTheIndexToo() {
        let raw = "@@ -1,5 +1,5 @@ f"
        XCTAssertEqual(DiffHunkHeaderTooltip.text(raw: raw, staged: .none), raw)
        XCTAssertEqual(DiffHunkHeaderTooltip.text(raw: raw, staged: .partial), raw + "\nPartly staged")
        XCTAssertEqual(DiffHunkHeaderTooltip.text(raw: raw, staged: .full), raw + "\nAlso staged")
    }

    // MARK: N14 and N6: the commands

    func testCommitIsNotACommandAndWrapLinesHasItsShortName() {
        XCTAssertNil(ReviewCommand(action: "review_commit"))
        XCTAssertFalse(ReviewCommand.allCases.map(\.title).contains("Commit…"))
        XCTAssertEqual(ReviewCommand.toggleWrap.title, "Wrap Lines")
        XCTAssertFalse(ReviewCommand.allCases.map(\.title).contains("Wrap Lines in Review"))
    }

    func testThePaletteIgnoresARecentCommandThatIsNoMoreAndStillListsTheRest() throws {
        let suite = "palette-recent-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CommandPaletteModel(defaults: defaults)
        model.record("review_commit")
        model.record("review_refresh")
        model.present(WoolooCommandItem.all, bindings: [:])
        XCTAssertFalse(model.results.contains { $0.item.action == "review_commit" })
        XCTAssertEqual(model.results.first?.item.action, "review_refresh", "the recent one that exists still comes first")
        XCTAssertTrue(model.results.first?.isRecent == true)
    }

    func testExpandAllAndCollapseAllFoldEveryFileAndSayWhenTheyHaveNothingToDo() async throws {
        let session = try await shownSession()
        let table = try XCTUnwrap(hosts.last?.table)
        XCTAssertEqual(session.availability(of: .expandAllFiles), false, "nothing is folded")
        XCTAssertEqual(session.availability(of: .collapseAllFiles), true)
        XCTAssertTrue(session.run(.collapseAllFiles))
        XCTAssertEqual(session.collapsed, Set(session.diff.files.map(\.key)))
        XCTAssertTrue(table.items.allSatisfy { $0.id.kind == .fileHeader }, "every file shows its header alone")
        XCTAssertEqual(session.availability(of: .collapseAllFiles), false)
        XCTAssertEqual(session.availability(of: .expandAllFiles), true)
        XCTAssertTrue(session.run(.expandAllFiles))
        XCTAssertTrue(session.collapsed.isEmpty)
        XCTAssertTrue(table.items.contains { $0.id.kind == .hunkHeader })
        XCTAssertEqual(session.availability(of: .expandAllFiles), false)
        session.close()
    }

    func testOneFoldedFileKeepsBothFoldingCommandsAvailable() async throws {
        let session = try await shownSession()
        let a = try XCTUnwrap(session.diff.files.first { $0.path == "a.txt" }).key
        hosts.last?.coordinator.toggle(a)
        XCTAssertEqual(session.collapsed, [a])
        XCTAssertEqual(session.availability(of: .expandAllFiles), true)
        XCTAssertEqual(session.availability(of: .collapseAllFiles), true)
        session.close()
    }

    func testTheCopyCommandsApplyToTheSelectionAndPutWhatCommandCPutsOnThePasteboard() async throws {
        var copied: [String] = []
        let session = try await shownSession { copied.append($0) }
        let copies: [(ReviewCommand, DiffCopyKind)] = [(.copyLines, .lines), (.copyOldSide, .oldSide), (.copyNewSide, .newSide), (.copyPatch, .patch)]
        for (command, _) in copies { XCTAssertEqual(session.availability(of: command), false, "\(command): nothing selected") }
        XCTAssertTrue(session.controller.select(hunk: try hunkOfA(session).id, origin: .person))
        for (command, kind) in copies {
            XCTAssertEqual(session.availability(of: command), true, "\(command)")
            XCTAssertEqual(session.availability(of: command), session.controller.availability(of: kind).isAvailable)
        }
        for (command, kind) in copies {
            copied.removeAll()
            session.controller.copy(kind)
            let expected = copied
            copied.removeAll()
            XCTAssertTrue(session.run(command))
            XCTAssertEqual(copied, expected, "\(command) copies what ⌘C and the context menu copy")
            XCTAssertEqual(copied.count, 1)
        }
        XCTAssertEqual(copied.first.map { $0.contains("@@") }, true, "the patch is a patch")
        session.close()
    }

    func testTheCommandsOfTheSessionAreNotTheViewsAndOthersAreLeftToIt() {
        let session = makeSession()
        XCTAssertNil(session.availability(of: .refresh))
        XCTAssertFalse(session.run(.refresh))
    }

    // MARK: N11: Branch with no base

    func testBranchWithNoBaseIsDisabledWithItsReasonAndNeverEndsInTheErrorScreen() async throws {
        try sandbox.sh("git branch -m trunk", in: "repo")
        let session = makeSession()
        session.open()
        await waitUntil("listing and base") { !session.isLoading && session.state.files.count == 2 && session.branchBase != nil }
        XCTAssertEqual(session.branchNote, ReviewBranchBase.noBase)
        XCTAssertEqual(session.availability(of: .scopeBranch), false, "the menu command and the palette entry")
        session.select(.branch)
        XCTAssertEqual(session.scope, .unstaged, "nothing changed")
        XCTAssertEqual(session.actionMessage, ReviewBranchBase.noBase, "the strip says why")
        XCTAssertNil(session.error)
        XCTAssertTrue(session.run(.scopeBranch))
        XCTAssertEqual(session.scope, .unstaged)
        XCTAssertNil(session.error)
        session.close()
    }

    func testBranchIsAvailableWhenABaseExists() async throws {
        let session = makeSession()
        session.open()
        await waitUntil("listing and base") { !session.isLoading && session.state.files.count == 2 && session.branchBase != nil }
        XCTAssertNil(session.branchNote)
        XCTAssertEqual(session.availability(of: .scopeBranch), true)
        session.close()
    }

    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private(set) var isWaiting = false
        func wait() async {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                isWaiting = true
            }
        }
        func open() { continuation?.resume(); continuation = nil }
    }

    func testTheListIsShownBeforeTheBaseIsLookedAtAndTheBaseFollows() async throws {
        let gate = Gate()
        let session = makeSession()
        session.branchBaseResolver = {
            await gate.wait()
            return .base("main")
        }
        session.open()
        await waitUntil("the lookup started") { gate.isWaiting }
        XCTAssertFalse(session.isLoading, "the read has been applied")
        XCTAssertEqual(session.state.files.count, 2)
        XCTAssertNil(session.error)
        XCTAssertNil(session.branchBase, "the base has not answered yet")
        gate.open()
        await waitUntil("the base arrived") { session.branchBase == .base("main") }
        session.close()
    }

    func testABaseThatDisappearsWhileBranchIsShownReturnsToUnstagedWithTheReason() async throws {
        try sandbox.sh("git checkout -q -b feature && git commit -q -am feature", in: "repo")
        let session = makeSession()
        session.open()
        await waitUntil("opened on Branch") { !session.isLoading && session.scope == .branch && session.state.files.count == 2 }
        XCTAssertNil(session.branchNote)
        try sandbox.sh("git branch -m main old", in: "repo")
        session.refresh(manual: true)
        await waitUntil("back on Unstaged") { session.scope == .unstaged && session.branchNote != nil }
        XCTAssertEqual(session.actionMessage, ReviewBranchBase.noBase)
        XCTAssertNil(session.error, "not the full-screen error")
        session.close()
    }

    // MARK: N3: the result of an action

    private final class Said { var lines: [String] = [] }

    /// Discards a.txt's first hunk and waits for the write and the read after it.
    private func discardFirstHunk(_ session: ReviewSession) async throws {
        let hunk = try hunkOfA(session)
        session.perform(.discard, on: .hunk(hunk.id))
        await waitUntil("the discard ran") { !session.isActing && session.resultMessage != nil }
    }

    func testADiscardLeavesItsAnnouncementInTheStripWithUndoAndVoiceOverHearsItOnce() async throws {
        let said = Said()
        let session = try await shownSession()
        session.announcer = { said.lines.append($0) }
        try await discardFirstHunk(session)
        let result = try XCTUnwrap(session.resultMessage)
        XCTAssertEqual(result.text, "Discarded hunk 1 of 2 in a.txt; ⌘Z to undo")
        XCTAssertTrue(result.canUndo)
        XCTAssertEqual(said.lines, [result.text], "VoiceOver is told the same text, once")
        XCTAssertNil(session.actionMessage)
        XCTAssertTrue(session.canUndoFromStrip)
        session.close()
    }

    func testUndoFromTheStripBringsTheHunkBackWhileAnotherFieldHasTheKeyboard() async throws {
        let session = try await shownSession()
        let table = try XCTUnwrap(hosts.last?.table)
        let window = try XCTUnwrap(table.window)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        table.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field), "the find bar has the keyboard, not the table")
        try await discardFirstHunk(session)
        XCTAssertEqual(try String(contentsOfFile: repo.root + "/a.txt", encoding: .utf8), Self.lines([18: "EIGHTEEN"]))
        session.undoLastResult()
        await waitUntil("undone") { !session.isActing && session.resultMessage?.text == "Undid discard hunk" }
        XCTAssertEqual(try String(contentsOfFile: repo.root + "/a.txt", encoding: .utf8), Self.lines([2: "TWO", 18: "EIGHTEEN"]))
        XCTAssertFalse(session.resultMessage?.canUndo ?? true, "an undo's message has no button")
        session.close()
    }

    func testUndoFromTheStripIsRefusedWhenTheFileChangedAndSaysWhy() async throws {
        let session = try await shownSession()
        try await discardFirstHunk(session)
        let edited = Self.lines([18: "EIGHTEEN", 10: "ELSEWHERE"])
        try sandbox.write(["a.txt": edited], in: "repo")
        session.undoLastResult()
        await waitUntil("refused") { !session.isActing && session.actionMessage != nil }
        XCTAssertTrue(session.actionMessage?.hasPrefix("Not ") == true, session.actionMessage ?? "nil")
        XCTAssertNil(session.resultMessage, "the refusal replaced the result")
        XCTAssertEqual(try String(contentsOfFile: repo.root + "/a.txt", encoding: .utf8), edited, "nothing written")
        session.close()
    }

    func testOnlyTheNewestMessageIsShownAndEachReplacesTheOther() {
        let session = makeSession()
        session.resultLifetime = .seconds(60)
        session.showResult("first", canUndo: true)
        session.showResult("second", canUndo: true)
        XCTAssertEqual(session.resultMessage?.text, "second")
        session.actionMessage = "Refused"
        XCTAssertNil(session.resultMessage, "a refusal replaces a result")
        session.showResult("third", canUndo: false)
        XCTAssertNil(session.actionMessage, "a result replaces a refusal")
        XCTAssertEqual(session.resultMessage?.text, "third")
        session.showResult("", canUndo: true)
        XCTAssertEqual(session.resultMessage?.text, "third", "an empty text shows nothing")
    }

    func testAResultExpiresAndAnOldTimerDoesNotTakeTheNewerOneAway() async {
        let session = makeSession()
        session.resultLifetime = .milliseconds(150)
        session.showResult("old", canUndo: true)
        try? await Task.sleep(for: .milliseconds(80))
        session.showResult("new", canUndo: true)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(session.resultMessage?.text, "new", "old's timer fired and did nothing")
        await waitUntil("new expired") { session.resultMessage == nil }
    }

    func testAResultDoesNotExpireUnderThePointerOrTheKeyboardAndGoesAfterAGraceOnceTheyLeave() async {
        let session = makeSession()
        session.resultLifetime = .milliseconds(60)
        session.resultGrace = .milliseconds(150)
        session.isStripHeld = true
        session.showResult("held", canUndo: true)
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(session.resultMessage?.text, "held")
        session.isStripHeld = false
        XCTAssertEqual(session.resultMessage?.text, "held", "its time had passed, but a grace follows the release")
        await waitUntil("gone after the grace") { session.resultMessage == nil }
    }

    func testTheGraceIsEndedByANewerResultAndByHoldingTheStripAgain() async {
        let session = makeSession()
        session.resultLifetime = .milliseconds(40)
        session.resultGrace = .milliseconds(150)
        session.isStripHeld = true
        session.showResult("first", canUndo: true)
        try? await Task.sleep(for: .milliseconds(120))
        session.isStripHeld = false
        session.resultLifetime = .seconds(60)
        session.showResult("second", canUndo: true)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(session.resultMessage?.text, "second", "the first one's grace did not end the newer result")
        session.resultLifetime = .milliseconds(40)
        session.isStripHeld = true
        session.showResult("third", canUndo: true)
        try? await Task.sleep(for: .milliseconds(120))
        session.isStripHeld = false
        try? await Task.sleep(for: .milliseconds(50))
        session.isStripHeld = true
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(session.resultMessage?.text, "third", "held again inside the grace: it stays")
    }

    func testAResultStaysWhileVoiceOverRunsUntilTheNextMessage() async {
        let session = makeSession()
        session.resultLifetime = .milliseconds(60)
        session.isVoiceOverEnabled = { true }
        session.showResult("spoken", canUndo: true)
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(session.resultMessage?.text, "spoken")
        session.isStripHeld = true
        session.isStripHeld = false
        XCTAssertEqual(session.resultMessage?.text, "spoken", "letting go does not end it either")
        session.actionMessage = "Next"
        XCTAssertNil(session.resultMessage)
    }

    func testAnActionAndAnUndoStepClearTheEarlierResult() async throws {
        let session = try await shownSession()
        session.resultLifetime = .seconds(60)
        try await discardFirstHunk(session)
        let first = try XCTUnwrap(session.resultMessage)
        // The result shows before the read that follows the write has put a.txt's patch back: wait for the hunk left.
        await waitUntil("a.txt's remaining hunk is read") {
            !session.isActing && session.diff.files.first { $0.path == "a.txt" }?.hunks.count == 1
        }
        let hunk = try hunkOfA(session)
        session.perform(.discard, on: .hunk(hunk.id))
        XCTAssertNil(session.resultMessage, "the new action starts: the earlier Undo names an action that is no longer the last")
        await waitUntil("second discard") { !session.isActing && session.resultMessage != nil }
        XCTAssertNotEqual(session.resultMessage?.id, first.id)
        session.close()
    }

    // MARK: #417 N16, #435: refusals expire, one grace at a time, Undo from the file list

    func testARefusalExpiresAfterItsOwnLifetimeAndStaysWhileHeld() async {
        let session = makeSession()
        session.refusalLifetime = .milliseconds(80)
        session.resultGrace = .milliseconds(100)
        session.actionMessage = "Refused"
        await waitUntil("the refusal expired") { session.actionMessage == nil }
        session.isStripHeld = true
        session.actionMessage = "Held"
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(session.actionMessage, "Held", "a refusal under the pointer stays")
        session.isStripHeld = false
        XCTAssertEqual(session.actionMessage, "Held", "a grace follows the release")
        await waitUntil("gone after the grace") { session.actionMessage == nil }
    }

    func testANewerRefusalIsNotEndedByAnEarlierOnesTimer() async {
        let session = makeSession()
        session.refusalLifetime = .milliseconds(150)
        session.actionMessage = "First"
        try? await Task.sleep(for: .milliseconds(100))
        session.actionMessage = "Second"
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(session.actionMessage, "Second", "the first one's timer did nothing")
        await waitUntil("second expired") { session.actionMessage == nil }
    }

    func testLettingGoTwiceDoesNotLetTheFirstGraceCutTheSecondShort() async {
        let session = makeSession()
        session.resultLifetime = .milliseconds(30)
        session.resultGrace = .milliseconds(200)
        session.isStripHeld = true
        session.showResult("held", canUndo: true)
        try? await Task.sleep(for: .milliseconds(100))
        session.isStripHeld = false          // grace A starts
        try? await Task.sleep(for: .milliseconds(120))
        session.isStripHeld = true
        session.isStripHeld = false          // grace B starts; A would end at 200 ms, 80 ms into B
        try? await Task.sleep(for: .milliseconds(130))
        XCTAssertEqual(session.resultMessage?.text, "held", "only the newest grace ends it")
        await waitUntil("gone after the second grace") { session.resultMessage == nil }
    }

    func testTheFileListsResponderAnswersUndoOnlyWhileTheReviewIsFocused() {
        let manager = UndoManager()
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: self) { _ in }
        manager.setActionName("Stage Hunk")
        manager.endUndoGrouping()
        let responder = ReviewListUndoResponder()
        responder.manager = manager
        let item = NSMenuItem(title: "Undo", action: #selector(ReviewListUndoResponder.undo(_:)), keyEquivalent: "z")
        XCTAssertFalse(responder.responds(to: #selector(ReviewListUndoResponder.undo(_:))), "not focused: Undo goes on")
        responder.isFocused = true
        XCTAssertTrue(responder.responds(to: #selector(ReviewListUndoResponder.undo(_:))))
        XCTAssertTrue(responder.validateMenuItem(item))
        XCTAssertEqual(item.title, "Undo Stage Hunk")
        let view = NSView(), after = NSResponder()
        view.nextResponder = after
        responder.install(after: view)
        responder.install(after: view)
        XCTAssertTrue(view.nextResponder === responder)
        XCTAssertTrue(responder.nextResponder === after, "installed once, the chain goes on as before")
    }

    // MARK: #417 N12: one viewed mark, a control in the file header

    func testTheFileHeaderShowsTheViewedMarkAsAControlOnlyWhereThereIsViewedState() throws {
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let file = try XCTUnwrap(ParsedDiff("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-x\n+y\n").files.first)
        let header = DiffFileHeaderView(frame: NSRect(x: 0, y: 0, width: 600, height: 28))
        func button() -> NSButton? {
            header.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.action == NSSelectorFromString("toggleViewed") }
        }
        var toggled = 0
        var decoration = DiffFileDecoration()
        decoration.canMarkViewed = true
        header.configure(file: file, path: "a.txt", showsStatus: false, collapsed: false, typography: WoolooTypography(),
                         palette: DiffPalette(theme: theme), decoration: decoration)
        header.layoutSubtreeIfNeeded()
        XCTAssertNil(button(), "a host without viewed state (a file diff tab) shows no mark")
        header.onToggleViewed = { toggled += 1 }
        header.layoutSubtreeIfNeeded()
        let mark = try XCTUnwrap(button())
        XCTAssertEqual(mark.toolTip, "Mark as viewed")
        mark.performClick(nil)
        XCTAssertEqual(toggled, 1)
        decoration.viewed = true
        header.configure(file: file, path: "a.txt", showsStatus: false, collapsed: false, typography: WoolooTypography(),
                         palette: DiffPalette(theme: theme), decoration: decoration)
        header.layoutSubtreeIfNeeded()
        XCTAssertEqual(button()?.toolTip, "Viewed. Mark as not viewed")
        decoration.canMarkViewed = false
        header.configure(file: file, path: "a.txt", showsStatus: false, collapsed: false, typography: WoolooTypography(),
                         palette: DiffPalette(theme: theme), decoration: decoration)
        header.layoutSubtreeIfNeeded()
        XCTAssertNil(button(), "a file with no key cannot be marked")
    }

    // MARK: #417 F8 and N2

    func testTheSeparatorsStepsAndTheHeadersFoldCallBack() throws {
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let palette = DiffPalette(theme: theme)
        let gap = DiffGapView(frame: NSRect(x: 0, y: 0, width: 600, height: 24))
        var steps: [DiffExpansion.Direction] = []
        gap.onStep = { steps.append($0) }
        gap.configure(count: 50, directions: [.up, .down], typography: WoolooTypography(), palette: palette)
        gap.layoutSubtreeIfNeeded()
        let buttons = gap.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden && $0.title.contains("20") }
        XCTAssertEqual(buttons.map(\.title), ["↑ 20", "↓ 20"])
        buttons.forEach { $0.performClick(nil) }
        XCTAssertEqual(steps, [.up, .down])
        gap.configure(count: 50, directions: [.up], typography: WoolooTypography(), palette: palette)
        XCTAssertEqual(gap.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden && $0.title.contains("20") }.map(\.title), ["↑ 20"])

        let file = try XCTUnwrap(ParsedDiff("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-x\n+y\n").files.first)
        let header = DiffFileHeaderView(frame: NSRect(x: 0, y: 0, width: 600, height: 28))
        var folded = 0
        header.onFoldContext = { folded += 1 }
        func fold() -> NSButton? { header.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.title == "Fold" } }
        header.configure(file: file, path: "a.txt", showsStatus: false, collapsed: false, typography: WoolooTypography(), palette: palette)
        header.layoutSubtreeIfNeeded()
        XCTAssertNil(fold(), "nothing revealed, nothing to fold")
        var decoration = DiffFileDecoration()
        decoration.contextRevealed = true
        header.configure(file: file, path: "a.txt", showsStatus: false, collapsed: false, typography: WoolooTypography(), palette: palette,
                         decoration: decoration)
        header.layoutSubtreeIfNeeded()
        try XCTUnwrap(fold()).performClick(nil)
        XCTAssertEqual(folded, 1)
    }

    func testTheLinkToTheReviewGoesToTheSelectedChangesFirstNewLine() {
        let diff = ParsedDiff("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -3 +3 @@\n-x\n+y\n@@ -40,2 +41,2 @@\n-p\n+q\n r\n")
        XCTAssertNil(WorkspaceDiffView.reviewLine(of: nil, in: diff), "nothing selected: the file's top")
        XCTAssertEqual(WorkspaceDiffView.reviewLine(of: diff.files[0].hunks[1].id, in: diff), 41)
    }
}
