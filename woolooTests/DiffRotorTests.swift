import AppKit
import XCTest
@testable import wooloo

/// VoiceOver on the diff table (issue #396): the three rotors and what landing on an item does, the custom actions of the
/// header rows, and when the table tells VoiceOver where the cursor is. Run on a Mac (CI); the pure rules are in
/// `DiffAccessibilityTests`.
@MainActor
final class DiffRotorTests: XCTestCase {
    private var windows: [NSWindow] = []
    /// Landings the table queued for the end of its run-loop turn: the tests run them when they say so, so none depends on
    /// how fast a loaded machine gets to the main queue. One test uses the real scheduler.
    private var queued: [() -> Void] = []

    private func landQueued() {
        let work = queued
        queued = []
        work.forEach { $0() }
    }

    override func tearDown() {
        MainActor.assumeIsolated {
            windows.forEach { $0.close() }
            windows = []
        }
        super.tearDown()
    }

    private let patch = """
    diff --git a/a.txt b/a.txt
    --- a/a.txt
    +++ b/a.txt
    @@ -1,2 +1,2 @@
    -one
    +ONE
     two
    @@ -9,3 +9,3 @@
     nine
    -ten
    +TEN
     eleven
    diff --git a/b.txt b/b.txt
    --- a/b.txt
    +++ b/b.txt
    @@ -1,2 +1,3 @@
     keep
    +added
     tail
    diff --git a/c.txt b/c.txt
    --- a/c.txt
    +++ b/c.txt
    @@ -1 +1 @@
    -x
    +y

    """

    /// Every action available and a record of what the table asked to perform.
    private struct AllowAll: DiffActions {
        func availability(of action: DiffAction, for target: DiffTarget) -> DiffActionAvailability {
            action == .discard ? .unavailable(reason: nil) : .available
        }
        func perform(_ action: DiffAction, on target: DiffTarget) async throws {}
    }

    private func makeTable(collapsed: Set<DiffFileKey> = [], mode: DiffDisplayMode = .unified, text: String? = nil, realScheduler: Bool = false,
                           _ setup: (DiffTableView) -> Void = { _ in }) throws -> (DiffTableView, ParsedDiff) {
        let diff = ParsedDiff(text ?? patch)
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        var inputs = DiffRowInputs()
        inputs.collapsedFiles = collapsed
        let content = DiffTableContent(diff: diff, items: DiffRows.build(diff, mode: mode, inputs: inputs), mode: mode, wraps: false,
                                       typography: WoolooTypography(), palette: DiffPalette(theme: theme), collapsedFiles: collapsed)
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        let window = NSWindow(contentRect: table.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = table
        windows.append(window)
        table.actions = AllowAll()
        if !realScheduler { table.rotorScheduler = { [unowned self] work in self.queued.append(work) } }
        setup(table)
        table.apply(content)
        table.layoutSubtreeIfNeeded()
        table.waitForPass()
        return (table, diff)
    }

    private func search(_ table: DiffTableView, _ kind: DiffAccessibilityModel.RotorKind, from current: NSAccessibilityElementProtocol? = nil,
                        forward: Bool = true, filter: String = "") -> NSAccessibilityCustomRotor.ItemResult? {
        let parameters = NSAccessibilityCustomRotor.SearchParameters()
        parameters.searchDirection = forward ? .next : .previous
        parameters.filterString = filter
        if let current { parameters.currentItem = NSAccessibilityCustomRotor.ItemResult(targetElement: current) }
        let delegate = table.rotorSearches[DiffAccessibilityModel.RotorKind.allCases.firstIndex(of: kind)!]
        let result = table.rotorResult(for: delegate, parameters)
        // A search lands at the end of its run-loop turn: here, when the test says so.
        landQueued()
        return result
    }

    func testTheTableHasTheThreeRotorsByName() throws {
        let (table, _) = try makeTable()
        XCTAssertEqual(table.table.accessibilityCustomRotors().map(\.label), ["Files", "Changes", "Changed Lines"])
    }

    func testTheChangesRotorStepsThroughHunksAndNamesTheirFile() throws {
        let (table, diff) = try makeTable()
        var origins: [DiffSelectionOrigin] = []
        let controller = DiffTableController()
        table.bind(controller)
        controller.onSelectionChanged = { origins.append($0) }
        let first = try XCTUnwrap(search(table, .changes))
        XCTAssertEqual(first.customLabel, "a.txt, hunk 1 of 2, old lines 1 to 2, new lines 1 to 2, 1 added, 1 removed")
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[0].id)
        let second = try XCTUnwrap(search(table, .changes, from: first.targetElement))
        XCTAssertTrue(try XCTUnwrap(second.customLabel).hasPrefix("a.txt, hunk 2 of 2"))
        let third = try XCTUnwrap(search(table, .changes, from: second.targetElement))
        XCTAssertTrue(try XCTUnwrap(third.customLabel).hasPrefix("b.txt, hunk 1 of 1"))
        XCTAssertEqual(controller.selectedHunk, diff.files[1].hunks[0].id, "a rotor move selects its target")
        XCTAssertEqual(origins, [.assistive, .assistive, .assistive])
        let back = try XCTUnwrap(search(table, .changes, from: third.targetElement, forward: false))
        XCTAssertTrue(try XCTUnwrap(back.customLabel).hasPrefix("a.txt, hunk 2 of 2"))
    }

