import Foundation

/// The YAML subset of a wiki crew's `now.md` frontmatter, read as herdr-crew's `board::frontmatter`
/// reads it: same accepted text, same values, same messages (with their line numbers).
enum CrewBoardFrontmatter {
    /// The frontmatter as a JSON value and the Markdown after it.
    static func parse(_ text: String) throws -> (value: CrewJSON, body: String) {
        var bytes = Array(text.utf8)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        guard let (first, afterOpen) = splitFirstLine(bytes[...]) else {
            throw Failure("line 1: missing opening YAML frontmatter delimiter '---'")
        }
        guard trimEnd(first, [0x20, 0x09]).elementsEqual("---".utf8) else {
            throw Failure("line 1: missing opening YAML frontmatter delimiter '---'")
        }
        var offset = afterOpen.startIndex
        var lineNumber = 2
        var rawLines: [(number: Int, text: Bytes)] = []
        var body: Bytes?
        while offset <= afterOpen.endIndex {
            let slice = afterOpen[offset...]
            if slice.isEmpty { break }
            var line: Bytes
            let consumed: Int
            if let newline = slice.firstIndex(of: 0x0A) {
                line = slice[slice.startIndex..<newline]
                consumed = newline - slice.startIndex + 1
            } else {
                line = slice
                consumed = slice.count
            }
            if line.last == 0x0D { line = line.dropLast() }
            let marker = trimEnd(line, [0x20, 0x09])
            if marker.elementsEqual("---".utf8) || marker.elementsEqual("...".utf8) {
                body = afterOpen[(offset + consumed)...]
                break
            }
            rawLines.append((lineNumber, line))
            offset += consumed
            lineNumber += 1
        }
        guard let body else { throw Failure("missing closing YAML frontmatter delimiter '---'") }

        var lines: [Line] = []
        for (number, raw) in rawLines {
            let stripped = stripComment(raw)
            let trimmedEnd = trimEnd(stripped, [0x20, 0x09])
            if trimStart(trimmedEnd, [0x20, 0x09]).isEmpty { continue }
            let afterSpaces = trimStart(trimmedEnd, [0x20])
            if afterSpaces.first == 0x09 {
                throw Failure("line \(number): tabs are not allowed for YAML indentation")
            }
            lines.append(Line(number: number, indent: trimmedEnd.count - afterSpaces.count, text: afterSpaces))
        }
        let bodyText = String(decoding: body, as: UTF8.self)
        if lines.isEmpty { return (.object(CrewJSON.Object()), bodyText) }
        var parser = Parser(lines: lines)
        guard lines[0].indent == 0 else {
            throw Failure("line \(lines[0].number): unexpected leading indentation at top level")
        }
        let value = try parser.node(indent: 0)
        if parser.index < lines.count {
            throw Failure("line \(lines[parser.index].number): unexpected trailing content")
        }
        return (value, bodyText)
    }

    /// How many block levels and flow brackets may be open at once. herdr-crew's parser has no limit
    /// and recurses until its stack ends; here a `now.md` that deep is refused, as `CrewJSON.parse`
    /// refuses 128 levels, so a board read on a small stack cannot crash the app.
    static let nestingLimit = 128

    struct Failure: Error, Equatable, Sendable, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    typealias Bytes = ArraySlice<UInt8>

    private struct Line {
        let number: Int
        let indent: Int
        let text: Bytes
    }

    // MARK: Text helpers

    private static func splitFirstLine(_ source: Bytes) -> (Bytes, Bytes)? {
        if source.isEmpty { return nil }
        if let newline = source.firstIndex(of: 0x0A) {
            var line = source[source.startIndex..<newline]
            if line.last == 0x0D { line = line.dropLast() }
            return (line, source[(newline + 1)...])
        }
        return (source.last == 0x0D ? source.dropLast() : source, source[source.endIndex...])
    }

    private static func trimEnd(_ bytes: Bytes, _ set: [UInt8]) -> Bytes {
        var end = bytes.endIndex
        while end > bytes.startIndex, set.contains(bytes[end - 1]) { end -= 1 }
        return bytes[bytes.startIndex..<end]
    }

    private static func trimStart(_ bytes: Bytes, _ set: [UInt8]) -> Bytes {
        var start = bytes.startIndex
        while start < bytes.endIndex, set.contains(bytes[start]) { start += 1 }
        return bytes[start...]
    }

