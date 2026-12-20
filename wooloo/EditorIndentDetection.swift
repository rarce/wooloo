import Foundation

/// How a file is indented (#454): tabs, or a width of spaces (2 to 8).
struct EditorIndentStyle: Equatable, Sendable {
    var usesTabs: Bool
    /// The width of one level in spaces; nil for tabs, whose width is the person's setting.
    var width: Int?
}

/// Reads how a file is indented from its first lines, so what is typed new matches the file. It never changes the text.
/// Foundation only.
enum EditorIndentDetection {
    static let lineLimit = 200
    /// Fewer indented lines than this say nothing.
    static let minimumIndentedLines = 2

    static func detect(_ text: String) -> EditorIndentStyle? {
        var tabLines = 0
        var spaceLines = 0
        var steps: [Int: Int] = [:]
        var previous = 0
        var seen = 0
        let units = Array(text.utf16)
        var index = 0
        while index < units.count, seen < lineLimit {
            // One line: its leading whitespace, then the first character of its content.
            var cursor = index
            var spaces = 0
            var startsWithTab = false
            while cursor < units.count, units[cursor] == 0x20 || units[cursor] == 0x09 {
                if units[cursor] == 0x09 { if cursor == index { startsWithTab = true } } else if !startsWithTab { spaces += 1 }
                cursor += 1
            }
            let first: UInt16? = cursor < units.count ? units[cursor] : nil
            let blank = first == nil || first == 0x0A || first == 0x0D
            // A line that starts with `*` after its indentation is a comment's continuation, aligned, not indented.
            let continuation = first == 0x2A
            if !blank, !continuation {
                if startsWithTab {
                    tabLines += 1
                    previous = 0
                } else if spaces > 0 {
                    spaceLines += 1
                    let step = abs(spaces - previous)
                    if (2...8).contains(step) { steps[step, default: 0] += 1 }
                    previous = spaces
                } else {
                    previous = 0
                }
            }
            // To the end of the line: LF, CRLF or a lone CR.
            while cursor < units.count, units[cursor] != 0x0A, units[cursor] != 0x0D { cursor += 1 }
            if cursor < units.count, units[cursor] == 0x0D, cursor + 1 < units.count, units[cursor + 1] == 0x0A { cursor += 1 }
            index = cursor + 1
            seen += 1
        }
        guard tabLines + spaceLines >= minimumIndentedLines else { return nil }
        if tabLines > spaceLines { return EditorIndentStyle(usesTabs: true, width: nil) }
        guard let width = steps.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })?.key else { return nil }
        return EditorIndentStyle(usesTabs: false, width: width)
    }
}