    /// The one test on the real scheduler: a landing is a block on the main queue and does arrive.
    func testTheRealSchedulerLandsOnTheMainQueue() throws {
        let (table, diff) = try makeTable(realScheduler: true)
        let controller = DiffTableController()
        table.bind(controller)
        let landed = expectation(description: "the landing ran")
        controller.onSelectionChanged = { _ in landed.fulfill() }
        XCTAssertNotNil(search(table, .changes))
        XCTAssertNil(controller.selectedHunk, "nothing lands before the turn ends")
        wait(for: [landed], timeout: 10)
        XCTAssertEqual(controller.selectedHunk, diff.files[0].hunks[0].id)
    }

    func testTheEndOfARotorIsNil() throws {
        let (table, _) = try makeTable()
        var last: NSAccessibilityCustomRotor.ItemResult?
        var guardCount = 0
        while let next = search(table, .changes, from: last?.targetElement), guardCount < 10 {
            last = next
            guardCount += 1
        }
        XCTAssertEqual(guardCount, 4, "a.txt's two hunks, b.txt's and c.txt's")
    }

    /// A rotor move is VoiceOver's own: it neither posts a focus notification nor drops the "and Next" being waited for.
    func testARotorMovePostsNothingAndDropsNothing() throws {
        var posted: [Any] = []
        var dropped = false
        let (table, _) = try makeTable { table in
            table.isVoiceOverEnabled = { true }
            table.accessibilityPoster = { posted.append($0) }
        }
        let controller = DiffTableController()
        table.bind(controller)
        controller.onSelectionChanged = { dropped = dropped || $0.dropsPendingNext }
        _ = search(table, .changes)
        _ = search(table, .changedLines)
        _ = search(table, .files)
        XCTAssertTrue(posted.isEmpty)
        XCTAssertFalse(dropped)
    }

    func testAChangedLineResultSelectsThatLine() throws {
        let (table, diff) = try makeTable()
        let controller = DiffTableController()
        table.bind(controller)
        let first = try XCTUnwrap(search(table, .changedLines))
        XCTAssertEqual(first.customLabel, "a.txt, line 1 removed: one")
        XCTAssertEqual(controller.selectedLines.count, 1)
        XCTAssertEqual(controller.selectedLines.first.flatMap { diff.line($0)?.text }, "one")
        let second = try XCTUnwrap(search(table, .changedLines, from: first.targetElement))
        XCTAssertEqual(second.customLabel, "a.txt, line 1 added: ONE")
    }