    /// Rust's `str::trim`: every Unicode `White_Space` scalar at either end.
    static func trim(_ bytes: Bytes) -> Bytes {
        let text = String(decoding: bytes, as: UTF8.self)
        var scalars = text.unicodeScalars[...]
        while let first = scalars.first, first.properties.isWhitespace { scalars.removeFirst() }
        while let last = scalars.last, last.properties.isWhitespace { scalars.removeLast() }
        return Array(String(scalars).utf8)[...]
    }

    static func trimUnicode(_ bytes: [UInt8]) -> [UInt8] { Array(trim(bytes[...])) }

    static func trimStartUnicode(_ bytes: [UInt8]) -> [UInt8] {
        var scalars = String(decoding: bytes, as: UTF8.self).unicodeScalars[...]
        while let first = scalars.first, first.properties.isWhitespace { scalars.removeFirst() }
        return Array(String(scalars).utf8)
    }

    private static func string(_ bytes: Bytes) -> String { String(decoding: bytes, as: UTF8.self) }

    /// Whether a quote at `bytes[index]` opens a quoted token rather than sitting inside a plain
    /// scalar, such as an apostrophe in `Don't`.
    private static func canOpenQuote(_ bytes: Bytes, start: Int, index: Int, allowDash: Bool) -> Bool {
        var j = index
        while j > start, bytes[j - 1] == 0x20 || bytes[j - 1] == 0x09 { j -= 1 }
        if j == start { return true }
        switch bytes[j - 1] {
        case UInt8(ascii: "["), UInt8(ascii: "{"), UInt8(ascii: ","): return true
        case UInt8(ascii: ":"): return j < index
        case UInt8(ascii: "-") where allowDash:
            return j < index && (j - 1 == start || bytes[j - 2] == 0x20 || bytes[j - 2] == 0x09)
        default: return false
        }
    }

    /// Removes an unquoted `# ...` comment.
    private static func stripComment(_ line: Bytes) -> Bytes {
        let start = line.startIndex
        var i = start
        var inSingle = false, inDouble = false
        while i < line.endIndex {
            let byte = line[i]
            if inDouble {
                if byte == UInt8(ascii: "\\"), i + 1 < line.endIndex { i += 2; continue }
                if byte == UInt8(ascii: "\"") { inDouble = false }
            } else if inSingle {
                if byte == UInt8(ascii: "'") {
                    if i + 1 < line.endIndex, line[i + 1] == UInt8(ascii: "'") { i += 2; continue }
                    inSingle = false
                }
            } else {
                switch byte {
                case UInt8(ascii: "\"") where canOpenQuote(line, start: start, index: i, allowDash: true): inDouble = true
                case UInt8(ascii: "'") where canOpenQuote(line, start: start, index: i, allowDash: true): inSingle = true
                case UInt8(ascii: "#") where i == start || line[i - 1] == 0x20 || line[i - 1] == 0x09:
                    return line[start..<i]
                default: break
                }
            }
            i += 1
        }
        return line
    }

    private static func isSequenceItem(_ text: Bytes) -> Bool {
        text.elementsEqual("-".utf8) || text.starts(with: "- ".utf8)
    }

    /// The entries of one mapping, in order: repeated keys are refused (compared as bytes), and the
    /// object is built with one sort at the end instead of one insertion per key.
    private struct Entries {
        private var pairs: [(key: String, value: CrewJSON)] = []
        private var seen: Set<[UInt8]> = []

        mutating func add(_ key: String, _ value: CrewJSON, line: Int) throws {
            if !seen.insert(Array(key.utf8)).inserted { throw Failure("line \(line): duplicate key \"\(key)\"") }
            pairs.append((key, value))
        }

        var object: CrewJSON.Object { CrewJSON.Object(pairs: pairs) }
    }

    // MARK: Parser

    private struct Parser {
        let lines: [Line]
        var index = 0
        /// Block mappings and sequences being read.
        var depth = 0

        init(lines: [Line]) { self.lines = lines }

        /// Counts one more open level, or fails at `line`.
        mutating func enter(_ line: Int) throws {
            if depth >= CrewBoardFrontmatter.nestingLimit {
                throw Failure("line \(line): nesting is deeper than \(CrewBoardFrontmatter.nestingLimit) levels")
            }
            depth += 1
        }

