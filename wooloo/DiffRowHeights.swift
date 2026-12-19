import Foundation

// The cell rule and the arithmetic row heights of the diff table (epic #385, D1). Foundation-only: heights
// are computed from cell counts and the columns that fit, never measured, so they can be tested without
// AppKit and the table can answer "where is row N" and "which row is at y" without laying anything out.

/// One thing the table draws in a line: a cluster, a symbol standing for a hidden character, or a piece
/// of the "no newline" marker, at a whole number of cells.
struct DiffCell: Equatable, Sendable {
    enum Kind: Sendable { case text, escape, symbol, marker }

    /// UTF-16 offsets in the line's own text, so syntax and emphasis ranges (which use them) apply.
    var source: Range<Int>
    var display: String
    var cells: Int
    var kind: Kind
}

/// How a line's text becomes cells. The row heights and the drawing both read this, so nothing else
/// decides how wide a cluster is.
enum DiffCellRule {
    /// A tab is this many cells wherever it is: it is not a tab stop.
    static let tabCells = 4
    static let missingNewlineMarker = "  ⊘ no newline at end of file"
    static var markerCells: Int { missingNewlineMarker.count }

    static func isPrintableASCII(_ text: String) -> Bool {
        text.utf8.allSatisfy { $0 >= 0x20 && $0 <= 0x7E }
    }

    /// `\u{AD}`: uppercase hex without leading zeros, as long in cells as in characters.
    static func escape(_ scalar: Unicode.Scalar) -> String {
        "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
    }

    // MARK: Cells

    static func cells(of text: String, marker: Bool = false) -> [DiffCell] {
        var result: [DiffCell] = []
        result.reserveCapacity(text.utf8.count)
        var offset = 0
        for character in text {
            append(character, at: offset, to: &result)
            offset += character.utf16.count
        }
        if marker {
            for character in missingNewlineMarker {
                result.append(DiffCell(source: offset..<offset, display: String(character), cells: 1, kind: .marker))
            }
        }
        return result
    }

    static func cellCount(of text: String, marker: Bool = false) -> Int {
        if isPrintableASCII(text) { return text.utf8.count + (marker ? markerCells : 0) }
        return cells(of: text, marker: marker).reduce(0) { $0 + $1.cells }
    }

    private static func append(_ character: Character, at offset: Int, to result: inout [DiffCell]) {
        let scalars = Array(character.unicodeScalars)
        let length = character.utf16.count
        if scalars.count == 1, let scalar = scalars.first {
            if scalar.value == 9 {
                result.append(DiffCell(source: offset..<(offset + 1), display: String(repeating: " ", count: tabCells),
                                       cells: tabCells, kind: .text))
                return
            }
            if scalar.value >= 0x20, scalar.value <= 0x7E {
                result.append(DiffCell(source: offset..<(offset + 1), display: String(character), cells: 1, kind: .text))
                return
            }
        }
        var pending: [Unicode.Scalar] = []
        var pendingStart = offset
        var position = offset
        func flush() {
            guard !pending.isEmpty else { return }
            var view = String.UnicodeScalarView()
            view.append(contentsOf: pending)
            let display = String(view)
            let width = display.reduce(0) { $0 + DisplayColumns.width(of: $1, at: 0, tabWidth: tabCells) }
            result.append(DiffCell(source: pendingStart..<position, display: display, cells: width, kind: .text))
            pending.removeAll()
        }
        for index in scalars.indices {
            let scalar = scalars[index]
            let scalarLength = String(scalar).utf16.count
            if let (text, kind) = replacement(for: scalars, at: index) {
                flush()
                result.append(DiffCell(source: position..<(position + scalarLength), display: text,
                                       cells: text.count, kind: kind))
                position += scalarLength
                pendingStart = position
            } else {
                if pending.isEmpty { pendingStart = position }
                pending.append(scalar)
                position += scalarLength
            }
        }
        flush()
        assert(position == offset + length)
    }

    // MARK: Hidden characters

