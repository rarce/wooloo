//
//  TextView+Select.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 10/20/23.
//

import AppKit
import TextStory

extension TextView {
    override public func selectAll(_ sender: Any?) {
        selectionManager.setSelectedRange(documentRange)
        unmarkTextIfNeeded()
        needsDisplay = true
    }

    override public func selectLine(_ sender: Any?) {
        let newSelections = selectionManager.textSelections.compactMap { textSelection -> NSRange? in
            guard let linePosition = layoutManager.textLineForOffset(textSelection.range.location) else {
                return nil
            }
            return linePosition.range
        }
        selectionManager.setSelectedRanges(newSelections)
        unmarkTextIfNeeded()
        needsDisplay = true
    }

    override public func selectWord(_ sender: Any?) {
        let text = textStorage.mutableString
        guard text.length > 0 else { return }
        let ranges = selectionManager.textSelections.map { selection in
            selection.range.isEmpty ? wordSelection(at: min(selection.range.location, text.length - 1), in: text)
                : selection.range
        }
        selectionManager.setSelectedRanges(ranges)
        unmarkTextIfNeeded()
        needsDisplay = true
    }

    func wordSelection(at offset: Int, in text: NSString) -> NSRange {
        enum Kind { case word, space, symbol, newline }
        func kind(_ range: NSRange) -> Kind {
            let cluster = text.substring(with: range)
            guard let scalar = cluster.unicodeScalars.first else { return .symbol }
            if scalar == "_" || CharacterSet.alphanumerics.contains(scalar) { return .word }
            if CharacterSet.newlines.contains(scalar) { return .newline }
            return CharacterSet.whitespaces.contains(scalar) ? .space : .symbol
        }

        var range = text.rangeOfComposedCharacterSequence(at: offset)
        let selectedKind = kind(range)
        guard selectedKind != .newline else { return range }
        while range.location > 0 {
            let previous = text.rangeOfComposedCharacterSequence(at: range.location - 1)
            guard kind(previous) == selectedKind else { break }
            range = NSUnionRange(previous, range)
        }
        while NSMaxRange(range) < text.length {
            let next = text.rangeOfComposedCharacterSequence(at: NSMaxRange(range))
            guard kind(next) == selectedKind else { break }
            range = NSUnionRange(range, next)
        }
        return range
    }
}
