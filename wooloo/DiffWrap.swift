import Foundation

// Reading options of the diff table (epic #385, issue #395): when Split reads as Unified, and where an unwrapped
// Split puts its two halves. Pure and Foundation-only; the table and its rows read these values.

extension DiffDisplayMode {
    /// A Split preference is shown as Unified while the table is narrower than this (VS Code's default).
    static let sideBySideMinimumWidth = 900.0

    /// The mode a table of `width` points shows for `preferred`. A width of 0 or less is a table that is not laid
    /// out yet: it shows the preference. Unified never changes.
    static func effective(preferred: DiffDisplayMode, width: Double) -> DiffDisplayMode {
        guard preferred == .split, width > 0, width < sideBySideMinimumWidth else { return preferred }
        return .unified
    }
}

/// Whether a diff's long lines wrap: View > Wrap Lines decides, in Unified and in Split, in every host (design 1).
/// A host used to force it on for Split; `mode` is here so that no host does again.
enum DiffWrapping {
    static func wraps(option: Bool, mode: DiffDisplayMode) -> Bool { option }
}

/// Where the halves of an unwrapped Split row are (design 1). The row is `viewport + scrollRange` wide; the clip
/// view's x is `offset`. Each half is `half` wide and follows the visible rect, so the line numbers, the markers
/// and the separator stay where they are on screen, while both texts keep the position a native scroll gives them
/// in the row and are clipped to their half. At offset 0 with no range this is the geometry of a Split row of
/// width `viewport`.
struct DiffSplitLayout: Equatable, Sendable {
    /// A span of x in the row's coordinates.
    struct Span: Equatable, Sendable {
        var minX: Double
        var maxX: Double
        var width: Double { maxX - minX }
        func contains(_ x: Double) -> Bool { x >= minX && x < maxX }
    }

    let viewport: Double
    /// The clip's x, clamped to `0…range` so a rubber-band over-scroll does not pull the gutters off their edges.
    let offset: Double
    let range: Double
    let half: Double
    let old: Span
    let separator: Span
    let new: Span

    init(viewport: Double, offset: Double, range: Double) {
        self.viewport = viewport
        self.range = max(0, range)
        self.offset = min(max(offset, 0), self.range)
        half = max(0, (viewport - DiffRowMetrics.separatorWidth) / 2)
        old = Span(minX: self.offset, maxX: self.offset + half)
        separator = Span(minX: self.offset + half, maxX: self.offset + half + DiffRowMetrics.separatorWidth)
        new = Span(minX: separator.maxX, maxX: self.offset + viewport)
    }

    func half(of side: DiffAnchor.Side) -> Span { side == .old ? old : new }

    /// Where a side's text starts in the row: the same for every offset (the text scrolls, the half does not).
    /// `textX` is `DiffRowMetrics.sideTextX(digits:)` of the line's file.
    func textOrigin(of side: DiffAnchor.Side, textX: Double) -> Double {
        side == .old ? textX : half + DiffRowMetrics.separatorWidth + textX
    }

    /// The part of a half where its text shows: right of the gutter, left of the trailing padding.
    func textClip(of side: DiffAnchor.Side, textX: Double) -> Span {
        let span = half(of: side)
        return Span(minX: span.minX + textX, maxX: max(span.minX + textX, span.maxX - DiffRowMetrics.trailingPadding))
    }

    /// The side a click at row x `x` is on.
    func side(atX x: Double) -> DiffAnchor.Side { x < separator.minX ? .old : .new }

    /// How far the widest line (of either side) overflows the narrowest text area. Zero when every line fits,
    /// which is a table exactly as wide as the viewport. `maxDigits` is the widest line-number column of any file,
    /// so every file can scroll to the end of its widest line.
    static func scrollRange(widestCells: Int, maxDigits: Int, viewport: Double, metrics: DiffRowMetrics) -> Double {
        let half = max(0, (viewport - DiffRowMetrics.separatorWidth) / 2)
        let area = half - metrics.sideTextX(digits: maxDigits) - DiffRowMetrics.trailingPadding
        return max(0, Double(widestCells) * metrics.cellWidth - area)
    }
}
