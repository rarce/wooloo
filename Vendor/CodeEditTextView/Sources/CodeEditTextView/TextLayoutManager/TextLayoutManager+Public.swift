//
//  TextLayoutManager+Public.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 9/13/23.
//

import AppKit

extension TextLayoutManager {
    public func estimatedHeight() -> CGFloat {
        max(lineStorage.height, estimateLineHeight())
    }

    public func estimatedWidth() -> CGFloat {
        maxLineWidth + edgeInsets.horizontal
    }

    /// Finds a text line for the given y position relative to the text view.
    ///
    /// Y values begin at the top of the view and extend down. Eg, a `0` y value would  return the first line in
    /// the text view if it exists. Though, for that operation the user should instead use
    /// ``TextLayoutManager/textLineForIndex(_:)`` for reliability.
    ///
    /// - Parameter posY: The y position to find a line for.
    /// - Returns: A text line position, if a line could be found at the given y position.
    public func textLineForPosition(_ posY: CGFloat) -> TextLineStorage<TextLine>.TextLinePosition? {
        lineStorage.getLine(atPosition: posY)
    }

    /// Finds a text line for a given text offset.
    ///
    /// This method will not do any checking for document bounds, and will simply return `nil` if the offset if negative
    /// or outside the range of the document.
    ///
    /// However, if the offset is equal to the length of the text storage (one index past the end of the document) this
    /// method will return the last line in the document if it exists.
    ///
    /// - Parameter offset: The offset in the document to fetch a line for.
    /// - Returns: A text line position, if a line could be found at the given offset.
    public func textLineForOffset(_ offset: Int) -> TextLineStorage<TextLine>.TextLinePosition? {
        if offset == lineStorage.length {
            return lineStorage.last
        } else {
            return lineStorage.getLine(atOffset: offset)
        }
    }

    /// Finds text line and returns it if found.
    /// Lines are 0 indexed.
    /// - Parameter index: The line to find.
    /// - Returns: The text line position if any, `nil` if the index is out of bounds.
    public func textLineForIndex(_ index: Int) -> TextLineStorage<TextLine>.TextLinePosition? {
        guard index >= 0 && index < lineStorage.count else { return nil }
        return lineStorage.getLine(atIndex: index)
    }

    /// Calculates the text position at the given point in the view.
    /// - Parameter point: The point to translate to text position.
    /// - Returns: The text offset in the document where the given point is laid out.
    /// - Warning: If the requested point has not been laid out or it's layout has since been invalidated by edits or
    ///            other changes, this method will return the invalid data. For best results, ensure the text around the
    ///            point has been laid out or is visible before calling this method.
    public func textOffsetAtPoint(_ point: CGPoint) -> Int? {
        guard point.y <= estimatedHeight() else { // End position is a special case.
            return textStorage?.length
        }
        guard let position = lineStorage.getLine(atPosition: point.y),
              let fragmentPosition = position.data.typesetter.lineFragments.getLine(
                atPosition: point.y - position.yPos
              ) else {
            return nil
        }
        let fragment = fragmentPosition.data

        let x = point.x - edgeInsets.left
        let fragmentIndex: Int
        if fragment.width == 0 {
            fragmentIndex = fragmentPosition.range.location
        } else if x > fragment.width {
            fragmentIndex = fragmentPosition.range.max
        } else {
            fragmentIndex = CTLineGetStringIndexForPosition(fragment.ctLine, CGPoint(x: x, y: fragment.height / 2))
        }
        let offset = position.range.location + fragmentIndex
        // A hit on the final fragment belongs before its terminator. CRLF takes two UTF-16 units.
        if fragmentPosition.range.max == position.range.length,
           offset >= position.range.max - 2, let text = textStorage?.mutableString {
            return min(offset, LineEnding.contentEnd(of: position.range, in: text))
        }
        return offset
    }

    /// A wrapped line can change the heights used for the next arrow's hit test.
    /// Only skip the reveal pass for a visible, current line that fits on one row.
    func canRevealWithoutLayout(at offset: Int) -> Bool {
        guard wrapLines else { return true }
        guard !needsLayout, pendingTop == nil, pendingEditTop == nil,
              let line = textLineForOffset(offset), visibleLineIds.contains(line.data.id),
              !line.data.needsLayout(maxWidth: maxLineLayoutWidth) else { return false }
        return line.data.lineFragments.first?.range.length == line.range.length
    }