        mutating func node(indent: Int) throws -> CrewJSON {
            isSequenceItem(lines[index].text) ? try sequence(indent: indent) : try mapping(indent: indent)
        }

        mutating func mapping(indent base: Int) throws -> CrewJSON {
            try enter(lines[index].number)
            defer { depth -= 1 }
            var map = Entries()
            while index < lines.count {
                let line = lines[index]
                if line.indent < base { break }
                if line.indent > base { throw Failure("line \(line.number): unexpected indentation") }
                if isSequenceItem(line.text) { break }
                guard let (key, rest) = try splitKeyValue(line.number, line.text) else {
                    throw Failure("line \(line.number): expected 'key: value' mapping entry")
                }
                index += 1
                let value = try mappingValue(line: line.number, parentIndent: base, rest: rest)
                try map.add(key, value, line: line.number)
            }
            return .object(map.object)
        }

        mutating func mappingValue(line: Int, parentIndent: Int, rest: Bytes) throws -> CrewJSON {
            let rest = trim(rest)
            if !rest.isEmpty { return try inlineValue(line: line, text: rest, open: depth) }
            if index < lines.count {
                let next = lines[index]
                if next.indent > parentIndent { return try node(indent: next.indent) }
                if next.indent == parentIndent, isSequenceItem(next.text) { return try sequence(indent: parentIndent) }
            }
            return .null
        }

        mutating func sequence(indent base: Int) throws -> CrewJSON {
            try enter(lines[index].number)
            defer { depth -= 1 }
            var items: [CrewJSON] = []
            while index < lines.count {
                let line = lines[index]
                if line.indent < base { break }
                if line.indent > base { throw Failure("line \(line.number): unexpected indentation") }
                if !isSequenceItem(line.text) { break }
                let afterDash: Bytes = line.text.elementsEqual("-".utf8) ? [] : line.text.dropFirst()
                let trimmedAfter = trimStart(afterDash, [0x20])
                let entryIndent = base + 1 + (afterDash.count - trimmedAfter.count)
                index += 1

                if trimmedAfter.isEmpty {
                    if index < lines.count, lines[index].indent > base {
                        items.append(try node(indent: lines[index].indent))
                    } else {
                        items.append(.null)
                    }
                    continue
                }
                if let (firstKey, firstRest) = try splitKeyValue(line.number, trimmedAfter) {
                    var map = Entries()
                    try map.add(firstKey, try mappingValue(line: line.number, parentIndent: entryIndent, rest: firstRest),
                                line: line.number)
                    while index < lines.count {
                        let next = lines[index]
                        if next.indent < entryIndent { break }
                        if next.indent > entryIndent { throw Failure("line \(next.number): unexpected indentation") }
                        if isSequenceItem(next.text) {
                            throw Failure("line \(next.number): unexpected sequence item inside mapping")
                        }
                        guard let (key, rest) = try splitKeyValue(next.number, next.text) else {
                            throw Failure("line \(next.number): expected 'key: value' mapping entry")
                        }
                        index += 1
                        let value = try mappingValue(line: next.number, parentIndent: entryIndent, rest: rest)
                        try map.add(key, value, line: next.number)
                    }
                    items.append(.object(map.object))
                } else {
                    items.append(try inlineValue(line: line.number, text: trimmedAfter, open: depth))
                }
            }
            return .array(items)
        }

        // MARK: Keys and inline values

        /// `key: value` when `text` starts with a bare or quoted key and a `:` that ends the line
        /// or is followed by a space or tab; nil when it is not a mapping entry.
        func splitKeyValue(_ line: Int, _ text: Bytes) throws -> (String, Bytes)? {
            if text.first == UInt8(ascii: "[") || text.first == UInt8(ascii: "{") { return nil }
            if text.first == UInt8(ascii: "\"") || text.first == UInt8(ascii: "'") {
                let (key, remainder) = text.first == UInt8(ascii: "\"")
                    ? try doubleQuotedPrefix(line, text) : try singleQuotedPrefix(line, text)
                let rest = trimStart(remainder, [0x20])
                if rest.first == UInt8(ascii: ":") {
                    let after = rest.dropFirst()
                    if after.isEmpty || after.first == 0x20 || after.first == 0x09 { return (key, after) }
                }
                return nil
            }
            var i = text.startIndex
            while i < text.endIndex {
                if text[i] == UInt8(ascii: ":") {
                    let separator = i + 1 == text.endIndex || text[i + 1] == 0x20 || text[i + 1] == 0x09
                    if separator {
                        let key = trimEnd(text[text.startIndex..<i], [0x20, 0x09])
                        if key.isEmpty { throw Failure("line \(line): empty mapping key") }
                        return (string(key), text[(i + 1)...])
                    }
                }
                i += 1
            }
            return nil
        }