    func testTheFilterNarrowsTheRotorByLabel() throws {
        let (table, _) = try makeTable()
        // The filter ignores case, so "TEN" would also match the removed "ten": filter on what only one row says.
        let result = try XCTUnwrap(search(table, .changedLines, filter: "10 added"))
        XCTAssertEqual(result.customLabel, "a.txt, line 10 added: TEN")
        XCTAssertNil(search(table, .changedLines, filter: "nothing like this"))
    }

    func testTheFilesRotorLandsOnAFileHeaderAndSelectsItsFirstChange() throws {
        let (table, diff) = try makeTable()
        let controller = DiffTableController()
        table.bind(controller)
        let first = try XCTUnwrap(search(table, .files))
        XCTAssertEqual(first.customLabel, "File a.txt, expanded, modified, 2 added, 2 removed")
        let second = try XCTUnwrap(search(table, .files, from: first.targetElement))
        XCTAssertTrue(try XCTUnwrap(second.customLabel).hasPrefix("File b.txt"))
        XCTAssertEqual(controller.selectedHunk, diff.files[1].hunks[0].id)
    }

    // MARK: Stand-ins

    func testACollapsedFileIsAStandInAndLandingOnItDoesNotExpandIt() throws {
        let probe = ParsedDiff(patch)
        let collapsedKey = probe.files[1].key
        var expanded: [DiffFileKey] = []
        let (table, diff) = try makeTable(collapsed: [collapsedKey]) { $0.onToggleFile = { expanded.append($0) } }
        let controller = DiffTableController()
        table.bind(controller)
        let second = try XCTUnwrap(search(table, .changes, from: try XCTUnwrap(search(table, .changes)).targetElement))
        let standIn = try XCTUnwrap(search(table, .changes, from: second.targetElement))
        XCTAssertEqual(standIn.customLabel, "b.txt, collapsed, 1 added, 0 removed")
        XCTAssertTrue(controller.selection.isEmpty, "landing on a stand-in clears the selection: no key acts on the hunk before")
        XCTAssertTrue(expanded.isEmpty)
        XCTAssertTrue(table.content?.collapsedFiles.contains(collapsedKey) ?? false)
        let next = try XCTUnwrap(search(table, .changes, from: standIn.targetElement))
        XCTAssertTrue(try XCTUnwrap(next.customLabel).hasPrefix("c.txt, hunk 1 of 1"), "the search goes on past the stand-in")
    }

    func testAFileNotReadYetIsAStandInWithTheListingsCountsAndAsksForItsPatch() throws {
        let key = ParsedDiff(patch).files[1].key
        var asked: [DiffFileKey] = []
        let (table, _) = try makeTable { table in
            table.isNotLoaded = { $0 == key }
            table.fileCounts = { $0 == key ? (3, 1) : nil }
            table.onNeedsPatch = { asked.append($0) }
        }
        var current: NSAccessibilityCustomRotor.ItemResult?
        var labels: [String] = []
        while let next = search(table, .changes, from: current?.targetElement), labels.count < 10 {
            current = next
            labels.append(next.customLabel ?? "")
        }
        XCTAssertTrue(labels.contains("b.txt, changes not loaded yet, 3 added, 1 removed"))
        XCTAssertEqual(asked, [key])
        XCTAssertEqual(labels.last?.hasPrefix("c.txt"), true, "the search goes on past it")
    }

    func testLandingOnANotLoadedStandInClearsTheSelectionAndPostsNothing() throws {
        let key = ParsedDiff(patch).files[1].key
        var posted: [Any] = []
        let (table, diff) = try makeTable { table in
            table.isNotLoaded = { $0 == key }
            table.isVoiceOverEnabled = { true }
            table.accessibilityPoster = { posted.append($0) }
        }
        let controller = DiffTableController()
        table.bind(controller)
        XCTAssertTrue(controller.select(hunk: diff.files[0].hunks[1].id, origin: .person))
        posted.removeAll()
        let current = try rowView(table, kind: .hunkHeader, nth: 1)
        let result = try XCTUnwrap(search(table, .changes, from: current))
        XCTAssertTrue(try XCTUnwrap(result.customLabel).hasPrefix("b.txt, changes not loaded yet"))
        XCTAssertTrue(controller.selection.isEmpty)
        XCTAssertTrue(posted.isEmpty)
    }

