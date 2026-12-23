import AppKit
import XCTest
@testable import wooloo

/// The diff table in an offscreen window (#388): heights and the pass behind them, the scroll anchor, the line
/// selection and copy, accessibility on the row view, and where each glyph is drawn.
@MainActor
final class DiffTableViewTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        MainActor.assumeIsolated {
            windows.forEach { $0.close() }
            windows = []
        }
        super.tearDown()
    }

    private func patch(_ lines: [String], path: String = "a.txt") -> String {
        "diff --git a/\(path) b/\(path)\nnew file mode 100644\n--- /dev/null\n+++ b/\(path)\n@@ -0,0 +1,\(lines.count) @@\n"
            + lines.map { "+\($0)" }.joined(separator: "\n") + "\n"
    }

    private func content(_ text: String, mode: DiffDisplayMode = .split, wraps: Bool = true,
                         collapsed: Set<DiffFileKey> = []) throws -> DiffTableContent {
        let diff = ParsedDiff(text)
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        var inputs = DiffRowInputs()
        inputs.collapsedFiles = collapsed
        return DiffTableContent(diff: diff, items: DiffRows.build(diff, mode: mode, inputs: inputs), mode: mode, wraps: wraps,
                                typography: WoolooTypography(), palette: DiffPalette(theme: theme), collapsedFiles: collapsed)
    }

    private func makeTable(_ content: DiffTableContent, width: CGFloat = 800, height: CGFloat = 400) -> DiffTableView {
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let window = NSWindow(contentRect: table.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false  // ARC owns the window; closing must not release it again
        window.contentView = table
        windows.append(window)
        table.apply(content)
        table.layoutSubtreeIfNeeded()
        table.waitForPass()
        return table
    }

    private func resize(_ table: DiffTableView, to width: CGFloat) {
        table.setFrameSize(NSSize(width: width, height: table.frame.height))
        table.layoutSubtreeIfNeeded()
    }

    private func varied(_ count: Int) -> [String] {
        (0..<count).map { String(repeating: "word\($0 % 7) ", count: 1 + ($0 * 5) % 40) }
    }

    // MARK: #583, names that stay readable and actions only on the active change

    private struct Actions: DiffActions {
        func availability(of action: DiffAction, for target: DiffTarget) -> DiffActionAvailability { .available }
        func offersButton(_ action: DiffAction, for target: DiffTarget) -> Bool { action == .stage || action == .discard }
        func perform(_ action: DiffAction, on target: DiffTarget) async throws {}
    }

    func testAHeadersPathGivesUpItsFolderBeforeItsNameAndNeverReadsLikeAnotherName() {
        func shown(_ path: String, among names: Set<String>, _ width: Int) -> String {
            DiffRowLabels.headerPath(path, names: names, width: Double(width), measure: { Double($0.count) })
        }
        let path = "wooloo/Sources/Review/README.md"
        XCTAssertEqual(shown(path, among: ["README.md"], 40), path)
        XCTAssertEqual(shown(path, among: ["README.md"], 20), "…/Review/README.md")
        XCTAssertEqual(shown(path, among: ["README.md"], 12), "README.md", "the folder gives way first")
        // Names that a middle cut would make alike, down to a width that holds little of them.
        let names: Set<String> = ["ReviewNoteModel.swift", "ReviewNoteMarks.swift", "ReviewNoteTray.swift",
                                  "README.md", "workflow.swift", "word.swift", "aaaaXbbbb.txt", "aaaaYbbbb.txt"]
        for width in [20, 16, 14, 12] {
            let texts = names.map { shown("dir/" + $0, among: names, width) }
            XCTAssertEqual(Set(texts).count, names.count, "\(width): \(texts.sorted())")
            XCTAssertTrue(texts.allSatisfy { $0.count <= width }, "\(width): \(texts.sorted())")
        }
        XCTAssertEqual(shown("a/same.swift", among: ["same.swift"], 10), "same.swift", "the same name may read the same")
    }

    /// The diff at 1000×700 with both sidebars open is about 300 points wide.
    /// The diff at the 850 pt window with both sidebars is 237 pt wide.
    func testAt237PointsTheNameWinsOverTheCountsAndTheButtons() throws {
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let paths = ["wooloo/ReviewNoteModel.swift", "wooloo/ReviewNoteMarks.swift"]
        let names = Set(paths.map { ($0 as NSString).lastPathComponent })
        for width in [237.0, 300, 700] {
            var shown: [Bool: [String]] = [:]
            for path in paths {
                let file = try XCTUnwrap(ParsedDiff("diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n@@ -1 +1 @@\n-x\n+y\n").files.first)
                let header = DiffFileHeaderView(frame: NSRect(x: 0, y: 0, width: width, height: 28))
                // As in Review, with the viewed mark, which takes its room.
                header.configure(file: file, path: path, showsStatus: true, collapsed: false, typography: WoolooTypography(),
                                 palette: DiffPalette(theme: theme), decoration: DiffFileDecoration(canMarkViewed: true), names: names)
                var pressed: [DiffAction] = []
                header.configureActions([.init(action: .stage, enabled: true, reason: nil, subject: "f"),
                                         .init(action: .discard, enabled: true, reason: nil, subject: "f")],
                                        font: .systemFont(ofSize: 11), palette: DiffPalette(theme: theme)) { pressed.append($0) }
                header.onToggleViewed = {}
                let bar = try XCTUnwrap(header.subviews.compactMap { $0 as? DiffActionBar }.first)
                for active in [false, true] {
                    header.isActive = active
                    header.layoutSubtreeIfNeeded()
                    shown[active, default: []].append(header.shownPath)
                    XCTAssertEqual(header.frame.height, 28)
                }
                XCTAssertEqual(bar.isCompact, width < 700, "\(width) \(shown)")
                XCTAssertEqual(bar.subviews.filter { !$0.isHidden }.count, bar.isCompact ? 1 : 2, "\(width)")
                if bar.isCompact {
                    let menu = bar.actionsMenu()
                    XCTAssertEqual(menu.items.map(\.title), ["Stage", "Discard"])
                    XCTAssertEqual(menu.items.map { $0.accessibilityLabel() }, ["Stage f", "Discard f"])
                    XCTAssertEqual(menu.items[1].attributedTitle?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                                   DiffPalette(theme: theme).removedText)
                    menu.performActionForItem(at: 1)
                    XCTAssertEqual(pressed, [.discard])
                }
            }
            for active in [false, true] {
                XCTAssertNotEqual(shown[active]?[0], shown[active]?[1], "\(width) active \(active): \(shown)")
            }
            // Hovering cuts no name anew: at most a path gives way to the whole name.
            for (rest, hovered) in zip(shown[false] ?? [], shown[true] ?? []) {
                XCTAssertTrue(rest == hovered || rest.hasSuffix("/" + hovered), "\(width): \(rest) -> \(hovered)")
            }
            if width == 700 { XCTAssertEqual(shown[false], shown[true], "nothing to cut, so hovering changes no name") }
        }
    }

    func testAt300PointsTwoFilesReadDifferentlyWithAndWithoutTheirButtons() throws {
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let paths = ["wooloo/ReviewNoteModelAndTargets.swift", "wooloo/ReviewNoteMarksAndTargets.swift"]
        let names = Set(paths.map { ($0 as NSString).lastPathComponent })
        for active in [false, true] {
            var shown: [String] = []
            for path in paths {
                let file = try XCTUnwrap(ParsedDiff("diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n@@ -1 +1 @@\n-x\n+y\n").files.first)
                let header = DiffFileHeaderView(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
                header.configure(file: file, path: path, showsStatus: true, collapsed: false, typography: WoolooTypography(),
                                 palette: DiffPalette(theme: theme), names: names)
                header.configureActions([.init(action: .stage, enabled: true, reason: nil, subject: "f"),
                                         .init(action: .discard, enabled: true, reason: nil, subject: "f")],
                                        font: .systemFont(ofSize: 11), palette: DiffPalette(theme: theme)) { _ in }
                header.isActive = active
                header.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(header.bitmapImageRepForCachingDisplay(in: header.bounds))
                header.cacheDisplay(in: header.bounds, to: bitmap)
                shown.append(header.shownPath)
                XCTAssertEqual(header.toolTip, path)
            }
            XCTAssertNotEqual(shown[0], shown[1], "active \(active): \(shown)")
            XCTAssertFalse(shown.contains { $0.hasPrefix("wooloo/") }, "the folder went first: \(shown)")
        }
    }

    func testAChangesButtonsShowOnlyUnderThePointerOrTheSelectionAndRowsKeepTheirHeight() throws {
        var content = try content(patch([String](repeating: "line", count: 3)))
        content.diff = ParsedDiff("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-x\n+y\n@@ -20 +20 @@\n-p\n+q\n")
        content.items = DiffRows.build(content.diff, mode: .unified, inputs: DiffRowInputs())
        let table = makeTable(content, width: 500)
        table.actions = Actions()
        table.table.reloadData()
        table.layoutSubtreeIfNeeded()
        let headers = table.items.indices.filter { table.items[$0].id.kind == .hunkHeader }
        XCTAssertEqual(headers.count, 2)
        func bar(_ row: Int) throws -> NSView {
            let view = try XCTUnwrap(table.table.view(atColumn: 0, row: row, makeIfNecessary: true))
            return try XCTUnwrap(view.subviews.first { $0 is DiffActionBar })
        }
        func shown() throws -> [Bool] { try ([0] + headers).map { try !bar($0).isHidden } }
        let heights = table.heightList
        XCTAssertEqual(try shown(), [false, false, false])
        // The pointer on a line of the first change shows that change's, not the file's or the other's.
        table.hover(row: headers[0] + 1)
        XCTAssertEqual(try shown(), [false, true, false])
        table.hover(row: 0)
        XCTAssertEqual(try shown(), [true, false, false])
        table.hover(row: nil)
        // The keyboard's selection counts.
        XCTAssertTrue(table.selectChange(forward: true))
        XCTAssertTrue(table.selectChange(forward: true))
        XCTAssertEqual(try shown(), [true, false, true])
        table.clearSelection()
        XCTAssertEqual(try shown(), [false, false, false])
        XCTAssertEqual(table.heightList, heights)
        // Assistive technology has every change's actions, buttons or not.
        for row in headers {
            let view = try XCTUnwrap(table.table.rowView(atRow: row, makeIfNecessary: true) as? DiffTableRowView)
            let names = view.accessibilityCustomActions()?.map(\.name) ?? []
            XCTAssertTrue(names.contains { $0.hasPrefix("Stage") } && names.contains { $0.hasPrefix("Discard") }
                          && names.contains { $0.hasPrefix("Add Note") }, "\(names)")
        }
    }

    func testTheFileListGivesWayWhereTheDiffWouldBeTooNarrow() {
        XCTAssertEqual(ReviewFileListLayout.shown(240, in: 990), 240)
        XCTAssertEqual(ReviewFileListLayout.shown(240, in: 550), 230)
        XCTAssertEqual(ReviewFileListLayout.shown(240, in: 400), 160, "never under its minimum")
        XCTAssertEqual(ReviewFileListLayout.shown(520, in: 700), 380)
    }

    /// #397: in an unwrapped diff wider than the viewport, the headers keep their counts and buttons in the
    /// visible width, and follow a horizontal scroll.
    func testHeadersStayInTheVisibleWidthOfAWideDiff() throws {
        for mode in DiffDisplayMode.allCases {
            let table = try makeTable(content(patch([String(repeating: "wide ", count: 120)]), mode: mode, wraps: false))
            let viewport = table.contentView.bounds.width
            let file = try XCTUnwrap(table.table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? DiffFileHeaderView)
            let hunk = try XCTUnwrap(table.table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? DiffHunkHeaderView)
            XCTAssertGreaterThan(file.bounds.width, viewport + 100, "\(mode): the row is wider than the viewport")
            for header in [file, hunk] as [NSView] {
                XCTAssertEqual(header.visibleBand.minX, 0, accuracy: 0.5)
                XCTAssertEqual(header.visibleBand.width, viewport, accuracy: 0.5, "\(mode): counts and buttons end at the visible edge")
            }
            table.contentView.scroll(to: NSPoint(x: 200, y: 0))
            table.reflectScrolledClipView(table.contentView)
            for header in [file, hunk] as [NSView] {
                XCTAssertTrue(header.needsLayout || header.needsDisplay, "\(mode): a horizontal scroll redraws the headers")
                XCTAssertEqual(header.visibleBand.minX, 200, accuracy: 0.5, "\(mode): the band follows the scroll")
            }
        }
    }

    // MARK: Heights

    func testWrappedRowsAreTallerAndTheDocumentIsTheSumOfTheHeights() throws {
        let table = try makeTable(content(patch(varied(60))))
        XCTAssertEqual(table.rowCount, table.heightList.count)
        XCTAssertGreaterThan(table.heightList.max() ?? 0, table.heightList.min() ?? 0)
        XCTAssertEqual(Double(table.table.frame.height), table.heightList.reduce(0, +), accuracy: 1)
    }

    /// #397: with more rows than the synchronous range, narrowing finishes in the background pass. NSTableView
    /// moves its rows but keeps its old frame height, which left the end of a large diff out of scroll reach.
    func testNarrowingALargeDiffKeepsTheTableAsTallAsItsRows() throws {
        let table = try makeTable(content(patch(varied(3000))), width: 1200, height: 800)
        resize(table, to: 900)
        table.waitForPass(timeout: 30)
        let sum = table.heightList.reduce(0, +)
        XCTAssertEqual(Double(table.table.rect(ofRow: table.rowCount - 1).maxY), sum, accuracy: 1)
        XCTAssertEqual(Double(table.table.frame.height), sum, accuracy: 1)
    }

    func testNarrowingTheTableRaisesTheHeights() throws {
        let table = try makeTable(content(patch(varied(60))), width: 900)
        let wide = table.heightList.reduce(0, +)
        resize(table, to: 400)
        table.waitForPass()
        XCTAssertGreaterThan(table.heightList.reduce(0, +), wide)
        XCTAssertEqual(Double(table.table.frame.height), table.heightList.reduce(0, +), accuracy: 1)
    }

    func testAWidthThatArrivesBeforeTheLastPassFinishedWins() throws {
        let table = try makeTable(content(patch(varied(200))), width: 900)
        var held: [@Sendable () -> Void] = []
        table.passExecutor = { work in held.append(work) }
        let middle = try XCTUnwrap(table.content?.items[80].id)
        table.scroll(to: middle, align: .top)
        let top = try XCTUnwrap(table.captureAnchor())
        XCTAssertEqual(top.id, middle)
        resize(table, to: 500)
        resize(table, to: 300)
        XCTAssertGreaterThanOrEqual(held.count, 2, "Each width starts a pass")
        for work in held { work() }  // the first pass finishes after the second began: its width is gone
        table.waitForPass()
        XCTAssertFalse(table.passPending)
        var fresh = DiffRowHeights(rows: try content(patch(varied(200))).items, mode: .split)
        let metrics = DiffRowMetrics(fonts: DiffFonts(WoolooTypography().codeFont), typography: WoolooTypography(), wraps: true)
        XCTAssertEqual(table.heightList, fresh.heights(metrics: metrics, width: Double(table.table.tableColumns[0].width)),
                       "Only the second width's pass was applied")
        XCTAssertEqual(table.captureAnchor()?.id, top.id, "The row that was at the top before the first change still is")
    }

    func testScrollingWhileAPassIsPendingKeepsTheNewPlace() throws {
        let table = try makeTable(content(patch(varied(200))), width: 900)
        var held: [@Sendable () -> Void] = []
        table.passExecutor = { work in held.append(work) }
        resize(table, to: 500)
        let target = try XCTUnwrap(table.rowFrame(of: table.captureAnchor()!.id)).minY + 1500
        table.contentView.scroll(to: NSPoint(x: 0, y: target))
        table.reflectScrolledClipView(table.contentView)
        table.userDidScroll()
        let scrolled = try XCTUnwrap(table.captureAnchor())
        held[0]()
        table.waitForPass()
        XCTAssertEqual(table.captureAnchor()?.id, scrolled.id, "The apply restores the place the user scrolled to")
    }

    func testAnAnchorIsNotKeptByAnApplyThatMovedNothing() throws {
        let table = try makeTable(content(patch(varied(200))), width: 900)
        table.apply(try content(patch(varied(200))))  // the same rows again, as after the sides load
        let middle = try XCTUnwrap(table.content?.items[80].id)
        table.scroll(to: middle, align: .top)
        resize(table, to: 500)  // a sidebar toggle or a divider drag, not a live resize
        table.waitForPass()
        XCTAssertEqual(table.captureAnchor()?.id, middle, "The place the user scrolled to is kept, not the one before")
    }

    func testACollapsedFileKeepsOnlyItsHeaderRow() throws {
        let text = patch(["one", "two"], path: "a.txt") + patch(["three"], path: "b.txt")
        let collapsed = ParsedDiff(text).files[0].key
        let table = try makeTable(content(text, mode: .unified, wraps: false, collapsed: [collapsed]))
        XCTAssertEqual(table.rowCount, 1 + 3, "The header of a, then b's header, hunk and line")
    }

    func testApplyingTheSameRowsAgainKeepsTheHeightsAndReloadsNothing() throws {
        let first = try content(patch(varied(60)))
        let table = makeTable(first)
        let heights = table.heightList
        let reloads = table.reloadCount
        table.apply(try content(patch(varied(60))))
        XCTAssertEqual(table.reloadCount, reloads, "The same rows are not reloaded")
        XCTAssertEqual(table.heightList, heights)
        XCTAssertFalse(table.passPending)
        table.apply(try content(patch(varied(61))))
        XCTAssertEqual(table.reloadCount, reloads + 1, "New rows are")
    }

    // MARK: Selection and copy

    private func copying(_ table: DiffTableView) -> () -> String? {
        var copied: String?
        table.effects = DiffTableEffects(copyToPasteboard: { copied = $0 })
        return { copied }
    }

    private func point(of row: Int, in table: DiffTableView, x: CGFloat = 200) -> CGPoint {
        let rect = table.table.rect(ofRow: row)
        return CGPoint(x: x, y: rect.midY)
    }

    func testClickShiftClickAndCopyLines() throws {
        let table = try makeTable(content(patch(["a", "b", "c", "d"]), mode: .unified, wraps: false))
        let copied = copying(table)
        // Rows: file header, hunk header, then the four lines.
        table.mouseDown(at: point(of: 2, in: table), extending: false)
        XCTAssertFalse(table.selection.isEmpty)
        table.mouseDown(at: point(of: 4, in: table), extending: true)
        table.performCopy(.lines)
        XCTAssertEqual(copied(), "a\nb\nc")
        table.mouseDown(at: point(of: 0, in: table), extending: false)
        XCTAssertTrue(table.selection.isEmpty, "A click on a header clears the selection")
    }

    func testAShiftClickInAnotherFileChangesNothing() throws {
        let text = patch(["a", "b"], path: "a.txt") + patch(["c", "d"], path: "b.txt")
        let table = try makeTable(content(text, mode: .unified, wraps: false))
        // Rows: header a, hunk, a, b, header b, hunk, c, d.
        table.mouseDown(at: point(of: 2, in: table), extending: false)
        let before = table.selection
        table.mouseDown(at: point(of: 7, in: table), extending: true)
        XCTAssertEqual(table.selection, before, "The selection stays in its file and is not replaced")
    }

    func testRightClickOutsideTheSelectionSelectsThatLineFirst() throws {
        let table = try makeTable(content(patch(["a", "b", "c"]), mode: .unified, wraps: false))
        table.mouseDown(at: point(of: 2, in: table), extending: false)
        let menu = try XCTUnwrap(table.menu(at: point(of: 4, in: table)))
        XCTAssertEqual(table.selection.selectedLines(in: DiffLineIndex(table.content!.diff)).count, 1)
        XCTAssertEqual(menu.items.map(\.title), ["Copy Lines", "Copy Old Side", "Copy New Side", "Copy Hunk Patch"])
        XCTAssertFalse(menu.items[1].isEnabled, "An added line has no old side")
    }

    func testKeysMoveAndExtendTheSelection() throws {
        let table = try makeTable(content(patch(["a", "b", "c"]), mode: .unified, wraps: false))
        let copied = copying(table)
        XCTAssertTrue(table.move(by: 1, extending: false))
        XCTAssertTrue(table.move(by: 1, extending: true))
        table.performCopy(.lines)
        XCTAssertEqual(copied(), "a\nb")
        table.selectAllInFile()
        table.performCopy(.lines)
        XCTAssertEqual(copied(), "a\nb\nc")
        table.clearSelection()
        XCTAssertTrue(table.selection.isEmpty)
    }

    func testAPatchOfAFileThatIsNotUTF8IsUnavailable() throws {
        let bytes = Data(patch(["x"]).utf8.dropLast()) + Data([0xE9, 0x0A])
        let text = ParsedDiff(bytes)
        XCTAssertFalse(text.files[0].isLossless)
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let table = makeTable(DiffTableContent(diff: text, items: DiffRows.build(text, mode: .unified), mode: .unified, wraps: false,
                                           typography: WoolooTypography(), palette: DiffPalette(theme: theme)))
        table.selectAllInFile()
        XCTAssertEqual(table.availability(of: .patch), .unavailable(reason: DiffCopy.notUTF8Reason))
        XCTAssertTrue(table.availability(of: .lines).isAvailable)
    }

    // MARK: Accessibility

    func testTheRowViewCarriesTheLabelAndTheSelectedState() throws {
        let table = try makeTable(content(patch(["hello"]), mode: .unified, wraps: false))
        table.mouseDown(at: point(of: 2, in: table), extending: false)
        let row = try XCTUnwrap(table.table.rowView(atRow: 2, makeIfNecessary: true) as? DiffTableRowView)
        XCTAssertEqual(row.accessibilityLabel(), "Line 1 added: hello")
        XCTAssertTrue(row.isAccessibilitySelected())
        XCTAssertEqual(row.accessibilityRole(), .row)
        let line = try XCTUnwrap(table.table.view(atColumn: 0, row: 2, makeIfNecessary: true))
        XCTAssertFalse(line.isAccessibilityElement(), "The content view is not a second element")
        XCTAssertEqual(table.selectedRowViews().count, 1)
    }

    func testAssistiveTechnologySelectsRows() throws {
        let table = try makeTable(content(patch(["a", "b", "c"]), mode: .unified, wraps: false))
        let first = try XCTUnwrap(table.table.rowView(atRow: 2, makeIfNecessary: true) as? DiffTableRowView)
        let last = try XCTUnwrap(table.table.rowView(atRow: 4, makeIfNecessary: true) as? DiffTableRowView)
        table.selectRows([first, last])
        XCTAssertEqual(table.selection.selectedLines(in: DiffLineIndex(table.content!.diff)).count, 3)
    }

    // MARK: Drawing

    /// Which cell columns have ink, from a bitmap of a line row.
    private func inkColumns(_ text: String, columns: Int = 24) throws -> Set<Int> {
        let table = try makeTable(content(patch([text]), mode: .unified, wraps: false), width: 900, height: 200)
        let view = try XCTUnwrap(table.table.view(atColumn: 0, row: 2, makeIfNecessary: true) as? DiffLineView)
        view.frame = NSRect(x: 0, y: 0, width: 900, height: 20)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let fonts = DiffFonts(WoolooTypography().codeFont)
        let metrics = DiffRowMetrics(fonts: fonts, typography: WoolooTypography(), wraps: false)
        let textX = metrics.unifiedTextX(digits: 3)
        // The bitmap has the display's pixels, two to a point on a Retina one, and the cells are in points.
        let scale = Double(bitmap.pixelsWide) / Double(view.bounds.width)
        var result: Set<Int> = []
        for column in 0..<columns {
            let x0 = Int((textX + Double(column) * metrics.cellWidth) * scale)
            let x1 = Int((textX + Double(column + 1) * metrics.cellWidth) * scale)
            inks: for x in x0..<x1 {
                for y in 0..<bitmap.pixelsHigh where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 {
                    result.insert(column)
                    break inks
                }
            }
        }
        return result
    }

    func testGlyphsSitAtTheirCellsEvenAfterATabAtColumnOne() throws {
        // i, a tab of four cells, i: the second i is at column 5, nothing between.
        let columns = try inkColumns("i\ti")
        XCTAssertTrue(columns.contains(0))
        XCTAssertTrue(columns.contains(5))
        XCTAssertTrue(columns.isDisjoint(with: [1, 2, 3, 4]), "\(columns.sorted())")
        XCTAssertFalse(columns.contains(6))
    }

    func testOperatorsKeepOneGlyphPerCell() throws {
        // "->" "!=" "===" are plain glyphs at their cells, not ligatures that merge them.
        let columns = try inkColumns("-> != ===")
        for column in [0, 1, 3, 4, 6, 7, 8] { XCTAssertTrue(columns.contains(column), "column \(column) in \(columns.sorted())") }
        XCTAssertFalse(columns.contains(10), "Nothing is drawn past the last cell: \(columns.sorted())")
    }

    func testARightToLeftOverrideIsDrawnAsItsEscapeAndNeverReorders() throws {
        // a, U+202E (drawn as \u{202E}: 8 cells, columns 1...8), b at column 9.
        let columns = try inkColumns("a\u{202E}b")
        XCTAssertTrue(columns.contains(0))
        XCTAssertTrue(columns.contains(9), "b is after the escape, in logical order: \(columns.sorted())")
        XCTAssertFalse(columns.contains(11))
        for column in 1...8 { XCTAssertTrue(columns.contains(column), "The escape has ink in cell \(column)") }
    }

    func testAControlCharacterIsDrawnAsAOneCellSymbol() throws {
        let columns = try inkColumns("a\u{1B}b")
        XCTAssertTrue([0, 1, 2].allSatisfy(columns.contains), "\(columns.sorted())")
        XCTAssertFalse(columns.contains(4))
    }
}