        func inlineValue(line: Int, text raw: Bytes, open: Int) throws -> CrewJSON {
            let text = trim(raw)
            switch text.first {
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                if open >= CrewBoardFrontmatter.nestingLimit {
                    throw Failure("line \(line): nesting is deeper than \(CrewBoardFrontmatter.nestingLimit) levels")
                }
                return text.first == UInt8(ascii: "[")
                    ? try flowSequence(line, text, open: open + 1) : try flowMapping(line, text, open: open + 1)
            case UInt8(ascii: "\""):
                let (value, rest) = try doubleQuotedPrefix(line, text)
                if !trim(rest).isEmpty { throw Failure("line \(line): unexpected characters after closing quote") }
                return .string(value)
            case UInt8(ascii: "'"):
                let (value, rest) = try singleQuotedPrefix(line, text)
                if !trim(rest).isEmpty { throw Failure("line \(line): unexpected characters after closing quote") }
                return .string(value)
            default: return plainScalar(text)
            }
        }

        func flowSequence(_ line: Int, _ text: Bytes, open: Int) throws -> CrewJSON {
            guard text.last == UInt8(ascii: "]"), text.count >= 2 else {
                throw Failure("line \(line): unclosed '[' in flow sequence")
            }
            let inner = trim(text.dropFirst().dropLast())
            if inner.isEmpty { return .array([]) }
            return .array(try splitFlowItems(line, inner).map { try inlineValue(line: line, text: $0, open: open) })
        }

        func flowMapping(_ line: Int, _ text: Bytes, open: Int) throws -> CrewJSON {
            guard text.last == UInt8(ascii: "}"), text.count >= 2 else {
                throw Failure("line \(line): unclosed '{' in flow mapping")
            }
            let inner = trim(text.dropFirst().dropLast())
            if inner.isEmpty { return .object(CrewJSON.Object()) }
            var map = Entries()
            for part in try splitFlowItems(line, inner) {
                guard let (key, rest) = try splitKeyValue(line, trim(part)) else {
                    throw Failure("line \(line): expected 'key: value' inside flow mapping")
                }
                let value = trim(rest)
                let parsed: CrewJSON = value.isEmpty ? .null : try inlineValue(line: line, text: value, open: open)
                try map.add(key, parsed, line: line)
            }
            return .object(map.object)
        }

        func splitFlowItems(_ line: Int, _ text: Bytes) throws -> [Bytes] {
            var out: [Bytes] = []
            var start = text.startIndex
            var i = text.startIndex
            var brackets = 0, braces = 0
            var inSingle = false, inDouble = false
            while i < text.endIndex {
                let byte = text[i]
                if inDouble {
                    if byte == UInt8(ascii: "\\"), i + 1 < text.endIndex { i += 2; continue }
                    if byte == UInt8(ascii: "\"") { inDouble = false }
                } else if inSingle {
                    if byte == UInt8(ascii: "'") {
                        if i + 1 < text.endIndex, text[i + 1] == UInt8(ascii: "'") { i += 2; continue }
                        inSingle = false
                    }
                } else {
                    switch byte {
                    case UInt8(ascii: "\"") where canOpenQuote(text, start: start, index: i, allowDash: false): inDouble = true
                    case UInt8(ascii: "'") where canOpenQuote(text, start: start, index: i, allowDash: false): inSingle = true
                    case UInt8(ascii: "["): brackets += 1
                    case UInt8(ascii: "]"):
                        if brackets == 0 { throw Failure("line \(line): unmatched ']'") }
                        brackets -= 1
                    case UInt8(ascii: "{"): braces += 1
                    case UInt8(ascii: "}"):
                        if braces == 0 { throw Failure("line \(line): unmatched '}'") }
                        braces -= 1
                    case UInt8(ascii: ",") where brackets == 0 && braces == 0:
                        let piece = trim(text[start..<i])
                        if piece.isEmpty { throw Failure("line \(line): empty item in flow collection") }
                        out.append(piece)
                        start = i + 1
                    default: break
                    }
                }
                i += 1
            }
            if inSingle || inDouble { throw Failure("line \(line): unclosed quoted string") }
            if brackets != 0 || braces != 0 { throw Failure("line \(line): unclosed nested flow collection") }
            let tail = trim(text[start...])
            if tail.isEmpty { throw Failure("line \(line): trailing comma in flow collection") }
            out.append(tail)
            return out
        }

