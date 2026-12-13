//
//  LineFragmentView.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 8/14/23.
//

import AppKit
import CodeEditTextViewObjC

/// Displays a line fragment.
final class LineFragmentView: NSView {
    private weak var lineFragment: LineFragment?

    override var isFlipped: Bool {
        true
    }

    override var isOpaque: Bool {
        false
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Prepare the view for reuse, clears the line fragment reference.
    override func prepareForReuse() {
        super.prepareForReuse()
        lineFragment = nil
    }

    /// wooloo patch: rows wider than this many points are shown through a window around the visible part
    /// instead of one view as wide as the row. AppKit leaves a layer tens of thousands of points wide blank, so
    /// an unwrapped minified line of a few thousand characters showed nothing.
    static let maximumDirectWidth: CGFloat = 8_192

    /// How far into the row the view starts, for a windowed row.
    private(set) var windowOffset: CGFloat = 0

    /// Whether the view shows only a window of its row.
    var isWindowed: Bool { (lineFragment?.width ?? 0) > Self.maximumDirectWidth }

    /// Set a new line fragment for this view, updating view size.
    /// - Parameter newFragment: The new fragment to use.
    public func setLineFragment(_ newFragment: LineFragment) {
        self.lineFragment = newFragment
        windowOffset = 0
        self.frame.size = CGSize(width: newFragment.width, height: newFragment.scaledHeight)
    }

    /// For a windowed row, covers the visible part with a margin of a visible width on each side, and moves
    /// only once the visible part leaves it. `leftInset` is where the row starts in the text view.
    func showWindow(around visibleRect: NSRect, leftInset: CGFloat) {
        guard let lineFragment, isWindowed else { return }
        let width = min(lineFragment.width, max(visibleRect.width, 1) * 3)
        let visibleStart = visibleRect.minX - leftInset
        let visibleEnd = visibleRect.maxX - leftInset
        if frame.width == width, windowOffset <= max(visibleStart, 0),
           windowOffset + width >= min(visibleEnd, lineFragment.width) {
            return
        }
        windowOffset = min(max(visibleStart - visibleRect.width, 0), lineFragment.width - width)
        frame = CGRect(x: leftInset + windowOffset, y: frame.minY, width: width, height: lineFragment.scaledHeight)
        needsDisplay = true
    }

    /// Draws the line fragment in the graphics context.
    override func draw(_ dirtyRect: NSRect) {
        guard let lineFragment, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        context.saveGState()

        // wooloo: inherit AppKit's native smoothing policy, as the terminal does.
        // Private smoothing overrides produced a different stroke weight here.
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)

        context.textMatrix = .init(scaleX: 1, y: -1)
        let baseline = CGPoint(
            x: 0,
            y: lineFragment.height - lineFragment.descent + (lineFragment.heightDifference/2)
        )
        // Align in device pixels, including the fragment's translated origin.
        let deviceBaseline = context.convertToDeviceSpace(baseline)
        context.textPosition = context.convertToUserSpace(
            CGPoint(x: deviceBaseline.x.rounded(), y: deviceBaseline.y.rounded())
        )

        if isWindowed {
            // wooloo patch: draw only the glyphs in the window, offset to where it starts in the row.
            context.translateBy(x: -windowOffset, y: 0)
            Self.drawGlyphs(of: lineFragment.ctLine, from: windowOffset + dirtyRect.minX - 64,
                            to: windowOffset + dirtyRect.maxX + 64, in: context)
        } else {
            CTLineDraw(lineFragment.ctLine, context)
        }
        context.restoreGState()
    }

    /// wooloo patch: draws the glyphs of `line` whose positions fall between `minX` and `maxX`, run by run, at
    /// the context's text position, as `CTLineDraw` would draw them; each run's range is found by binary search.
    static func drawGlyphs(of line: CTLine, from minX: CGFloat, to maxX: CGFloat, in context: CGContext) {
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return }
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            func x(_ glyph: Int) -> CGFloat {
                var point = CGPoint.zero
                CTRunGetPositions(run, CFRange(location: glyph, length: 1), &point)
                return point.x
            }
            let runStart = min(x(0), x(count - 1))
            let runEnd = runStart + CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
            guard runStart <= maxX, runEnd >= minX else { continue }
            // Glyphs of right-to-left and reordered runs are not in visual order: draw them whole.
            let status = CTRunGetStatus(run)
            if status.contains(.nonMonotonic) || status.contains(.rightToLeft) {
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
                continue
            }
            // The first glyph for which `isPast` holds; positions grow with the glyph index.
            func firstGlyph(where isPast: (CGFloat) -> Bool) -> Int {
                var low = 0, high = count
                while low < high {
                    let middle = (low + high) / 2
                    if isPast(x(middle)) { high = middle } else { low = middle + 1 }
                }
                return low
            }
            let start = max(firstGlyph { $0 >= minX } - 1, 0)
            let end = min(firstGlyph { $0 > maxX } + 1, count)
            guard end > start else { continue }
            CTRunDraw(run, context, CFRange(location: start, length: end - start))
        }
    }
}
