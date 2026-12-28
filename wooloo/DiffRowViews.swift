import AppKit
import CodeEditLanguages
import CodeEditSourceEditor
import CoreText

// The views of the diff table's rows (epic #385, #388). A line row draws itself from the cell rule
// (`DiffCellRule`), the same one the heights use, with every glyph at `column × cellWidth`; header and
// gap rows are small ordinary views. None of them is an accessibility element: the table's row view
// carries the label (`DiffTableRowView`), except a gap's button.

/// Fills `rect` with `color` over what is there. (`NSRect.fill()` copies, which replaces what is under a
/// translucent tint instead of blending with it.)
func diffFill(_ rect: CGRect, _ color: NSColor) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    context.setFillColor(color.usingColorSpace(.deviceRGB)?.cgColor ?? color.cgColor)
    context.fill(rect)
}

// MARK: - Palette and fonts

/// The colours the table draws with, from the same theme tokens the SwiftUI view used.
struct DiffPalette {
    var added: NSColor
    var removed: NSColor
    var hunk: NSColor
    /// These and the warning as text, which reads where the plain colors are fills and marks (#584).
    var addedText, removedText, hunkText, warningText: NSColor
    var muted: NSColor
    var text: NSColor
    var warning: NSColor
    var selection: NSColor
    var accent: NSColor
    var keywords, comments, numbers, strings, types, attributes: NSColor
    /// How strongly the edited words of an added or a removed line are tinted: per theme (`WoolooTheme.diffEmphasis`).
    var addedEmphasisAlpha = 0.35
    var removedEmphasisAlpha = 0.35

    init(theme: WoolooTheme) {
        addedEmphasisAlpha = theme.diffEmphasis(.added).alpha
        removedEmphasisAlpha = theme.diffEmphasis(.removed).alpha
        added = NSColor(theme.diffAdded)
        removed = NSColor(theme.diffRemoved)
        hunk = NSColor(theme.diffHunk)
        addedText = NSColor(theme.addedText)
        removedText = NSColor(theme.removedText)
        hunkText = NSColor(theme.hunkText)
        warningText = NSColor(theme.warningText)
        muted = NSColor(theme.muted)
        text = .labelColor
        warning = NSColor(theme.warning)
        // The theme's accent, not the system's, as everything else in the review (#417 N10).
        accent = NSColor(theme.accent)
        selection = NSColor(theme.accent).withAlphaComponent(0.3)
        let editor = theme.editorTheme
        keywords = editor.keywords
        comments = editor.comments
        numbers = editor.numbers
        strings = editor.strings
        types = editor.types
        attributes = editor.attributes
    }

    /// The colour of a line's sign and numbers. A selected line has the plain text's: neither green nor red reads on
    /// the selection, and the sign says which it is.
    func color(for kind: DiffLine.Kind, selected: Bool = false) -> NSColor {
        switch kind {
        case _ where selected: text
        case .added: addedText
        case .removed: removedText
        case .context: text
        }
    }

    /// The tint behind an edited word of a line of `kind`.
    func emphasis(for kind: DiffLine.Kind) -> NSColor {
        let fill = kind == .added ? added : kind == .removed ? removed : text
        return fill.withAlphaComponent(kind == .removed ? removedEmphasisAlpha : addedEmphasisAlpha)
    }

    func background(for kind: DiffLine.Kind) -> NSColor? {
        switch kind {
        case .added: added.withAlphaComponent(0.12)
        case .removed: removed.withAlphaComponent(0.12)
        case .context: nil
        }
    }

    /// The editor theme's colour for a syntax capture, as `SyntaxPalette` maps them.
    func color(for capture: CaptureName) -> NSColor? {
        switch capture {
        case .include, .constructor, .keyword, .boolean, .variableBuiltin,
             .keywordReturn, .keywordFunction, .repeat, .conditional, .tag: keywords
        case .textTitle, .textStrong, .textStrongEmphasis: keywords
        case .textLiteral, .textURI: strings
        case .textReference, .textEmphasis: attributes
        case .punctuation, .comment: comments
        case .number, .float: numbers
        case .string: strings
        case .type: types
        case .typeAlternate: attributes
        default: nil
        }
    }
}

/// The code font and its bold and italic faces, with the numbers the geometry needs. The cell is measured
/// once, on "M", as the terminal does; the faces share the regular face's cell, and every glyph is placed
/// at its column anyway, so a fallback face with another advance cannot move the next glyph.
struct DiffFonts {
    let regular: NSFont
    let bold: NSFont
    let italic: NSFont
    let boldItalic: NSFont
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let baseline: CGFloat

    init(_ font: NSFont) {
        regular = font
        bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        italic = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        boldItalic = NSFontManager.shared.convert(bold, toHaveTrait: .italicFontMask)
        cellWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
        cellHeight = NSLayoutManager().defaultLineHeight(for: font)
        baseline = cellHeight - ceil(-font.descender)
    }

