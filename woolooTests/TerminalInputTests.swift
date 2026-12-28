import AppKit
import XCTest
@testable import wooloo

/// A 20×4 surface with two panes side by side and the divider between them at column 10.
private func twoPaneSurface(mouseReporting: Set<String> = []) -> HerdrSurface {
    let blank = SurfaceModel.blank
    var cells = Array(repeating: blank, count: 20 * 4)
    for (offset, character) in "hello wor".enumerated() {
        cells[offset] = HerdrCell(symbol: String(character), foreground: 0, background: 0, modifier: 0, skip: false)
    }
    let left = HerdrRect(x: 0, y: 0, width: 10, height: 4)
    let right = HerdrRect(x: 11, y: 0, width: 9, height: 4)
    let split = HerdrSplit(direction: .horizontal, pos: 10, area: HerdrRect(x: 0, y: 0, width: 20, height: 4),
                           hitRect: HerdrRect(x: 10, y: 0, width: 1, height: 4), path: [true])
    return HerdrSurface(bootID: "boot", projectionRevision: 1, revision: 1, width: 20, height: 4, cells: cells,
                        cursor: nil, paneIDs: ["w1:p1", "w1:p2"],
                        paneRects: ["w1:p1": left, "w1:p2": right], paneInnerRects: ["w1:p1": left, "w1:p2": right],
                        mouseReportingPaneIDs: mouseReporting, splits: [split], graphics: [])
}

/// Two panes side by side, "left N" and "right N" on each row, around a divider.
private func splitTextSurface(mouseReporting: Set<String> = []) -> HerdrSurface {
    var surface = twoPaneSurface(mouseReporting: mouseReporting)
    let blank = SurfaceModel.blank
    surface.cells = HerdrCellRows(Array(repeating: blank, count: 20 * 4), width: 20)
    func put(_ text: String, column: Int, row: Int) {
        for (offset, character) in text.enumerated() {
            surface.cells[row * 20 + column + offset] = HerdrCell(symbol: String(character), foreground: 0, background: 0,
                                                                   modifier: 0, skip: false)
        }
    }
    for row in 0..<4 {
        put("left \(row)", column: 0, row: row)
        put("│", column: 10, row: row)
        put("right \(row)", column: 11, row: row)
    }
    return surface
}

/// Where the pointer lands on a surface: panes, splits, words and scroll lines.
final class TerminalPointerTests: XCTestCase {
    @MainActor
    func testWheelReachesScrollbackWithoutMouseReporting() {
        let view = TerminalRenderHarness.makeView(width: 20, height: 4)
        view.show(twoPaneSurface())
        var events: [(HerdrMouseEvent, String)] = []
        view.sendMouse = { events.append(($0, $1)) }
        let point = NSPoint(x: view.textContainerInset.width + 13 * TerminalPaneView.cellWidth,
                            y: view.textContainerInset.height + 2 * TerminalPaneView.cellHeight)
        XCTAssertTrue(view.scrollPane(at: point, deltaX: 0, deltaY: 3, precise: false, modifiers: []))
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.1, "w1:p2")
        if case .scrollUp = events.first?.0.kind {} else { XCTFail("Wheel direction was not forwarded") }
        XCTAssertEqual(events.first?.0.lines, 3)
    }

    func testCellsMapToPanesAndTheirContent() throws {
        let surface = twoPaneSurface()
        XCTAssertEqual(TerminalPointer.paneID(atColumn: 3, row: 2, in: surface), "w1:p1")
        XCTAssertEqual(TerminalPointer.paneID(atColumn: 12, row: 0, in: surface), "w1:p2")
        XCTAssertNil(TerminalPointer.paneID(atColumn: 10, row: 0, in: surface), "The divider belongs to no pane")
        XCTAssertNil(TerminalPointer.paneID(atColumn: 25, row: 0, in: surface))

        let hit = try XCTUnwrap(TerminalPointer.pane(atColumn: 13, row: 3, in: surface))
        XCTAssertEqual(hit.id, "w1:p2")
        XCTAssertEqual([hit.column, hit.row], [2, 3], "Reports are relative to the pane's content")
    }

    func testCellsAreClampedToThePaneContent() {
        let inner = HerdrRect(x: 11, y: 1, width: 9, height: 2)
        let above = TerminalPointer.cell(column: 5, row: 0, inside: inner)
        XCTAssertEqual([above?.column, above?.row], [0, 0])
        let beyond = TerminalPointer.cell(column: 40, row: 9, inside: inner)
        XCTAssertEqual([beyond?.column, beyond?.row], [8, 1])
        XCTAssertNil(TerminalPointer.cell(column: 0, row: 0, inside: HerdrRect(x: 0, y: 0, width: 0, height: 3)))
    }

    func testSplitsAreHitOnTheirDivider() {
        let surface = twoPaneSurface()
        XCTAssertEqual(TerminalPointer.split(atColumn: 10, row: 3, in: surface)?.path, [true])
        XCTAssertNil(TerminalPointer.split(atColumn: 9, row: 3, in: surface))
    }

    func testSplitRatioFollowsThePointerWithinLimits() throws {
        let split = try XCTUnwrap(twoPaneSurface().splits.first)
        XCTAssertEqual(TerminalPointer.splitRatio(split, pointer: 15, grabOffset: 0), 0.75)
        XCTAssertEqual(TerminalPointer.splitRatio(split, pointer: 14, grabOffset: 1), 0.75, "The grab point is kept")
        XCTAssertEqual(TerminalPointer.splitRatio(split, pointer: 40, grabOffset: 0), 0.9)
        XCTAssertEqual(TerminalPointer.splitRatio(split, pointer: -5, grabOffset: 0), 0.1)

        let vertical = HerdrSplit(direction: .vertical, pos: 2, area: HerdrRect(x: 0, y: 2, width: 20, height: 10),
                                  hitRect: HerdrRect(x: 0, y: 4, width: 20, height: 1), path: [])
        XCTAssertEqual(TerminalPointer.splitRatio(vertical, pointer: 5, grabOffset: 0), 0.3)
    }

    func testModifierBits() {
        XCTAssertEqual(TerminalPointer.modifiers([]), 0)
        XCTAssertEqual(TerminalPointer.modifiers([.shift, .control, .option]), 7)
        XCTAssertEqual(TerminalPointer.modifiers([.command, .capsLock]), 0, "Herdr has no bit for Command")
    }

    func testWordsAreRunsOfNonBlankCells() {
        let symbols = "ls -la  src/main.swift".map(String.init)
        XCTAssertEqual(TerminalPointer.wordRange(in: symbols, at: 4), 3..<6)
        XCTAssertEqual(TerminalPointer.wordRange(in: symbols, at: 21), 8..<22)
        XCTAssertEqual(TerminalPointer.wordRange(in: symbols, at: 0), 0..<2)
        XCTAssertNil(TerminalPointer.wordRange(in: symbols, at: 6))
        XCTAssertNil(TerminalPointer.wordRange(in: symbols, at: 99))
    }

    /// A trackpad's small deltas add up to whole lines; a wheel scrolls by its own count.
    func testScrollDeltasBecomeLines() {
        var scroll = TerminalScrollAccumulator()
        XCTAssertNil(scroll.lines(for: 6, precise: true, lineHeight: 16))
        XCTAssertNil(scroll.lines(for: 6, precise: true, lineHeight: 16))
        XCTAssertEqual(scroll.lines(for: 6, precise: true, lineHeight: 16), 1)
        XCTAssertEqual(scroll.remainder, 2)
        XCTAssertEqual(scroll.lines(for: -50, precise: true, lineHeight: 16), 3, "Changing direction scrolls back")
        XCTAssertEqual(scroll.lines(for: 16 * 40, precise: true, lineHeight: 16), 20, "At most 20 lines at once")
        scroll.reset()
        XCTAssertEqual(scroll.remainder, 0)

        XCTAssertEqual(scroll.lines(for: 0.2, precise: false, lineHeight: 16), 1, "A wheel click is at least a line")
        XCTAssertEqual(scroll.lines(for: -3, precise: false, lineHeight: 16), 3)
        XCTAssertEqual(scroll.lines(for: 90, precise: false, lineHeight: 16), 20)
    }
}

/// Inline images and dropped files.
@MainActor
final class TerminalGraphicsAndDropTests: XCTestCase {
    private func graphic(_ format: HerdrGraphicKey.Format, width: Int, height: Int, data: Data) -> HerdrGraphic {
        let key = HerdrGraphicKey(identity: Data([1]), width: width, height: height, format: format,
                                  isPopup: false, dataLength: data.count)
        return HerdrGraphic(key: key, data: data, x: 0, y: 0, cols: 1, rows: 1, sourceX: 0, sourceY: 0,
                            sourceWidth: width, sourceHeight: height, xOffset: 0, yOffset: 0, z: 0)
    }

    func testRawAndPNGImagesDecode() throws {
        let rgba = HerdrTerminalTextView.decodeGraphic(graphic(.rgba, width: 2, height: 3, data: Data(count: 24)))
        XCTAssertEqual(rgba?.size, NSSize(width: 2, height: 3))
        let rgb = HerdrTerminalTextView.decodeGraphic(graphic(.rgb, width: 2, height: 1, data: Data(count: 6)))
        XCTAssertEqual(rgb?.size, NSSize(width: 2, height: 1))

        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertEqual(HerdrTerminalTextView.decodeGraphic(graphic(.png, width: 4, height: 2, data: png))?.size,
                       NSSize(width: 4, height: 2))
    }

