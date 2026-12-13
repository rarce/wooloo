//
//  TextLayoutManager.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 6/21/23.
//

import Foundation
import AppKit

public protocol TextLayoutManagerDelegate: AnyObject {
    func layoutManagerHeightDidUpdate(newHeight: CGFloat)
    func layoutManagerMaxWidthDidChange(newWidth: CGFloat)
    func layoutManagerTypingAttributes() -> [NSAttributedString.Key: Any]
    func textViewportSize() -> CGSize
    func layoutManagerYAdjustment(_ yAdjustment: CGFloat)
    func layoutManagerDidEndTransaction()

    var visibleRect: NSRect { get }
}

public extension TextLayoutManagerDelegate {
    func layoutManagerDidEndTransaction() { }
}

/// The text layout manager manages laying out lines in a code document.
public class TextLayoutManager: NSObject {
    // MARK: - Public Properties

    public weak var delegate: TextLayoutManagerDelegate?
    public var lineHeightMultiplier: CGFloat {
        didSet {
            setNeedsLayout()
        }
    }
    public var wrapLines: Bool {
        didSet {
            // wooloo patch: every line gets the estimated height again, as in a newly opened document, rather than
            // keeping the height it was laid out at until it comes into view, and the row at the top stays there.
            if wrapLines != oldValue {
                // A second toggle before a pass would find the lines without layout: keep the first anchor.
                if pendingTop == nil {
                    pendingTop = topAnchor()
                }
                lineStorage.resetHeights(to: estimateLineHeight()) { line in
                    if !line.lineFragments.isEmpty { line.setNeedsLayout() }
                }
                layoutView?.needsLayout = true
            }
            setNeedsLayout()
        }
    }
    public var detectedLineEnding: LineEnding = .lineFeed
    /// The edge insets to inset all text layout with.
    public var edgeInsets: HorizontalEdgeInsets = .zero {
        didSet {
            delegate?.layoutManagerMaxWidthDidChange(newWidth: maxLineWidth + edgeInsets.horizontal)
            setNeedsLayout()
        }
    }

    /// The number of lines in the document
    public var lineCount: Int {
        lineStorage.count
    }

    /// The strategy to use when breaking lines. Defaults to ``LineBreakStrategy/word``.
    public var lineBreakStrategy: LineBreakStrategy = .word {
        didSet {
            setNeedsLayout()
        }
    }

    /// The amount of extra vertical padding used to lay out lines in before they come into view.
    ///
    /// This solves a small problem with layout performance, if you're seeing layout lagging behind while scrolling,
    /// adjusting this value higher may help fix that.
    /// Defaults to `350`.
    public var verticalLayoutPadding: CGFloat = 350 {
        didSet {
            setNeedsLayout()
        }
    }

    // MARK: - Internal

    weak var textStorage: NSTextStorage?
    var lineStorage: TextLineStorage<TextLine> = TextLineStorage()
    var markedTextManager: MarkedTextManager = MarkedTextManager()
    private let viewReuseQueue: ViewReuseQueue<LineFragmentView, UUID> = ViewReuseQueue()
    package var visibleLineIds: Set<TextLine.ID> = []
    /// Used to force a complete re-layout using `setNeedsLayout`
    package var needsLayout: Bool = false

    package var transactionCounter: Int = 0
    public var isInTransaction: Bool {
        transactionCounter > 0
    }
    #if DEBUG
    /// Guard variable for an assertion check in debug builds.
    /// Ensures that layout calls are not overlapping, potentially causing layout issues.
    /// This is used over a lock, as locks in performant code such as this would be detrimental to performance.
    /// Also only included in debug builds. DO NOT USE for checking if layout is active or not. That is an anti-pattern.
    private var isInLayout: Bool = false
    #endif

    weak var layoutView: NSView?