    func face(strong: Bool, emphasized: Bool) -> NSFont {
        switch (strong, emphasized) {
        case (false, false): regular
        case (true, false): bold
        case (false, true): italic
        case (true, true): boldItalic
        }
    }
}

extension DiffRowMetrics {
    /// The geometry of the table for a code font and a text scale: today's numbers (a header's text plus
    /// its padding) over the cell measured on "M".
    init(fonts: DiffFonts, typography: WoolooTypography, wraps: Bool) {
        func line(_ size: CGFloat) -> Double { Double(ceil(NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: size)))) }
        self.init(cellWidth: Double(fonts.cellWidth), cellHeight: Double(fonts.cellHeight), wraps: wraps,
                  fileHeaderHeight: line(typography.body) + 12,
                  hunkHeaderHeight: Double(ceil(fonts.cellHeight)) + 6,
                  gapHeight: line(typography.secondary) + 6)
    }
}

// MARK: - Text layout

/// A line's cells and where its rows start for a number of columns. Built when a row view is configured
/// or resized, never during a pass over many rows.
struct DiffTextLayout {
    let cells: [DiffCell]
    let starts: [Int]
    let columns: Int

    init(line: DiffLine, columns: Int) {
        let cells = DiffCellRule.cells(of: line.text, marker: line.missingNewline)
        self.cells = cells
        self.columns = columns
        starts = DiffCellRule.rowStarts(cells: cells, columns: columns)
    }

    var rowCount: Int { starts.count }

    func range(ofRow row: Int) -> Range<Int> {
        starts[row]..<(row + 1 < starts.count ? starts[row + 1] : cells.count)
    }
}

// MARK: - Line row

/// What of a row is selected, by side: a unified line is `old`, a split context line both.
struct DiffRowSelection: Equatable {
    var old = false
    var new = false
}

/// A unified or split line row. It draws only its own rect from its item: backgrounds over the full width
/// of the row, the gutter, the marker, and every glyph at its cell.
final class DiffLineView: NSView {
    private(set) var item: DiffRowItem?
    private var metrics: DiffRowMetrics?
    private var fonts: DiffFonts?
    private var palette: DiffPalette?
    private var wraps = false
    /// How far an unwrapped Split scrolls sideways (design 1); 0 for a wrapped or unified table, which have no offset.
    private var splitRange = 0.0
    var selected = DiffRowSelection() { didSet { if selected != oldValue { needsDisplay = true } } }
    private var layouts: [DiffTextLayout]?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    func configure(item: DiffRowItem, metrics: DiffRowMetrics, fonts: DiffFonts, palette: DiffPalette, wraps: Bool,
                   splitRange: Double = 0, selected: DiffRowSelection) {
        self.item = item
        self.splitRange = splitRange
        self.metrics = metrics
        self.fonts = fonts
        self.palette = palette
        self.wraps = wraps
        self.selected = selected
        layouts = nil
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { layouts = nil; needsDisplay = true }
    }

    /// Where the halves of a split row are now: they follow the visible rect (design 1). Outside a scroll view, or
    /// with no range, this is a split row of the view's own width.
    var splitLayout: DiffSplitLayout {
        let clip = enclosingScrollView?.contentView.bounds
        return DiffSplitLayout(viewport: Double(clip?.width ?? bounds.width), offset: Double(clip?.minX ?? 0), range: splitRange)
    }

    /// The side a click at `x` is on in a split row.
    func side(atX x: CGFloat) -> DiffAnchor.Side { splitLayout.side(atX: Double(x)) }

    // MARK: Layout

