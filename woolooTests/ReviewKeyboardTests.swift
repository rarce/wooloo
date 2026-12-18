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