    /// A collapsed file whose patch is not read is still collapsed, and nothing asks for the patch of a collapsed file.
    func testACollapsedFileWithNoPatchReadIsCollapsedAndIsNotAskedFor() throws {
        let text = patch.components(separatedBy: "diff --git a/b.txt").first! + "diff --git a/b.txt b/b.txt\n"
        let key = ParsedDiff(text).files[1].key
        var asked: [DiffFileKey] = []
        let (table, _) = try makeTable(collapsed: [key], text: text) { table in
            table.isNotLoaded = { $0 == key }
            table.onNeedsPatch = { asked.append($0) }
        }
        let labels = rotorLabels(table, .changes)
        XCTAssertEqual(labels.last, "b.txt, collapsed")
        _ = search(table, .files, from: try rowView(table, kind: .fileHeader, nth: 0))
        XCTAssertTrue(asked.isEmpty)
    }

    /// VoiceOver's Rotor menu may search once per item to list them: only the last search of a turn lands.
    func testTwoSearchesInOneTurnLandOnlyTheSecondAndAskForOnePatch() throws {
        // b.txt and c.txt are what a review shows before their patches are read: a header and no hunks.
        let text = patch.components(separatedBy: "diff --git a/b.txt").first!
            + "diff --git a/b.txt b/b.txt\ndiff --git a/c.txt b/c.txt\n"
        let probe = ParsedDiff(text)
        XCTAssertEqual(probe.files.count, 3)
        let (b, c) = (probe.files[1].key, probe.files[2].key)
        var asked: [DiffFileKey] = []
        var queued: [() -> Void] = []
        let (table, diff) = try makeTable(text: text) { table in
            table.isNotLoaded = { $0 == b || $0 == c }
            table.onNeedsPatch = { asked.append($0) }
            table.rotorScheduler = { queued.append($0) }
        }
        let controller = DiffTableController()
        table.bind(controller)
        XCTAssertTrue(controller.select(hunk: diff.files[0].hunks[1].id, origin: .person))
        let delegate = table.rotorSearches[1]
        let parameters = NSAccessibilityCustomRotor.SearchParameters()
        parameters.searchDirection = .next
        parameters.currentItem = NSAccessibilityCustomRotor.ItemResult(targetElement: try rowView(table, kind: .hunkHeader, nth: 1))
        let first = try XCTUnwrap(table.rotorResult(for: delegate, parameters))
        parameters.currentItem = first
        let second = try XCTUnwrap(table.rotorResult(for: delegate, parameters))
        XCTAssertEqual(first.customLabel, "b.txt, changes not loaded yet")
        XCTAssertEqual(second.customLabel, "c.txt, changes not loaded yet", "the second search steps on from the first result's element")
        XCTAssertFalse(controller.selection.isEmpty, "nothing has landed yet: the search only returned the element")
        XCTAssertTrue(asked.isEmpty)
        queued.forEach { $0() }
        XCTAssertEqual(asked, [c], "only the second search landed")
        XCTAssertTrue(controller.selection.isEmpty)
    }

    private func rotorLabels(_ table: DiffTableView, _ kind: DiffAccessibilityModel.RotorKind) -> [String] {
        var labels: [String] = []
        var current: NSAccessibilityCustomRotor.ItemResult?
        while let next = search(table, kind, from: current?.targetElement), labels.count < 10 {
            current = next
            labels.append(next.customLabel ?? "")
        }
        return labels
    }

    func testAFileWithNoTextChangesIsNotAStandIn() throws {
        // Not collapsed, and not "not loaded yet": a binary, too large or submodule file looks like this to the table.
        let (table, _) = try makeTable { $0.isNotLoaded = { _ in false } }
        var labels: [String] = []
        var current: NSAccessibilityCustomRotor.ItemResult?
        while let next = search(table, .changes, from: current?.targetElement), labels.count < 10 {
            current = next
            labels.append(next.customLabel ?? "")
        }
        XCTAssertFalse(labels.contains { $0.contains("collapsed") || $0.contains("not loaded") })
    }