    private func columns(digits: Int, width: CGFloat, split: Bool) -> Int {
        guard let metrics, wraps else { return 1 << 20 }
        return split ? metrics.sideColumns(width: Double(width * 2 + CGFloat(DiffRowMetrics.separatorWidth)), digits: digits)
            : metrics.unifiedColumns(width: Double(width), digits: digits)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let item, let metrics, let fonts, let palette, let context = NSGraphicsContext.current?.cgContext else { return }
        let cellWidth = CGFloat(metrics.cellWidth)
        switch item.row {
        case .line(let line, let digits):
            let columns = columns(digits: digits, width: bounds.width, split: false)
            let layout = cachedLayout(0, line: line, columns: columns)
            drawLine(line, layout: layout, in: CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height),
                     numbers: [line.oldNumber, line.newNumber], digits: digits, selected: selected.old || selected.new,
                     metrics: metrics, fonts: fonts, palette: palette, cellWidth: cellWidth, context: context)
            drawNoteMark(noteMark(side: nil), in: bounds, palette: palette)
        case .pair(let old, let new, let digits):
            let geometry = splitLayout
            let half = CGFloat(geometry.half)
            let separator = CGRect(x: geometry.separator.minX, y: 0, width: CGFloat(DiffRowMetrics.separatorWidth), height: bounds.height)
            for (index, line) in [old, new].enumerated() {
                let side: DiffAnchor.Side = index == 0 ? .old : .new
                let span = geometry.half(of: side)
                let rect = CGRect(x: span.minX, y: 0, width: span.width, height: bounds.height)
                guard let line else {
                    diffFill(rect, palette.muted.withAlphaComponent(0.08))
                    continue
                }
                let columns = columns(digits: digits, width: half, split: true)
                let layout = cachedLayout(index, line: line, columns: columns)
                let clip = geometry.textClip(of: side, textX: metrics.sideTextX(digits: digits))
                drawLine(line, layout: layout, in: rect, numbers: [index == 0 ? line.oldNumber : line.newNumber], digits: digits,
                         selected: index == 0 ? selected.old : selected.new, metrics: metrics, fonts: fonts, palette: palette,
                         cellWidth: cellWidth, context: context, textShift: CGFloat(geometry.offset),
                         textClip: CGRect(x: clip.minX, y: 0, width: clip.width, height: bounds.height))
                drawNoteMark(noteMark(side: side), in: rect, palette: palette)
            }
            diffFill(separator, palette.muted.withAlphaComponent(0.35))
        default:
            break
        }
    }

    private func cachedLayout(_ index: Int, line: DiffLine, columns: Int) -> DiffTextLayout {
        if let layouts, layouts.indices.contains(index), layouts[index].columns == columns { return layouts[index] }
        let layout = DiffTextLayout(line: line, columns: columns)
        var all = layouts ?? []
        while all.count <= index { all.append(layout) }
        all[index] = layout
        layouts = all
        return layout
    }

    /// The notes on this row's line (or on one half of a split row), if any.
    private func noteMark(side: DiffAnchor.Side?) -> DiffLineDecoration? {
        switch item?.decoration {
        case .line(let decoration)?: decoration
        case .pair(let old, let new)?: side == .old ? old : new
        default: nil
        }
    }

    /// A bar at the line's left edge for a note on it (#417 N4): the accent, or the warning colour when a note no
    /// longer matches the text it was written on.
    private func drawNoteMark(_ mark: DiffLineDecoration?, in rect: CGRect, palette: DiffPalette) {
        guard let mark, mark.noteCount > 0 || mark.outdated else { return }
        diffFill(CGRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height), mark.outdated ? palette.warning : palette.accent)
    }

    private func drawLine(_ line: DiffLine, layout: DiffTextLayout, in rect: CGRect, numbers: [Int?], digits: Int, selected: Bool,
                          metrics: DiffRowMetrics, fonts: DiffFonts, palette: DiffPalette, cellWidth: CGFloat, context: CGContext,
                          textShift: CGFloat = 0, textClip: CGRect? = nil) {
        let kindColor = palette.color(for: line.kind, selected: selected)
        if let tint = palette.background(for: line.kind) { diffFill(rect, tint) }
        if selected { diffFill(rect, palette.selection) }
        // Gutter numbers, right-aligned in their columns.
        let numberWidth = CGFloat(metrics.numberWidth(digits: digits))
        let numberAttributes: [NSAttributedString.Key: Any] = [
            .font: fonts.regular,
            .foregroundColor: line.kind == .context ? palette.muted : kindColor,
        ]
        var x = rect.minX
        for number in numbers {
            if let number {
                let text = String(number) as NSString
                let size = text.size(withAttributes: numberAttributes)
                text.draw(at: CGPoint(x: x + numberWidth - 4 - size.width, y: rect.minY + CGFloat(DiffRowMetrics.linePadding)),
                          withAttributes: numberAttributes)
            }
            x += numberWidth
        }
        // The marker, centred in its column.
        let marker = (line.kind == .added ? "+" : line.kind == .removed ? "−" : " ") as NSString
        let markerWidth = CGFloat(metrics.markerWidth)
        let markerSize = marker.size(withAttributes: [.font: fonts.regular])
        marker.draw(at: CGPoint(x: x + (markerWidth - markerSize.width) / 2, y: rect.minY + CGFloat(DiffRowMetrics.linePadding)),
                    withAttributes: [.font: fonts.regular, .foregroundColor: kindColor])
        x += markerWidth
        // An unwrapped Split's text keeps its native place in the row while its half follows the visible rect: shift
        // it back by the scroll offset and keep it inside the half's text area (design 1).
        x -= textShift
        context.saveGState()
        if let textClip { context.clip(to: textClip) }
        defer { context.restoreGState() }
        // Text: emphasis tint first, then every glyph at its cell.
        let top = rect.minY + CGFloat(DiffRowMetrics.linePadding)
        for row in 0..<layout.rowCount {
            var column = 0
            let y = top + CGFloat(row) * fonts.cellHeight
            for index in layout.range(ofRow: row) {
                let cell = layout.cells[index]
                if cell.kind == .text, line.emphasis.contains(where: { $0.overlaps(cell.source) }) {
                    diffFill(CGRect(x: x + CGFloat(column) * cellWidth, y: y, width: CGFloat(cell.cells) * cellWidth, height: fonts.cellHeight),
                             palette.emphasis(for: line.kind))
                }
                column += cell.cells
            }
        }
        context.saveGState()
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsFontSubpixelPositioning(true)
        let coverage = Self.spanCoverage(of: line)
        for row in 0..<layout.rowCount {
            drawGlyphs(of: layout, row: row, line: line, coverage: coverage, originX: x, baselineY: top + CGFloat(row) * fonts.cellHeight + fonts.baseline,
                       fonts: fonts, palette: palette, cellWidth: cellWidth, context: context)
        }
        context.restoreGState()
    }

    private func drawGlyphs(of layout: DiffTextLayout, row: Int, line: DiffLine, coverage: [Int32], originX: CGFloat, baselineY: CGFloat, fonts: DiffFonts,
                            palette: DiffPalette, cellWidth: CGFloat, context: CGContext) {
        // Core Text draws upside down in a flipped view: flip once per row, then place glyphs at (dx, 0).
        context.saveGState()
        context.translateBy(x: originX, y: baselineY)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        var column = 0
        var run = GlyphRun()
        for index in layout.range(ofRow: row) {
            let cell = layout.cells[index]
            let x = CGFloat(column) * cellWidth
            switch cell.kind {
            case .text:
                let style = style(of: cell, in: line, coverage: coverage, palette: palette, fonts: fonts)
                if cell.display.allSatisfy({ $0 == " " }) {
                    break  // A space or a tab draws nothing.
                } else if cell.cells == 1, let glyph = DiffGlyphs.asciiGlyph(for: cell.display, in: style.font) {
                    run.add(glyph: glyph, at: x, font: style.font, color: style.color, context: context)
                } else {
                    run.flush(context)
                    drawCluster(cell.display, at: x, font: style.font, color: style.color, context: context)
                }
            case .escape, .symbol:
                run.flush(context)
                var offset = 0
                for character in cell.display {
                    drawCluster(String(character), at: x + CGFloat(offset) * cellWidth, font: fonts.regular, color: palette.warningText, context: context)
                    offset += 1
                }
            case .marker:
                if cell.display != " " {
                    if let glyph = DiffGlyphs.asciiGlyph(for: cell.display, in: fonts.regular) {
                        run.add(glyph: glyph, at: x, font: fonts.regular, color: palette.muted, context: context)
                    } else {
                        run.flush(context)
                        drawCluster(cell.display, at: x, font: fonts.regular, color: palette.muted, context: context)
                    }
                }
            }
            column += cell.cells
        }
        run.flush(context)
        context.restoreGState()
    }

    /// For each UTF-16 offset of the line, the index of the last syntax span that covers it (-1 for none),
    /// built once per line so each cell looks its span up instead of searching the spans.
    private static func spanCoverage(of line: DiffLine) -> [Int32] {
        guard !line.syntax.isEmpty else { return [] }
        var coverage = [Int32](repeating: -1, count: line.text.utf16.count)
        for (index, span) in line.syntax.enumerated() {
            let range = span.range.clamped(to: 0..<coverage.count)
            for offset in range { coverage[offset] = Int32(index) }
        }
        return coverage
    }

    private func style(of cell: DiffCell, in line: DiffLine, coverage: [Int32], palette: DiffPalette,
                       fonts: DiffFonts) -> (font: NSFont, color: NSColor) {
        let offset = cell.source.lowerBound
        guard coverage.indices.contains(offset), coverage[offset] >= 0 else { return (fonts.regular, palette.text) }
        let capture = line.syntax[Int(coverage[offset])].capture
        let strong = capture == .textTitle || capture == .textStrong || capture == .textStrongEmphasis
        let emphasized = capture == .textEmphasis || capture == .textStrongEmphasis
        return (fonts.face(strong: strong, emphasized: emphasized), palette.color(for: capture) ?? palette.text)
    }

    /// One cluster shaped alone, ligatures off, drawn at `x`: used for wide, accented and symbol cells.
    private func drawCluster(_ text: String, at x: CGFloat, font: NSFont, color: NSColor, context: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .ligature: 0,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = CGPoint(x: x, y: 0)
        CTLineDraw(line, context)
    }
}