    /// Find a position for the character at a given offset.
    /// Returns the rect of the character at the given offset.
    /// The rect may represent more than one unicode unit, for instance if the offset is at the beginning of an
    /// emoji or non-latin glyph.
    /// - Parameter offset: The offset to create the rect for.
    /// - Returns: The found rect for the given offset.
    public func rectForOffset(_ offset: Int) -> CGRect? {
        guard offset != lineStorage.length else {
            return rectForEndOffset()
        }
        guard let linePosition = lineStorage.getLine(atOffset: offset) else {
            return nil
        }
        if linePosition.data.lineFragments.isEmpty {
            let newHeight = ensureLayoutFor(position: linePosition)
            if linePosition.height != newHeight {
                delegate?.layoutManagerHeightDidUpdate(newHeight: lineStorage.height)
            }
        }

        guard let fragmentPosition = linePosition.data.typesetter.lineFragments.getLine(
            atOffset: offset - linePosition.range.location
        ) else {
            return nil
        }

        // Get the *real* length of the character at the offset. If this is a surrogate pair it'll return the correct
        // length of the character at the offset.
        let realRange = textStorage?.length == 0
        ? NSRange(location: offset, length: 0)
        : textStorage?.mutableString.rangeOfComposedCharacterSequence(at: offset)
        ?? NSRange(location: offset, length: 0)

        let minXPos = Self.caretOffset(
            in: fragmentPosition.data.ctLine,
            at: realRange.location - linePosition.range.location // CTLines have the same relative range as the line
        )
        let maxXPos = Self.caretOffset(
            in: fragmentPosition.data.ctLine,
            at: realRange.max - linePosition.range.location
        )

        return CGRect(
            x: minXPos + edgeInsets.left,
            y: linePosition.yPos + fragmentPosition.yPos,
            width: maxXPos - minXPos,
            height: fragmentPosition.data.scaledHeight
        )
    }

    /// wooloo patch: rows longer than this many UTF-16 units take a caret's offset from glyph
    /// positions; see `caretOffset(in:at:)`.
    public static let fastCaretOffsetLength = 4_096

    /// wooloo patch: `CTLineGetOffsetForStringIndex` walks every caret cluster of the row, so on an
    /// unwrapped minified line each caret update after an edit or a highlight took seconds. A long
    /// row instead finds the run holding `index` and the glyph for it by binary search. Shorter rows,
    /// and runs that are right-to-left or out of string order, keep Core Text's answer.
    public static func caretOffset(in line: CTLine, at index: Int) -> CGFloat {
        if CTLineGetStringRange(line).length > fastCaretOffsetLength, let offset = glyphOffset(in: line, at: index) {
            return offset
        }
        return CTLineGetOffsetForStringIndex(line, index, nil)
    }

