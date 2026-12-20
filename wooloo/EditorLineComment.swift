import Foundation

/// Toggle Line Comment for every selection at once (#454), on plain text so it is tested without an editor. One decision
/// for all the lines: when every line that has text is commented the marks are removed, otherwise each such line is
/// commented, after its own indentation. Only content changes, never a line ending. Foundation only.
enum EditorLineComment {
    enum Marks: Equatable {
        /// "//", "#": one mark at the start.
        case line(String)
        /// "<!--" and "-->", "/*" and "*/": one at each end of the line.
        case range(String, String)
    }

    struct Replacement: Equatable {
        var range: NSRange
        var string: String
    }

    /// The edits, last in the text first, so applying them in order keeps every offset valid.
    static func toggle(_ selections: [NSRange], in text: NSString, marks: Marks) -> [Replacement] {
        let lines = contentRanges(of: selections, in: text)
        guard !lines.isEmpty else { return [] }
        let start: String, end: String?
        switch marks {
        case .line(let mark): start = mark; end = nil
        case .range(let open, let close): start = open; end = close
        }
        guard !start.isEmpty else { return [] }
        // A line with only whitespace takes no part, unless every line is like that.
        var counted = lines.filter { !isBlank($0, in: text) }
        if counted.isEmpty { counted = lines }
        let allCommented = counted.allSatisfy { line in
            let content = text.substring(with: line)
            let trimmed = content.trimmingCharacters(in: .whitespaces)
            return trimmed.hasPrefix(start) && (end.map { trimmed.hasSuffix($0) && trimmed.count >= start.count + $0.count } ?? true)
        }
        var edits: [Replacement] = []
        for line in counted {
            let content = text.substring(with: line)
            // Leading and trailing whitespace are the same set everywhere (a no-break space is whitespace on both sides).
            let leading = leadingWhitespace(of: content)
            let at = line.location + leading
            if isBlank(content) {
                // Only when every selected line is blank: one insertion, the marks around a space, so the cursor goes between.
                var blank: String = start + " "
                if let end { blank = start + "  " + end }
                edits.append(Replacement(range: NSRange(location: at, length: 0), string: blank))
                continue
            }
            let contentEnd = line.location + trimmedLength(of: content)
            if allCommented {
                var length = start.utf16.count
                if text.substring(with: NSRange(location: at + length, length: min(1, NSMaxRange(line) - at - length))) == " " { length += 1 }
                edits.append(Replacement(range: NSRange(location: at, length: length), string: ""))
                if let end {
                    var endLength = end.utf16.count
                    var endAt = contentEnd - endLength
                    if endAt > at + length, text.substring(with: NSRange(location: endAt - 1, length: 1)) == " " { endAt -= 1; endLength += 1 }
                    edits.append(Replacement(range: NSRange(location: endAt, length: endLength), string: ""))
                }
            } else {
                edits.append(Replacement(range: NSRange(location: at, length: 0), string: start + " "))
                if let end {
                    edits.append(Replacement(range: NSRange(location: contentEnd, length: 0), string: " " + end))
                }
            }
        }
        return edits.sorted { $0.range.location > $1.range.location }
    }

    static func apply(_ edits: [Replacement], to text: String) -> String {
        let result = NSMutableString(string: text)
        for edit in edits { result.replaceCharacters(in: edit.range, with: edit.string) }
        return result as String
    }

    /// Each selected line once, as the range of its content (without CR or LF), in order. A selection that ends at the start
    /// of a line does not include that line.
    static func contentRanges(of selections: [NSRange], in text: NSString) -> [NSRange] {
        var seen = Set<Int>()
        var lines: [NSRange] = []
        for selection in selections.sorted(by: { $0.location < $1.location }) {
            let location = min(selection.location, text.length)
            var end = min(NSMaxRange(selection), text.length)
            if selection.length > 0, end > location, end <= text.length,
               text.lineRange(for: NSRange(location: end, length: 0)).location == end { end -= 1 }
            var cursor = text.lineRange(for: NSRange(location: location, length: 0)).location
            while true {
                let full = text.lineRange(for: NSRange(location: cursor, length: 0))
                if seen.insert(full.location).inserted { lines.append(content(of: full, in: text)) }
                let next = NSMaxRange(full)
                if next > end || next >= text.length { break }
                cursor = next
            }
        }
        return lines
    }

    private static func content(of full: NSRange, in text: NSString) -> NSRange {
        var end = NSMaxRange(full)
        while end > full.location, [0x0A, 0x0D].contains(text.character(at: end - 1)) { end -= 1 }
        return NSRange(location: full.location, length: end - full.location)
    }

    private static func isBlank(_ line: NSRange, in text: NSString) -> Bool { isBlank(text.substring(with: line)) }
    private static func isBlank(_ content: String) -> Bool { content.unicodeScalars.allSatisfy(CharacterSet.whitespaces.contains) }

    /// UTF-16 length of the leading whitespace, in the set `CharacterSet.whitespaces`.
    private static func leadingWhitespace(of content: String) -> Int {
        content.unicodeScalars.prefix(while: CharacterSet.whitespaces.contains).reduce(0) { $0 + String($1).utf16.count }
    }

    /// UTF-16 length of the content without its trailing whitespace, in the same set.
    private static func trimmedLength(of content: String) -> Int {
        var scalars = Substring(content).unicodeScalars
        while let last = scalars.last, CharacterSet.whitespaces.contains(last) { scalars.removeLast() }
        return String(scalars).utf16.count
    }
}