    func testMalformedImagesAreSkipped() {
        XCTAssertNil(HerdrTerminalTextView.decodeGraphic(graphic(.rgba, width: 2, height: 2, data: Data(count: 15))),
                     "Too few bytes for the size")
        XCTAssertNil(HerdrTerminalTextView.decodeGraphic(graphic(.png, width: 1, height: 1, data: Data([1, 2, 3]))))
    }

    /// Dropped files paste their escaped paths, as Terminal does; dropped text pastes as is.
    func testDropsPasteEscapedPathsOrText() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("wooloo-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let view = HerdrTerminalTextView(usingTextLayoutManager: false)

        pasteboard.clearContents()
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/My Files/a (1).txt") as NSURL,
                                 URL(fileURLWithPath: "/tmp/b.txt") as NSURL])
        XCTAssertEqual(view.droppedText(pasteboard), "/tmp/My\\ Files/a\\ \\(1\\).txt /tmp/b.txt ")

        pasteboard.clearContents()
        pasteboard.setString("echo hi", forType: .string)
        XCTAssertEqual(view.droppedText(pasteboard), "echo hi")

        pasteboard.clearContents()
        XCTAssertNil(view.droppedText(pasteboard))
        XCTAssertEqual(HerdrTerminalTextView.shellEscaped("/a/$HOME;rm*.txt"), "/a/\\$HOME\\;rm\\*.txt")
        XCTAssertEqual(HerdrTerminalTextView.shellEscaped("/tmp/café"), "/tmp/café", "Non-ASCII letters stay")
    }
}

/// Mouse input on a live terminal in an offscreen window: selection, reports to mouse-aware
/// programs, split dragging and the context menu.
@MainActor
final class TerminalMouseTests: XCTestCase {
    private var view: HerdrTerminalTextView!
    private var window: NSWindow!
    private var mouse: [String] = []
    private var ratios: [Double] = []
    private var selectedPanes: [String] = []
    private var actions: [String] = []
    private var pastes: [String] = []
    private var pasteboard: NSPasteboard!

    private func show(_ surface: HerdrSurface) {
        view = TerminalRenderHarness.makeView(width: surface.width, height: surface.height)
        window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        TerminalRenderHarness.show(surface, in: view)
        view.paneID = "w1:p1"
        view.sendMouse = { [unowned self] event, pane in
            mouse.append("\(pane) \(event.kind) \(event.column),\(event.row) m\(event.modifiers)")
        }
        view.setSplitRatio = { [unowned self] _, ratio in ratios.append(ratio) }
        view.selectPane = { [unowned self] in selectedPanes.append($0) }
        view.onShortcut = { [unowned self] in actions.append($0) }
        view.sendPaste = { [unowned self] text, pane in pastes.append("\(pane) \(text)") }
        pasteboard = NSPasteboard(name: NSPasteboard.Name("wooloo-tests-\(UUID().uuidString)"))
        view.pasteboard = pasteboard
    }

    override func tearDown() {
        pasteboard?.releaseGlobally()
        window?.close()
        window = nil
        view = nil
    }