    /// wooloo patch: where the view's top was before the lines rewrap, to go back to after the pass.
    struct TopAnchor {
        /// The first character of the row at the top, or a character in it.
        let offset: Int
        /// How far into that row the view starts.
        let dy: CGFloat
    }
    /// wooloo patch: the top before wrapping changed or a batch edited its hidden rows, until layout can run.
    var pendingTop: TopAnchor?
    /// A batch maps document positions, never the character offsets of stale wrapped rows.
    struct EditTop {
        var anchor: TopAnchor
        var rowStart: Int
        var lineStart: Int
        var shouldKeep = false
        let viewportTop: CGFloat
    }
    var editTop: EditTop?
    var pendingEditTop: EditTop?
    /// A canceled or unavailable anchor must not be captured again from partially edited rows.
    var capturedEditTop = false
    /// wooloo patch: the last top kept, used again while it is still at the top, so that going to another width and
    /// back keeps the same character rather than the start of the row it was in.
    var keptTop: TopAnchor?
    /// wooloo patch: the line that keeps the rows a new font dropped, until the next layout pass.
    weak var lineKeepingRows: TextLine?
    private var lastLayoutWidth: CGFloat?
    /// wooloo patch: where an adjustment of the scroll position meant the view's top to be, while the layout passes
    /// it causes run.
    private var adjustedTop: CGFloat?

    /// The calculated maximum width of all laid out lines.
    /// - Note: This does not indicate *the* maximum width of the text view if all lines have not been laid out.
    ///         This will be updated if it comes across a wider line.
    var maxLineWidth: CGFloat = 0 {
        didSet {
            delegate?.layoutManagerMaxWidthDidChange(newWidth: maxLineWidth + edgeInsets.horizontal)
        }
    }
    /// The maximum width available to lay out lines in.
    var maxLineLayoutWidth: CGFloat {
        wrapLines ? (delegate?.textViewportSize().width ?? .greatestFiniteMagnitude) - edgeInsets.horizontal
        : .greatestFiniteMagnitude
    }

    /// Contains all data required to perform layout on a text line.
    private struct LineLayoutData {
        let minY: CGFloat
        let maxY: CGFloat
        let maxWidth: CGFloat
    }

    // MARK: - Init

    /// Initialize a text layout manager and prepare it for use.
    /// - Parameters:
    ///   - textStorage: The text storage object to use as a data source.
    ///   - lineHeightMultiplier: The multiplier to use for line heights.
    ///   - wrapLines: Set to true to wrap lines to the visible editor width.
    ///   - textView: The view to layout text fragments in.
    ///   - delegate: A delegate for the layout manager.
    init(
        textStorage: NSTextStorage,
        lineHeightMultiplier: CGFloat,
        wrapLines: Bool,
        textView: NSView,
        delegate: TextLayoutManagerDelegate?
    ) {
        self.textStorage = textStorage
        self.lineHeightMultiplier = lineHeightMultiplier
        self.wrapLines = wrapLines
        self.layoutView = textView
        self.delegate = delegate
        super.init()
        prepareTextLines()
    }

    /// Prepares the layout manager for use.
    /// Parses the text storage object into lines and builds the `lineStorage` object from those lines.
    func prepareTextLines() {
        guard lineStorage.count == 0, let textStorage else { return }
        #if DEBUG
        // Grab some performance information if debugging.
        var info = mach_timebase_info()
        guard mach_timebase_info(&info) == KERN_SUCCESS else { return }
        let start = mach_absolute_time()
        #endif

        lineStorage.buildFromTextStorage(textStorage, estimatedLineHeight: estimateLineHeight())
        detectedLineEnding = LineEnding.detectLineEnding(lineStorage: lineStorage, textStorage: textStorage)

        #if DEBUG
        let end = mach_absolute_time()
        let elapsed = end - start
        let nanos = elapsed * UInt64(info.numer) / UInt64(info.denom)
        let msec = TimeInterval(nanos) / TimeInterval(NSEC_PER_MSEC)
        logger.info("TextLayoutManager built in: \(msec, privacy: .public)ms")
        #endif
    }