/// Consecutive glyphs of one face and colour, drawn with one call.
private struct GlyphRun {
    var font: NSFont?
    var color: NSColor?
    var glyphs: [CGGlyph] = []
    var positions: [CGPoint] = []

    mutating func add(glyph: CGGlyph, at x: CGFloat, font: NSFont, color: NSColor, context: CGContext) {
        if let current = self.font, current !== font || self.color != color { flush(context) }
        self.font = font
        self.color = color
        glyphs.append(glyph)
        positions.append(CGPoint(x: x, y: 0))
    }

    mutating func flush(_ context: CGContext) {
        defer {
            glyphs.removeAll(keepingCapacity: true)
            positions.removeAll(keepingCapacity: true)
        }
        guard let font, let color, !glyphs.isEmpty else { return }
        context.setFillColor(color.usingColorSpace(.deviceRGB)?.cgColor ?? color.cgColor)
        // `CTLineDraw` moves the text position as it draws; glyph positions are relative to it, so put it back.
        context.textPosition = .zero
        CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, context)
    }
}

/// The glyph of each printable ASCII character straight from the font's character map: no shaping, so no
/// ligature or contextual alternate can form and `->`, `!=` and `===` are plain glyphs at their cells.
enum DiffGlyphs {
    nonisolated(unsafe) private static var tables: [String: [CGGlyph]] = [:]
    private static let lock = NSLock()

