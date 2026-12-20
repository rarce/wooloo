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
    /// The most UTF-16 units read: a file of one huge line is not scanned.
    static let unitLimit = 65_536
    /// Fewer indented lines than this say nothing.
    static let minimumIndentedLines = 2

    static func detect(_ text: String) -> EditorIndentStyle? {
        var tabLines = 0
        var spaceLines = 0
        var steps: [Int: Int] = [:]
        var previous = 0
        var lines = 0
        var consumed = 0
        // Walks the string's own UTF-16 view by index, without copying it, and stops at the caps.
        let units = text.utf16
        var index = units.startIndex
        let end = units.endIndex
        func unit() -> UInt16? { index < end && consumed < unitLimit ? units[index] : nil }
        func advance() { index = units.index(after: index); consumed += 1 }

        while index < end, lines < lineLimit, consumed < unitLimit {
            var spaces = 0
            var startsWithTab = false
            var atStart = true
            while let current = unit(), current == 0x20 || current == 0x09 {
                if current == 0x09 { if atStart { startsWithTab = true } } else if !startsWithTab { spaces += 1 }
                atStart = false
                advance()
            }
            let first = unit()
            let blank = first == nil || first == 0x0A || first == 0x0D
            // A line that starts with `*` after its indentation is a comment's continuation, aligned, not indented.
            if !blank, first != 0x2A {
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
            while let current = unit(), current != 0x0A, current != 0x0D { advance() }
            if let current = unit() {
                advance()
                if current == 0x0D, let next = unit(), next == 0x0A { advance() }
            }
            lines += 1
        }
        guard tabLines + spaceLines >= minimumIndentedLines else { return nil }
        if tabLines > spaceLines { return EditorIndentStyle(usesTabs: true, width: nil) }
        guard let width = steps.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key })?.key else { return nil }
        return EditorIndentStyle(usesTabs: false, width: width)
    }
}