    /// What a scalar is drawn as when it would otherwise be invisible or control a display, or nil when it
    /// is drawn as itself.
    private static func replacement(for scalars: [Unicode.Scalar], at index: Int) -> (String, DiffCell.Kind)? {
        let scalar = scalars[index]
        let value = scalar.value
        if value < 0x20 && value != 9 { return (String(Unicode.Scalar(0x2400 + value)!), .symbol) }
        if value == 0x7F { return ("\u{2421}", .symbol) }
        if (0x80...0x9F).contains(value) { return ("\u{2370}", .symbol) }
        if value == 0x2028 || value == 0x2029 { return (escape(scalar), .escape) }
        if (0xFE00...0xFE0F).contains(value) || (0xE0100...0xE01EF).contains(value) {
            return keepsVariationSelector(scalars, at: index) ? nil : (escape(scalar), .escape)
        }
        if (0xE0000...0xE007F).contains(value) {
            return keepsTag(scalars, at: index) ? nil : (escape(scalar), .escape)
        }
        if value == 0x200D { return keepsJoiner(scalars, at: index) ? nil : (escape(scalar), .escape) }
        if scalar.properties.generalCategory == .format { return (escape(scalar), .escape) }
        return nil
    }

    private static func isPictographic(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value > 0x7F && scalar.properties.isEmoji
    }

    /// A zero-width joiner between two pictographs (a skin tone or U+FE0F may sit before it).
    private static func keepsJoiner(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
        guard index > 0, index + 1 < scalars.count else { return false }
        var before = index - 1
        while before >= 0, scalars[before].value == 0xFE0F || (0x1F3FB...0x1F3FF).contains(scalars[before].value) {
            before -= 1
        }
        return before >= 0 && isPictographic(scalars[before]) && isPictographic(scalars[index + 1])
    }

    private static func keepsVariationSelector(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
        guard index > 0 else { return false }
        let before = scalars[index - 1]
        let value = scalars[index].value
        if isPictographic(before) { return true }
        if value == 0xFE0F, before.properties.isEmoji, index + 1 < scalars.count, scalars[index + 1].value == 0x20E3 {
            return true // a keycap: 1, U+FE0F, U+20E3
        }
        return value != 0xFE0E && value != 0xFE0F && before.properties.isIdeographic
    }

    /// Tag characters are visible only as the letters of a flag sequence that starts with the black flag.
    private static func keepsTag(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
        guard index >= 1, scalars[0].value == 0x1F3F4, scalars[index].value >= 0xE0020 else { return false }
        return (1...index).allSatisfy { (0xE0020...0xE007F).contains(scalars[$0].value) }
    }

    // MARK: Rows

    /// The rows a line takes in `columns` columns: a greedy fill by cell. A cell that does not fit in what
    /// is left of a row starts the next one, a cell wider than a row takes a row of its own, and an empty
    /// line takes one row.
    static func rowCount(cells: [DiffCell], columns: Int) -> Int {
        let columns = max(1, columns)
        var rows = 1
        var filled = 0
        for cell in cells where cell.cells > 0 {
            if filled > 0, filled + cell.cells > columns {
                rows += 1
                filled = 0
            }
            filled += cell.cells
        }
        return rows
    }

