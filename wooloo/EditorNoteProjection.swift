#if os(macOS)
import Foundation

/// Where the lines of the saved file are in a buffer with unsaved edits (#449), from the same line diff the change
/// bars use. A line is placed only when the diff kept it, so a mark is on a line whose text is the saved line's, or
/// it is not shown.
enum EditorNoteProjection {
    /// For each line of `saved` (0-based) its 0-based line in `buffer`, nil when it was removed or replaced or when
    /// the diff gave up on the stretch it is in. The common prefix and suffix are always placed.
    static func map(saved: String, buffer: String) -> [Int?] {
        // `EditorLineChanges.lines(of:)`, not `String.split`: Swift reads "\r\n" as one `Character` that is not "\n", so a
        // CRLF file would be a single line and every mark would go with the first edit.
        let old = EditorLineChanges.lines(of: saved)
        guard saved != buffer else { return Array(0..<old.count) }
        let new = EditorLineChanges.lines(of: buffer)
        let edits = EditorLineChanges.lineEdits(from: old, to: new)
        var result = [Int?](repeating: nil, count: old.count)
        for index in 0..<edits.prefix { result[index] = index }
        for back in 0..<edits.suffix { result[old.count - 1 - back] = new.count - 1 - back }
        var i = 0, j = 0
        while i < edits.removed.count || j < edits.inserted.count {
            if i < edits.removed.count, edits.removed[i] {
                i += 1
            } else if j < edits.inserted.count, edits.inserted[j] {
                j += 1
            } else if i < edits.removed.count, j < edits.inserted.count {
                result[edits.prefix + i] = edits.prefix + j
                i += 1
                j += 1
            } else {
                break
            }
        }
        return result
    }

    /// The same for one 1-based line.
    static func line(_ line: Int, saved: String, buffer: String) -> Int? {
        let placed = map(saved: saved, buffer: buffer)
        guard line >= 1, line <= placed.count else { return nil }
        return placed[line - 1].map { $0 + 1 }
    }
}
#endif
