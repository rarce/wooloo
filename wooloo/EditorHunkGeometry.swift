import AppKit
import CodeEditTextView
import CodeEditSourceEditor

/// Where a hunk is in the editor, in the text view's coordinates (the gutter shares them: it is a floating
/// subview that scrolls with the document and draws with the same line positions). One place for the tint of
/// unseen changes, the peek popover and the gutter click, so they agree with the bars.
enum EditorHunkGeometry {
    /// A deletion is a point, drawn by the gutter as a wedge this tall on each side of its edge.
    static let deletionReach: CGFloat = 6

    /// The vertical span of `count` lines starting at `line`, from the frames of the lines (`frame(i)` is the
    /// top and the height of line `i`, nil when it has none). A change spans its first line's top to its last
    /// line's bottom, the last clamped to the text. A deletion (`count == 0`) is an edge, top equal to bottom:
    /// the top of the line it precedes, or the bottom of the last line when it is at the end of the text.
    /// Nothing when the text has no lines.
    static func span(line: Int, count: Int, lineCount: Int,
                     frame: (Int) -> (y: CGFloat, height: CGFloat)?) -> (top: CGFloat, bottom: CGFloat)? {
        guard lineCount > 0 else { return nil }
        if count <= 0 {
            if line < lineCount {
                return frame(max(line, 0)).map { ($0.y, $0.y) }
            }
            return frame(lineCount - 1).map { ($0.y + $0.height, $0.y + $0.height) }
        }
        let first = min(max(line, 0), lineCount - 1)
        let last = min(max(line + count - 1, first), lineCount - 1)
        guard let top = frame(first), let bottom = frame(last) else { return nil }
        return (top.y, bottom.y + bottom.height)
    }

    /// The rect of lines `line..<line + count` across the text view, or nil before the text has laid out. A
    /// deletion gets a band of twice `deletionReach` around its edge, so something can point at it.
    @MainActor
    static func rect(line: Int, count: Int, in textView: TextView) -> CGRect? {
        let layout = textView.layoutManager
        guard let layout, let extent = span(line: line, count: count, lineCount: layout.lineCount, frame: { index in
            layout.textLineForIndex(index).map { ($0.yPos, $0.height) }
        }) else { return nil }
        if count <= 0 {
            return CGRect(x: 0, y: extent.top - deletionReach, width: textView.bounds.width, height: deletionReach * 2)
        }
        return CGRect(x: 0, y: extent.top, width: textView.bounds.width, height: extent.bottom - extent.top)
    }

    @MainActor
    static func rect(of hunk: EditorHunk, in textView: TextView) -> CGRect? {
        rect(line: hunk.newLine, count: hunk.newCount, in: textView)
    }
}

/// Which change of the gutter a point hits. Pure: the caller gives the lines' frames.
enum EditorGutterHit {
    /// The click target along the gutter's leading edge: the bar is 3 pt wide, too thin to aim at.
    static let stripWidth: CGFloat = 12

    /// The index of the bar the point (`x`, `y`, in the gutter) hits, from `bars` as `(line, count)`, `count`
    /// 0 for a deletion. Only the leading strip counts. A bar with lines is hit anywhere along them (top
    /// included, bottom not, so adjacent bars do not both match); a deletion within `deletionReach` of its
    /// edge. A bar wins over a deletion, which sits on the boundary between two lines, and among deletions
    /// the nearest does.
    static func index(atX x: CGFloat, y: CGFloat, bars: [(line: Int, count: Int)],
                      lineSpan: (_ line: Int, _ count: Int) -> (top: CGFloat, bottom: CGFloat)?) -> Int? {
        guard x >= 0, x < stripWidth else { return nil }
        var wedge: (index: Int, distance: CGFloat)?
        for (index, bar) in bars.enumerated() {
            guard let span = lineSpan(bar.line, bar.count) else { continue }
            if bar.count > 0 {
                if y >= span.top && y < span.bottom { return index }
            } else {
                let distance = abs(y - span.top)
                if distance <= EditorHunkGeometry.deletionReach, distance < (wedge?.distance ?? .infinity) {
                    wedge = (index, distance)
                }
            }
        }
        return wedge?.index
    }

    /// The drawn change at a point of `gutter`, read against the text view's layout.
    @MainActor
    static func change(at point: CGPoint, in changes: [GutterView.LineChange], textView: TextView) -> GutterView.LineChange? {
        guard let layout = textView.layoutManager else { return nil }
        let found = index(atX: point.x, y: point.y, bars: changes.map { ($0.line, $0.kind == .deleted ? 0 : $0.count) },
                          lineSpan: { line, count in
            EditorHunkGeometry.span(line: line, count: count, lineCount: layout.lineCount, frame: { index in
                layout.textLineForIndex(index).map { ($0.yPos, $0.height) }
            })
        })
        return found.map { changes[$0] }
    }
}
