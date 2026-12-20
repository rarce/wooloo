import Foundation

/// A place the editor jumped from (#453): a tab, and a 1-based line and column in it. A tab that is not a file (a review,
/// a change, a commit) is a place too, with no line.
struct EditorJumpPlace: Equatable, Sendable {
    var documentID: String
    var line: Int?
    var column: Int?

    /// Two places are the same when they are on the same line of the same tab (or both in a tab with no line): a column
    /// that moved on the line is not another place.
    func isSame(as other: EditorJumpPlace) -> Bool { documentID == other.documentID && line == other.line }
}

/// The places a person jumped from, and where Go Back and Go Forward take them. A list with a cursor, as a browser has:
/// `cursor == entries.count` means "at the live position, which is not in the list"; otherwise the person is at
/// `entries[cursor]`. Foundation only.
struct EditorJumpHistory: Equatable, Sendable {
    static let capacity = 100

    private(set) var entries: [EditorJumpPlace] = []
    private(set) var cursor = 0

    /// Notes the place the person is at, just before a big jump. What was ahead after going back is forgotten, and a place
    /// equal to the last one replaces it instead of adding a second.
    mutating func record(origin: EditorJumpPlace) {
        if cursor < entries.count { entries.removeSubrange(cursor...) }
        if let last = entries.last, last.isSame(as: origin) {
            entries[entries.count - 1] = origin
        } else {
            entries.append(origin)
            if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
        }
        cursor = entries.count
    }

    /// The place before `current`, which the history is moved to; nil (and nothing changes) when there is none. The place
    /// being left takes the current position, so Go Forward returns to where the person had moved to. Places whose tab
    /// is no longer open (`isOpen`) are forgotten.
    mutating func back(from current: EditorJumpPlace, isOpen: (String) -> Bool) -> EditorJumpPlace? {
        var copy = self
        let leftGone = copy.forget(isOpen)
        var here: Int
        if leftGone, copy.cursor < copy.entries.count {
            // The place the person was "at" is a closed tab: the current place is inserted before the next entry, which keeps.
            copy.entries.insert(current, at: copy.cursor)
            here = copy.cursor
        } else if copy.cursor >= copy.entries.count {
            // At the live position: the current place becomes the end of the list, unless it already is.
            if let last = copy.entries.last, last.isSame(as: current) {
                copy.entries[copy.entries.count - 1] = current
            } else {
                copy.entries.append(current)
            }
            here = copy.entries.count - 1
        } else {
            here = copy.cursor
            copy.entries[here] = current
        }
        var target = here - 1
        while target >= 0, copy.entries[target].isSame(as: current) { target -= 1 }
        guard target >= 0 else { return nil }
        copy.cursor = target
        self = copy
        return entries[target]
    }

    /// The place after `current`, the counterpart of `back`.
    mutating func forward(from current: EditorJumpPlace, isOpen: (String) -> Bool) -> EditorJumpPlace? {
        var copy = self
        let leftGone = copy.forget(isOpen)
        guard copy.cursor < copy.entries.count else { return nil }
        if leftGone { copy.entries.insert(current, at: copy.cursor) } else { copy.entries[copy.cursor] = current }
        var target = copy.cursor + 1
        while target < copy.entries.count, copy.entries[target].isSame(as: current) { target += 1 }
        guard target < copy.entries.count else { return nil }
        copy.cursor = target
        self = copy
        return entries[target]
    }

    func canGoBack(from current: EditorJumpPlace, isOpen: (String) -> Bool) -> Bool {
        var copy = self
        return copy.back(from: current, isOpen: isOpen) != nil
    }

    func canGoForward(from current: EditorJumpPlace, isOpen: (String) -> Bool) -> Bool {
        var copy = self
        return copy.forward(from: current, isOpen: isOpen) != nil
    }

    /// Drops the places of tabs that are not open, keeping the cursor on the same place (or the next one). True when the
    /// place at the cursor was one of them: the person is no longer "at" an entry, and the one now at the cursor is ahead.
    @discardableResult
    private mutating func forget(_ isOpen: (String) -> Bool) -> Bool {
        var cursorGone = false
        var kept: [EditorJumpPlace] = []
        var newCursor = 0
        for (index, place) in entries.enumerated() {
            if index == cursor { newCursor = kept.count }
            if isOpen(place.documentID) { kept.append(place) } else if index == cursor { cursorGone = true }
        }
        if cursor >= entries.count { newCursor = kept.count }
        entries = kept
        cursor = newCursor
        return cursorGone
    }
}