    /// A mouse event over a cell, a quarter of the way in so it also counts as that caret position.
    private func event(_ type: NSEvent.EventType, _ column: Int, _ row: Int, clicks: Int = 1,
                       flags: NSEvent.ModifierFlags = []) -> NSEvent {
        let inset = view.textContainerInset
        let point = NSPoint(x: inset.width + (CGFloat(column) + 0.25) * TerminalPaneView.cellWidth,
                            y: inset.height + (CGFloat(row) + 0.5) * TerminalPaneView.cellHeight)
        return NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: flags,
                                  timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                  clickCount: clicks, pressure: 1)!
    }

    private func click(_ column: Int, _ row: Int, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: event(.leftMouseDown, column, row, clicks: clicks, flags: flags))
        view.mouseUp(with: event(.leftMouseUp, column, row, clicks: clicks, flags: flags))
    }

    func testDraggingSelectsCells() {
        show(twoPaneSurface())
        view.mouseDown(with: event(.leftMouseDown, 0, 0))
        view.mouseDragged(with: event(.leftMouseDragged, 5, 0))
        view.mouseUp(with: event(.leftMouseUp, 5, 0))
        XCTAssertEqual(view.selectedCellText(), "hello")
        XCTAssertEqual(selectedPanes, ["w1:p1"])
        XCTAssertTrue(mouse.isEmpty, "A pane that does not report the mouse gets no events")
    }

    func testDoubleAndTripleClicksSelectAWordAndALine() {
        show(twoPaneSurface())
        click(7, 0, clicks: 2)
        XCTAssertEqual(view.selectedCellText(), "wor")
        click(2, 0, clicks: 3)
        XCTAssertEqual(view.selectedCellText()?.trimmingCharacters(in: .whitespaces), "hello wor")
        click(15, 2, clicks: 2)
        XCTAssertNil(view.selectedCellText(), "Double-clicking a blank selects nothing")
    }

    func testShiftClickExtendsTheSelection() {
        show(twoPaneSurface())
        click(0, 0)
        click(4, 0, flags: .shift)
        XCTAssertEqual(view.selectedCellText(), "hell")
    }

    /// Programs that ask for the mouse get presses, drags and releases relative to their pane.
    func testMouseReportingPanesReceiveTheMouse() {
        show(twoPaneSurface(mouseReporting: ["w1:p2"]))
        view.mouseDown(with: event(.leftMouseDown, 12, 1, flags: .control))
        view.mouseDragged(with: event(.leftMouseDragged, 14, 2))
        view.mouseUp(with: event(.leftMouseUp, 30, 9))
        XCTAssertEqual(mouse, ["w1:p2 down(0) 1,1 m2", "w1:p2 drag(0) 3,2 m0", "w1:p2 up(0) 8,3 m0"])
        XCTAssertEqual(selectedPanes, ["w1:p2"])
        XCTAssertNil(view.selectedCellText())

        mouse = []
        view.mouseDown(with: event(.leftMouseDown, 12, 0, flags: .shift))
        view.mouseDragged(with: event(.leftMouseDragged, 16, 0, flags: .shift))
        view.mouseUp(with: event(.leftMouseUp, 16, 0, flags: .shift))
        XCTAssertTrue(mouse.isEmpty, "Shift selects text even in a mouse-aware program")
        XCTAssertNotNil(view.selectedCellText())
    }

    func testDraggingADividerResizesTheSplit() {
        show(twoPaneSurface())
        view.mouseDown(with: event(.leftMouseDown, 10, 1))
        view.mouseDragged(with: event(.leftMouseDragged, 15, 1))
        view.mouseDragged(with: event(.leftMouseDragged, 15, 2))
        view.mouseUp(with: event(.leftMouseUp, 16, 1))
        XCTAssertEqual(ratios, [0.75, 0.8], "An unchanged ratio is not sent again")
        XCTAssertTrue(selectedPanes.isEmpty)
        XCTAssertNil(view.selectedCellText())
    }

    /// Dividers show a resize cursor along their axis, also in a nested split, and keep it
    /// through a drag that leaves them; NSTextView would show its I-beam there.
    func testDividersShowAResizeCursor() {
        let outer = twoPaneSurface()
        let top = HerdrRect(x: 11, y: 0, width: 9, height: 1), bottom = HerdrRect(x: 11, y: 2, width: 9, height: 2)
        let nested = HerdrSplit(direction: .vertical, pos: 1, area: HerdrRect(x: 11, y: 0, width: 9, height: 4),
                                hitRect: HerdrRect(x: 11, y: 1, width: 9, height: 1), path: [false])
        let left = outer.paneRects["w1:p1"]!
        show(HerdrSurface(bootID: "boot", projectionRevision: 1, revision: 1, width: 20, height: 4,
                          cells: Array(outer.cells), cursor: nil, paneIDs: ["w1:p1", "w1:p2", "w1:p3"],
                          paneRects: ["w1:p1": left, "w1:p2": top, "w1:p3": bottom],
                          paneInnerRects: ["w1:p1": left, "w1:p2": top, "w1:p3": bottom],
                          mouseReportingPaneIDs: [], splits: outer.splits + [nested], graphics: []))
        let column = HerdrTerminalTextView.resizeCursor(for: outer.splits[0])
        let row = HerdrTerminalTextView.resizeCursor(for: nested)
        XCTAssertNotEqual(column, row)
        func cursor(after send: () -> Void) -> NSCursor {
            NSCursor.arrow.set()
            send()
            return NSCursor.current
        }
        XCTAssertEqual(cursor { view.mouseMoved(with: event(.mouseMoved, 10, 2)) }, column)
        XCTAssertEqual(cursor { view.mouseMoved(with: event(.mouseMoved, 15, 1)) }, row)
        XCTAssertEqual(cursor { view.cursorUpdate(with: event(.mouseMoved, 10, 0)) }, column)
        XCTAssertNotEqual(cursor { view.mouseMoved(with: event(.mouseMoved, 3, 1)) }, column, "Panes keep their cursor")

        XCTAssertEqual(cursor { view.mouseDown(with: event(.leftMouseDown, 10, 1)) }, column)
        XCTAssertEqual(cursor { view.mouseDragged(with: event(.leftMouseDragged, 15, 1)) }, column, "The drag left the divider")
        XCTAssertEqual(cursor { view.mouseUp(with: event(.leftMouseUp, 15, 1)) }, row, "The drag ended on the nested divider")
        XCTAssertEqual(ratios, [0.75])
    }

    /// When a divider drag ends, or its split goes away, the cursor is the one under the pointer:
    /// a link's hand with Command, the arrow off the view; views drawn over the divider keep theirs.
    func testCursorAfterDividerDragsAndUnderOtherViews() {
        var surface = twoPaneSurface()
        for (offset, character) in "http://a.b".enumerated() {
            surface.cells[offset] = HerdrCell(symbol: String(character), foreground: 0, background: 0, modifier: 0, skip: false)
        }
        show(surface)
        let column = HerdrTerminalTextView.resizeCursor(for: surface.splits[0])
        func cursor(after send: () -> Void) -> NSCursor {
            NSCursor.iBeam.set()
            send()
            return NSCursor.current
        }
        view.mouseDown(with: event(.leftMouseDown, 10, 1))
        XCTAssertEqual(cursor { view.mouseUp(with: event(.leftMouseUp, 2, 0, flags: .command)) }, .pointingHand)
        view.mouseDown(with: event(.leftMouseDown, 10, 1))
        XCTAssertEqual(cursor { view.mouseUp(with: event(.leftMouseUp, 30, 9)) }, .arrow, "Released off the view")

        view.mouseDown(with: event(.leftMouseDown, 10, 1))
        var moved = surface
        moved.revision = 2
        TerminalRenderHarness.show(HerdrSurface(bootID: "other-boot", projectionRevision: 1, revision: 1,
                                                width: 20, height: 4, cells: Array(moved.cells), cursor: nil,
                                                paneIDs: moved.paneIDs, paneRects: moved.paneRects,
                                                paneInnerRects: moved.paneInnerRects, mouseReportingPaneIDs: [],
                                                splits: moved.splits, graphics: []), in: view)
        XCTAssertNotEqual(cursor { view.mouseDragged(with: event(.leftMouseDragged, 4, 1)) }, column, "The drag ended")
        view.mouseUp(with: event(.leftMouseUp, 4, 1))

        // A view over the divider, as a sidebar's resize handle may be, keeps the pointer.
        let container = NSView(frame: view.frame)
        window.contentView = container
        container.addSubview(view)
        let cover = NSView(frame: NSRect(x: 0, y: 0, width: view.frame.width, height: view.frame.height))
        container.addSubview(cover, positioned: .above, relativeTo: view)
        XCTAssertEqual(cursor { view.cursorUpdate(with: event(.mouseMoved, 10, 1)) }, .iBeam)
        XCTAssertEqual(cursor { view.mouseMoved(with: event(.mouseMoved, 10, 1)) }, .iBeam)
    }

    /// A drag whose split disappeared, e.g. after the layout changed, stops quietly.
    func testDividerDragStopsWhenTheSplitIsGone() {
        show(twoPaneSurface())
        view.mouseDown(with: event(.leftMouseDown, 10, 1))
        var changed = twoPaneSurface()
        changed.revision = 2
        TerminalRenderHarness.show(HerdrSurface(bootID: "other-boot", projectionRevision: 1, revision: 1,
                                                width: 20, height: 4, cells: changed.cells, cursor: nil,
                                                paneIDs: changed.paneIDs, paneRects: changed.paneRects,
                                                paneInnerRects: changed.paneInnerRects, mouseReportingPaneIDs: [],
                                                splits: changed.splits, graphics: []), in: view)
        view.mouseDragged(with: event(.leftMouseDragged, 15, 1))
        view.mouseUp(with: event(.leftMouseUp, 15, 1))
        XCTAssertTrue(ratios.isEmpty)
    }

    /// The context menu runs Herdr actions, shows their bindings, and offers Copy only with a selection.
    func testContextMenuRunsHerdrActions() throws {
        show(twoPaneSurface())
        let menu = try XCTUnwrap(view.menu(for: event(.rightMouseDown, 2, 1)))
        let copy = try XCTUnwrap(menu.items.first { $0.title == "Copy" })
        XCTAssertNil(copy.action, "Nothing is selected")

        let items = menu.items + menu.items.compactMap(\.submenu).flatMap(\.items)
        let herdrItems = items.filter { $0.representedObject is String }
        XCTAssertEqual(herdrItems.count, 18)
        for item in herdrItems {
            let action = try XCTUnwrap(item.representedObject as? String)
            XCTAssertNotNil(HerdrCommand(action: action), "\(action) is not a command")
        }
        let split = try XCTUnwrap(items.first { $0.representedObject as? String == "split_vertical" })
        XCTAssertTrue(split.title.hasPrefix("Split Right\t"), split.title)
        XCTAssertNotNil(split.toolTip, "The item shows Herdr's binding")
        _ = (split.target as? NSObject)?.perform(split.action, with: split)
        XCTAssertEqual(actions, ["split_vertical"])

        view.selectAll(nil)
        let selected = try XCTUnwrap(view.menu(for: event(.rightMouseDown, 2, 1))?.items.first { $0.title == "Copy" })
        XCTAssertNotNil(selected.action)
    }

    // MARK: Copy and paste

    /// What Copy puts on the clipboard.
    private func copied() -> String? {
        pasteboard.clearContents()
        view.copy(nil)
        return pasteboard.string(forType: .string)
    }

    private func drag(from start: (Int, Int), to end: (Int, Int), flags: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: event(.leftMouseDown, start.0, start.1, flags: flags))
        view.mouseDragged(with: event(.leftMouseDragged, end.0, end.1, flags: flags))
        view.mouseUp(with: event(.leftMouseUp, end.0, end.1, flags: flags))
    }

    /// herdr-core terminals pass for Ghostty, so Copy without a selection goes to the program,
    /// as in Ghostty 1.2+; Codex then copies its own selection. Elsewhere it does nothing.
    func testCopyWithoutASelectionSendsCommandCWhereTheTerminalForwardsIt() {
        show(splitTextSurface())
        var keys: [String] = []
        view.sendKey = { key, _ in keys.append(key) }
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        XCTAssertFalse(view.validateUserInterfaceItem(copy))
        XCTAssertNil(copied())
        XCTAssertEqual(keys, [])

        view.forwardsCopyShortcut = true
        XCTAssertTrue(view.validateUserInterfaceItem(copy))
        XCTAssertNil(copied(), "The program copies, not wooloo")
        XCTAssertEqual(keys, ["cmd+c"])

        drag(from: (0, 0), to: (6, 1))
        XCTAssertEqual(copied(), "left 0\nleft 1", "A selection of wooloo's own is copied as before")
        XCTAssertEqual(keys, ["cmd+c"])
    }

    func testCopyPutsTheSelectionOnTheClipboardWithoutTrailingBlanks() {
        show(splitTextSurface())
        drag(from: (0, 0), to: (6, 1))
        XCTAssertEqual(copied(), "left 0\nleft 1")
    }

    /// Selecting across the divider stops at the edge of the pane where the drag began, as
    /// Ghostty and iTerm2 do with split panes.
    func testSelectionStaysInThePaneWhereItBegan() {
        show(splitTextSurface())
        drag(from: (0, 0), to: (16, 2))
        XCTAssertEqual(copied(), "left 0\nleft 1\nleft 2")

        drag(from: (18, 3), to: (2, 1))
        XCTAssertEqual(copied(), "right 1\nright 2\nright 3", "Dragging back past the divider stops at the pane's edge")
    }

    func testTripleClickSelectsOnlyThePanesLine() {
        show(splitTextSurface())
        click(13, 1, clicks: 3)
        XCTAssertEqual(copied(), "right 1")
        click(2, 2, clicks: 2)
        XCTAssertEqual(copied(), "left", "Double-click selects a word")
    }

    func testSelectAllSelectsTheFocusedPane() {
        show(splitTextSurface())
        view.paneID = "w1:p2"
        view.selectAll(nil)
        XCTAssertEqual(copied(), "right 0\nright 1\nright 2\nright 3")
    }

    /// Shift selects in a pane whose program takes the mouse; it must start where the drag
    /// begins, not extend an earlier click.
    func testShiftSelectsFromTheDragInAMouseReportingPane() {
        show(splitTextSurface(mouseReporting: ["w1:p2"]))
        click(2, 3)
        drag(from: (12, 1), to: (16, 1), flags: .shift)
        XCTAssertTrue(mouse.isEmpty)
        XCTAssertEqual(copied(), "ight")
    }

    func testShiftClickDoesNotExtendIntoAnotherPane() {
        show(splitTextSurface())
        click(1, 0)
        click(16, 2, flags: .shift)
        XCTAssertEqual(copied(), nil, "A click in another pane starts there")
    }

    /// Copy takes the text that was selected, even after the program redraws those cells.
    func testCopyKeepsTheSelectedTextAfterTheScreenChanges() {
        show(splitTextSurface())
        drag(from: (0, 1), to: (6, 1))
        var redrawn = splitTextSurface()
        redrawn.revision = 2
        for column in 0..<6 {
            redrawn.cells[20 + column] = HerdrCell(symbol: "x", foreground: 0, background: 0, modifier: 0, skip: false)
        }
        TerminalRenderHarness.show(redrawn, in: view)
        XCTAssertEqual(copied(), "left 1")
    }

    /// A selection whose pane closed or moved is dropped, so it never marks other text.
    func testASelectionEndsWhenItsPaneChanges() {
        show(splitTextSurface())
        drag(from: (0, 0), to: (6, 1))
        var resized = splitTextSurface()
        resized.revision = 2
        resized.paneInnerRects["w1:p1"] = HerdrRect(x: 0, y: 0, width: 8, height: 4)
        TerminalRenderHarness.show(resized, in: view)
        XCTAssertNil(view.selectedCellText())
        XCTAssertNil(copied())
    }

    /// Herdr can send a pane too small for content, or one that reaches past the surface.
    func testPanesWithoutContentSelectNothing() {
        var surface = splitTextSurface()
        surface.paneInnerRects["w1:p2"] = HerdrRect(x: 11, y: 0, width: 9, height: 0)
        show(surface)
        drag(from: (12, 0), to: (16, 2))
        click(13, 1, clicks: 3)
        XCTAssertNil(copied())

        surface.paneInnerRects["w1:p2"] = HerdrRect(x: 11, y: 2, width: 30, height: 9)
        surface.revision = 2
        show(surface)
        drag(from: (12, 3), to: (19, 3))
        XCTAssertEqual(copied(), "ight 3", "The selection stops at the surface's edge")
    }

    /// Double- and triple-click on a pane's border or title select nothing.
    func testClicksOnAPaneBorderSelectNoContent() {
        var surface = splitTextSurface()
        surface.paneInnerRects["w1:p1"] = HerdrRect(x: 0, y: 1, width: 10, height: 3)
        show(surface)
        click(2, 0, clicks: 2)
        XCTAssertNil(copied())
        click(2, 0, clicks: 3)
        XCTAssertNil(copied())
        click(2, 2, clicks: 3)
        XCTAssertEqual(copied(), "left 2")
    }

    /// A press in a gap of the layout selects in the focused pane, never across panes.
    func testSelectingFromAGapStaysInTheFocusedPane() {
        var surface = splitTextSurface()
        surface.paneRects["w1:p2"] = HerdrRect(x: 11, y: 0, width: 9, height: 3)
        surface.paneInnerRects["w1:p2"] = HerdrRect(x: 11, y: 0, width: 9, height: 3)
        show(surface)
        view.paneID = "w1:p2"
        drag(from: (12, 3), to: (12, 1))
        XCTAssertEqual(copied(), "ight 1\nr", "The press clamps to the right pane's last row")
    }

    /// Edit > Copy (⌘C) is enabled only with a selection, and Edit > Paste (⌘V) sends the
    /// clipboard to the focused pane as a paste.
    func testCopyAndPasteMenuItemsWork() {
        show(splitTextSurface())
        let copyItem = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        XCTAssertFalse(view.validateUserInterfaceItem(copyItem))
        drag(from: (11, 0), to: (16, 0))
        XCTAssertTrue(view.validateUserInterfaceItem(copyItem))
        XCTAssertFalse(view.validateUserInterfaceItem(pasteItem), "Paste follows the view's pasteboard, which is empty")

        pasteboard.clearContents()
        pasteboard.setString("echo hi\nls", forType: .string)
        XCTAssertTrue(view.validateUserInterfaceItem(pasteItem))
        view.paneID = "w1:p2"
        view.paste(nil)
        XCTAssertEqual(pastes, ["w1:p2 echo hi\nls"])
        XCTAssertTrue(mouse.isEmpty)
    }

    // MARK: Scrollback selection (herdr-core)

    private func historySurface(revision: UInt64 = 1, leftTop: Int, rightTop: Int = 0,
                                generation: UInt64 = 1, minRow: Int = 0, totalRows: Int = 50,
                                cols: Int = 10, viewportRows: Int = 4,
                                leftAlt: Bool = false, mouseReporting: Set<String> = []) -> HerdrSurface {
        var surface = splitTextSurface(mouseReporting: mouseReporting)
        surface.revision = revision
        surface.paneScrollback = [
            "w1:p1": HerdrPaneScrollback(generation: generation, topRow: leftTop, minRow: minRow,
                                         totalRows: totalRows, cols: cols, viewportRows: viewportRows,
                                         isAlternateScreen: leftAlt),
            "w1:p2": HerdrPaneScrollback(generation: generation, topRow: rightTop, minRow: 0,
                                         totalRows: totalRows, cols: 9, viewportRows: 4,
                                         isAlternateScreen: false),
        ]
        return surface
    }

    /// The place of a pane whose picture has not come (#561) has nothing to select: what is drawn there later was not selected.
    func testNothingIsSelectedInAPaneWithoutAPicture() {
        var empty = historySurface(revision: 1, leftTop: 10)
        empty.paneScrollback["w1:p1"] = nil
        for select in [{ self.drag(from: (2, 1), to: (6, 2)) }, { self.click(2, 1, clicks: 3) }, { self.view.selectAll(nil) }] {
            show(empty)
            select()
            XCTAssertTrue(view.visibleSelectedRanges().isEmpty)
            TerminalRenderHarness.show(historySurface(revision: 2, leftTop: 10), in: view)
            XCTAssertTrue(view.visibleSelectedRanges().isEmpty)
        }
        // With the picture there is.
        drag(from: (2, 1), to: (6, 2))
        XCTAssertFalse(view.visibleSelectedRanges().isEmpty)
    }

    func testHistorySelectionFollowsScrollbackAndCopiesOffscreen() {
        var reads: [(String, UInt64, Int, Int, Int, Int)] = []
        show(historySurface(revision: 1, leftTop: 10))
        view.readSelectedText = { pane, gen, r0, c0, r1, c1 in
            reads.append((pane, gen, r0, c0, r1, c1))
            return "offscreen line"
        }
        drag(from: (0, 2), to: (6, 2))
        XCTAssertEqual(view.visibleSelectedRanges().map(\.row), [2])
        XCTAssertEqual(view.visibleSelectedRanges().first?.columns, 0..<6)
        XCTAssertEqual(reads.last?.2, 12)
        XCTAssertEqual(reads.last?.4, 12)

        // Scrolling down 1 row shifts the highlight up to row 1.
        TerminalRenderHarness.show(historySurface(revision: 2, leftTop: 11), in: view)
        XCTAssertEqual(view.visibleSelectedRanges().map(\.row), [1])
        XCTAssertEqual(view.visibleSelectedRanges().first?.columns, 0..<6)

        // Scrolling past the selection hides the highlight while Copy stays enabled and reads offscreen.
        TerminalRenderHarness.show(historySurface(revision: 3, leftTop: 13), in: view)
        XCTAssertTrue(view.visibleSelectedRanges().isEmpty)
        let copyItem = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        XCTAssertTrue(view.validateUserInterfaceItem(copyItem))
        XCTAssertEqual(copied(), "offscreen line")

        // Multi-line selection partially scrolled off the top clips cleanly to row 0.
        TerminalRenderHarness.show(historySurface(revision: 4, leftTop: 10), in: view)
        drag(from: (2, 0), to: (5, 3))
        TerminalRenderHarness.show(historySurface(revision: 5, leftTop: 12), in: view)
        XCTAssertEqual(view.visibleSelectedRanges().map(\.row), [0, 1])
        XCTAssertEqual(view.visibleSelectedRanges().map(\.columns), [0..<10, 0..<5])
    }

    func testHistoryShiftClickExtendsAcrossScrollback() {
        var reads: [(Int, Int, Int, Int)] = []
        show(historySurface(revision: 1, leftTop: 10))
        view.readSelectedText = { _, _, r0, c0, r1, c1 in
            reads.append((r0, c0, r1, c1))
            return "extended"
        }
        click(1, 1)
        TerminalRenderHarness.show(historySurface(revision: 2, leftTop: 20), in: view)
        click(6, 2, flags: .shift)
        XCTAssertEqual(reads.last?.0, 11)
        XCTAssertEqual(reads.last?.1, 1)
        XCTAssertEqual(reads.last?.2, 22)
        XCTAssertEqual(reads.last?.3, 6)
        XCTAssertEqual(copied(), "extended")
    }

    func testHistorySelectionIsPerPaneAndClearsOnGenerationOrEviction() {
        show(historySurface(revision: 1, leftTop: 10, rightTop: 5))
        drag(from: (0, 2), to: (6, 2))
        // Scrolling the right pane leaves the left pane's highlight untouched.
        TerminalRenderHarness.show(historySurface(revision: 2, leftTop: 10, rightTop: 15), in: view)
        XCTAssertEqual(view.visibleSelectedRanges().map(\.row), [2])

        // Eviction past the selection clears it.
        TerminalRenderHarness.show(historySurface(revision: 3, leftTop: 20, minRow: 13), in: view)
        XCTAssertTrue(view.visibleSelectedRanges().isEmpty)

        // Exact boundary: selection ending at (row: 12, column: 0) is also cleared when minRow reaches 12.
        TerminalRenderHarness.show(historySurface(revision: 4, leftTop: 10, minRow: 0), in: view)
        drag(from: (0, 1), to: (0, 2))
        XCTAssertFalse(view.visibleSelectedRanges().isEmpty)
        TerminalRenderHarness.show(historySurface(revision: 5, leftTop: 15, minRow: 12), in: view)
        let copyItem = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        XCTAssertFalse(view.validateUserInterfaceItem(copyItem))
        XCTAssertTrue(view.visibleSelectedRanges().isEmpty)

        // Generation change (resize / alt screen) clears selection.
        TerminalRenderHarness.show(historySurface(revision: 6, leftTop: 10, generation: 1), in: view)
        drag(from: (0, 1), to: (4, 1))
        XCTAssertFalse(view.visibleSelectedRanges().isEmpty)
        TerminalRenderHarness.show(historySurface(revision: 7, leftTop: 10, generation: 2), in: view)
        XCTAssertTrue(view.visibleSelectedRanges().isEmpty)
    }

    /// #561: another attachment takes the pane's place, with its rows elsewhere.
    func testHistorySelectionStaysOnItsTextWhenAnotherAttachmentTakesThePane() {
        var reads: [(UInt64, Int, Int, Int, Int)] = [], selected: [TerminalSelectedRows?] = []
        show(historySurface(revision: 1, leftTop: 10))
        view.readSelectedText = { _, generation, r0, c0, r1, c1 in
            reads.append((generation, r0, c0, r1, c1))
            return "text"
        }
        view.onSelectionChanged = { selected.append($0) }
        drag(from: (2, 1), to: (6, 2))
        XCTAssertEqual(selected.last, TerminalSelectedRows(paneID: "w1:p1", generation: 1, rows: 11...12))
        let said = selected.count
        view.mouseDragged(with: event(.leftMouseDragged, 6, 2))
        XCTAssertEqual(selected.count, said, "Said once")
        var moved = historySurface(revision: 2, leftTop: 1009, generation: 9, totalRows: 1050)
        let scrollback = moved.paneScrollback["w1:p1"]!
        moved.paneScrollback["w1:p1"]!.move = HerdrHistoryMove(from: 1, shift: 999, rows: IndexSet(integersIn: 11...14))
        TerminalRenderHarness.show(moved, in: view)
        XCTAssertEqual(view.visibleSelectedRanges().map(\.row), [1, 2], "The same rows on screen")
        XCTAssertEqual(view.visibleSelectedRanges().map(\.columns), [2..<10, 0..<6])
        XCTAssertEqual(selected.last, TerminalSelectedRows(paneID: "w1:p1", generation: 9, rows: 1010...1011))
        XCTAssertEqual(copied(), "text")
        // The surfaces after it say so too, and move nothing twice.
        moved.revision = 3
        TerminalRenderHarness.show(moved, in: view)
        XCTAssertEqual(view.visibleSelectedRanges().map(\.row), [1, 2])
        // Extended, it is read again: from where it started, with the new rows.
        click(6, 3, flags: .shift)
        XCTAssertEqual(reads.last.map { [Int($0.0), $0.1, $0.2, $0.3, $0.4] }, [9, 1010, 2, 1012, 6])
        // A move from other rows than the selected ones says nothing about them.
        var other = moved
        other.revision = 4
        other.paneScrollback["w1:p1"] = HerdrPaneScrollback(generation: 11, topRow: scrollback.topRow, minRow: 0, totalRows: 1050, cols: 10,
                                                            viewportRows: 4, isAlternateScreen: false,
                                                            move: HerdrHistoryMove(from: 10, shift: 5))
        TerminalRenderHarness.show(other, in: view)
        XCTAssertTrue(view.visibleSelectedRanges().isEmpty)
        XCTAssertEqual(selected.last, .some(nil))
    }

    /// #561: Select All wants the older lines too, which a pane at the end of an SSH line may not have yet.
    func testSelectAllAsksForTheHistoryOfItsPane() {
        var asked: [String] = []
        show(historySurface(revision: 1, leftTop: 10))
        view.loadHistory = { asked.append($0) }
        view.selectAll(nil)
        XCTAssertEqual(asked, ["w1:p1"])
        // A full-screen program has none.
        TerminalRenderHarness.show(historySurface(revision: 2, leftTop: 0, leftAlt: true), in: view)
        view.selectAll(nil)
        XCTAssertEqual(asked, ["w1:p1"])
    }

    /// The older lines come after Select All: they are selected too, and copied, wherever the old rows went.
    func testSelectAllTakesInTheOlderLinesThatComeAfterIt() {
        var reads: [[Int]] = [], selected: [TerminalSelectedRows?] = []
        func begin(_ surface: HerdrSurface) {
            show(surface)
            view.readSelectedText = { _, generation, r0, c0, r1, c1 in
                reads.append([Int(generation), r0, c0, r1, c1])
                return "text"
            }
            view.onSelectionChanged = { selected.append($0) }
        }
        /// The pane's 4 rows, then the same after 1000 older ones.
        func surfaces(found: Bool) -> (HerdrSurface, HerdrSurface) {
            var after = historySurface(revision: 2, leftTop: 1000, generation: 9, totalRows: 1004)
            after.paneScrollback["w1:p1"]!.move = HerdrHistoryMove(from: 1, shift: 1000, rows: found ? IndexSet(0...3) : IndexSet())
            return (historySurface(revision: 1, leftTop: 0, totalRows: 4), after)
        }
        for found in [true, false] {
            let (before, after) = surfaces(found: found)
            begin(before)
            view.selectAll(nil)
            XCTAssertEqual(selected.last, TerminalSelectedRows(paneID: "w1:p1", generation: 1, rows: 0...3, isAll: true))
            TerminalRenderHarness.show(after, in: view)
            XCTAssertEqual(copied(), "text")
            XCTAssertEqual(reads.last, [9, 0, 0, 1003, 10], "found \(found)")
            XCTAssertEqual(selected.last, TerminalSelectedRows(paneID: "w1:p1", generation: 9, rows: 0...1003, isAll: true))
            // And again, for what a find brings after that.
            var deeper = historySurface(revision: 3, leftTop: 1500, generation: 11, totalRows: 1504)
            deeper.paneScrollback["w1:p1"]!.move = HerdrHistoryMove(from: 9, shift: 500)
            TerminalRenderHarness.show(deeper, in: view)
            XCTAssertEqual(copied(), "text")
            XCTAssertEqual(reads.last, [11, 0, 0, 1503, 10])
            view.clearTerminalSelection()
        }
        // A selection made since is not everything.
        var (before, after) = surfaces(found: true)
        before.revision = 11
        after.revision = 12
        begin(before)
        view.selectAll(nil)
        drag(from: (2, 1), to: (6, 2))
        XCTAssertEqual(selected.last??.isAll, false)
        TerminalRenderHarness.show(after, in: view)
        XCTAssertEqual(selected.last, TerminalSelectedRows(paneID: "w1:p1", generation: 9, rows: 1001...1002))
        // What the program cleared is not selected any more, as before.
        TerminalRenderHarness.show(historySurface(revision: 13, leftTop: 0, generation: 20, totalRows: 4), in: view)
        view.selectAll(nil)
        TerminalRenderHarness.show(historySurface(revision: 14, leftTop: 0, generation: 21, totalRows: 4), in: view)
        XCTAssertTrue(view.visibleSelectedRanges().isEmpty)
        XCTAssertEqual(selected.last, .some(nil))
    }

    /// #561: a selection dragged above the first row asks for the older lines, and goes on when they are there.
    func testDraggingASelectionPastTheTopAsksForTheHistory() {
        var asked: [String] = []
        show(historySurface(revision: 1, leftTop: 0, totalRows: 4))
        view.loadHistory = { asked.append($0) }
        view.mouseDown(with: event(.leftMouseDown, 2, 1))
        view.mouseDragged(with: event(.leftMouseDragged, 2, 0))
        view.performDragAutoscroll()
        XCTAssertEqual(asked, [], "Not above the top")
        view.mouseDown(with: event(.leftMouseDown, 2, 1))
        view.mouseDragged(with: event(.leftMouseDragged, 2, -2))
        view.performDragAutoscroll()
        XCTAssertEqual(asked, ["w1:p1"])
        view.performDragAutoscroll()
        XCTAssertEqual(asked, ["w1:p1"], "Once in a drag, not at every step of it")
        XCTAssertTrue(mouse.isEmpty)
        XCTAssertFalse(view.visibleSelectedRanges().isEmpty, "The selection stays")
        // Another drag may ask again: the first one may have been refused.
        view.mouseUp(with: event(.leftMouseUp, 2, -2))
        view.mouseDown(with: event(.leftMouseDown, 2, 1))
        view.mouseDragged(with: event(.leftMouseDragged, 2, -2))
        view.performDragAutoscroll()
        XCTAssertEqual(asked, ["w1:p1", "w1:p1"])
        var after = historySurface(revision: 2, leftTop: 1000, generation: 9, totalRows: 1004)
        after.paneScrollback["w1:p1"]!.move = HerdrHistoryMove(from: 1, shift: 1000, rows: IndexSet(0...3))
        TerminalRenderHarness.show(after, in: view)
        XCTAssertFalse(view.visibleSelectedRanges().isEmpty)
        view.performDragAutoscroll()
        XCTAssertTrue(mouse.count == 1 && mouse[0].hasPrefix("w1:p1 scrollUp"), "It goes on upwards: \(mouse)")
        view.mouseUp(with: event(.leftMouseUp, 2, -2))
    }

    /// Where the same text was not found, nothing is selected rather than something else.
    func testHistorySelectionGoesWhenItsTextIsNotInTheNewAttachment() {
        show(historySurface(revision: 1, leftTop: 10))
        drag(from: (2, 1), to: (6, 2))
        var moved = historySurface(revision: 2, leftTop: 1009, generation: 9, totalRows: 1050)
        moved.paneScrollback["w1:p1"]!.move = HerdrHistoryMove(from: 1, shift: 1000, rows: IndexSet([10, 11, 13]))
        TerminalRenderHarness.show(moved, in: view)
        XCTAssertTrue(view.visibleSelectedRanges().isEmpty)
    }

    func testDoubleClickReadsSelectedTextOnce() {
        var readCount = 0
        show(historySurface(revision: 1, leftTop: 10))
        view.readSelectedText = { _, _, _, _, _, _ in
            readCount += 1
            return "left"
        }
        click(1, 0, clicks: 2)
        XCTAssertEqual(readCount, 1)
        XCTAssertEqual(copied(), "left")
        XCTAssertEqual(readCount, 1)
    }

    func testClippedObserverPaneSelectAllAndBottomAutoscroll() {
        var readCalls: [(Int, Int, Int, Int)] = []
        // Emulator is 80x24 while this observer pane is 10x4, currently at the bottom (topRow 26 + 24 == 50).
        show(historySurface(revision: 1, leftTop: 26, totalRows: 50, cols: 80, viewportRows: 24))
        view.readSelectedText = { _, _, r0, c0, r1, c1 in
            readCalls.append((r0, c0, r1, c1))
            return "wide-all"
        }
        view.mouseDown(with: event(.leftMouseDown, 2, 1))
        view.mouseDragged(with: event(.leftMouseDragged, 2, 6))
        view.performDragAutoscroll()
        view.mouseUp(with: event(.leftMouseUp, 2, 6))
        XCTAssertTrue(mouse.isEmpty, "Already at emulator bottom even though viewport is shorter")

        view.selectAll(nil)
        XCTAssertEqual(copied(), "wide-all")
        XCTAssertEqual(readCalls.last?.0, 0)
        XCTAssertEqual(readCalls.last?.1, 0)
        XCTAssertEqual(readCalls.last?.2, 49)
        XCTAssertEqual(readCalls.last?.3, 80)
    }

    func testHistorySelectAllSpansScrollbackLazily() {
        var readCalls: [(String, UInt64, Int, Int, Int, Int)] = []
        show(historySurface(revision: 1, leftTop: 20, generation: 7, minRow: 5, totalRows: 80))
        view.readSelectedText = { pane, gen, r0, c0, r1, c1 in
            readCalls.append((pane, gen, r0, c0, r1, c1))
            return "all"
        }
        view.selectAll(nil)
        XCTAssertTrue(readCalls.isEmpty, "Select All must not copy the whole scrollback before Copy")
        XCTAssertEqual(copied(), "all")
        XCTAssertEqual(readCalls.count, 1)
        XCTAssertEqual(readCalls.first?.0, "w1:p1")
        XCTAssertEqual(readCalls.first?.1, 7)
        XCTAssertEqual(readCalls.first?.2, 5)
        XCTAssertEqual(readCalls.first?.3, 0)
        XCTAssertEqual(readCalls.first?.4, 84)
        XCTAssertEqual(readCalls.first?.5, 10)
    }

    func testDragAutoscrollEmitsWheelOnlyForScrollbackPanes() {
        var reads: [(Int, Int, Int, Int)] = []
        show(historySurface(revision: 1, leftTop: 10, totalRows: 50))
        view.readSelectedText = { _, _, r0, c0, r1, c1 in
            reads.append((r0, c0, r1, c1))
            return "auto"
        }
        view.mouseDown(with: event(.leftMouseDown, 2, 2))
        // Drag above the pane's top edge.
        view.mouseDragged(with: event(.leftMouseDragged, 2, -2))
        view.performDragAutoscroll()
        XCTAssertTrue(mouse.contains { $0.hasPrefix("w1:p1 scrollUp") })

        // New surface after scrolling up extends selectionHead to the top visible row.
        TerminalRenderHarness.show(historySurface(revision: 2, leftTop: 8, totalRows: 50), in: view)
        view.mouseUp(with: event(.leftMouseUp, 2, -2))
        XCTAssertEqual(reads.last?.0, 8)
        XCTAssertEqual(reads.last?.2, 12)

        // Drag below the pane's bottom edge.
        mouse = []
        view.mouseDown(with: event(.leftMouseDown, 2, 1))
        view.mouseDragged(with: event(.leftMouseDragged, 2, 6))
        view.performDragAutoscroll()
        XCTAssertTrue(mouse.contains { $0.hasPrefix("w1:p1 scrollDown") })
        TerminalRenderHarness.show(historySurface(revision: 3, leftTop: 12, totalRows: 50), in: view)
        view.mouseUp(with: event(.leftMouseUp, 2, 6))
        XCTAssertEqual(reads.last?.0, 9)
        XCTAssertEqual(reads.last?.2, 15)

        // Alternate screen, mouse-reporting panes, and TUI surfaces (no paneScrollback) never autoscroll.
        mouse = []
        show(historySurface(revision: 3, leftTop: 0, totalRows: 4, leftAlt: true))
        view.mouseDown(with: event(.leftMouseDown, 2, 2))
        view.mouseDragged(with: event(.leftMouseDragged, 2, -2))
        view.performDragAutoscroll()
        view.mouseUp(with: event(.leftMouseUp, 2, -2))
        XCTAssertTrue(mouse.isEmpty)

        show(historySurface(revision: 4, leftTop: 10, mouseReporting: ["w1:p1"]))
        view.mouseDown(with: event(.leftMouseDown, 2, 2, flags: .shift))
        view.mouseDragged(with: event(.leftMouseDragged, 2, -2, flags: .shift))
        view.performDragAutoscroll()
        view.mouseUp(with: event(.leftMouseUp, 2, -2, flags: .shift))
        XCTAssertTrue(mouse.isEmpty)

        show(splitTextSurface())
        view.mouseDown(with: event(.leftMouseDown, 2, 2))
        view.mouseDragged(with: event(.leftMouseDragged, 2, -2))
        view.performDragAutoscroll()
        view.mouseUp(with: event(.leftMouseUp, 2, -2))
        XCTAssertTrue(mouse.isEmpty)
    }
}

