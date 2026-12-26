import AppKit

// The diff table (epic #385, D1, issue #388): an NSTableView of reused row views whose heights are
// arithmetic (`DiffRowHeights`), with a line selection of our own (`DiffSelection`), no native text
// selection, copy commands, and a scroll anchor that survives a resize or a refresh. All of AppKit stays
// in this file and `DiffRowViews`: `DiffTableController` (below) exposes only ids, selections and rects.

// MARK: - Inputs and effects

/// What the table shows and how.
struct DiffTableContent {
    var diff: ParsedDiff
    var items: [DiffRowItem]
    var mode: DiffDisplayMode
    /// Whether long lines wrap or scroll sideways: one option for both modes (issue #395).
    var wraps: Bool
    var typography: WoolooTypography
    var palette: DiffPalette
    var collapsedFiles: Set<DiffFileKey> = []
    /// The file header's path when it is not the file's own (the settings comparison names its file).
    var pathOverride: String? = nil
    var showsFileStatus = true
}

/// Side effects of the table, so tests can replace the pasteboard.
struct DiffTableEffects {
    var copyToPasteboard: (String) -> Void = { text in
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

enum DiffScrollAlignment { case top, center, nearest }

/// The row at the top of the viewport and how far into it the viewport starts, for putting the same row
/// back after a width change or a refresh. `index` is where it was, for a row that no longer exists.
struct DiffTopRowAnchor: Equatable {
    var id: DiffRowID
    var offset: CGFloat
    var index: Int
}

/// Lets a pass over the rows ask, from its thread, whether a newer width has replaced it.
final class DiffPassToken: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    @discardableResult
    func advance() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

private final class WeakTable: @unchecked Sendable {
    weak var table: DiffTableView?
    init(_ table: DiffTableView) { self.table = table }
}

// MARK: - Controller

/// What the owner (the file diff view today, the review surface in #390) binds commands to. It says nothing
/// about AppKit: its inputs and results are ids, selections and rects, so the table behind it can change.
@MainActor
final class DiffTableController {
    fileprivate weak var table: DiffTableView?

    var selection: DiffSelection { table?.selection ?? DiffSelection() }
    var rowCount: Int { table?.rowCount ?? 0 }

    @discardableResult
    func move(by offset: Int, extending: Bool) -> Bool { table?.move(by: offset, extending: extending) ?? false }
    func selectAll() { table?.selectAllInFile() }
    func clearSelection() { table?.clearSelection() }
    func select(_ id: DiffLineID) { table?.select(id) }
    /// Selects the line and scrolls to it (a find match).
    func reveal(_ id: DiffLineID) { table?.reveal(id) }
    func availability(of kind: DiffCopyKind) -> DiffCopyAvailability {
        table?.availability(of: kind) ?? .unavailable(reason: DiffCopy.nothingSelectedReason)
    }
    func copy(_ kind: DiffCopyKind) { table?.performCopy(kind) }
    /// Scrolls to the row; false when there is no table or it has no such row (a review tab not shown has no table).
    @discardableResult
    func scroll(to id: DiffRowID, align: DiffScrollAlignment = .nearest) -> Bool { table?.scroll(to: id, align: align) ?? false }
    func nextHunk() { table?.jump(toKind: .hunkHeader, forward: true) }
    func previousHunk() { table?.jump(toKind: .hunkHeader, forward: false) }
    func nextFile() { table?.jump(toKind: .fileHeader, forward: true) }
    func previousFile() { table?.jump(toKind: .fileHeader, forward: false) }
    func rowFrame(of id: DiffRowID) -> CGRect? { table?.rowFrame(of: id) }
    /// Gives the keyboard back to the table, after a button acted.
    func focus() { table?.focusTable() }

    // The review's keyboard (#394).

    /// The diff table is the first responder of its key window. Reported to `onKeyboardChange`.
    private(set) var hasKeyboard = false
    var onKeyboardChange: (Bool) -> Void = { _ in }
    /// The table took a new diff (its rows and line index are the new ones).
    var onContentChanged: () -> Void = {}
    /// The lines of the selection, in patch order.
    var selectedLines: [DiffLineID] { table?.selectedLines ?? [] }
    /// The selection changed: `origin` says who moved it (a person, the review's own selection of a change, or VoiceOver).
    var onSelectionChanged: (_ origin: DiffSelectionOrigin) -> Void = { _ in }
    /// Return in the table: the file and line of the selection's head.
    var onOpenAtLine: (DiffFileKey, Int) -> Void = { _, _ in }
    @discardableResult
    func openAtSelection() -> Bool { table?.openAtSelection() ?? false }
    /// A key of stage, unstage or discard reached the table because its menu item was off: the review says why.
    var onActionKey: ((DiffAction) -> Void)?
    /// Set by the host, which owns the expansion state.
    var expansion: DiffExpansionControl?
    /// The file and hunk of the row at the top of the view changed (a scroll, a new diff): where the reader is (#417 N5).
    var onTopRowChanged: (_ file: DiffFileKey, _ hunk: DiffHunkID?) -> Void = { _, _ in }

    fileprivate func setKeyboard(_ has: Bool) {
        guard has != hasKeyboard else { return }
        hasKeyboard = has
        onKeyboardChange(has)
    }

    /// Selects the changed lines of the next or previous hunk, across files. False at the ends.
    @discardableResult
    func selectChange(forward: Bool) -> Bool { table?.selectChange(forward: forward) ?? false }
    /// Selects the first change of the next or previous file.
    @discardableResult
    func selectFile(forward: Bool) -> Bool { table?.selectFile(forward: forward) ?? false }
    /// Selects the changed lines of a hunk and scrolls its header to the top; `origin` is `.review` for the review's own.
    @discardableResult
    func select(hunk: DiffHunkID, origin: DiffSelectionOrigin = .person) -> Bool { table?.select(hunk: hunk, origin: origin) ?? false }
    func selectFileHeader(_ key: DiffFileKey) { table?.scroll(to: DiffRowID(file: key, kind: .fileHeader, hunk: nil), align: .top) }
    /// The hunk of the selection's head, if any.
    var selectedHunk: DiffHunkID? { selection.head?.hunk }
    var canExpandContext: Bool { selectedHunk.map { expansion?.canExpandAfter($0) ?? false } ?? false }
    /// The selected file's reveals; with nothing selected, every reveal, so context revealed with the mouse (which
    /// selects nothing) can be folded from the menu (#435).
    var canCollapseContext: Bool {
        guard let file = selection.head?.file else { return expansion?.canCollapseAll() ?? false }
        return expansion?.canCollapse(file) ?? false
    }
    /// One step below the selected hunk.
    @discardableResult
    func expandContext() -> Bool { selectedHunk.map { expansion?.expandAfter($0) ?? false } ?? false }
    /// Folds every reveal of the selected file, or every reveal when nothing is selected.
    @discardableResult
    func collapseContext() -> Bool {
        guard let file = selection.head?.file else { return expansion?.collapseAll() ?? false }
        return expansion?.collapse(file) ?? false
    }
    /// Expand All Files and Collapse All Files: whether some file would change, and doing it.
    func canFoldAllFiles(collapsed: Bool) -> Bool { expansion?.canFoldAllFiles(collapsed) ?? false }
    @discardableResult
    func foldAllFiles(collapsed: Bool) -> Bool { expansion?.foldAllFiles(collapsed) ?? false }
    var topRowAnchor: DiffTopRowAnchor? { table?.captureAnchor() }
    func restore(_ anchor: DiffTopRowAnchor) { table?.restore(anchor) }
}

extension DiffTableView {
    /// Hands the controller this table. It lives here so the controller's own API says nothing about AppKit.
    func bind(_ controller: DiffTableController) {
        controller.table = self
        boundController = controller
    }
}

// MARK: - The table

@MainActor
final class DiffTableView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation {
    // Called by the owner.
    var onSelectionChange: (DiffSelection) -> Void = { _ in }
    var onToggleFile: (DiffFileKey) -> Void = { _ in }
    var onReveal: (DiffGap) -> Void = { _ in }
    /// One step of a gap from one end; and folding a file's revealed lines (#417 F8). Nil offers neither.
    var onStep: ((DiffGap, DiffExpansion.Direction) -> Void)?
    var onFoldContext: ((DiffFileKey) -> Void)?
    var onVisibleFiles: (Set<DiffFileKey>) -> Void = { _ in }
    /// What acts on the diff (stage, unstage, discard): asked for each header's buttons and the context menu.
    /// The owner bumps its inputs revision when availability changes, so the rows are configured again.
    var actions: any DiffActions = NoDiffActions()
    var onAction: (DiffAction, DiffTarget) -> Void = { _, _ in }
    /// The review's viewed toggle, which only the review has: it decides whether a file header offers a viewed action to
    /// assistive technology (issue #396). A viewed mark is not a `DiffAction`: it has no availability and no undo.
    var onToggleViewed: ((DiffFileKey) -> Void)?
    /// The line counts the file listing knows for a file (nil where unknown), for the rotors' stand-ins of files whose
    /// patch the table does not hold. A collapsed file with its patch loaded counts its own lines.
    var fileCounts: (DiffFileKey) -> (additions: Int, deletions: Int)? = { _ in nil }
    /// A file whose changes exist but whose patch is not read yet, so the table shows its header alone. Binary, too large,
    /// submodule and struck-out files are not that: they have no text changes to find.
    var isNotLoaded: (DiffFileKey) -> Bool = { _ in false }
    /// A rotor landed on a file whose patch is not read: asks the owner to read it.
    var onNeedsPatch: (DiffFileKey) -> Void = { _ in }
    /// The review's own undo manager. The table answers the Edit menu with it (see `DiffNSTable`): the window's
    /// `undoManager` is not a way in, because a window that was asked once keeps the manager it made.
    var reviewUndoManager: UndoManager?
    /// The review is the focused document of its window. Only then does the table use `reviewUndoManager`, so a
    /// review that is on screen but not focused leaves undo to the notebook or editor that is.
    var undoIsFocused = false
    fileprivate weak var boundController: DiffTableController?
    private var keyObservers: [NSObjectProtocol] = []
    /// Who is selecting now: the person, except while the review selects a change or VoiceOver moves through a rotor.
    private var selectionOrigin = DiffSelectionOrigin.person
    /// Tells VoiceOver which element has the cursor, and whether VoiceOver is running: replaced by tests.
    var accessibilityPoster: (_ element: Any) -> Void = { NSAccessibility.post(element: $0, notification: .focusedUIElementChanged) }
    var isVoiceOverEnabled: () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
    var effects = DiffTableEffects()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach { NotificationCenter.default.removeObserver($0) }
        keyObservers = []
        if let window {
            // The keyboard is the table's only while its window is the key window: a window that resigns key
            // leaves a first responder that no key reaches.
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                keyObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reportKeyboard() }
                })
            }
        }
        reportKeyboard()
    }

    override func removeFromSuperview() {
        super.removeFromSuperview()
        boundController?.setKeyboard(false)
    }

    /// Tells the controller whether the table has the keyboard now.
    fileprivate func reportKeyboard(resigning: Bool = false) {
        let has = !resigning && window?.isKeyWindow == true && window?.firstResponder === table
        boundController?.setKeyboard(has)
    }

    func focusTable() { window?.makeFirstResponder(table) }
    /// Runs a pass over all the rows' heights off the main thread. Tests replace it to hold a pass back.
    var passExecutor: (@escaping @Sendable () -> Void) -> Void = { work in DispatchQueue.global(qos: .userInitiated).async(execute: work) }

    let table = DiffNSTable()
    /// The three rotors (Files, Changes, Changed Lines), made once: a rotor holds its search delegate weakly.
    /// The rotors' landing waits for the end of the run-loop turn (see `DiffRotors.swift`); a test replaces the scheduler.
    var rotorScheduler: (@escaping () -> Void) -> Void = { work in DispatchQueue.main.async(execute: work) }
    var rotorLandingToken = 0
    private(set) lazy var rotorSearches: [DiffRotorSearch] = DiffAccessibilityModel.RotorKind.allCases.map { DiffRotorSearch(kind: $0, table: self) }
    private(set) lazy var rotors: [NSAccessibilityCustomRotor] = rotorSearches.map {
        NSAccessibilityCustomRotor(label: $0.kind.name, itemSearchDelegate: $0)
    }
    private(set) var content: DiffTableContent?
    private var fonts = DiffFonts(NSFont.monospacedSystemFont(ofSize: 12, weight: .regular))
    private var metrics: DiffRowMetrics?
    private(set) var items: [DiffRowItem] = []
    private var heights = DiffRowHeights(rows: [], mode: .unified)
    private(set) var heightList: [Double] = []
    private(set) var rowIndex: [DiffRowID: Int] = [:]
    private var lineRow: [DiffLineID: Int] = [:]
    private var lineIndex = DiffLineIndex(ParsedDiff(""))
    /// Git's header line of every hunk, built with `lineIndex`, so a hunk row's tooltip is a lookup while scrolling (#417).
    private var rawHeaders: [DiffHunkID: String] = [:]
    private var maxDigits = 3
    private var widestCells = 0
    /// How far an unwrapped Split scrolls sideways; 0 in every other layout (design 1).
    private(set) var splitRange = 0.0
    /// The clip view's width when the headers were last told about the visible band.
    private var lastClipWidth: CGFloat = 0
    /// The table's own width, which decides the effective display mode (design 2). It is the scroll view's frame:
    /// no scroller and no content changes it. The owner may answer by changing the rows, so it is called after the
    /// layout pass that measured it, never inside it.
    var onWidth: (Double) -> Void = { _ in }
    private var lastReportedWidth: CGFloat = -1
    private(set) var selection = DiffSelection()
    /// The row under the pointer, whose change shows its actions (#583).
    private(set) var hoveredRow: Int?
    /// Where the pointer is in the window, wherever it is on the screen; tests put it somewhere.
    var pointerInWindow: (NSWindow) -> CGPoint = { $0.mouseLocationOutsideOfEventStream }
    /// Whether the window is the one under the pointer, and not another over it.
    var pointerIsOver: (NSWindow) -> Bool = {
        $0.isVisible && NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == $0.windowNumber
    }
    /// The hunks and files with a selected line, whose actions show too.
    private var selectedHunks: Set<DiffHunkID> = []
    private var selectedFiles: Set<DiffFileKey> = []
    /// The names of the files shown, which no two headers may make read alike.
    private var fileNames: Set<String> = []
    private var selectedSet: Set<DiffLineID> = []
    private var lastWidth: CGFloat = 0
    private var lastVisibleFiles: Set<DiffFileKey> = []
    private let passToken = DiffPassToken()
    private(set) var passPending = false
    private var pendingAnchor: DiffTopRowAnchor?
    private var isRestoring = false
    private var isChangingHeights = false
    private var lastClipOrigin = CGPoint.zero

    var rowCount: Int { items.count }

    // MARK: Setup

    override init(frame: NSRect) {
        super.init(frame: frame)
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        borderType = .noBorder
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("diff"))
        column.resizingMask = []
        column.minWidth = 10
        column.width = 10
        table.addTableColumn(column)
        table.owner = self
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.allowsColumnSelection = false
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.backgroundColor = .clear
        table.style = .plain
        table.focusRingType = .none
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.setAccessibilityLabel("Diff")
        documentView = table
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged), name: NSView.boundsDidChangeNotification,
                                               object: contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(userScrolled), name: NSScrollView.didLiveScrollNotification,
                                               object: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: Content

    /// Shows `content`: new rows, a new mode, a new font or just a new palette. The row at the top stays
    /// at the top, and the selection follows its lines into the new diff.
    func apply(_ content: DiffTableContent) {
        let previous = self.content
        let names = Set(content.diff.files.map { ($0.path as NSString).lastPathComponent })
        // The same set is kept, so the headers see at once that it did not change.
        if names != fileNames { fileNames = names }
        hoveredRow = nil
        if previous == nil || previous?.typography != content.typography {
            fonts = DiffFonts(content.typography.codeFont)
        }
        // Only the theme, palette or colours changed: the same rows with the same text keep their heights and
        // the table reloads just the rows on screen.
        let reusable = previous.map { Self.sameLayout(old: items, new: content.items, previous: $0, content: content) } ?? false
        self.content = content
        if reusable {
            items = content.items
            lineIndex = DiffLineIndex(content.diff)
            rawHeaders = Self.rawHeaders(of: content.diff)
            if let previous { selection = selection.remapped(from: previous.diff, to: content.diff) }
            selectionBookkeeping()
            reloadVisibleRows()
            reportVisibleFiles()
            hoverUnderPointer()
            boundController?.onContentChanged()
            return
        }
        // The row at the top is put back after the new rows are laid out; the reusable path above moves nothing.
        if pendingAnchor == nil { pendingAnchor = captureAnchor() }
        metrics = DiffRowMetrics(fonts: fonts, typography: content.typography, wraps: content.wraps)
        items = content.items
        heights = DiffRowHeights(rows: items, mode: content.mode)
        rowIndex = [:]
        lineRow = [:]
        rowIndex.reserveCapacity(items.count)
        var digits = 3
        for (index, item) in items.enumerated() {
            rowIndex[item.id] = index
            switch item.id.kind {
            case .line(let id): lineRow[id] = index
            case .pair(let old, let new):
                if let old { lineRow[old] = index }
                if let new { lineRow[new] = index }
            default: break
            }
            switch item.row {
            case .line(_, let value), .pair(_, _, let value): digits = max(digits, value)
            default: break
            }
        }
        maxDigits = digits
        widestCells = content.wraps ? 0 : heights.widest()
        lineIndex = DiffLineIndex(content.diff)
        rawHeaders = Self.rawHeaders(of: content.diff)
        if let previous { selection = selection.remapped(from: previous.diff, to: content.diff) }
        selectionBookkeeping()
        defer { boundController?.onContentChanged() }
        let estimate = metrics?.lineHeight(rows: 1) ?? 17
        heightList = items.map { item in
            switch item.row {
            case .file: metrics?.fileHeaderHeight ?? 30
            case .hunk: metrics?.hunkHeaderHeight ?? 20
            case .gap: metrics?.gapHeight ?? 22
            case .line, .pair: estimate
            }
        }
        reloadCount += 1
        isChangingHeights = true
        table.reloadData()
        applyColumnWidth()
        isChangingHeights = false
        relayoutHeights()
        reportVisibleFiles()
    }

    /// How many times the table reloaded every row, which a refresh with the same rows must not do.
    private(set) var reloadCount = 0

    private static func sameLayout(old: [DiffRowItem], new: [DiffRowItem], previous: DiffTableContent, content: DiffTableContent) -> Bool {
        guard previous.mode == content.mode, previous.wraps == content.wraps, previous.typography == content.typography,
              old.count == new.count else { return false }
        for (a, b) in zip(old, new) {
            guard a.id == b.id else { return false }
            switch (a.row, b.row) {
            case (.file, .file), (.hunk, .hunk): continue
            case (.gap(_, let x), .gap(_, let y)): if x != y { return false }
            case (.line(let x, let d), .line(let y, let e)):
                if x.text != y.text || x.missingNewline != y.missingNewline || d != e { return false }
            case (.pair(let xo, let xn, let d), .pair(let yo, let yn, let e)):
                if xo?.text != yo?.text || xn?.text != yn?.text || xo?.missingNewline != yo?.missingNewline
                    || xn?.missingNewline != yn?.missingNewline || d != e { return false }
            default: return false
            }
        }
        return true
    }

    private func reloadVisibleRows() {
        let visible = table.rows(in: contentView.bounds)
        guard visible.length > 0 else { return }
        let rows = IndexSet(integersIn: visible.location..<min(items.count, visible.location + visible.length))
        table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0))
        for row in rows {
            if let rowView = table.rowView(atRow: row, makeIfNecessary: false) as? DiffTableRowView { configure(rowView, row: row) }
        }
    }

    private func configure(_ rowView: DiffTableRowView, row: Int) {
        let item = items[row]
        rowView.rowIdentity = item.id
        if let diff = content?.diff {
            rowView.rowLabel = DiffRowLabels.label(for: item, in: diff, collapsed: content?.collapsedFiles ?? [])
        }
        let state = rowSelection(item)
        rowView.isLineSelected = state.old || state.new
        rowView.customActions = { [weak self] in self?.headerAccessibilityActions(for: item) ?? [] }
        if case .file(let file) = item.row {
            let key = file.key
            rowView.onPress = { [weak self] in self?.onToggleFile(key) }
        } else {
            rowView.onPress = nil
        }
    }

    // MARK: Width and heights

    /// `tile` runs after the clip view has its new size, from `setFrameSize` and not from a layout pass.
    override func tile() {
        super.tile()
        let width = contentView.bounds.width
        if width != lastWidth {
            lastWidth = width
            if metrics != nil, !items.isEmpty {
                applyColumnWidth()
                relayoutHeights()
            }
        }
        if !items.isEmpty { reportVisibleFiles() }
        if frame.width != lastReportedWidth {
            lastReportedWidth = frame.width
            let measured = Double(frame.width)
            Task { @MainActor [weak self] in self?.onWidth(measured) }
        }
    }

    private func applyColumnWidth() {
        guard let metrics, let column = table.tableColumns.first else { return }
        let viewport = contentView.bounds.width
        var width = viewport
        var range = 0.0
        if let content, !content.wraps {
            if content.mode == .unified {
                let text = metrics.unifiedTextX(digits: maxDigits) + Double(widestCells) * metrics.cellWidth + DiffRowMetrics.trailingPadding
                width = max(viewport, CGFloat(text))
            } else {
                // Split: the separator stays in the middle of the viewport and the sides share one offset, so the
                // column is only as much wider as the widest line overflows one side.
                range = DiffSplitLayout.scrollRange(widestCells: widestCells, maxDigits: maxDigits, viewport: Double(viewport), metrics: metrics)
                width = viewport + CGFloat(range)
            }
        }
        // The clip view blits on scroll, which would drag the gutters and the separator along until the rows
        // redraw: an unwrapped Split redraws instead (design 1).
        contentView.copiesOnScroll = range == 0
        if range != splitRange {
            splitRange = range
            reloadVisibleRows()
        }
        if column.width != width {
            column.width = width
            table.setFrameSize(NSSize(width: width, height: table.frame.height))
        }
    }

    /// The width the rows are laid out in.
    private var rowWidth: Double { Double(table.tableColumns.first?.width ?? lastWidth) }

    /// Heights for the new width or rows: the rows near the viewport at once and the rest in a pass off
    /// the main thread, which a newer call cancels. The anchor is the one captured before the first change
    /// and is put back after each apply.
    private func relayoutHeights() {
        guard let metrics, !items.isEmpty else {
            pendingAnchor = nil
            return
        }
        if pendingAnchor == nil { pendingAnchor = captureAnchor() }
        let generation = passToken.advance()
        let width = rowWidth
        let range = syncRange()
        let fresh = heights.heights(of: range, metrics: metrics, width: width)
        for (offset, value) in zip(range, fresh) { heightList[offset] = value }
        notifyHeightsChanged()
        restoreAnchor()
        hoverUnderPointer()
        guard metrics.wraps else {
            // Unwrapped rows are one line each: nothing is left to compute, and a pass started while wrapping
            // is stale.
            passPending = false
            finishAnchor()
            return
        }
        passPending = true
        let model = heights
        let token = passToken
        let weakSelf = WeakTable(self)
        passExecutor { @Sendable in
            var local = model
            guard let result = local.heights(metrics: metrics, width: width, isCancelled: { token.current != generation }) else { return }
            let finished = local
            DispatchQueue.main.async {
                MainActor.assumeIsolated { weakSelf.table?.finishPass(generation, heights: result, model: finished) }
            }
        }
    }

    private func finishPass(_ generation: Int, heights result: [Double], model: DiffRowHeights) {
        guard generation == passToken.current, result.count == items.count else { return }
        heights = model
        heightList = result
        passPending = false
        notifyHeightsChanged()
        restoreAnchor()
        finishAnchor()
        hoverUnderPointer()
    }

    /// The rows in the viewport and a viewport's worth above and below.
    private func syncRange() -> Range<Int> {
        let count = items.count
        let visible = table.rows(in: contentView.bounds)
        guard visible.length > 0 else { return 0..<min(count, 120) }
        let margin = visible.length
        return max(0, visible.location - margin)..<min(count, visible.location + visible.length + margin)
    }

    private func notifyHeightsChanged() {
        isChangingHeights = true
        defer { isChangingHeights = false }
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count))
        NSAnimationContext.endGrouping()
        settleRowGeometry()
    }

    /// After `noteHeightOfRows`, NSTableView places the rows it has not measured one by one at estimated
    /// offsets, so on a large diff the end could be out of reach and rows drawn in the wrong place (#425).
    /// Asking for each row's rect makes it take every height; the document then ends where the rows do.
    private func settleRowGeometry() {
        guard let last = items.indices.last else { return }
        for row in 0...last { _ = table.rect(ofRow: row) }
        let bottom = table.rect(ofRow: last).maxY
        if abs(table.frame.height - bottom) > 0.5 { table.setFrameSize(NSSize(width: table.frame.width, height: bottom)) }
    }

    /// The anchor is released once no pass is pending and no live resize is going on.
    private func finishAnchor() {
        if !passPending, !inLiveResize { pendingAnchor = nil }
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        pendingAnchor = captureAnchor()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        finishAnchor()
    }

    // MARK: Anchor

    func captureAnchor() -> DiffTopRowAnchor? {
        guard !items.isEmpty else { return nil }
        let top = contentView.bounds.minY
        var row = table.row(at: CGPoint(x: 1, y: top))
        if row < 0 { row = top <= 0 ? 0 : items.count - 1 }
        row = min(max(row, 0), items.count - 1)
        return DiffTopRowAnchor(id: items[row].id, offset: top - table.rect(ofRow: row).minY, index: row)
    }

    /// The row an anchor's row is now: the same row, or, after a change of mode (a line row and a split pair
    /// have different ids), the row that holds the same line.
    private func rowHolding(_ id: DiffRowID) -> Int? {
        if let row = rowIndex[id] { return row }
        switch id.kind {
        case .line(let line): return lineRow[line]
        case .pair(let old, let new): return new.flatMap { lineRow[$0] } ?? old.flatMap { lineRow[$0] }
        default: return nil
        }
    }

    func restore(_ anchor: DiffTopRowAnchor) {
        guard !items.isEmpty else { return }
        let found = rowHolding(anchor.id)
        let row = found ?? min(anchor.index, items.count - 1)
        let offset = rowIndex[anchor.id] == nil ? 0 : anchor.offset
        scrollToY(table.rect(ofRow: row).minY + offset)
    }

    private func restoreAnchor() {
        if let pendingAnchor { restore(pendingAnchor) }
    }

    private func scrollToY(_ y: CGFloat) {
        let maximum = max(0, table.frame.height - contentView.bounds.height)
        let target = min(max(y, 0), maximum)
        guard abs(target - contentView.bounds.minY) > 0.01 else { return }
        isRestoring = true
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: target))
        reflectScrolledClipView(contentView)
        isRestoring = false
        lastClipOrigin = contentView.bounds.origin
        hoverUnderPointer()
    }

    /// The user scrolled: if a pass is pending, later applies keep this place, not the one before.
    @objc private func userScrolled(_ notification: Notification) { userDidScroll() }

    func userDidScroll() {
        if passPending || inLiveResize { pendingAnchor = captureAnchor() }
    }

    @objc private func clipBoundsChanged(_ notification: Notification) {
        guard !isRestoring else { return }
        // A change of origin that is neither ours nor a height change is the user's scroll (a scroller drag, the
        // keys); a change of size, as in a live resize, is not.
        let origin = contentView.bounds.origin
        defer { lastClipOrigin = origin }
        if !isChangingHeights, origin != lastClipOrigin { userDidScroll() }
        // Another row is under the pointer now.
        if origin != lastClipOrigin { hoverUnderPointer() }
        if origin.x != lastClipOrigin.x || contentView.bounds.width != lastClipWidth {
            lastClipWidth = contentView.bounds.width
            let split = content?.mode == .split && content?.wraps == false
            table.enumerateAvailableRowViews { rowView, _ in
                for subview in rowView.subviews {
                    switch subview {
                    // The halves follow the visible rect: every visible row draws its whole self again.
                    case let line as DiffLineView where split: line.needsDisplay = true
                    // Headers keep their text and buttons in the visible width.
                    case is DiffFileHeaderView, is DiffHunkHeaderView:
                        subview.needsLayout = true
                        subview.needsDisplay = true
                    default: break
                    }
                }
                if split { rowView.needsDisplay = true }
            }
        }
        reportVisibleFiles()
    }

    private func reportVisibleFiles() {
        let visible = table.rows(in: contentView.bounds)
        guard visible.length > 0 else { return }
        reportTopRow()
        var keys: Set<DiffFileKey> = []
        for row in visible.location..<min(items.count, visible.location + visible.length) { keys.insert(items[row].id.file) }
        guard keys != lastVisibleFiles else { return }
        lastVisibleFiles = keys
        onVisibleFiles(keys)
    }

    private var lastTopRow: (file: DiffFileKey, hunk: DiffHunkID?)?

    /// Tells the controller which file and hunk are at the top, only when they change.
    private func reportTopRow() {
        guard let id = captureAnchor()?.id else { return }
        if let last = lastTopRow, last.file == id.file, last.hunk == id.hunk { return }
        lastTopRow = (id.file, id.hunk)
        boundController?.onTopRowChanged(id.file, id.hunk)
    }

    // MARK: Scrolling

    @discardableResult
    func scroll(to id: DiffRowID, align: DiffScrollAlignment) -> Bool {
        guard let row = rowIndex[id] else { return false }
        defer { reportVisibleFiles() }
        let rect = table.rect(ofRow: row)
        let visible = contentView.bounds
        switch align {
        case .top: scrollToY(rect.minY)
        case .center: scrollToY(rect.midY - visible.height / 2)
        case .nearest:
            if rect.minY < visible.minY { scrollToY(rect.minY) } else if rect.maxY > visible.maxY { scrollToY(rect.maxY - visible.height) }
        }
        userDidScroll()
        return true
    }

    // MARK: Changes and files by keyboard (#394)

    var selectedLines: [DiffLineID] { selection.selectedLines(in: lineIndex) }

    /// The hunk to go on from when nothing is selected: the last hunk header at or above the top row going
    /// forward, the first at or below it going back, so the first press lands on the next one the way `jump` did.
    private func originHunk(forward: Bool) -> DiffHunkID? {
        let top = captureAnchor()?.index ?? 0
        let headers = items.indices.filter { items[$0].id.kind == .hunkHeader }
        let row = forward ? headers.last(where: { $0 <= top }) : headers.first(where: { $0 >= top })
        return row.flatMap { items[$0].id.hunk }
    }

    @discardableResult
    func selectChange(forward: Bool) -> Bool {
        guard let diff = content?.diff else { return false }
        let origin = selection.head?.hunk ?? originHunk(forward: forward)
        guard let target = DiffNavigation.change(from: origin, forward: forward, in: diff) else { return false }
        return select(hunk: target, origin: .person)
    }

    @discardableResult
    func selectFile(forward: Bool) -> Bool {
        guard let diff = content?.diff else { return false }
        let origin = selection.head?.file ?? originHunk(forward: forward)?.file
        guard let target = DiffNavigation.file(from: origin, forward: forward, in: diff, selected: selection.head?.hunk) else { return false }
        return select(hunk: target, origin: .person)
    }

    @discardableResult
    func select(hunk: DiffHunkID, origin: DiffSelectionOrigin) -> Bool {
        guard let diff = content?.diff, let range = DiffNavigation.selection(of: hunk, in: diff) else { return false }
        selectionOrigin = origin
        defer { selectionOrigin = .person }
        selection.click(range.anchor)
        selection.extend(to: range.head)
        selectionChanged()
        let header = DiffRowID(file: hunk.file, kind: .hunkHeader, hunk: hunk)
        scroll(to: header, align: .top)
        // Only a person's own move tells VoiceOver; the review's and VoiceOver's own would steal or echo the cursor (design 4).
        if origin.postsFocus(voiceOverEnabled: isVoiceOverEnabled()) { postFocus(onRow: header) }
        return true
    }

    /// Tells VoiceOver the row has the cursor: the row's view is made first, since a row scrolled into view may not exist yet.
    private func postFocus(onRow id: DiffRowID) {
        guard let row = rowIndex[id] else { return }
        table.layoutSubtreeIfNeeded()
        if let view = table.rowView(atRow: row, makeIfNecessary: true) { accessibilityPoster(view) }
    }

    /// The file and line the selection's head is on, for Open File at Line.
    func openAtSelection() -> Bool {
        guard let head = selection.head, let line = content?.diff.line(head) else { return false }
        boundController?.onOpenAtLine(head.file, line.newNumber ?? line.oldNumber ?? 1)
        return true
    }

    func jump(toKind kind: DiffRowID.Kind, forward: Bool) {
        guard !items.isEmpty else { return }
        let top = captureAnchor()?.index ?? 0
        let candidates = items.indices.filter { items[$0].id.kind == kind }
        let target = forward ? candidates.first { $0 > top } : candidates.last { $0 < top }
        if let target { scroll(to: items[target].id, align: .top) }
    }

    func rowFrame(of id: DiffRowID) -> CGRect? {
        rowIndex[id].map { table.rect(ofRow: $0) }
    }

    // MARK: Selection

    private func selectionBookkeeping() {
        selectedSet = Set(selection.selectedLines(in: lineIndex))
        selectedHunks = Set(selectedSet.compactMap(\.hunk))
        selectedFiles = Set(selectedSet.map(\.file))
        refreshActiveHeaders()
    }

    // MARK: The active change

    /// The pointer is over `row`, or over none.
    func hover(row: Int?) {
        let row = row.flatMap { items.indices.contains($0) ? $0 : nil }
        guard row != hoveredRow else { return }
        hoveredRow = row
        refreshActiveHeaders()
    }

    /// Asks the pointer where it is, as after a scroll or a change of heights moved the rows under it.
    private func hoverUnderPointer() {
        guard let window = table.window else { return }
        let point = table.convert(pointerInWindow(window), from: nil)
        // The window server is asked only for a pointer that is on the rows: this runs at each step of a scroll.
        guard table.visibleRect.contains(point), pointerIsOver(window) else { return hover(row: nil) }
        hover(row: table.row(at: point))
    }

    private func isActive(_ item: DiffRowItem) -> Bool {
        let hovered = hoveredRow.flatMap { items.indices.contains($0) ? items[$0].id : nil }
        switch item.id.kind {
        case .fileHeader: return hovered == item.id || selectedFiles.contains(item.id.file)
        case .hunkHeader:
            guard let hunk = item.id.hunk else { return false }
            return hovered?.hunk == hunk || selectedHunks.contains(hunk)
        default: return false
        }
    }

    private func refreshActiveHeaders() {
        // The table keeps rows alive off screen too, and may scroll to them next.
        table.enumerateAvailableRowViews { _, row in
            guard self.items.indices.contains(row) else { return }
            switch self.table.view(atColumn: 0, row: row, makeIfNecessary: false) {
            case let view as DiffFileHeaderView: view.isActive = self.isActive(self.items[row])
            case let view as DiffHunkHeaderView: view.isActive = self.isActive(self.items[row])
            default: break
            }
        }
    }

    private func selectionChanged() {
        boundController?.onSelectionChanged(selectionOrigin)
        selectionBookkeeping()
        // Off-screen rows that are alive too: selecting a change scrolls to it after this.
        table.enumerateAvailableRowViews { _, row in
            if self.items.indices.contains(row) { self.refreshSelection(ofRow: row) }
        }
        NSAccessibility.post(element: table, notification: .selectedRowsChanged)
        onSelectionChange(selection)
    }

    private func refreshSelection(ofRow row: Int) {
        let state = rowSelection(items[row])
        if let rowView = table.rowView(atRow: row, makeIfNecessary: false) as? DiffTableRowView {
            rowView.isLineSelected = state.old || state.new
        }
        if let line = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? DiffLineView { line.selected = state }
    }

    private func rowSelection(_ item: DiffRowItem) -> DiffRowSelection {
        guard !selectedSet.isEmpty else { return DiffRowSelection() }
        switch item.id.kind {
        case .line(let id):
            let value = selectedSet.contains(id)
            return DiffRowSelection(old: value, new: value)
        case .pair(let old, let new):
            return DiffRowSelection(old: old.map(selectedSet.contains) ?? false, new: new.map(selectedSet.contains) ?? false)
        default:
            return DiffRowSelection()
        }
    }

    func clearSelection(origin: DiffSelectionOrigin = .person) {
        guard !selection.isEmpty else { return }
        selectionOrigin = origin
        defer { selectionOrigin = .person }
        selection.clear()
        selectionChanged()
    }

    func select(_ id: DiffLineID, origin: DiffSelectionOrigin = .person) {
        selectionOrigin = origin
        defer { selectionOrigin = .person }
        selection.click(id)
        selectionChanged()
    }

    func reveal(_ id: DiffLineID) {
        select(id)
        if let row = lineRow[id] {
            table.scrollRowToVisible(row)
            userDidScroll()
        }
    }

    @discardableResult
    func move(by offset: Int, extending: Bool) -> Bool {
        let moved = selection.move(by: offset, extending: extending, in: lineIndex)
        guard moved else { return false }
        selectionChanged()
        if let head = selection.head, let row = lineRow[head] {
            table.scrollRowToVisible(row)
            userDidScroll()
        }
        return true
    }

    /// Every line of the file the head is in, or of the first file.
    func selectAllInFile() {
        let file = selection.head?.file ?? lineIndex.entries.first?.file
        let lines = lineIndex.entries.filter { $0.file == file }
        guard let first = lines.first, let last = lines.last else { return }
        selection.click(first.id)
        selection.extend(to: last.id)
        selectionChanged()
    }

    // MARK: Mouse and keys (called by DiffNSTable)

    func lineID(at point: CGPoint) -> (row: Int, line: DiffLineID?)? {
        let row = table.row(at: point)
        guard row >= 0, row < items.count else { return nil }
        var side = DiffAnchor.Side.new
        if case .pair = items[row].id.kind, let line = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? DiffLineView {
            side = line.side(atX: point.x)
        }
        return (row, DiffSelection.line(in: items[row], side: side))
    }

    func mouseDown(at point: CGPoint, extending: Bool) {
        guard let hit = lineID(at: point), let line = hit.line else {
            clearSelection()
            return
        }
        if extending, !selection.isEmpty {
            // A shift-click in another file does nothing: a selection stays in one file.
            if selection.extend(to: line) { selectionChanged() }
            return
        }
        selection.click(line)
        selectionChanged()
    }

    func mouseDragged(to point: CGPoint) {
        guard let hit = lineID(at: point), let line = hit.line, selection.extend(to: line) else { return }
        selectionChanged()
    }

    /// Returns whether the key was handled; unhandled keys go on to the responder chain.
    fileprivate func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 125, 126:
            // ⌥↑ and ⌥↓ go by hunk, as the commands do; the others by line.
            if flags == .option {
                if !selectChange(forward: event.keyCode == 125) { NSSound.beep() }
                return true
            }
            guard flags.subtracting(.shift).isEmpty else { return false }
            move(by: event.keyCode == 125 ? 1 : -1, extending: flags.contains(.shift))
            return true
        case 36, 76:
            // Return opens the file at the selected line; with nothing selected it is not ours.
            guard flags.isEmpty, !event.isARepeat else { return false }
            return openAtSelection()
        case 51:
            // ⌘⌫ that the menu left unhandled (nothing to discard here): the review says why.
            guard flags == .command, let handler = boundController?.onActionKey else { return false }
            handler(.discard)
            return true
        case 53:
            guard flags.isEmpty, !selection.isEmpty else { return false }
            clearSelection()
            return true
        default:
            // ⌘Y and ⇧⌘Y the menu left unhandled: the review says why, or what to select.
            if (flags == .command || flags == [.command, .shift]), event.charactersIgnoringModifiers?.lowercased() == "y",
               let handler = boundController?.onActionKey {
                handler(flags == .command ? .stage : .unstage)
                return true
            }
            // ⌥⌘N the menu left unhandled (nothing selected, or whitespace ignored): the review says why.
            if flags == [.option, .command], event.charactersIgnoringModifiers?.lowercased() == "n",
               let handler = boundController?.onActionKey {
                handler(.addNote)
                return true
            }
            if flags == .command, event.charactersIgnoringModifiers == "a" {
                selectAllInFile()
                return true
            }
            return false
        }
    }

    // MARK: Copy and menu

    func availability(of kind: DiffCopyKind) -> DiffCopyAvailability {
        guard let diff = content?.diff else { return .unavailable(reason: DiffCopy.nothingSelectedReason) }
        return DiffCopy.availability(kind, selection: selection.selectedLines(in: lineIndex), in: diff)
    }

    func performCopy(_ kind: DiffCopyKind) {
        guard let diff = content?.diff,
              let text = DiffCopy.text(kind, selection: selection.selectedLines(in: lineIndex), in: diff) else { return }
        effects.copyToPasteboard(text)
    }

    @objc func copy(_ sender: Any?) { performCopy(.lines) }
    @objc private func copyLines(_ sender: Any?) { performCopy(.lines) }
    @objc private func copyOldSide(_ sender: Any?) { performCopy(.oldSide) }
    @objc private func copyNewSide(_ sender: Any?) { performCopy(.newSide) }
    @objc private func copyPatch(_ sender: Any?) { performCopy(.patch) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copyLines(_:)), #selector(copy(_:)): availability(of: .lines).isAvailable
        case #selector(copyOldSide(_:)): availability(of: .oldSide).isAvailable
        case #selector(copyNewSide(_:)): availability(of: .newSide).isAvailable
        case #selector(copyPatch(_:)): availability(of: .patch).isAvailable
        default: true
        }
    }

    /// The buttons a target gets: the actions the view does not offer at all (no reason) are left out; the others
    /// are shown, off with their reason when they cannot run.
    private func actionItems(for target: DiffTarget, subject: String) -> [DiffActionBar.Item] {
        [DiffAction.stage, .unstage, .discard, .addNote].compactMap { action -> DiffActionBar.Item? in
            guard actions.offersButton(action, for: target) else { return nil }
            switch actions.availability(of: action, for: target) {
            case .available: return DiffActionBar.Item(action: action, enabled: true, reason: nil, subject: subject)
            case .unavailable(let reason?): return DiffActionBar.Item(action: action, enabled: false, reason: reason, subject: subject)
            case .unavailable(nil): return nil
            }
        }
    }

    /// "hunk 2 of 5 in a.txt": what a button's VoiceOver label ends with.
    /// Git's header line of the hunk a row names: the tooltip of its header view.
    private func rawHeader(of id: DiffHunkID) -> String? { rawHeaders[id] }

    /// The ends a gap can grow from by a step: none when one step shows it all (its own button does that), up only
    /// before the first hunk, down only after the last.
    nonisolated static func stepDirections(of gap: DiffGap, in diff: ParsedDiff, count: Int) -> [DiffExpansion.Direction] {
        guard count > DiffExpansion.stepSize, diff.files.indices.contains(gap.file) else { return [] }
        let hunks = diff.files[gap.file].hunks.count
        if gap.hunk == 0 { return [.up] }
        if gap.hunk >= hunks { return [.down] }
        return [.up, .down]
    }

    nonisolated static func rawHeaders(of diff: ParsedDiff) -> [DiffHunkID: String] {
        var result: [DiffHunkID: String] = [:]
        for file in diff.files { for hunk in file.hunks where result[hunk.id] == nil { result[hunk.id] = hunk.header } }
        return result
    }

    private func hunkSubject(_ id: DiffHunkID) -> String {
        guard let file = content?.diff.files.first(where: { $0.key == id.file }),
              let index = file.hunks.firstIndex(where: { $0.id == id }) else { return "hunk" }
        return "hunk \(index + 1) of \(file.hunks.count) in \(file.path)"
    }

    /// The custom actions of a file or hunk header row: the actions its buttons have that the diff's actions allow right
    /// now, asked when VoiceOver asks. Each goes through `onAction`, as a click does, so it announces and undoes the same.
    fileprivate func headerAccessibilityActions(for item: DiffRowItem) -> [NSAccessibilityCustomAction] {
        var viewed: Bool?
        if onToggleViewed != nil {
            if case .file(let decoration)? = item.decoration { viewed = decoration.viewed } else { viewed = false }
        }
        return DiffRowActionSpecs.specs(for: item, viewed: viewed).compactMap { spec in
            switch spec.kind {
            case .action(let action, let target):
                guard actions.availability(of: action, for: target).isAvailable else { return nil }
                return NSAccessibilityCustomAction(name: spec.name) { [weak self] in
                    self?.onAction(action, target)
                    return true
                }
            case .markViewed(let key):
                return NSAccessibilityCustomAction(name: spec.name) { [weak self] in
                    self?.onToggleViewed?(key)
                    return true
                }
            }
        }
    }

    /// The actions on the selected lines, for assistive technology (the table's custom actions).
    fileprivate func selectionAccessibilityActions() -> [NSAccessibilityCustomAction] {
        let target = DiffTarget.lines(selection.selectedLines(in: lineIndex))
        return [DiffAction.stage, .unstage, .discard, .addNote].compactMap { action in
            guard actions.availability(of: action, for: target).isAvailable else { return nil }
            let lines = selection.selectedLines(in: lineIndex).count
            let name = action == .addNote ? "Add Note on \(lines == 1 ? "line" : "\(lines) lines")"
                : "\(DiffActionBar.title(action)) \(lines == 1 ? "line" : "\(lines) lines")"
            return NSAccessibilityCustomAction(name: name) { [weak self] in
                self?.onAction(action, target)
                return true
            }
        }
    }

    @objc private func runMenuAction(_ sender: NSMenuItem) {
        guard let action = DiffAction(rawValue: sender.representedObject as? String ?? "") else { return }
        onAction(action, .lines(selection.selectedLines(in: lineIndex)))
    }

    /// A right-click on a line outside the selection selects that line first.
    func menu(at point: CGPoint) -> NSMenu? {
        guard let hit = lineID(at: point), let line = hit.line else { return nil }
        if !selectedSet.contains(line) {
            selection.click(line)
            selectionChanged()
        }
        let lines = selection.selectedLines(in: lineIndex)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let patchTitle = content.map { DiffCopy.patchTitle(selection: lines, in: $0.diff) } ?? DiffCopyKind.patch.title
        for (title, kind, action) in [("Copy Lines", DiffCopyKind.lines, #selector(copyLines(_:))),
                                      ("Copy Old Side", .oldSide, #selector(copyOldSide(_:))),
                                      ("Copy New Side", .newSide, #selector(copyNewSide(_:))),
                                      (patchTitle, .patch, #selector(copyPatch(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            switch availability(of: kind) {
            case .available: item.isEnabled = true
            case .unavailable(let reason):
                item.isEnabled = false
                item.toolTip = reason
            }
            menu.addItem(item)
        }
        let target = DiffTarget.lines(lines)
        var acting: [NSMenuItem] = []
        for action in [DiffAction.stage, .unstage, .discard, .addNote] {
            let title = action == .addNote ? "Add Note…"
                : lines.count == 1 ? "\(DiffActionBar.title(action)) Line" : "\(DiffActionBar.title(action)) Lines"
            let item = NSMenuItem(title: title, action: #selector(runMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            switch actions.availability(of: action, for: target) {
            case .available: item.isEnabled = true
            case .unavailable(let reason?):
                item.isEnabled = false
                item.toolTip = reason
            case .unavailable(nil): continue
            }
            acting.append(item)
        }
        if !acting.isEmpty {
            menu.addItem(.separator())
            acting.forEach(menu.addItem)
        }
        return menu
    }

    // MARK: Accessibility

    func selectedRowViews() -> [NSAccessibilityRow] {
        var result: [NSAccessibilityRow] = []
        for row in items.indices {
            let state = rowSelection(items[row])
            guard state.old || state.new, let view = table.rowView(atRow: row, makeIfNecessary: true) as? DiffTableRowView else { continue }
            result.append(view)
        }
        return result
    }

    /// Assistive technology selects rows: the first and last given become the anchor and the head.
    func selectRows(_ rows: [NSAccessibilityRow]) {
        let indexes = rows.compactMap { ($0 as? DiffTableRowView)?.rowIdentity }.compactMap { rowIndex[$0] }.sorted()
        guard let first = indexes.first, let last = indexes.last else {
            clearSelection()
            return
        }
        func line(_ row: Int, side: DiffAnchor.Side) -> DiffLineID? { DiffSelection.line(in: items[row], side: side) }
        guard let start = line(first, side: .old) ?? line(first, side: .new),
              let end = line(last, side: .new) ?? line(last, side: .old) else { return }
        selectionOrigin = .assistive
        defer { selectionOrigin = .person }
        selection.click(start)
        selection.extend(to: end)
        selectionChanged()
    }

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        row < heightList.count ? CGFloat(heightList[row]) : 20
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let identifier = NSUserInterfaceItemIdentifier("row")
        let rowView = (tableView.makeView(withIdentifier: identifier, owner: nil) as? DiffTableRowView) ?? {
            let view = DiffTableRowView()
            view.identifier = identifier
            return view
        }()
        configure(rowView, row: row)
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let content, let metrics, row < items.count else { return nil }
        let item = items[row]
        let palette = content.palette
        func reuse<V: NSView>(_ name: String, make: () -> V) -> V {
            let identifier = NSUserInterfaceItemIdentifier(name)
            if let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? V { return view }
            let view = make()
            view.identifier = identifier
            return view
        }
        switch item.row {
        case .file(let file):
            let view = reuse("file") { DiffFileHeaderView(frame: .zero) }
            let key = file.key
            view.onToggle = { [weak self] in self?.onToggleFile(key) }
            view.onToggleViewed = onToggleViewed == nil ? nil : { [weak self] in self?.onToggleViewed?(key) }
            view.onFoldContext = onFoldContext == nil ? nil : { [weak self] in self?.onFoldContext?(key) }
            var decoration = DiffFileDecoration()
            if case .file(let value)? = item.decoration { decoration = value }
            if file.hunks.isEmpty, let counts = fileCounts(key) {
                decoration.listedAdditions = counts.additions
                decoration.listedDeletions = counts.deletions
            }
            view.configure(file: file, path: content.pathOverride ?? file.path, showsStatus: content.showsFileStatus,
                           collapsed: content.collapsedFiles.contains(key), typography: content.typography, palette: palette,
                           decoration: decoration, names: fileNames)
            view.isActive = isActive(item)
            let target = DiffTarget.file(key)
            view.configureActions(actionItems(for: target, subject: "file \(file.path)"), font: NSFont.systemFont(ofSize: content.typography.secondary),
                                  palette: palette) { [weak self] action in self?.onAction(action, target) }
            return view
        case .hunk(let title):
            let view = reuse("hunk") { DiffHunkHeaderView(frame: .zero) }
            var staged = DiffStagedState.none
            if case .hunk(let value)? = item.decoration { staged = value.staged }
            view.isActive = isActive(item)
            view.configure(title: title, raw: item.id.hunk.flatMap { rawHeader(of: $0) } ?? title, font: fonts.regular, palette: palette, staged: staged)
            if let hunk = item.id.hunk {
                let target = DiffTarget.hunk(hunk)
                view.configureActions(actionItems(for: target, subject: hunkSubject(hunk)), font: NSFont.systemFont(ofSize: content.typography.secondary),
                                      palette: palette) { [weak self] action in self?.onAction(action, target) }
            } else {
                view.configureActions([], font: fonts.regular, palette: palette) { _ in }
            }
            return view
        case .gap(let gap, let count):
            let view = reuse("gap") { DiffGapView(frame: .zero) }
            view.onReveal = { [weak self] in self?.onReveal(gap) }
            view.onStep = { [weak self] direction in self?.onStep?(gap, direction) }
            view.configure(count: count, directions: onStep == nil ? [] : Self.stepDirections(of: gap, in: content.diff, count: count),
                           typography: content.typography, palette: palette)
            return view
        case .line, .pair:
            let view = reuse("line") { DiffLineView(frame: .zero) }
            view.configure(item: item, metrics: metrics, fonts: fonts, palette: palette, wraps: content.wraps,
                           splitRange: splitRange, selected: rowSelection(item))
            return view
        }
    }

    // MARK: Testing

    /// Runs until no pass is pending, for tests that use the default executor.
    func waitForPass(timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while passPending, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }
}

// MARK: - NSTableView subclass

/// The table without its own selection: clicks, drags and keys go to the owner, which keeps a line
/// selection, and a right-click gets the copy menu.
final class DiffNSTable: NSTableView {
    fileprivate weak var owner: DiffTableView?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        owner?.hover(row: row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        owner?.hover(row: row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        owner?.hover(row: nil)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { owner?.reportKeyboard() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { owner?.reportKeyboard(resigning: true) }
        return resigned
    }

    /// The review's manager while the review is the focused document and this table has the keyboard.
    private var reviewManager: UndoManager? { owner.flatMap { $0.undoIsFocused ? $0.reviewUndoManager : nil } }
    override var undoManager: UndoManager? { reviewManager ?? super.undoManager }

    // Edit > Undo and Redo reach the first responder before the window, so the review's own steps ("Undo Stage Hunk")
    // are found whenever the table has the keyboard, whatever the window has already answered. A text field of the
    // review (the find bar) is another first responder with its own field editor, so its text keeps its own undo.
    @objc func undo(_ sender: Any?) { reviewManager?.undo() }
    @objc func redo(_ sender: Any?) { reviewManager?.redo() }

    /// A review that is not the focused document does not claim Undo and Redo, so they reach whatever is next in the
    /// responder chain.
    override func responds(to selector: Selector!) -> Bool {
        if selector == #selector(undo(_:)) || selector == #selector(redo(_:)) { return reviewManager != nil }
        return super.responds(to: selector)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        // The first click of a double click selects; the second opens (below). ⌘-click acts as a plain click.
        owner?.mouseDown(at: convert(event.locationInWindow, from: nil), extending: event.modifierFlags.contains(.shift))
        // A double click opens the file at the line it selected, as Return does.
        if event.clickCount == 2, !event.modifierFlags.contains(.shift) { _ = owner?.openAtSelection() }
    }

    override func mouseDragged(with event: NSEvent) {
        autoscroll(with: event)
        owner?.mouseDragged(to: convert(event.locationInWindow, from: nil))
    }

    override func keyDown(with event: NSEvent) {
        if owner?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.menu(at: convert(event.locationInWindow, from: nil))
    }

    @objc func copy(_ sender: Any?) { owner?.performCopy(.lines) }

    override func selectAll(_ sender: Any?) { owner?.selectAllInFile() }

    /// The Edit menu's Copy and Select All act on the line selection.
    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)):
            return owner?.availability(of: .lines).isAvailable ?? false
        case #selector(undo(_:)):
            guard let manager = reviewManager else { return false }
            menuItem.title = manager.undoMenuItemTitle
            return manager.canUndo
        case #selector(redo(_:)):
            guard let manager = reviewManager else { return false }
            menuItem.title = manager.redoMenuItemTitle
            return manager.canRedo
        default:
            return true
        }
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? { owner?.selectionAccessibilityActions() }

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] { owner?.rotors ?? [] }

    // The selected rows follow the line selection and can be set by assistive technology. These two
    // overrides are the part to check first if the accessibility types differ on a newer SDK.
    override func accessibilitySelectedRows() -> [NSAccessibilityRow]? { owner?.selectedRowViews() ?? [] }

    override func setAccessibilitySelectedRows(_ selectedRows: [NSAccessibilityRow]?) {
        owner?.selectRows(selectedRows ?? [])
    }
}