        func doubleQuotedPrefix(_ line: Int, _ text: Bytes) throws -> (String, Bytes) {
            guard text.first == UInt8(ascii: "\"") else { throw Failure("line \(line): expected opening double quote") }
            var out: [UInt8] = []
            var i = text.startIndex + 1
            while i < text.endIndex {
                let byte = text[i]
                if byte == UInt8(ascii: "\"") { return (String(decoding: out, as: UTF8.self), text[(i + 1)...]) }
                if byte == UInt8(ascii: "\\") {
                    i += 1
                    guard i < text.endIndex else {
                        throw Failure("line \(line): unterminated escape in double-quoted string")
                    }
                    switch text[i] {
                    case UInt8(ascii: "\""): out.append(0x22)
                    case UInt8(ascii: "\\"): out.append(0x5C)
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "t"): out.append(0x09)
                    default:
                        // The whole scalar, which can span several bytes.
                        var end = i + 1
                        while end < text.endIndex, text[end] & 0xC0 == 0x80 { end += 1 }
                        throw Failure("line \(line): unsupported escape '\\\(string(text[i..<end]))' in double-quoted string")
                    }
                } else {
                    out.append(byte)
                }
                i += 1
            }
            throw Failure("line \(line): unclosed double-quoted string")
        }

        func singleQuotedPrefix(_ line: Int, _ text: Bytes) throws -> (String, Bytes) {
            guard text.first == UInt8(ascii: "'") else { throw Failure("line \(line): expected opening single quote") }
            var out: [UInt8] = []
            var i = text.startIndex + 1
            while i < text.endIndex {
                let byte = text[i]
                if byte == UInt8(ascii: "'") {
                    if i + 1 < text.endIndex, text[i + 1] == UInt8(ascii: "'") {
                        out.append(UInt8(ascii: "'"))
                        i += 2
                        continue
                    }
                    return (String(decoding: out, as: UTF8.self), text[(i + 1)...])
                }
                out.append(byte)
                i += 1
            }
            throw Failure("line \(line): unclosed single-quoted string")
        }

        func plainScalar(_ text: Bytes) -> CrewJSON {
            let word = string(text)
            switch word {
            case "null", "~": return .null
            case "true": return .bool(true)
            case "false": return .bool(false)
            default: break
            }
            let unsigned = text.first == UInt8(ascii: "-") ? text.dropFirst() : text
            let digitsOnly = unsigned.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
            let looksInteger = !text.isEmpty
                && (word == "0" || (!word.hasPrefix("0") && !word.hasPrefix("-0") && digitsOnly))
            if looksInteger, let number = Int64(word) {
                return .number(number < 0 ? .signed(number) : .unsigned(UInt64(number)))
            }
            if text.contains(UInt8(ascii: ".")),
               unsigned.allSatisfy({ ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || $0 == UInt8(ascii: ".") }),
               let value = Self.float(unsigned), value.isFinite {
                return .number(.float(text.first == UInt8(ascii: "-") ? -value : value))
            }
            return .string(word)
        }

        /// Rust's `f64::from_str` on digits with at most one point and at least one digit.
        static func float(_ unsigned: Bytes) -> Double? {
            let parts = unsigned.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
            guard parts.count == 2, !(parts[0].isEmpty && parts[1].isEmpty) else { return nil }
            let text = (parts[0].isEmpty ? "0" : String(decoding: parts[0], as: UTF8.self))
                + "." + (parts[1].isEmpty ? "0" : String(decoding: parts[1], as: UTF8.self))
            return Double(text)
        }
    }
}