/// Native NSEvents travel through keyDown, the pane/popup route and an independent decoder.
@MainActor
final class TerminalKeyInputTests: XCTestCase {
    private func event(_ code: UInt16, _ characters: String, ignoring: String? = nil,
                       flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                      timestamp: 0, windowNumber: 0, context: nil, characters: characters,
                                      charactersIgnoringModifiers: ignoring ?? characters,
                                      isARepeat: repeatKey, keyCode: code))
    }

    func testEverySupportedModifierCombinationReachesPaneAndPopupSpecialKeys() throws {
        let keys: [(UInt16, String, UInt64)] = [(36, "\r", 1), (76, "\r", 1), (48, "\t", 10),
            (53, "\u{1b}", 14), (51, "\u{7f}", 0), (117, "\u{f728}", 12),
            (123, "\u{f702}", 2), (124, "\u{f703}", 3), (125, "\u{f701}", 5),
            (126, "\u{f700}", 4), (115, "\u{f729}", 6), (119, "\u{f72b}", 7),
            (116, "\u{f72c}", 8), (121, "\u{f72d}", 9)]
        for (code, text, wireCode) in keys {
            for mask in 0..<8 {
                var flags: NSEvent.ModifierFlags = []
                if mask & 1 != 0 { flags.insert(.shift) }
                if mask & 2 != 0 { flags.insert(.control) }
                if mask & 4 != 0 { flags.insert(.option) }
                for popup in [false, true] {
                    let input = try route(event(code, text, flags: flags), popup: popup)
                    XCTAssertEqual(input.code, wireCode == 10 && mask & 1 != 0 ? 11 : wireCode)
                    XCTAssertEqual(input.modifiers, UInt8(mask), "keyCode \(code), popup \(popup)")
                }
            }
        }
    }

    func testFunctionKeysReachPaneAndPopupWithTheirModifiers() throws {
        let keys: [(UInt16, String, UInt8)] = [(122, "\u{f704}", 1), (96, "\u{f708}", 5), (111, "\u{f70f}", 12),
                                              (105, "\u{f710}", 13), (0, "\u{f71b}", 24)]
        for (code, text, number) in keys {
            for mask in 0..<8 {
                var flags: NSEvent.ModifierFlags = .function
                if mask & 1 != 0 { flags.insert(.shift) }
                if mask & 2 != 0 { flags.insert(.control) }
                if mask & 4 != 0 { flags.insert(.option) }
                for popup in [false, true] {
                    let input = try route(event(code, text, flags: flags), popup: popup)
                    XCTAssertEqual(input.code, 16)
                    XCTAssertEqual(input.function, number)
                    XCTAssertEqual(input.modifiers, UInt8(mask), "F\(number), popup \(popup)")
                }
            }
        }
        XCTAssertNil(TerminalKeyInput.name(for: try event(96, "\u{f708}", flags: [.command, .function])))
        XCTAssertNil(TerminalKeyInput.name(for: try event(0, "\u{f71c}", flags: .function)), "F25")
    }

    func testBoundFunctionKeysRunAndTheRestReachTheTerminal() throws {
        let view = TerminalRenderHarness.makeView(width: 20, height: 4)
        var sent: [String] = [], actions: [String] = []
        view.sendKey = { key, _ in sent.append(key) }
        view.onShortcut = { actions.append($0) }
        let f5 = try event(96, "\u{f708}", flags: .function)
        let shiftF5 = try event(96, "\u{f708}", flags: [.shift, .function])
        view.keyDown(with: f5)
        view.keyDown(with: shiftF5)
        XCTAssertEqual(sent, ["f5", "shift+f5"])

        sent = []
        view.shortcutMap = HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\nprefix = \"f12\"\nzoom = \"f5\"\n"))
        view.keyDown(with: f5)
        view.keyDown(with: shiftF5)
        XCTAssertEqual(actions, ["zoom"])
        XCTAssertEqual(sent, ["shift+f5"])
        let f12 = try event(111, "\u{f70f}", flags: .function)
        view.keyDown(with: f12)
        view.keyDown(with: f12)
        XCTAssertEqual(sent, ["shift+f5", "f12"], "A function key prefix pressed twice reaches the terminal")
    }

    func testCombinedCharacterModifiersPreserveShiftAndLayoutSymbols() throws {
        let cases: [(UInt16, String, String, NSEvent.ModifierFlags, String, UInt8)] = [
            (0, "\u{1}", "A", [.control, .shift], "a", 3),
            (0, "\u{1}", "a", [.control, .option], "a", 6),
            (0, "\u{1}", "A", [.control, .option, .shift], "a", 7),
            (24, "+", "+", [.control, .shift], "+", 3),
            (24, "+", "+", [.control, .option, .shift], "+", 7),
            (44, "?", "?", [.control, .option, .shift], "?", 7),
            (0, "\u{0}", " ", [.control, .option], " ", 6)
        ]
        for (code, text, ignoring, flags, character, modifiers) in cases {
            for popup in [false, true] {
                let input = try route(event(code, text, ignoring: ignoring, flags: flags), popup: popup)
                XCTAssertEqual(input.character, character)
                XCTAssertEqual(input.modifiers, modifiers)
                XCTAssertEqual(input.kind, 0, "The existing semantic model sends each native repeat as a Press")
                XCTAssertEqual(input.repeatCount, 1)
            }
        }
    }

    func testAgentCtrlBAndRepeatedCustomPrefixReachTheTerminal() throws {
        let view = TerminalRenderHarness.makeView(width: 20, height: 4)
        var keys: [String] = []
        var prefixes: [Bool] = []
        view.sendKey = { key, _ in keys.append(key) }
        view.onPrefixChanged = { prefixes.append($0) }
        let ctrlB = try event(11, "\u{2}", ignoring: "b", flags: .control)
        view.keyDown(with: ctrlB)
        XCTAssertEqual(keys, ["ctrl+b"])
        view.shortcutMap = HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\nprefix = \"ctrl+b\""))
        view.keyDown(with: ctrlB)
        XCTAssertEqual(keys, ["ctrl+b"])
        view.keyDown(with: ctrlB)
        XCTAssertEqual(keys, ["ctrl+b", "ctrl+b"])
        XCTAssertEqual(prefixes, [true, false])
        view.keyDown(with: try event(8, "\u{3}", ignoring: "c", flags: .control))
        XCTAssertEqual(keys.last, "ctrl+c", "The repeated prefix must clear the pending state")
    }

    func testPlainTypingDeadKeysAndCompositionStayWithAppKit() throws {
        XCTAssertNil(TerminalKeyInput.name(for: try event(0, "a")))
        XCTAssertNil(TerminalKeyInput.name(for: try event(0, "A", flags: .shift)))
        XCTAssertNil(TerminalKeyInput.name(for: try event(14, "", ignoring: "e", flags: .option)))
        XCTAssertNil(TerminalKeyInput.name(for: try event(0, "你好", flags: .control)))
        let view = TerminalRenderHarness.makeView(width: 20, height: 4)
        var keys: [String] = [], text: [String] = [], pastes: [String] = []
        view.sendKey = { key, _ in keys.append(key) }
        view.sendText = { value, _ in text.append(value) }
        view.sendPaste = { value, _ in pastes.append(value) }
        view.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(view.hasMarkedText())
        view.keyDown(with: try event(123, "\u{f702}"))
        XCTAssertTrue(keys.isEmpty, "Composition navigation must not reach the pane")
        view.unmarkText()
        view.insertText("日本語 é 😀", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(text.last, "日本語 é 😀", "AppKit may commit the marked text when navigating")
        text.removeAll()
        view.setMarkedText("よ", selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        view.insertText("予", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(view.hasMarkedText(), "Forwarding an IME commit must end composition")
        XCTAssertEqual(text, ["予"])
        view.keyDown(with: try event(124, "\u{f703}", flags: .control))
        XCTAssertEqual(keys, ["ctrl+right"], "Physical input resumes after a commit")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("first\nsecond", forType: .string)
        view.pasteboard = pasteboard
        view.paste(nil)
        XCTAssertEqual(pastes, ["first\nsecond"])
    }

    func testOptionTextAndDeadKeysUseTheInputMethodInsteadOfAltChords() throws {
        for (code, characters, ignoring, flags) in [
            (UInt16(14), "", "e", NSEvent.ModifierFlags.option),
            (14, "´", "e", .option),
            (32, "¨", "u", .option),
            (45, "˜", "n", .option),
            (0, "å", "a", .option),
            (0, "Å", "A", [.option, .shift])
        ] {
            XCTAssertNil(TerminalKeyInput.name(for: try event(code, characters, ignoring: ignoring, flags: flags)))
        }
        let view = TerminalRenderHarness.makeView(width: 20, height: 4)
        var text: [String] = [], keys: [String] = []
        view.sendText = { value, _ in text.append(value) }
        view.sendKey = { value, _ in keys.append(value) }
        // AppKit supplies the composed characters in the next native event.
        for character in ["á", "é", "í", "ó", "ú", "ü", "ñ", "Á"] {
            view.keyDown(with: try event(0, character))
        }
        XCTAssertEqual(text, ["á", "é", "í", "ó", "ú", "ü", "ñ", "Á"])
        XCTAssertTrue(keys.isEmpty)
        view.keyDown(with: try event(123, "\u{f702}", flags: .option))
        XCTAssertEqual(keys, ["alt+left"], "Option navigation remains a terminal chord")
    }

    func testUnmarkTextAloneCommitsMarkedTextOnce() {
        let view = TerminalRenderHarness.makeView(width: 20, height: 4)
        view.string = "Shell output"
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        var text: [String] = []
        view.sendText = { value, _ in text.append(value) }
        let composition = NSAttributedString(string: "日本語 😀")
        view.setMarkedText(composition, selectedRange: NSRange(location: composition.length, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(text.isEmpty)
        view.unmarkText()
        view.unmarkText()
        XCTAssertEqual(text, ["日本語 😀"])
        XCTAssertFalse(view.hasMarkedText())
        XCTAssertEqual(view.string, "Shell output")
    }

    func testDeadKeyPreeditIsReplacedByTheCommittedCharacter() throws {
        let view = TerminalRenderHarness.makeView(width: 20, height: 4)
        let unspecified = NSRange(location: NSNotFound, length: 0)
        let caret = NSRange(location: 1, length: 0)
        view.string = "Shell output"
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        var text: [String] = []
        view.sendText = { value, _ in text.append(value) }
        let cases: [(String, UInt16, String, NSEvent.ModifierFlags)] = [
            ("´", 0, "Á", .shift),
            ("˜", 45, "ñ", []),
            ("´", 49, "´", [])
        ]
        for (accent, code, character, flags) in cases {
            // AppKit displays the dead key as marked text, then handles the next key.
            view.setMarkedText(accent, selectedRange: caret, replacementRange: unspecified)
            XCTAssertTrue(view.hasMarkedText())
            XCTAssertTrue(text.isEmpty)
            view.keyDown(with: try event(code, character, flags: flags))
            XCTAssertEqual(text, [character])
            XCTAssertFalse(view.hasMarkedText())
            XCTAssertEqual(view.string, "Shell output")
            text.removeAll()
        }
    }

    func testNativeCommandAndHerdrShortcutsRunBeforeTerminalMapping() throws {
        let view = TerminalRenderHarness.makeView(width: 20, height: 4)
        var sent: [String] = [], actions: [String] = []
        view.sendKey = { key, _ in sent.append(key) }
        view.sendText = { text, _ in sent.append(text) }
        view.shortcutMap = HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\nzoom = \"ctrl+alt+z\"\n"))
        view.onShortcut = { actions.append($0) }
        view.keyDown(with: try event(6, "z", flags: [.control, .option]))
        XCTAssertEqual(actions, ["zoom"])
        XCTAssertNil(TerminalKeyInput.name(for: try event(8, "c", flags: .command)))
        XCTAssertNil(TerminalKeyInput.name(for: try event(0, "a", flags: [.command, .shift, .option])))
        XCTAssertTrue(sent.isEmpty)
    }

    func testRepeatedNativeEventsAreDeliveredOnceEachAndFocusTargetsTheCurrentPane() throws {
        let view = TerminalRenderHarness.makeView(width: 20, height: 4)
        var sent: [String] = []
        view.sendKey = { key, pane in sent.append("\(pane) \(key)") }
        view.paneID = "w1:p1"
        view.keyDown(with: try event(123, "\u{f702}", flags: [.control, .option]))
        view.paneID = "w1:p2"
        view.keyDown(with: try event(123, "\u{f702}", flags: [.control, .option], repeatKey: true))
        view.keyDown(with: try event(123, "\u{f702}", flags: [.control, .option], repeatKey: true))
        XCTAssertEqual(sent, ["w1:p1 ctrl+alt+left", "w1:p2 ctrl+alt+left", "w1:p2 ctrl+alt+left"])
    }

    /// Opt-in end-to-end probe: a test-only Herdr session runs a raw PTY collector. The
    /// fixture describes native events and independently expected bytes for the child mode.
    func testLiveHerdrKeyboardProbe() async throws {
        guard let path = ProcessInfo.processInfo.environment["WOOLOO_LIVE_KEY_PROBE"] else {
            throw XCTSkip("Set WOOLOO_LIVE_KEY_PROBE to an isolated PTY probe fixture")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let config = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let socket = try XCTUnwrap(config["socket"] as? String)
        let pane = try XCTUnwrap(config["pane"] as? String)
        let cases = try XCTUnwrap(config["cases"] as? [[String: Any]])
        let directory = URL(fileURLWithPath: try XCTUnwrap(config["directory"] as? String))
        let stream = HerdrSurfaceStream()
        let state = LiveKeyProbeState()
        let ready = expectation(description: "live endpoint ready")
        let finished = expectation(description: "live endpoint finished")
        Thread.detachNewThread {
            defer { finished.fulfill() }
            do {
                try stream.run(path: socket, cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                               onReady: { ready.fulfill() }, onSurface: { surface in
                    state.lock.withLock { state.surface = surface }
                })
            } catch { state.lock.withLock { state.failure = error } }
        }
        defer { stream.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        let view = TerminalRenderHarness.makeView(width: 80, height: 24)
        view.paneID = pane
        view.sendKey = { key, id in XCTAssertTrue(stream.sendInput(.key(key), to: id)) }
        view.sendText = { text, id in XCTAssertTrue(stream.sendInput(.text(text), to: id)) }
        view.sendPaste = { text, id in XCTAssertTrue(stream.sendInput(.paste(text), to: id)) }
        view.sendPopupInput = { input, id, _ in XCTAssertTrue(stream.sendPopupInput(input, terminalID: id)) }
        for (index, item) in cases.enumerated() {
            let readyPath = directory.appendingPathComponent("ready-\(index)")
            await waitUntil("the PTY collector is ready: \(index)") { FileManager.default.fileExists(atPath: readyPath.path) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: readyPath.path), "PTY collector not ready: \(index)")
            await waitUntil("a surface") { state.lock.withLock({ state.surface != nil }) }
            let surface = try XCTUnwrap(state.lock.withLock { state.surface })
            view.show(surface)
            XCTAssertEqual(surface.popup != nil, config["popup"] as? Bool ?? false)
            switch item["kind"] as? String ?? "key" {
            case "text": view.insertText(item["text"] as? String ?? "", replacementRange: NSRange(location: NSNotFound, length: 0))
            case "paste":
                let pasteboard = NSPasteboard.withUniqueName()
                pasteboard.setString(item["text"] as? String ?? "", forType: .string)
                view.pasteboard = pasteboard
                view.paste(nil)
                pasteboard.releaseGlobally()
            default:
                let mask = item["modifiers"] as? Int ?? 0
                var flags: NSEvent.ModifierFlags = []
                if mask & 1 != 0 { flags.insert(.shift) }
                if mask & 2 != 0 { flags.insert(.control) }
                if mask & 4 != 0 { flags.insert(.option) }
                let count = item["count"] as? Int ?? 1
                for repeatIndex in 0..<count {
                    view.keyDown(with: try event(UInt16(item["code"] as? Int ?? 0), item["characters"] as? String ?? "",
                                                ignoring: item["ignoring"] as? String, flags: flags, repeatKey: repeatIndex > 0))
                }
            }
            let result = directory.appendingPathComponent("result-\(index).json")
            await waitUntil("the result of \(index)") { FileManager.default.fileExists(atPath: result.path) }
            let resultData = try Data(contentsOf: result)
            let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: resultData) as? [String: Any])
            XCTAssertEqual(decoded["hex"] as? String, item["expected"] as? String, "\(item["name"] ?? index)")
        }
        stream.cancel()
        await fulfillment(of: [finished], timeout: 3)
    }

    private func route(_ event: NSEvent, popup: Bool) throws -> ReferenceKeyInput {
        let view = TerminalRenderHarness.makeView(width: 20, height: 4)
        view.paneID = "w1:p1"
        var received: [Data] = []
        view.sendKey = { key, pane in
            if let frame = SurfaceWriter.paneInput(paneID: pane, event: .key(key)) { received.append(frame) }
        }
        view.sendPopupInput = { input, terminal, _ in
            if let frame = SurfaceWriter.popupInput(terminalID: terminal, event: input) { received.append(frame) }
        }
        if popup {
            var surface = SurfaceModel(width: 20, height: 4).surface
            surface.popup = HerdrPopup(terminalID: "popup-test", title: "Test", width: nil, height: nil,
                                       cols: 1, rows: 1, cells: [SurfaceModel.blank], cursor: nil, hyperlinks: [],
                                       mouseReporting: false, pixelMouse: false, pixelWidth: 0, pixelHeight: 0)
            view.show(surface)
        }
        view.keyDown(with: event)
        XCTAssertEqual(received.count, 1)
        let decoded = try ReferenceKeyInput(try XCTUnwrap(received.first))
        XCTAssertEqual(decoded.tag, popup ? 14 : 13)
        XCTAssertEqual(decoded.id, popup ? "popup-test" : "w1:p1")
        return decoded
    }
}

/// Independent reader of the generation-1 ClientPaneInputEvent::Key wire contract. It does
/// not call SurfaceWriter or reuse its key-name parser/modifier mapping.
struct ReferenceKeyInput {
    let tag: UInt64
    let id: String
    let code: UInt64
    let character: String?
    let function: UInt8?
    let modifiers: UInt8
    let kind: UInt64
    let repeatCount: UInt64

    init(_ data: Data) throws {
        let bytes = Array(data)
        var offset = 0
        func byte() throws -> UInt8 {
            guard offset < bytes.count else { throw CocoaError(.coderReadCorrupt) }
            defer { offset += 1 }
            return bytes[offset]
        }
        func number() throws -> UInt64 {
            let first = try byte()
            guard first >= 251 else { return UInt64(first) }
            let width: Int
            switch first {
            case 251: width = 2
            case 252: width = 4
            case 253: width = 8
            default: throw CocoaError(.coderReadCorrupt)
            }
            var value: UInt64 = 0
            for index in 0..<width { value |= UInt64(try byte()) << (index * 8) }
            return value
        }
        func string() throws -> String {
            let length = Int(try number())
            guard length <= bytes.count - offset else { throw CocoaError(.coderReadCorrupt) }
            defer { offset += length }
            guard let value = String(bytes: bytes[offset..<(offset + length)], encoding: .utf8) else {
                throw CocoaError(.coderReadCorrupt)
            }
            return value
        }
        tag = try number()
        id = try string()
        guard try number() == 1, try number() == 0 else { throw CocoaError(.coderReadCorrupt) }
        code = try number()
        if code == 15 {
            let first = try byte()
            let count = first < 0x80 ? 1 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4
            var utf8 = [first]
            for _ in 1..<count { utf8.append(try byte()) }
            guard let value = String(bytes: utf8, encoding: .utf8), value.unicodeScalars.count == 1 else {
                throw CocoaError(.coderReadCorrupt)
            }
            character = value
        } else { character = nil }
        function = try code == 16 ? byte() : nil
        modifiers = try byte()
        kind = try number()
        repeatCount = try number()
        // shifted_codepoint=None, generated_text=None, tracks_release=true,
        // physical_key_id=None, windows_record=None (the existing synthetic key model).
        guard try byte() == 0, try byte() == 0, try byte() == 1, try byte() == 0,
              try byte() == 0, offset == bytes.count else { throw CocoaError(.coderReadCorrupt) }
    }
}

private final class LiveKeyProbeState: @unchecked Sendable {
    let lock = NSLock()
    var surface: HerdrSurface?
    var failure: Error?
}