    /// The same count without the cells when the line is printable ASCII: `ceil(cells / columns)`.
    static func rowCount(of text: String, marker: Bool = false, columns: Int) -> Int {
        let columns = max(1, columns)
        if isPrintableASCII(text) {
            let count = text.utf8.count + (marker ? markerCells : 0)
            return max(1, (count + columns - 1) / columns)
        }
        // As `rowCount(cells:columns:)` over `cells(of:marker:)`, without building a cell and its string for every
        // character: a character's cells depend on it alone, so printable ASCII and tabs are counted directly
        // and only the rest go through the cell rule (#397).
        var rows = 1
        var filled = 0
        func add(_ width: Int) {
            guard width > 0 else { return }
            if filled > 0, filled + width > columns {
                rows += 1
                filled = 0
            }
            filled += width
        }
        var scratch: [DiffCell] = []
        func addCells(of character: Character) {
            scratch.removeAll(keepingCapacity: true)
            append(character, at: 0, to: &scratch)
            for cell in scratch { add(cell.cells) }
        }
        // An ASCII byte followed by another ASCII byte (other than CR before LF) is a cluster of its own, so long
        // ASCII runs are read as bytes; clusters are found only around the rest.
        let utf8 = text.utf8
        var index = utf8.startIndex
        while index != utf8.endIndex {
            let byte = utf8[index]
            let following = utf8.index(after: index)
            if byte < 0x80, following == utf8.endIndex || (utf8[following] < 0x80 && !(byte == 13 && utf8[following] == 10)) {
                if byte == 9 { add(tabCells) }
                else if byte >= 0x20, byte <= 0x7E { add(1) }
                else { addCells(of: Character(Unicode.Scalar(byte))) }
                index = following
                continue
            }
            addCells(of: text[index])
            index = text.index(after: index)
        }
        if marker { for _ in 0..<markerCells { add(1) } }
        return rows
    }

    /// The index in `cells` where each row starts, for drawing; always starts with 0.
    static func rowStarts(cells: [DiffCell], columns: Int) -> [Int] {
        let columns = max(1, columns)
        var starts = [0]
        var filled = 0
        for (index, cell) in cells.enumerated() where cell.cells > 0 {
            if filled > 0, filled + cell.cells > columns {
                starts.append(index)
                filled = 0
            }
            filled += cell.cells
        }
        return starts
    }
}

/// The sizes the table is laid out with. The cell is measured once, on "M"; every width below is an
/// arithmetic function of it.
struct DiffRowMetrics: Equatable, Sendable {
    var cellWidth: Double
    var cellHeight: Double
    /// Unified mode scrolls sideways and does not wrap; split wraps.
    var wraps: Bool
    var fileHeaderHeight: Double
    var hunkHeaderHeight: Double
    var gapHeight: Double

    static let linePadding = 1.0
    static let numberPadding = 16.0
    static let markerPadding = 8.0
    static let trailingPadding = 10.0
    static let separatorWidth = 1.0

    func numberWidth(digits: Int) -> Double { Double(digits) * cellWidth + Self.numberPadding }
    var markerWidth: Double { cellWidth + Self.markerPadding }
    /// Where a line's text starts in unified mode.
    func unifiedTextX(digits: Int) -> Double { 2 * numberWidth(digits: digits) + markerWidth }
    /// Where a split side's text starts, from the side's left edge.
    func sideTextX(digits: Int) -> Double { numberWidth(digits: digits) + markerWidth }

    func unifiedColumns(width: Double, digits: Int) -> Int {
        columns(in: width - unifiedTextX(digits: digits) - Self.trailingPadding)
    }

    func sideColumns(width: Double, digits: Int) -> Int {
        columns(in: (width - Self.separatorWidth) / 2 - sideTextX(digits: digits) - Self.trailingPadding)
    }

    private func columns(in available: Double) -> Int {
        max(1, Int((available / cellWidth + 1e-9).rounded(.down)))
    }

    func lineHeight(rows: Int) -> Double { Double(rows) * cellHeight + 2 * Self.linePadding }
}

/// The height of every row of a table, with the per-line row counts cached by the columns they were
/// computed for: a width that leaves a line's columns as they were recomputes nothing for it.
struct DiffRowHeights: Sendable {
    let rows: [DiffRowItem]
    let mode: DiffDisplayMode
    private var counts: [Int32]
    private var columnsUsed: [Int32]
    private(set) var widestLineCells: Int?

    init(rows: [DiffRowItem], mode: DiffDisplayMode) {
        self.rows = rows
        self.mode = mode
        counts = Array(repeating: 1, count: rows.count)
        columnsUsed = Array(repeating: 0, count: rows.count)
    }