    static func asciiGlyph(for text: String, in font: NSFont) -> CGGlyph? {
        guard text.utf8.count == 1, let byte = text.utf8.first, byte >= 0x20, byte <= 0x7E else { return nil }
        let key = "\(font.fontName)@\(font.pointSize)"
        lock.lock()
        defer { lock.unlock() }
        if tables[key] == nil {
            var characters = (0x20...0x7E).map { UniChar($0) }
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            let mapped = CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
            // A font that lacks one of them is drawn cluster by cluster, so the answer is "no table".
            tables[key] = mapped ? glyphs : []
        }
        guard let table = tables[key], !table.isEmpty else { return nil }
        return table[Int(byte) - 0x20]
    }
}

// MARK: - Header rows

/// A file's header: the disclosure triangle, its path and status, and the counts.
extension NSView {
    /// The part of the view inside its scroll view's visible width. An unwrapped diff can be wider than the
    /// viewport; the headers keep their text, counts and buttons in this band so they stay on screen.
    var visibleBand: CGRect {
        guard let clip = enclosingScrollView?.contentView else { return bounds }
        let visible = convert(clip.bounds, from: clip)
        let minX = max(bounds.minX, visible.minX)
        let maxX = min(bounds.maxX, visible.maxX)
        guard maxX > minX else { return bounds }
        return CGRect(x: minX, y: bounds.minY, width: maxX - minX, height: bounds.height)
    }
}

final class DiffFileHeaderView: NSView {
    private var file: DiffFile?
    private var path = ""
    private var showsStatus = true
    private var collapsed = false
    private var typography = WoolooTypography()
    private var palette: DiffPalette?
    private var decoration = DiffFileDecoration()
    private let disclosure = NSButton()
    private let actionBar = DiffActionBar()
    /// The viewed mark, the same symbol as the review's file list (#417 N12); shown only where viewed state exists.
    private let viewedButton = NSButton()
    /// "Fold": hides the file's revealed unchanged lines again (#417 F8), while it has some.
    private let foldButton = NSButton()
    /// The pointer is on the header or the selection in its file: only then are Stage and Discard shown (#583).
    var isActive = true { didSet { if isActive != oldValue { updateActions() } } }
    private var offersActions = false
    /// The names of the review's files, which this header's must not read like.
    private var names: Set<String> = []
    var onFoldContext: (() -> Void)? {
        didSet { plan = nil; needsLayout = true; needsDisplay = true }
    }
    private var showsFoldButton: Bool { onFoldContext != nil && decoration.contextRevealed }
    var onToggle: () -> Void = {}
    var onToggleViewed: (() -> Void)? {
        didSet { plan = nil; needsLayout = true; needsDisplay = true }
    }
    /// What gets drawn in the room the row has, kept between drawings: a scroll draws the same header again and again.
    private struct Plan {
        var band: CGRect
        var compact = false
        var showsCounts = true
        var noteWidth: CGFloat = 0
        var path = ""
        var distinct = true
    }
    private var plan: Plan?
    /// The cuts of the name for the widths tried, kept while the pointer goes in and out of the header: the plan is made
    /// again each time, and comparing the names of a large review is the slow part.
    private var cuts: [CGFloat: (text: String, distinct: Bool)] = [:]
    /// How many times the name was cut, which hovering must not do again.
    private(set) var cutCount = 0
    /// What the header shows of the path.
    var shownPath: String { currentPlan().path }
    var showsCounts: Bool { currentPlan().showsCounts }
    private var showsViewedButton: Bool { onToggleViewed != nil && decoration.canMarkViewed }

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    /// The Stage, Unstage and Discard buttons of the file; none when the view offers no action.
    func configureActions(_ items: [DiffActionBar.Item], font: NSFont, palette: DiffPalette, onPress: @escaping (DiffAction) -> Void) {
        actionBar.configure(items, font: font, palette: palette)
        actionBar.onPress = onPress
        offersActions = !items.isEmpty
        updateActions()
    }

    private func updateActions() {
        actionBar.isHidden = !offersActions || !isActive
        plan = nil
        needsLayout = true
        needsDisplay = true
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(actionBar)
        disclosure.isBordered = false
        disclosure.imagePosition = .imageOnly
        disclosure.target = self
        disclosure.action = #selector(toggle)
        disclosure.setAccessibilityElement(false)
        addSubview(disclosure)
        viewedButton.isBordered = false
        viewedButton.imagePosition = .imageOnly
        viewedButton.target = self
        viewedButton.action = #selector(toggleViewed)
        // VoiceOver reaches it as the header's "Mark as viewed" custom action (#396).
        viewedButton.setAccessibilityElement(false)
        addSubview(viewedButton)
        foldButton.isBordered = false
        foldButton.target = self
        foldButton.action = #selector(foldContext)
        foldButton.toolTip = "Fold the unchanged lines shown"
        foldButton.setAccessibilityLabel("Fold Context")
        addSubview(foldButton)
    }

