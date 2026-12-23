//
//  TextView+ReplaceCharacters.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 9/3/23.
//

import AppKit
import TextStory

extension TextView {
    /// Replace the characters in the given ranges with the given string.
    /// - Parameters:
    ///   - ranges: The ranges to replace
    ///   - string: The string to insert in the ranges.
    public func replaceCharacters(in ranges: [NSRange], with string: String) {
        guard isEditable else { return }
        NotificationCenter.default.post(name: Self.textWillChangeNotification, object: self)
        layoutManager.beginTransaction()
        textStorage.beginEditing()

        // wooloo patch: one edit at several cursors is one undo step. The first mutation starts or continues a group
        // as usual, and the others join it.
        var groupsRanges = false
        defer { if groupsRanges { _undoManager?.endGrouping() } }

        // Can't insert an empty string into an empty range. One must be not empty
        for range in ranges.sorted(by: { $0.location > $1.location }) where
        (!range.isEmpty || !string.isEmpty) &&
        (delegate?.textView(self, shouldReplaceContentsIn: range, with: string) ?? true) {
            delegate?.textView(self, willReplaceContentsIn: range, with: string)

            layoutManager.willReplaceCharactersInRange(range: range, with: string)
            _undoManager?.registerMutation(
                TextMutation(string: string as String, range: range, limit: textStorage.length)
            )
            if ranges.count > 1, !groupsRanges, let undoManager = _undoManager, !undoManager.isGrouping {
                undoManager.continueGrouping()
                groupsRanges = true
            }
            textStorage.replaceCharacters(
                in: range,
                with: NSAttributedString(string: string, attributes: typingAttributes)
            )
            selectionManager.didReplaceCharacters(in: range, replacementLength: (string as NSString).length)

            delegate?.textView(self, didReplaceContentsIn: range, with: string)
        }

        textStorage.endEditing()
        hasPendingEditFinalization = true
        layoutManager.endTransaction()
    }

    /// wooloo patch: makes `edits` one undo step of their own, or part of the group already open. Use this, not
    /// `undoManager?.beginUndoGrouping()`: that groups on `NSUndoManager`, which the editor's undo stack does not read.
    public func asOneUndoStep(_ edits: () -> Void) {
        guard let undoManager = _undoManager, !undoManager.isGrouping else { return edits() }
        undoManager.beginGrouping()
        defer { undoManager.endGrouping() }
        edits()
    }

    /// An undo group or a caller's outer transaction publishes and reveals only its final selections.
    func finishReplacingCharacters() {
        guard hasPendingEditFinalization, !layoutManager.isInTransaction else { return }
        hasPendingEditFinalization = false
        selectionManager.notifyAfterEdit()
        NotificationCenter.default.post(name: Self.textDidChangeNotification, object: self)

        // `scrollSelectionToVisible` is a little expensive to call every time. Instead we just check if the first
        // selection is entirely visible. `.contains` checks that all points in the rect are inside. 
        if let selection = selectionManager.textSelections.first, !visibleRect.contains(selection.boundingRect) {
            scrollSelectionToVisible()
        }
    }

    /// Replace the characters in a range with a new string.
    /// - Parameters:
    ///   - range: The range to replace.
    ///   - string: The string to insert in the range.
    public func replaceCharacters(in range: NSRange, with string: String) {
        replaceCharacters(in: [range], with: string)
    }
}