    func height(of index: Int, metrics: DiffRowMetrics, width: Double) -> Double {
        var copy = self
        return copy.computeHeight(of: index, metrics: metrics, width: width)
    }

    /// Every row's height, computing only the rows whose columns changed since last time; nil when
    /// `isCancelled` says so (checked between chunks), leaving the cache as far as it got.
    mutating func heights(metrics: DiffRowMetrics, width: Double, isCancelled: () -> Bool = { false }) -> [Double]? {
        var result = [Double](repeating: 0, count: rows.count)
        for index in rows.indices {
            if index % 512 == 0, isCancelled() { return nil }
            result[index] = computeHeight(of: index, metrics: metrics, width: width)
        }
        return result
    }

    /// The heights of `range` only, for the rows around the viewport.
    mutating func heights(of range: Range<Int>, metrics: DiffRowMetrics, width: Double) -> [Double] {
        range.map { computeHeight(of: $0, metrics: metrics, width: width) }
    }

    mutating func computeHeight(of index: Int, metrics: DiffRowMetrics, width: Double) -> Double {
        switch rows[index].row {
        case .file: return metrics.fileHeaderHeight
        case .hunk: return metrics.hunkHeaderHeight
        case .gap: return metrics.gapHeight
        case .line(let line, let digits):
            guard metrics.wraps else { return metrics.lineHeight(rows: 1) }
            let columns = metrics.unifiedColumns(width: width, digits: digits)
            return metrics.lineHeight(rows: lineRows(at: index, line: line, columns: columns))
        case .pair(let old, let new, let digits):
            guard metrics.wraps else { return metrics.lineHeight(rows: 1) }
            let columns = metrics.sideColumns(width: width, digits: digits)
            if columnsUsed[index] != Int32(columns) {
                columnsUsed[index] = Int32(columns)
                let oldRows = old.map { rowsOfLine($0, columns: columns) } ?? 1
                let newRows = new.map { rowsOfLine($0, columns: columns) } ?? 1
                counts[index] = Int32(max(oldRows, newRows))
            }
            return metrics.lineHeight(rows: Int(counts[index]))
        }
    }

    private mutating func lineRows(at index: Int, line: DiffLine, columns: Int) -> Int {
        if columnsUsed[index] != Int32(columns) {
            columnsUsed[index] = Int32(columns)
            counts[index] = Int32(rowsOfLine(line, columns: columns))
        }
        return Int(counts[index])
    }

    private func rowsOfLine(_ line: DiffLine, columns: Int) -> Int {
        DiffCellRule.rowCount(of: line.text, marker: line.missingNewline, columns: columns)
    }

    /// The widest line in cells, for the sideways extent of an unwrapped table.
    mutating func widest() -> Int {
        if let widestLineCells { return widestLineCells }
        var widest = 0
        for item in rows {
            switch item.row {
            case .line(let line, _): widest = max(widest, DiffCellRule.cellCount(of: line.text, marker: line.missingNewline))
            case .pair(let old, let new, _):
                for line in [old, new].compactMap({ $0 }) {
                    widest = max(widest, DiffCellRule.cellCount(of: line.text, marker: line.missingNewline))
                }
            default: break
            }
        }
        widestLineCells = widest
        return widest
    }

    // MARK: Offsets

    /// `offsets[i]` is the top of row `i` and `offsets[rows.count]` the document's height.
    static func offsets(_ heights: [Double]) -> [Double] {
        var result = [Double](repeating: 0, count: heights.count + 1)
        var total = 0.0
        for (index, height) in heights.enumerated() {
            result[index] = total
            total += height
        }
        result[heights.count] = total
        return result
    }

    /// The row at `y`: the last row whose top is at or above it, clamped to the rows there are.
    static func row(atY y: Double, in offsets: [Double]) -> Int {
        guard offsets.count > 1 else { return 0 }
        var low = 0, high = offsets.count - 2
        while low < high {
            let middle = (low + high + 1) / 2
            if offsets[middle] <= y { low = middle } else { high = middle - 1 }
        }
        return low
    }
}