    @objc private func foldContext() { onFoldContext?() }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(file: DiffFile, path: String, showsStatus: Bool, collapsed: Bool, typography: WoolooTypography, palette: DiffPalette,
                   decoration: DiffFileDecoration = DiffFileDecoration(), names: Set<String> = []) {
        if path != self.path || names != self.names || typography != self.typography { cuts = [:] }
        self.names = names
        toolTip = path
        self.decoration = decoration
        self.file = file
        self.path = path
        self.showsStatus = showsStatus
        self.collapsed = collapsed
        self.typography = typography
        self.palette = palette
        plan = nil
        disclosure.image = NSImage(systemSymbolName: collapsed ? "chevron.right" : "chevron.down", accessibilityDescription: nil)
        disclosure.contentTintColor = palette.muted
        let viewed = decoration.viewed
        viewedButton.image = NSImage(systemSymbolName: viewed ? "checkmark.circle.fill" : "circle", accessibilityDescription: nil)
        viewedButton.contentTintColor = viewed ? palette.accent : palette.muted
        viewedButton.toolTip = viewed ? "Viewed. Mark as not viewed" : "Mark as viewed"
        foldButton.attributedTitle = NSAttributedString(string: "Fold", attributes: [
            .font: NSFont.systemFont(ofSize: typography.secondary), .foregroundColor: palette.hunkText,
        ])
        needsLayout = true
        needsDisplay = true
    }

    /// The width the viewed control takes at the right of the header, with its gap.
    private static let viewedWidth: CGFloat = 30

    override func layout() {
        super.layout()
        let band = visibleBand
        disclosure.frame = CGRect(x: band.minX + 4, y: (bounds.height - 18) / 2, width: 18, height: 18)
        viewedButton.isHidden = !showsViewedButton
        let viewedSpace = showsViewedButton ? Self.viewedWidth : 0
        // Clear of the overlay scroller, which takes the last ~15 points of the row.
        viewedButton.frame = CGRect(x: band.maxX - 14 - 18, y: (bounds.height - 18) / 2, width: 18, height: 18)
        actionBar.isCompact = currentPlan().compact
        let width = actionBar.isHidden ? 0 : actionBar.contentWidth
        actionBar.frame = CGRect(x: band.maxX - 10 - (viewedSpace > 0 ? viewedSpace + 8 : 0) - width, y: 0, width: width, height: bounds.height)
        foldButton.isHidden = !showsFoldButton
        let foldWidth = foldButtonWidth
        foldButton.frame = CGRect(x: actionBar.frame.minX - (width > 0 ? 8 : 0) - foldWidth, y: 0, width: foldWidth, height: bounds.height)
    }

    private var foldButtonWidth: CGFloat { showsFoldButton ? ceil(foldButton.attributedTitle.size().width) + 8 : 0 }