    /// The leading edge of the glyph for `index`, or the trailing edge of the run when `index` is past
    /// its end; inside a cluster such as a ligature, the cluster's leading edge.
    public static func glyphOffset(in line: CTLine, at index: Int) -> CGFloat? {
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty else { return nil }
        var low = 0, high = runs.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if CTRunGetStringRange(runs[middle]).location <= index { low = middle } else { high = middle - 1 }
        }
        let run = runs[low]
        let status = CTRunGetStatus(run)
        let count = CTRunGetGlyphCount(run)
        let range = CTRunGetStringRange(run)
        guard count > 0, index >= range.location, !status.contains(.rightToLeft), !status.contains(.nonMonotonic)
        else { return nil }
        func stringIndex(_ glyph: Int) -> Int {
            var value: CFIndex = 0
            CTRunGetStringIndices(run, CFRange(location: glyph, length: 1), &value)
            return value
        }
        func position(_ glyph: Int) -> CGFloat {
            var point = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: glyph, length: 1), &point)
            return point.x
        }
        func trailingEdge() -> CGFloat {
            var advance = CGSize.zero
            CTRunGetAdvances(run, CFRange(location: count - 1, length: 1), &advance)
            return position(count - 1) + advance.width
        }
        guard index < range.location + range.length else { return trailingEdge() }
        // The first glyph at or after `index`; string indices only grow in a left-to-right run.
        var first = 0, last = count
        while first < last {
            let middle = (first + last) / 2
            if stringIndex(middle) < index { first = middle + 1 } else { last = middle }
        }
        if first == count { return trailingEdge() }
        if stringIndex(first) == index || first == 0 { return position(first) }
        return position(first - 1)
    }

    /// wooloo patch: vertical anchors need only the row tree, not Core Text's caret
    /// offsets. A caret query can scan every cluster of a multi-megabyte unwrapped row.
    func verticalRectForOffset(_ offset: Int) -> CGRect? {
        guard let position = textLineForOffset(offset) else { return nil }
        if position.range.isEmpty {
            return CGRect(x: 0, y: position.yPos, width: 0, height: position.height)
        }
        if position.data.lineFragments.isEmpty { _ = ensureLayoutFor(position: position) }
        let localOffset = min(offset - position.range.location, position.range.length - 1)
        guard let row = position.data.lineFragments.getLine(atOffset: localOffset) else { return nil }
        return CGRect(x: 0, y: position.yPos + row.yPos, width: 0, height: row.height)
    }

    /// Finds a suitable cursor rect for the end position.
    /// - Returns: A CGRect if it could be created.
    private func rectForEndOffset() -> CGRect? {
        if let last = lineStorage.last {
            if last.range.isEmpty {
                // Return a 0-width rect at the end of the last line.
                return CGRect(x: edgeInsets.left, y: last.yPos, width: 0, height: last.height)
            } else if let rect = rectForOffset(last.range.max - 1) {
                return  CGRect(x: rect.maxX, y: rect.minY, width: 0, height: rect.height)
            }
        } else if lineStorage.isEmpty {
            // Text is empty, create a new rect with estimated height at the origin
            return CGRect(
                x: edgeInsets.left,
                y: 0.0,
                width: 0,
                height: estimateLineHeight()
            )
        }
        return nil
    }

    /// Forces layout calculation for all lines up to and including the given offset.
    /// - Parameter offset: The offset to ensure layout until.
    public func ensureLayoutUntil(_ offset: Int) {
        guard let linePosition = lineStorage.getLine(atOffset: offset),
              let visibleRect = delegate?.visibleRect,
              visibleRect.maxY < linePosition.yPos + linePosition.height,
              let startingLinePosition = lineStorage.getLine(atPosition: visibleRect.minY)
        else {
            return
        }
        let originalHeight = lineStorage.height

        for linePosition in lineStorage.linesInRange(
            NSRange(start: startingLinePosition.range.location, end: linePosition.range.max)
        ) {
            let height = ensureLayoutFor(position: linePosition)
            if height != linePosition.height {
                lineStorage.update(
                    atIndex: linePosition.range.location,
                    delta: 0,
                    deltaHeight: height - linePosition.height
                )
            }
        }

        if originalHeight != lineStorage.height || layoutView?.frame.size.height != lineStorage.height {
            delegate?.layoutManagerHeightDidUpdate(newHeight: lineStorage.height)
        }
    }

    /// Forces layout calculation for all lines up to and including the given offset.
    /// - Parameter offset: The offset to ensure layout until.
    private func ensureLayoutFor(position: TextLineStorage<TextLine>.TextLinePosition) -> CGFloat {
        guard let textStorage else { return 0 }
        // wooloo patch: cursor/reveal requests often revisit a long wrapped line.
        // Keep its fragments while the text, attributes and width are still current.
        let width = maxLineLayoutWidth
        if !needsLayout, !position.data.needsLayout(maxWidth: width) {
            return position.data.lineFragments.height
        }
        let displayData = TextLine.DisplayData(
            maxWidth: width,
            lineHeightMultiplier: lineHeightMultiplier,
            estimatedLineHeight: estimateLineHeight()
        )
        position.data.prepareForDisplay(
            displayData: displayData,
            range: position.range,
            stringRef: textStorage,
            markedRanges: markedTextManager.markedRanges(in: position.range),
            breakStrategy: lineBreakStrategy
        )
        return position.data.lineFragments.height
    }
}