    /// Resets the layout manager to an initial state.
    func reset() {
        lineStorage.removeAll()
        visibleLineIds.removeAll()
        viewReuseQueue.queuedViews.removeAll()
        viewReuseQueue.usedViews.removeAll()
        maxLineWidth = 0
        markedTextManager.removeAll()
        keptTop = nil // wooloo patch: offsets into the old text
        pendingTop = nil
        editTop = nil
        pendingEditTop = nil
        capturedEditTop = false
        prepareTextLines()
        setNeedsLayout()
    }

    /// Estimates the line height for the current typing attributes.
    /// Takes into account ``TextLayoutManager/lineHeightMultiplier``.
    /// - Returns: The estimated line height.
    public func estimateLineHeight() -> CGFloat {
        if let _estimateLineHeight {
            return _estimateLineHeight
        } else {
            let string = NSAttributedString(string: "0", attributes: delegate?.layoutManagerTypingAttributes() ?? [:])
            let typesetter = CTTypesetterCreateWithAttributedString(string)
            let ctLine = CTTypesetterCreateLine(typesetter, CFRangeMake(0, 1))
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)
            _estimateLineHeight = (ascent + descent + leading) * lineHeightMultiplier
            return _estimateLineHeight!
        }
    }

    /// The last known line height estimate. If  set to `nil`, will be recalculated the next time
    /// ``TextLayoutManager/estimateLineHeight()`` is called.
    private var _estimateLineHeight: CGFloat?

    // MARK: - Layout

    /// Asserts that the caller is not in an active layout pass.
    /// See docs on ``isInLayout`` for more details.
    private func assertNotInLayout() {
        #if DEBUG // This is redundant, but it keeps the flag debug-only too which helps prevent misuse.
        assert(!isInLayout, "layoutLines called while already in a layout pass. This is a programmer error.")
        #endif
    }

    /// Lays out all visible lines
    func layoutLines(in rect: NSRect? = nil) { // swiftlint:disable:this function_body_length
        assertNotInLayout()
        guard layoutView?.superview != nil,
              let visibleRect = rect ?? delegate?.visibleRect,
              !isInTransaction,
              let textStorage else {
            return
        }
        // A skipped pass must retain its anchor. A scroll while waiting cancels it; consume it
        // before layout can itself scroll, so those synchronous viewport callbacks cannot replay it.
        cancelTopAfterScrolling()
        let toggledTop = pendingTop
        pendingTop = nil
        pendingEditTop = nil
        // wooloo patch: lines rewrapped to another width have other heights; keep the row at the top in place.
        // Noted before the pass: finding it can lay out the line at the top, which can lay out again.
        let layoutWidth = maxLineLayoutWidth
        var anchor = toggledTop
        if anchor == nil, let lastLayoutWidth, lastLayoutWidth != layoutWidth {
            anchor = topAnchor()
        }
        lastLayoutWidth = layoutWidth
        let keepsTop = anchor != nil
        #if DEBUG
        isInLayout = true
        #endif
        let minY = max(visibleRect.minY - verticalLayoutPadding, 0)
        let maxY = max(visibleRect.maxY + verticalLayoutPadding, 0)
        // wooloo patch: the lines above the view's top that change height move the view by as much, not only the
        // line that starts above the layout rect, as upstream does. `grown` is how much the lines laid out so far in
        // this pass grew, to find where a line started before the pass. The view's own top, also for a pass over
        // another rect (Shift-Page Up or Down lays out a page at the cursor), since the adjustment scrolls the view.
        let top = viewTop ?? visibleRect.minY
        var grown: CGFloat = 0
        let originalHeight = lineStorage.height
        var usedFragmentIDs = Set<UUID>()
        var forceLayout: Bool = needsLayout
        var newVisibleLines: Set<TextLine.ID> = []
        var yContentAdjustment: CGFloat = 0
        var maxFoundLineWidth = maxLineWidth

        // Layout all lines, fetching lines lazily as they are laid out.
        for linePosition in lineStorage.linesStartingAt(minY, until: maxY).lazy {
            guard linePosition.yPos < maxY else { break }
            if forceLayout
                || linePosition.data.needsLayout(maxWidth: layoutWidth) // wooloo patch: once a pass
                || !visibleLineIds.contains(linePosition.data.id) {
                // wooloo patch: how far below the line's start the view's top is, and for the line it is in, the row
                // there as laid out before, also when a new font dropped it (its first character in the line, and how
                // far into the row the top is, as a share of the row's height, which can change).
                let depth = top - (linePosition.yPos - grown)
                let straddlesTop = depth > 0 && depth < linePosition.height
                let topRow = straddlesTop ? linePosition.data.lastRow(atPosition: depth, height: linePosition.height)
                    : nil
                let lineSize = layoutLine(
                    linePosition,
                    textStorage: textStorage,
                    layoutData: LineLayoutData(minY: minY, maxY: maxY, maxWidth: layoutWidth),
                    laidOutFragmentIDs: &usedFragmentIDs
                )
                if lineSize.height != linePosition.height {
                    let deltaHeight = lineSize.height - linePosition.height
                    lineStorage.update(
                        atIndex: linePosition.range.location,
                        delta: 0,
                        deltaHeight: deltaHeight
                    )
                    // If we've updated a line's height, force re-layout for the rest of the pass.
                    forceLayout = true
                    grown += deltaHeight

                    if depth >= linePosition.height {
                        // Adjust the scroll position by the difference between the new height and old.
                        yContentAdjustment += deltaHeight
                    } else if let topRow, let row = linePosition.data.lineFragments.getLine(atOffset: topRow.offset) {
                        // wooloo patch: the row that was at the top stays there.
                        yContentAdjustment += row.yPos + topRow.share * row.height - depth
                    } else if straddlesTop {
                        // wooloo patch: without its rows from before (an estimated height), the same share of the
                        // line stays above the top.
                        yContentAdjustment += deltaHeight * depth / linePosition.height
                    }
                }
                if maxFoundLineWidth < lineSize.width {
                    maxFoundLineWidth = lineSize.width
                }
            } else {
                // wooloo patch: a line taller than the layout rect has views only for its rows inside the rect.
                // Place the rows that scrolled in and keep the views of those still inside; the rest are dequeued.
                if !linePosition.range.isEmpty {
                    placeFragmentViews(of: linePosition, minY: minY, maxY: maxY, missingOnly: true,
                                       placedFragmentIDs: &usedFragmentIDs)
                }
            }
            newVisibleLines.insert(linePosition.data.id)
        }

        // wooloo patch: rows kept for the line at the top serve this pass only.
        lineKeepingRows?.dropKeptRows()
        lineKeepingRows = nil

        // Enqueue any lines not used in this layout pass.
        viewReuseQueue.enqueueViews(notInSet: usedFragmentIDs)
        // wooloo patch: a horizontal scroll lays out no row again; move the windows of wide rows to it.
        updateWideFragmentWindows(visibleRect)

        // Update the visible lines with the new set.
        visibleLineIds = newVisibleLines

        #if DEBUG
        isInLayout = false
        #endif

        // These are fine to update outside of `isInLayout` as our internal data structures are finalized at this point
        // so laying out again won't break our line storage or visible line.

        if maxFoundLineWidth > maxLineWidth {
            maxLineWidth = maxFoundLineWidth
        }

        if yContentAdjustment != 0 && !keepsTop { // wooloo patch: keeping the top moves the view instead
            // wooloo patch: from where the adjustment that led to this pass meant the top to be, rather than where
            // the scroll view put it, aligned to the display's pixels: on a 1x display each scroll lands up to half a
            // point away, which added up over the passes the adjustments cause.
            let adjustment = yContentAdjustment + (adjustedTop.map { $0 - top } ?? 0)
            let outerTop = adjustedTop
            adjustedTop = top + adjustment
            delegate?.layoutManagerYAdjustment(adjustment)
            adjustedTop = outerTop
        }

        if originalHeight != lineStorage.height || layoutView?.frame.size.height != lineStorage.height {
            delegate?.layoutManagerHeightDidUpdate(newHeight: lineStorage.height)
        }

        needsLayout = false

        // wooloo patch: when the top cannot be found after all, make up for the lines above as upstream does.
        if let anchor, !keepTop(anchor), yContentAdjustment != 0 {
            delegate?.layoutManagerYAdjustment(yContentAdjustment)
        }
    }

    // MARK: - wooloo patch: keep the row at the top

    /// The view's top in the text view, below the scroll view's top inset; unlike `visibleRect`, not rounded.
    var viewTop: CGFloat? {
        if let scrollView = layoutView?.enclosingScrollView {
            return scrollView.documentVisibleRect.minY + scrollView.contentInsets.top
        }
        return delegate?.visibleRect.minY
    }

    /// Called at the viewport callback too, so scrolling away and back still cancels a pending edit.
    func cancelTopAfterScrolling() {
        guard let top = viewTop else { return }
        // A wrapping toggle resets every height estimate and can automatically clamp the
        // scroll position before its pass. Its existing anchor must survive that clamp.
        let expectedTop = editTop?.viewportTop ?? pendingEditTop?.viewportTop
        guard let expectedTop, abs(top - expectedTop) > 0.5 else { return }
        editTop = nil
        pendingEditTop = nil
        pendingTop = nil
        keptTop = nil
    }

    /// The character at the start of the row at the top of the view, as laid out now, and how far into the row the
    /// view starts; or the last top kept while the view is still there.
    func topAnchor() -> TopAnchor? {
        guard let top = viewTop else { return nil }
        // Still at the top, as kept: within a point, since the scroll view can round the position to the display's
        // pixels afterwards. Lines above can have grown since, moving other text under the same y.
        // Measured only on a line laid out, as it is now; measuring would lay it out at the new width.
        if let keptTop, keptTop.offset <= (textStorage?.length ?? 0),
           textLineForOffset(keptTop.offset)?.data.lineFragments.isEmpty == false,
           let row = verticalRectForOffset(keptTop.offset), abs(row.minY + keptTop.dy - top) < 1 {
            return keptTop
        }
        // Just inside the top: the row above can end there. A line without layout gives its start, as
        // `EditorSessionCoordinator.anchor(in:)` does.
        guard let position = textLineForPosition(top + 1) else { return nil }
        let fragment = position.data.lineFragments.getLine(atPosition: top + 1 - position.yPos)
        let offset = position.range.location + (fragment?.range.location ?? 0)
        guard let row = verticalRectForOffset(offset) else { return nil }
        return TopAnchor(offset: offset, dy: top - row.minY)
    }

    /// Scrolls `anchor` back to the top of the view, again while laying out the lines that come into view moves
    /// it, at most 20 times. Returns false when it could not find the anchor, without scrolling.
    private func keepTop(_ anchor: TopAnchor) -> Bool {
        guard anchor.offset <= (textStorage?.length ?? 0), viewTop != nil, verticalRectForOffset(anchor.offset) != nil else {
            return false
        }
        for _ in 0..<20 {
            guard let top = viewTop, let row = verticalRectForOffset(anchor.offset) else { break }
            let target = row.minY + anchor.dy
            guard abs(target - top) > 0.5 else { break }
            delegate?.layoutManagerYAdjustment(target - top)
            // At the end of the document, or the view did not move.
            if viewTop == top { break }
        }
        keptTop = anchor
        return true
    }

    /// Lays out a single text line.
    /// - Parameters:
    ///   - position: The line position from storage to use for layout.
    ///   - textStorage: The text storage object to use for text info.
    ///   - layoutData: The information required to perform layout for the given line.
    ///   - laidOutFragmentIDs: Updated by this method as line fragments are laid out.
    /// - Returns: A `CGSize` representing the max width and total height of the laid out portion of the line.
    private func layoutLine(
        _ position: TextLineStorage<TextLine>.TextLinePosition,
        textStorage: NSTextStorage,
        layoutData: LineLayoutData,
        laidOutFragmentIDs: inout Set<UUID>
    ) -> CGSize {
        let lineDisplayData = TextLine.DisplayData(
            maxWidth: layoutData.maxWidth,
            lineHeightMultiplier: lineHeightMultiplier,
            estimatedLineHeight: estimateLineHeight()
        )

        let line = position.data
        line.prepareForDisplay(
            displayData: lineDisplayData,
            range: position.range,
            stringRef: textStorage,
            markedRanges: markedTextManager.markedRanges(in: position.range),
            breakStrategy: lineBreakStrategy
        )

        if position.range.isEmpty {
            return CGSize(width: 0, height: estimateLineHeight())
        }

        // wooloo patch: return the whole line's height, as upstream does since 0.10.0, while placing views only for
        // the rows inside the layout rect. Returning the height of the rows placed stored part of a wrapped line's
        // height as its height when the line started above the rect. The pass then moved the scroll position by the
        // difference, the scroll laid out again from a point inside the same line, which got another partial
        // height, and so on until the stack overflowed (`layoutManagerYAdjustment` → scroll → `updatedViewport`).
        // Upstream places every row instead, which for a long wrapped line means tens of thousands of views.
        let width = placeFragmentViews(of: position, minY: layoutData.minY, maxY: layoutData.maxY, missingOnly: false,
                                       placedFragmentIDs: &laidOutFragmentIDs)
        return CGSize(width: width, height: line.lineFragments.height)
    }

    /// wooloo patch: places views for the rows of a laid out line inside `minY..<maxY`, or with `missingOnly` only
    /// for those without one, and returns the widest row's width.
    @discardableResult
    private func placeFragmentViews(
        of position: TextLineStorage<TextLine>.TextLinePosition,
        minY: CGFloat,
        maxY: CGFloat,
        missingOnly: Bool,
        placedFragmentIDs: inout Set<UUID>
    ) -> CGFloat {
        var width: CGFloat = 0
        let relativeMinY = max(minY - position.yPos, 0)
        let relativeMaxY = max(maxY - position.yPos, relativeMinY)
        for lineFragmentPosition in position.data.lineFragments.linesStartingAt(relativeMinY, until: relativeMaxY) {
            let lineFragment = lineFragmentPosition.data
            if !missingOnly || viewReuseQueue.usedViews[lineFragment.id] == nil {
                layoutFragmentView(for: lineFragmentPosition, at: position.yPos + lineFragmentPosition.yPos)
            }
            width = max(width, lineFragment.width)
            placedFragmentIDs.insert(lineFragment.id)
        }
        return width
    }

    /// Lays out a line fragment view for the given line fragment at the specified y value.
    /// - Parameters:
    ///   - lineFragment: The line fragment position to lay out a view for.
    ///   - yPos: The y value at which the line should begin.
    private func layoutFragmentView(
        for lineFragment: TextLineStorage<LineFragment>.TextLinePosition,
        at yPos: CGFloat
    ) {
        let view = viewReuseQueue.getOrCreateView(forKey: lineFragment.data.id)
        view.setLineFragment(lineFragment.data)
        view.frame.origin = CGPoint(x: edgeInsets.left, y: yPos)
        if let visibleRect = delegate?.visibleRect {
            view.showWindow(around: visibleRect, leftInset: edgeInsets.left)
        }
        layoutView?.addSubview(view)
        view.needsDisplay = true
    }

    /// wooloo patch: keeps each row wider than `LineFragmentView.maximumDirectWidth` drawing the part of it
    /// around `visibleRect`.
    private func updateWideFragmentWindows(_ visibleRect: NSRect) {
        for view in viewReuseQueue.usedViews.values where view.isWindowed {
            view.showWindow(around: visibleRect, leftInset: edgeInsets.left)
        }
    }

    deinit {
        lineStorage.removeAll()
        layoutView = nil
        delegate = nil
    }
}