    @objc private func toggle() { onToggle() }
    @objc private func toggleViewed() { onToggleViewed?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let file, let palette else { return }
        diffFill(bounds, palette.muted.withAlphaComponent(0.12))
        diffFill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1), palette.muted.withAlphaComponent(0.3))
        let body = NSFont.systemFont(ofSize: typography.body)
        let semibold = NSFont.systemFont(ofSize: typography.body, weight: .semibold)
        func size(_ text: String, _ font: NSFont) -> CGSize { (text as NSString).size(withAttributes: [.font: font]) }
        let y = (bounds.height - size("Ag", body).height) / 2
        let plan = currentPlan()
        let band = plan.band
        var right = band.maxX - 10 - (showsViewedButton ? Self.viewedWidth + 8 : 0)
            - (actionBar.isHidden ? 0 : (plan.compact ? actionBar.compactWidth : actionBar.fullWidth) + 8)
            - (showsFoldButton ? foldButtonWidth + 8 : 0)
        if plan.showsCounts {
            for (text, color) in counts(file, palette) {
                let width = size(text, body).width
                (text as NSString).draw(at: CGPoint(x: right - width, y: y), withAttributes: [.font: body, .foregroundColor: color])
                right -= width + 8
            }
        }
        if plan.noteWidth > 0, let note = note(file) {
            draw(note, in: CGRect(x: right - plan.noteWidth, y: y, width: plan.noteWidth, height: bounds.height - y),
                 font: body, color: palette.muted)
            right -= plan.noteWidth + 8
        }
        var left = band.minX + 26
        let pathWidth = min(ceil(size(plan.path, semibold).width), max(0, right - left))
        draw(plan.path, in: CGRect(x: left, y: y, width: pathWidth, height: bounds.height - y), font: semibold,
             color: decoration.struckOut ? palette.muted : palette.text, truncation: .byTruncatingMiddle, struck: decoration.struckOut)
        left += pathWidth + 8
        if showsStatus, let status = file.status, right - left > 20 {
            draw(status, in: CGRect(x: left, y: y, width: right - left, height: bounds.height - y), font: body, color: palette.muted)
        }
    }

    /// A file with no changed lines to count (binary, too large, a submodule or LFS pointer bump, a rename or mode
    /// change alone) shows its banner, not "+0 −0" (#435).
    private func counts(_ file: DiffFile, _ palette: DiffPalette) -> [(String, NSColor)] {
        let (additions, deletions) = DiffFileDecoration.shownCounts(file: file, decoration: decoration)
        return additions == 0 && deletions == 0 && file.hunks.isEmpty
            ? [] : [("−\(deletions)", palette.removedText), ("+\(additions)", palette.addedText)]
    }

    /// A hunkless file shows its last extended-header line, but not the `index <hash>..<hash>` one.
    private func note(_ file: DiffFile) -> String? {
        decoration.banner ?? file.note ?? (file.hunks.isEmpty ? file.notes.last(where: { !$0.hasPrefix("index ") }) : nil)
    }

    /// The name comes first (#583). Where the buttons of the active header would leave it reading like another file's,
    /// they become one "…" menu, and only then do the counts go. Of the ways that tell the names apart, one that keeps
    /// the name as it was before the buttons showed is taken first.
    private func currentPlan() -> Plan {
        let band = visibleBand
        if let plan, plan.band == band { return plan }
        if cuts.count > 16 { cuts = [:] }  // A live resize tries many widths.
        guard let file, let palette else { return Plan(band: band) }
        let body = NSFont.systemFont(ofSize: typography.body)
        let semibold = NSFont.systemFont(ofSize: typography.body, weight: .semibold)
        func width(_ text: String, _ font: NSFont) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        let name = (path as NSString).lastPathComponent
        let edge = band.maxX - 10 - (showsViewedButton ? Self.viewedWidth + 8 : 0) - (showsFoldButton ? foldButtonWidth + 8 : 0)
        let countsWidth = counts(file, palette).reduce(0) { $0 + width($1.0, body) + 8 }
        let left = band.minX + 26
        /// `keeping` is what the header showed without the buttons: it stays where it fits, so hovering changes no name.
        func attempt(bar: CGFloat, compact: Bool, showsCounts: Bool, keeping: String? = nil) -> Plan {
            var plan = Plan(band: band, compact: compact, showsCounts: showsCounts)
            var right = edge - (bar > 0 ? bar + 8 : 0) - (showsCounts ? countsWidth : 0)
            if let note = note(file) {
                // The note gets what the name leaves, up to a third of the row.
                let spare = right - left - width(name, semibold) - 16
                let wanted = min(width(note, body), max(0, band.width / 3), max(showsCounts ? 40 : 0, spare))
                if wanted >= 30 {
                    plan.noteWidth = wanted
                    right -= wanted + 8
                }
            }
            let room = max(0, right - left)
            if let keeping, width(keeping, semibold) <= room {
                (plan.path, plan.distinct) = (keeping, true)
                return plan
            }
            if cuts[room] == nil {
                cuts[room] = DiffRowLabels.headerCut(path, names: names, width: Double(room), measure: { Double(width($0, semibold)) })
                cutCount += 1
            }
            (plan.path, plan.distinct) = cuts[room]!
            return plan
        }
        var rest = attempt(bar: 0, compact: false, showsCounts: true)
        if !rest.distinct { rest = attempt(bar: 0, compact: false, showsCounts: false) }
        var chosen = rest
        if !actionBar.isHidden {
            var tried: [Plan] = []
            var kept: Plan?
            for (bar, compact, showsCounts) in [(actionBar.fullWidth, false, true), (actionBar.compactWidth, true, true),
                                                (actionBar.compactWidth, true, false)] {
                let next = attempt(bar: bar, compact: compact, showsCounts: showsCounts,
                                   keeping: rest.distinct ? rest.path : nil)
                tried.append(next)
                if next.distinct, next.path.hasSuffix(name) || next.path == rest.path { kept = next; break }
            }
            chosen = kept ?? tried.first(where: \.distinct) ?? tried[tried.count - 1]
        }
        plan = chosen
        return chosen
    }

    private func draw(_ text: String, in rect: CGRect, font: NSFont, color: NSColor, truncation: NSLineBreakMode = .byTruncatingTail,
                      struck: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = truncation
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        if struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }
}

/// A hunk's header line.
final class DiffHunkHeaderView: NSView {
    private(set) var title = ""
    private var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var palette: DiffPalette?
    private let actionBar = DiffActionBar()
    /// The pointer or the selection is on this change: only then are its buttons shown (#583). The row keeps its height.
    var isActive = true { didSet { if isActive != oldValue { updateActions() } } }
    private var offersActions = false

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(actionBar)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The Stage, Unstage and Discard buttons of the hunk; none when the view offers no action.
    func configureActions(_ items: [DiffActionBar.Item], font: NSFont, palette: DiffPalette, onPress: @escaping (DiffAction) -> Void) {
        actionBar.configure(items, font: font, palette: palette)
        actionBar.onPress = onPress
        offersActions = !items.isEmpty
        updateActions()
    }