    // MARK: Header row actions

    private func rowView(_ table: DiffTableView, kind: DiffRowID.Kind, nth: Int = 0) throws -> DiffTableRowView {
        let row = try XCTUnwrap(table.items.indices.filter { table.items[$0].id.kind == kind }[safe: nth])
        table.layoutSubtreeIfNeeded()
        return try XCTUnwrap(table.table.rowView(atRow: row, makeIfNecessary: true) as? DiffTableRowView)
    }

    func testAHunkHeaderOffersItsAvailableActionsAndPerformingOneCallsOnAction() throws {
        var performed: [(DiffAction, DiffTarget)] = []
        let (table, diff) = try makeTable { $0.onAction = { performed.append(($0, $1)) } }
        let header = try rowView(table, kind: .hunkHeader)
        let actions = try XCTUnwrap(header.accessibilityCustomActions())
        XCTAssertEqual(actions.map(\.name), ["Stage Hunk", "Unstage Hunk", "Add Note"], "Discard is refused by these actions")
        let stage = try XCTUnwrap(actions.first)
        XCTAssertTrue(stage.handler?() ?? false)
        XCTAssertEqual(performed.count, 1)
        XCTAssertEqual(performed.first?.0, .stage)
        XCTAssertEqual(performed.first?.1, .hunk(diff.files[0].hunks[0].id))
    }

    func testAFileHeaderHasNoAddNoteAndAViewedActionOnlyWhereTheHostHasOne() throws {
        let (plain, _) = try makeTable()
        let plainHeader = try rowView(plain, kind: .fileHeader)
        XCTAssertEqual(plainHeader.accessibilityCustomActions()?.map(\.name), ["Stage File", "Unstage File"])
        var toggled: [DiffFileKey] = []
        let (review, diff) = try makeTable { $0.onToggleViewed = { toggled.append($0) } }
        let header = try rowView(review, kind: .fileHeader)
        let actions = try XCTUnwrap(header.accessibilityCustomActions())
        XCTAssertEqual(actions.map(\.name), ["Stage File", "Unstage File", "Mark as viewed"])
        XCTAssertTrue(actions.last?.handler?() ?? false)
        XCTAssertEqual(toggled, [diff.files[0].key])
    }

    func testALineHasNoCustomActions() throws {
        let (table, _) = try makeTable()
        let row = try XCTUnwrap(table.items.indices.first { if case .line = table.items[$0].row { true } else { false } })
        table.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(table.table.rowView(atRow: row, makeIfNecessary: true) as? DiffTableRowView)
        XCTAssertNil(view.accessibilityCustomActions())
    }

    // MARK: Where the cursor goes

    func testAPersonsNextChangePostsOnceWhileVoiceOverRunsAndNothingElseDoes() throws {
        var posted: [Any] = []
        var running = true
        let (table, diff) = try makeTable { table in
            table.isVoiceOverEnabled = { running }
            table.accessibilityPoster = { posted.append($0) }
        }
        let controller = DiffTableController()
        table.bind(controller)
        XCTAssertTrue(controller.selectChange(forward: true))
        XCTAssertEqual(posted.count, 1)
        let view = try XCTUnwrap(posted.first as? DiffTableRowView)
        XCTAssertEqual(view.rowIdentity, DiffRowID(file: diff.files[0].key, kind: .hunkHeader, hunk: diff.files[0].hunks[0].id))
        _ = controller.select(hunk: diff.files[0].hunks[1].id, origin: .review)
        _ = controller.select(hunk: diff.files[1].hunks[0].id, origin: .assistive)
        XCTAssertEqual(posted.count, 1, "the review's own and VoiceOver's own moves post nothing")
        running = false
        XCTAssertTrue(controller.selectChange(forward: true))
        XCTAssertEqual(posted.count, 1, "VoiceOver off: nothing")
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
