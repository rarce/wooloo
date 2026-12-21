import Foundation

/// What the peek at a change (#446) shows and does, as pure functions of the buffer's text and the base's. Lines are the
/// hunks' own: 0-based and split at LF only (`EditorLineChanges.lines(of:)`), so a "\r", a U+2028 or any other separator
/// stays inside its line.
enum EditorHunkPeek {
    /// The lines of `base` a hunk replaced: `[oldLine, oldLine + oldCount)`, which is none for an addition.
    static func oldLines(of hunk: EditorHunk, base: String) -> [String] {
        let lines = EditorLineChanges.lines(of: base)
        guard hunk.oldLine >= 0, hunk.oldCount > 0, hunk.oldLine + hunk.oldCount <= lines.count else { return [] }
        return lines[hunk.oldLine..<(hunk.oldLine + hunk.oldCount)].map(String.init)
    }

    /// The line with its spaces and tabs visible (`·`, `→`) and a final "\r" as `␍`, so a change that is only whitespace can
    /// be seen.
    static func visible(_ line: String) -> String {
        var shown = line.replacingOccurrences(of: " ", with: "·").replacingOccurrences(of: "\t", with: "→")
        if shown.hasSuffix("\r") { shown = String(shown.dropLast()) + "␍" }
        return shown
    }

    /// The two sides differ, but not once all whitespace is taken out. Never for a pure addition or removal, where one
    /// side has no lines.
    static func isWhitespaceOnly(old: [String], new: [String]) -> Bool {
        func stripped(_ lines: [String]) -> String { lines.joined(separator: "\n").filter { !$0.isWhitespace } }
        return !old.isEmpty && !new.isEmpty && old != new && stripped(old) == stripped(new)
    }

    /// The hunk the cursor's line is in, else the first that starts after it, else the first; nil with no hunks.
    static func hunk(atCursor line: Int, in hunks: [EditorHunk]) -> EditorHunk? {
        hunks.first { $0.newLine <= line && line < $0.newLine + max($0.newCount, 1) }
            ?? hunks.first { $0.newLine > line } ?? hunks.first
    }

    /// The unstaged hunk the cursor's line is in, and no other: what Revert Change reverts. Unlike `hunk(atCursor:)` it
    /// does not fall back to the next one, since reverting a change the caret is not in would surprise; a staged hunk is
    /// not reverted in the buffer, because the index and HEAD already hold it.
    static func revertible(atCursor line: Int, in hunks: [EditorHunk]) -> EditorHunk? {
        hunks.first { $0.newLine <= line && line < $0.newLine + max($0.newCount, 1) && !$0.isStaged }
    }

    /// "Lines 12–18", "Line 30" or, for a deletion, "Removed above line 40": 1-based lines.
    static func title(of hunk: EditorHunk) -> String {
        if hunk.isDeletion { return "Removed above line \(hunk.newLine + 1)" }
        return hunk.newCount > 1 ? "Lines \(hunk.newLine + 1)–\(hunk.newLine + hunk.newCount)" : "Line \(hunk.newLine + 1)"
    }

    /// "Modified", "Added" or "Removed", with "staged" for a hunk that is only staged.
    static func kind(of hunk: EditorHunk) -> String {
        let word = hunk.isDeletion ? "Removed" : (hunk.isAddition ? "Added" : "Modified")
        return hunk.isStaged ? "\(word), staged" : word
    }

    /// What the old lines are called: the index's for a hunk with unstaged changes, HEAD's for a staged one.
    static func baseName(of hunk: EditorHunk) -> String { hunk.isStaged ? "HEAD" : "Index" }

    /// The document status after a revert: "Unsaved: ⌘S writes the file" instead of "Unsaved" while the buffer the revert
    /// made dirty is still dirty. "Saving…", a failed save and a conflict with the disk (and a file deleted on disk) keep
    /// their own words, and "Saved" comes back when undo restores the saved text. `base` is `saveStatus`.
    static func status(_ base: String, afterRevert: Bool, isPrioritised: Bool) -> String {
        guard afterRevert, !isPrioritised, base == "Unsaved" else { return base }
        return "Unsaved: ⌘S writes the file"
    }

    /// One edit of the buffer: replace `range` (UTF-16 offsets) with `replacement`.
    struct Edit: Equatable, Sendable {
        var range: NSRange
        var replacement: String
    }

    /// The edit that puts the base's lines back in place of the hunk's, or nil when the hunk does not fit the texts.
    ///
    /// With `N` the buffer's lines, `O` the base's, `[a, b)` the hunk's lines in `N` and `[o, p)` its lines in `O`:
    /// - lines on both sides: the lines `a ..< b` (without the terminator of the last one) become `O[o ..< p]`;
    /// - only old lines (a deletion): `O[o ..< p]` and a terminator are inserted at the start of line `a`, or, when `a` is past the
    ///   last line (a text with no final newline), a terminator and `O[o ..< p]` at the end;
    /// - only new lines (an addition): they go with one terminator, the one after them or, when they are the last lines, the
    ///   one before them.
    /// Applying it gives `N[..< a] + O[o ..< p] + N[b...]` joined by "\n", the buffer with the hunk reverted.
    static func revertEdit(text: String, base: String, hunk: EditorHunk) -> Edit? {
        let new = EditorLineChanges.lines(of: text).map(String.init)
        let old = EditorLineChanges.lines(of: base).map(String.init)
        let (a, b) = (hunk.newLine, hunk.newLine + hunk.newCount)
        let (o, p) = (hunk.oldLine, hunk.oldLine + hunk.oldCount)
        guard a >= 0, b <= new.count, o >= 0, p <= old.count, hunk.newCount > 0 || hunk.oldCount > 0 else { return nil }
        // Where line `i` starts; `new.count` is one past the end of the text, as if the last line had a terminator.
        func start(_ i: Int) -> Int { new[..<i].reduce(0) { $0 + $1.utf16.count + 1 } }
        let total = text.utf16.count
        let restored = old[o..<p].joined(separator: "\n")
        switch (hunk.newCount > 0, hunk.oldCount > 0) {
        case (true, true):
            return Edit(range: NSRange(location: start(a), length: start(b) - 1 - start(a)), replacement: restored)
        case (true, false):
            if b < new.count { return Edit(range: NSRange(location: start(a), length: start(b) - start(a)), replacement: "") }
            let from = a > 0 ? start(a) - 1 : 0
            return Edit(range: NSRange(location: from, length: total - from), replacement: "")
        case (false, true):
            if a < new.count { return Edit(range: NSRange(location: start(a), length: 0), replacement: restored + "\n") }
            return Edit(range: NSRange(location: total, length: 0), replacement: "\n" + restored)
        case (false, false):
            return nil
        }
    }
}