    private func updateActions() {
        actionBar.isHidden = !offersActions || !isActive
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let band = visibleBand
        let width = actionBar.isHidden ? 0 : actionBar.contentWidth
        actionBar.frame = CGRect(x: band.maxX - 10 - width, y: 0, width: width, height: bounds.height)
    }

    /// `raw` is git's header line, the tooltip's first line (the title is the readable one).
    func configure(title: String, raw: String, font: NSFont, palette: DiffPalette, staged: DiffStagedState = .none) {
        // The All scope marks the hunks that are also in the index (a drawing aid; see the review's design).
        switch staged {
        case .none: self.title = title
        case .partial: self.title = title + "   · Partly staged"
        case .full: self.title = title + "   · Also staged"
        }
        toolTip = DiffHunkHeaderTooltip.text(raw: raw, staged: staged)
        self.font = font
        self.palette = palette
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let palette else { return }
        diffFill(bounds, palette.hunk.withAlphaComponent(0.1))
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let reserved = actionBar.isHidden ? 0 : actionBar.contentWidth + 8
        let band = visibleBand
        (title as NSString).draw(with: CGRect(x: band.minX + 10, y: 3, width: max(0, band.width - 20 - reserved), height: max(0, bounds.height - 3)),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                 attributes: [.font: font, .foregroundColor: palette.hunkText, .paragraphStyle: style])
    }
}

/// "Show N unchanged lines": a button, the one accessibility element inside a row.
final class DiffGapView: NSView {
    private let button = NSButton()
    /// "↑ 20" and "↓ 20": a step from the end next to the hunk below or above (#417 F8).
    private let upButton = NSButton()
    private let downButton = NSButton()
    private var palette: DiffPalette?
    var onReveal: () -> Void = {}
    var onStep: (DiffExpansion.Direction) -> Void = { _ in }

    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        button.isBordered = false
        button.imagePosition = .imageLeading
        button.alignment = .left
        button.target = self
        button.action = #selector(reveal)
        button.image = NSImage(systemSymbolName: "arrow.up.and.down", accessibilityDescription: nil)
        addSubview(button)
        for (step, action) in [(upButton, #selector(stepUp)), (downButton, #selector(stepDown))] {
            step.isBordered = false
            step.target = self
            step.action = action
            step.isHidden = true
            addSubview(step)
        }
    }

    @objc private func stepUp() { onStep(.up) }
    @objc private func stepDown() { onStep(.down) }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(count: Int, directions: [DiffExpansion.Direction] = [], typography: WoolooTypography, palette: DiffPalette) {
        self.palette = palette
        let title = DiffRowLabels.gapLabel(count: count)
        let font = NSFont.systemFont(ofSize: typography.secondary)
        button.attributedTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: palette.hunkText])
        let step = DiffExpansion.stepSize
        for (view, direction, text, label) in [(upButton, DiffExpansion.Direction.up, "↑ \(step)", "Show \(step) lines above the change"),
                                               (downButton, .down, "↓ \(step)", "Show \(step) lines below the change")] {
            view.isHidden = !directions.contains(direction)
            view.attributedTitle = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: palette.hunkText])
            view.toolTip = label
            view.setAccessibilityLabel(label)
        }
        // The whole gap reads as "Show all": the steps sit beside it.
        if !directions.isEmpty { button.toolTip = "Show all \(count) lines" }
        button.contentTintColor = palette.hunkText
        button.setAccessibilityLabel(title)
        button.setAccessibilityRole(.button)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        var right = bounds.width - 10
        for view in [upButton, downButton].reversed() where !view.isHidden {
            let width = ceil(view.attributedTitle.size().width) + 12
            view.frame = CGRect(x: right - width, y: 0, width: width, height: bounds.height)
            right -= width + 4
        }
        button.frame = CGRect(x: 10, y: 0, width: max(0, right - 10), height: bounds.height)
    }

    @objc private func reveal() { onReveal() }

    override func draw(_ dirtyRect: NSRect) {
        guard let palette else { return }
        diffFill(bounds, palette.hunk.withAlphaComponent(0.05))
    }
}

// MARK: - Row view

/// The table's row, the element the accessibility tree sees: it reads its label, says whether its line is
/// selected, and holds one content view.
final class DiffTableRowView: NSTableRowView {
    var rowLabel = ""
    var isLineSelected = false
    var rowIdentity: DiffRowID?
    /// What pressing the row does for assistive technology: a file's header collapses or expands it.
    var onPress: (() -> Void)?
    /// The row's custom actions for assistive technology, asked when VoiceOver asks (a header's Stage, Unstage, Discard...).
    var customActions: () -> [NSAccessibilityCustomAction] = { [] }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .row }
    override func accessibilityLabel() -> String? { rowLabel }
    override func isAccessibilitySelected() -> Bool { isLineSelected }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let actions = customActions()
        return actions.isEmpty ? nil : actions
    }
    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }
}
