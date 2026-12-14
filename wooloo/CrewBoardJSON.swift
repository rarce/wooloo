import Foundation

/// A JSON value as `serde_json::Value` holds it, read and written with the same messages, so the
/// board reader reports what herdr-crew's `board::model` reports.
enum CrewJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Number)
    case string(String)
    case array([CrewJSON])
    case object(Object)

    enum Number: Equatable, Sendable {
        case unsigned(UInt64)
        case signed(Int64)
        case float(Double)

        var asDouble: Double {
            switch self {
            case .unsigned(let value): return Double(value)
            case .signed(let value): return Double(value)
            case .float(let value): return value
            }
        }
    }

    /// `serde_json::Map`: keys in byte order, a repeated key keeping its last value. Keys compare
    /// as bytes, as Rust's `String` does, never as canonically equivalent text.
    struct Object: Equatable, Sendable {
        private(set) var keys: [String] = []
        private(set) var values: [CrewJSON] = []

        init() {}

        /// The object `pairs` make when inserted in order, built with one sort: byte order, and the
        /// last value of a repeated key wins, as in a `BTreeMap`. Inserting one by one is quadratic.
        init(pairs: [(key: String, value: CrewJSON)]) {
            let bytes = pairs.map { Array($0.key.utf8) }
            let order = pairs.indices.sorted {
                bytes[$0].lexicographicallyPrecedes(bytes[$1]) || (bytes[$0] == bytes[$1] && $0 < $1)
            }
            keys.reserveCapacity(order.count)
            values.reserveCapacity(order.count)
            for (position, index) in order.enumerated() {
                if position + 1 < order.count, bytes[order[position + 1]] == bytes[index] { continue }
                keys.append(pairs[index].key)
                values.append(pairs[index].value)
            }
        }

        var count: Int { keys.count }
        var entries: [(key: String, value: CrewJSON)] { zip(keys, values).map { (key: $0, value: $1) } }

        static func == (lhs: Object, rhs: Object) -> Bool {
            lhs.keys.count == rhs.keys.count
                && zip(lhs.keys, rhs.keys).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
                && lhs.values == rhs.values
        }

        subscript(key: String) -> CrewJSON? {
            let (index, found) = search(key)
            return found ? values[index] : nil
        }

        mutating func insert(_ key: String, _ value: CrewJSON) {
            let (index, found) = search(key)
            if found {
                values[index] = value
            } else {
                keys.insert(key, at: index)
                values.insert(value, at: index)
            }
        }

        private func search(_ key: String) -> (index: Int, found: Bool) {
            var low = 0, high = keys.count
            while low < high {
                let middle = (low + high) / 2
                if keys[middle].utf8.elementsEqual(key.utf8) { return (middle, true) }
                if keys[middle].utf8.lexicographicallyPrecedes(key.utf8) { low = middle + 1 } else { high = middle }
            }
            return (low, false)
        }
    }

    /// The length of the longest valid UTF-8 prefix, as `str::from_utf8` reports `valid_up_to`.
    static func validUTF8Prefix(_ bytes: [UInt8]) -> Int { Parser.validUTF8Prefix(bytes) ?? bytes.count }

    static func isValidUTF8(_ bytes: [UInt8]) -> Bool { validUTF8Prefix(bytes) == bytes.count }

    /// How serde names a value it did not expect.
    var unexpected: String {
        switch self {
        case .null: return "null"
        case .bool(let value): return "boolean `\(value)`"
        case .number(.unsigned(let value)): return "integer `\(value)`"
        case .number(.signed(let value)): return "integer `\(value)`"
        case .number(.float(let value)): return "floating point `\(Self.format(value))`"
        case .string(let text): return "string \(CrewBoardText.debugQuoted(text))"
        case .array: return "sequence"
        case .object: return "map"
        }
    }

    // MARK: Writing

    /// `Value`'s `Display`: compact JSON.
    var compact: String {
        var out = ""
        write(to: &out, indent: nil, level: 0)
        return out
    }

    /// `serde_json::to_string_pretty`: two spaces, `[]` and `{}` for empty ones.
    var pretty: String {
        var out = ""
        write(to: &out, indent: "  ", level: 0)
        return out
    }

    private func write(to out: inout String, indent: String?, level: Int) {
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .number(.unsigned(let value)): out += String(value)
        case .number(.signed(let value)): out += String(value)
        case .number(.float(let value)): out += Self.format(value)
        case .string(let text): Self.writeString(text, to: &out)
        case .array(let items):
            guard !items.isEmpty else { out += "[]"; return }
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                Self.newline(&out, indent, level + 1)
                item.write(to: &out, indent: indent, level: level + 1)
            }
            Self.newline(&out, indent, level)
            out += "]"
        case .object(let object):
            guard object.count > 0 else { out += "{}"; return }
            out += "{"
            for (index, entry) in object.entries.enumerated() {
                if index > 0 { out += "," }
                Self.newline(&out, indent, level + 1)
                Self.writeString(entry.key, to: &out)
                out += indent == nil ? ":" : ": "
                entry.value.write(to: &out, indent: indent, level: level + 1)
            }
            Self.newline(&out, indent, level)
            out += "}"
        }
    }

    private static func newline(_ out: inout String, _ indent: String?, _ level: Int) {
        guard let indent else { return }
        out += "\n" + String(repeating: indent, count: level)
    }

    static func writeString(_ text: String, to out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    let hex = String(scalar.value, radix: 16)
                    out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }

    /// A float as serde_json writes it (the shortest digits that read back, `zmij`): plain
    /// notation with a decimal point from 1e-5 up to below 1e16, otherwise `1e+20` or `1.5e-7`.
    static func format(_ value: Double) -> String {
        if value == 0 { return value.sign == .minus ? "-0.0" : "0.0" }
        var text = "\(abs(value))"
        var exponent = 0
        if let marker = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = Int(text[text.index(after: marker)...]) ?? 0
            text = String(text[..<marker])
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let whole = String(parts[0])
        var digits = Array(whole + (parts.count > 1 ? String(parts[1]) : "")).map { UInt8(String($0))! }
        // The decimal exponent of the first digit.
        var scientific = whole.count - 1 + exponent
        while digits.count > 1, digits.first == 0 { digits.removeFirst(); scientific -= 1 }
        while digits.count > 1, digits.last == 0 { digits.removeLast() }
        let sign = value < 0 ? "-" : ""
        let text10 = digits.map(String.init).joined()
        if (-5...15).contains(scientific) {
            if scientific < 0 {
                return sign + "0." + String(repeating: "0", count: -scientific - 1) + text10
            }
            if digits.count <= scientific + 1 {
                return sign + text10 + String(repeating: "0", count: scientific + 1 - digits.count) + ".0"
            }
            let split = text10.index(text10.startIndex, offsetBy: scientific + 1)
            return sign + text10[..<split] + "." + text10[split...]
        }
        let mantissa = digits.count == 1 ? text10 : String(text10.first!) + "." + text10.dropFirst()
        return sign + mantissa + "e" + (scientific < 0 ? "-" : "+") + String(abs(scientific))
    }
}

/// Text helpers shared by the board reader's messages.
enum CrewBoardText {
    /// A string as Rust's `{:?}` writes it, for messages that quote a value.
    static func debugQuoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case "\n": out += "\\n"
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\0": out += "\\0"
            default:
                // Rust's `escape_debug`: anything not printable (controls, format, private use,
                // unassigned, separators other than the ASCII space) and every grapheme-extending
                // mark, such as a combining accent, anywhere in the string.
                let category = scalar.properties.generalCategory
                if category == .control || scalar.properties.isGraphemeExtend
                    || (scalar != " " && category == .spaceSeparator)
                    || [.format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate].contains(category) {
                    out += "\\u{\(String(scalar.value, radix: 16))}"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// `[a-z][a-z0-9_-]{0,31}`, the shape of a herdr agent name.
    static func isAgentName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard let first = bytes.first, (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(first), bytes.count <= 32 else { return false }
        return bytes.allSatisfy {
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-")
        }
    }

    /// Whether two strings hold the same bytes, as Rust compares them; Swift's `==` also equates
    /// canonically equivalent text.
    static func same(_ lhs: String, _ rhs: String) -> Bool { lhs.utf8.elementsEqual(rhs.utf8) }
}

// MARK: - Reading

/// A syntax error, worded as serde_json words it.
struct CrewJSONError: Error, Equatable, Sendable, CustomStringConvertible {
    let message: String
    var description: String { message }
}

extension CrewJSON {
    /// `serde_json::from_slice::<Value>`: the same accepted text, the same errors with line and column.
    static func parse(_ bytes: [UInt8]) throws -> CrewJSON {
        var parser = Parser(bytes: bytes)
        let value = try parser.parseValue()
        try parser.end()
        return value
    }

    fileprivate enum Code: String {
        case eofList = "EOF while parsing a list"
        case eofObject = "EOF while parsing an object"
        case eofString = "EOF while parsing a string"
        case eofValue = "EOF while parsing a value"
        case expectedColon = "expected `:`"
        case expectedListCommaOrEnd = "expected `,` or `]`"
        case expectedObjectCommaOrEnd = "expected `,` or `}`"
        case expectedIdent = "expected ident"
        case expectedValue = "expected value"
        case invalidEscape = "invalid escape"
        case invalidNumber = "invalid number"
        case numberOutOfRange = "number out of range"
        case invalidUnicodeCodePoint = "invalid unicode code point"
        case controlCharacter = "control character (\\u0000-\\u001F) found while parsing a string"
        case keyMustBeString = "key must be a string"
        case loneSurrogate = "lone leading surrogate in hex escape"
        case trailingComma = "trailing comma"
        case trailingCharacters = "trailing characters"
        case unexpectedEndOfHexEscape = "unexpected end of hex escape"
        case recursionLimit = "recursion limit exceeded"
    }

    fileprivate struct Parser {
        let bytes: [UInt8]
        var index = 0
        var remainingDepth = 128

        init(bytes: [UInt8]) { self.bytes = bytes }

        // MARK: Positions

        /// `SliceRead::position_of_index`: the line, and the bytes since its start.
        private func position(of index: Int) -> (line: Int, column: Int) {
            var line = 1, start = 0
            var position = 0
            while position < index {
                if bytes[position] == UInt8(ascii: "\n") { line += 1; start = position + 1 }
                position += 1
            }
            return (line, index - start)
        }

        private func error(_ code: Code, at index: Int? = nil) -> CrewJSONError {
            let place = position(of: index ?? self.index)
            return CrewJSONError(message: "\(code.rawValue) at line \(place.line) column \(place.column)")
        }

        /// An error positioned after the next byte, where `peek` has looked.
        private func peekError(_ code: Code) -> CrewJSONError {
            error(code, at: min(bytes.count, index + 1))
        }

        // MARK: Bytes

        private func peek() -> UInt8? { index < bytes.count ? bytes[index] : nil }
        private func peekOrNull() -> UInt8 { peek() ?? 0 }
        private mutating func next() -> UInt8? {
            guard index < bytes.count else { return nil }
            defer { index += 1 }
            return bytes[index]
        }

        private mutating func skipWhitespace() -> UInt8? {
            while let byte = peek(), byte == 0x20 || byte == 0x0A || byte == 0x09 || byte == 0x0D { index += 1 }
            return peek()
        }

        mutating func end() throws {
            if skipWhitespace() != nil { throw peekError(.trailingCharacters) }
        }

        // MARK: Values

        mutating func parseValue() throws -> CrewJSON {
            guard let first = skipWhitespace() else { throw peekError(.eofValue) }
            switch first {
            case UInt8(ascii: "n"):
                index += 1
                try parseIdent("ull")
                return .null
            case UInt8(ascii: "t"):
                index += 1
                try parseIdent("rue")
                return .bool(true)
            case UInt8(ascii: "f"):
                index += 1
                try parseIdent("alse")
                return .bool(false)
            case UInt8(ascii: "-"):
                index += 1
                return .number(try parseInteger(positive: false))
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                return .number(try parseInteger(positive: true))
            case UInt8(ascii: "\""):
                index += 1
                return .string(try parseString())
            case UInt8(ascii: "["):
                try enter()
                index += 1
                let value = try parseArray()
                remainingDepth += 1
                try endSequence()
                return value
            case UInt8(ascii: "{"):
                try enter()
                index += 1
                let value = try parseObject()
                remainingDepth += 1
                try endMap()
                return value
            default:
                throw peekError(.expectedValue)
            }
        }

        private mutating func enter() throws {
            remainingDepth -= 1
            if remainingDepth == 0 { throw peekError(.recursionLimit) }
        }

        private mutating func parseIdent(_ rest: String) throws {
            for expected in rest.utf8 {
                guard let byte = next() else { throw error(.eofValue) }
                if byte != expected { throw error(.expectedIdent) }
            }
        }

        // MARK: Arrays and objects

        private mutating func parseArray() throws -> CrewJSON {
            var items: [CrewJSON] = []
            var first = true
            while true {
                guard let peek = skipWhitespace() else { throw peekError(.eofList) }
                if peek == UInt8(ascii: "]") { break }
                if first {
                    first = false
                } else if peek == UInt8(ascii: ",") {
                    index += 1
                    switch skipWhitespace() {
                    case UInt8(ascii: "]"): throw peekError(.trailingComma)
                    case .some: break
                    case .none: throw peekError(.eofValue)
                    }
                } else {
                    throw peekError(.expectedListCommaOrEnd)
                }
                items.append(try parseValue())
            }
            return .array(items)
        }

        private mutating func parseObject() throws -> CrewJSON {
            var pairs: [(key: String, value: CrewJSON)] = []
            var first = true
            while true {
                guard let peek = skipWhitespace() else { throw peekError(.eofObject) }
                if peek == UInt8(ascii: "}") { break }
                if first {
                    first = false
                    if peek != UInt8(ascii: "\"") { throw peekError(.keyMustBeString) }
                } else if peek == UInt8(ascii: ",") {
                    index += 1
                    switch skipWhitespace() {
                    case UInt8(ascii: "\""): break
                    case UInt8(ascii: "}"): throw peekError(.trailingComma)
                    case .some: throw peekError(.keyMustBeString)
                    case .none: throw peekError(.eofValue)
                    }
                } else {
                    throw peekError(.expectedObjectCommaOrEnd)
                }
                index += 1
                let key = try parseString()
                switch skipWhitespace() {
                case UInt8(ascii: ":"): index += 1
                case .some: throw peekError(.expectedColon)
                case .none: throw peekError(.eofObject)
                }
                pairs.append((key, try parseValue()))
            }
            return .object(Object(pairs: pairs))
        }

        /// After an array or object whose entries were read: the closing bracket.
        private mutating func endSequence() throws {
            switch skipWhitespace() {
            case UInt8(ascii: "]"): index += 1
            case UInt8(ascii: ","):
                index += 1
                if skipWhitespace() == UInt8(ascii: "]") { throw peekError(.trailingComma) }
                throw peekError(.trailingCharacters)
            case .some: throw peekError(.trailingCharacters)
            case .none: throw peekError(.eofList)
            }
        }

        private mutating func endMap() throws {
            switch skipWhitespace() {
            case UInt8(ascii: "}"): index += 1
            case UInt8(ascii: ","): throw peekError(.trailingComma)
            case .some: throw peekError(.trailingCharacters)
            case .none: throw peekError(.eofObject)
            }
        }

        // MARK: Strings

        /// A string after its opening quote, with serde_json's escapes and UTF-8 check.
        private mutating func parseString() throws -> String {
            var scratch: [UInt8] = []
            while true {
                guard let byte = peek() else { throw error(.eofString) }
                if byte == UInt8(ascii: "\"") {
                    index += 1
                    return try text(scratch)
                }
                index += 1
                if byte == UInt8(ascii: "\\") {
                    try parseEscape(&scratch)
                } else if byte < 0x20 {
                    throw error(.controlCharacter)
                } else {
                    scratch.append(byte)
                }
            }
        }

        /// `as_str`: the bytes must be UTF-8; the error points at the first bad byte, counted back
        /// from the end of the string.
        private func text(_ scratch: [UInt8]) throws -> String {
            if let valid = Self.validUTF8Prefix(scratch), valid < scratch.count {
                let place = position(of: index)
                throw CrewJSONError(message: "\(Code.invalidUnicodeCodePoint.rawValue) at line \(place.line) column \(max(0, place.column - (scratch.count - valid)))")
            }
            return String(decoding: scratch, as: UTF8.self)
        }

        /// The length of the longest valid UTF-8 prefix, as `str::from_utf8` reports `valid_up_to`.
        static func validUTF8Prefix(_ bytes: [UInt8]) -> Int? {
            var index = 0
            func continuation(_ at: Int, _ range: ClosedRange<UInt8> = 0x80...0xBF) -> Bool {
                at < bytes.count && range.contains(bytes[at])
            }
            while index < bytes.count {
                let byte = bytes[index]
                switch byte {
                case 0x00...0x7F: index += 1
                case 0xC2...0xDF:
                    guard continuation(index + 1) else { return index }
                    index += 2
                case 0xE0:
                    guard continuation(index + 1, 0xA0...0xBF), continuation(index + 2) else { return index }
                    index += 3
                case 0xE1...0xEC, 0xEE...0xEF:
                    guard continuation(index + 1), continuation(index + 2) else { return index }
                    index += 3
                case 0xED:
                    guard continuation(index + 1, 0x80...0x9F), continuation(index + 2) else { return index }
                    index += 3
                case 0xF0:
                    guard continuation(index + 1, 0x90...0xBF), continuation(index + 2), continuation(index + 3) else { return index }
                    index += 4
                case 0xF1...0xF3:
                    guard continuation(index + 1), continuation(index + 2), continuation(index + 3) else { return index }
                    index += 4
                case 0xF4:
                    guard continuation(index + 1, 0x80...0x8F), continuation(index + 2), continuation(index + 3) else { return index }
                    index += 4
                default: return index
                }
            }
            return bytes.count
        }

        private mutating func parseEscape(_ scratch: inout [UInt8]) throws {
            guard let byte = next() else { throw error(.eofString) }
            switch byte {
            case UInt8(ascii: "\""): scratch.append(0x22)
            case UInt8(ascii: "\\"): scratch.append(0x5C)
            case UInt8(ascii: "/"): scratch.append(0x2F)
            case UInt8(ascii: "b"): scratch.append(0x08)
            case UInt8(ascii: "f"): scratch.append(0x0C)
            case UInt8(ascii: "n"): scratch.append(0x0A)
            case UInt8(ascii: "r"): scratch.append(0x0D)
            case UInt8(ascii: "t"): scratch.append(0x09)
            case UInt8(ascii: "u"): try parseUnicodeEscape(&scratch)
            default: throw error(.invalidEscape)
            }
        }

        private mutating func hexEscape() throws -> UInt16 {
            guard index + 4 <= bytes.count else {
                index = bytes.count
                throw error(.eofString)
            }
            var value: UInt16 = 0
            var valid = true
            for offset in 0..<4 {
                let byte = bytes[index + offset]
                let digit: UInt16
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = UInt16(byte - UInt8(ascii: "0"))
                case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = UInt16(byte - UInt8(ascii: "a")) + 10
                case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = UInt16(byte - UInt8(ascii: "A")) + 10
                default: digit = 0; valid = false
                }
                value = value << 4 | digit
            }
            index += 4
            guard valid else { throw error(.invalidEscape) }
            return value
        }

        private mutating func parseUnicodeEscape(_ scratch: inout [UInt8]) throws {
            var n = try hexEscape()
            if n >= 0xDC00 && n <= 0xDFFF { throw error(.loneSurrogate) }
            while true {
                if n < 0xD800 || n > 0xDBFF {
                    scratch.append(contentsOf: Array(String(Unicode.Scalar(UInt32(n))!).utf8))
                    return
                }
                let leading = n
                guard let first = peek() else { throw error(.eofString) }
                if first == UInt8(ascii: "\\") {
                    index += 1
                } else {
                    index += 1
                    throw error(.unexpectedEndOfHexEscape)
                }
                guard let second = peek() else { throw error(.eofString) }
                if second == UInt8(ascii: "u") {
                    index += 1
                } else {
                    index += 1
                    throw error(.unexpectedEndOfHexEscape)
                }
                n = try hexEscape()
                if n < 0xDC00 || n > 0xDFFF { throw error(.loneSurrogate) }
                let scalar = (((UInt32(leading) - 0xD800) << 10) | (UInt32(n) - 0xDC00)) + 0x1_0000
                scratch.append(contentsOf: Array(String(Unicode.Scalar(scalar)!).utf8))
                return
            }
        }

        // MARK: Numbers

        private mutating func parseInteger(positive: Bool) throws -> Number {
            guard let first = next() else { throw error(.eofValue) }
            switch first {
            case UInt8(ascii: "0"):
                if (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(peekOrNull()) { throw peekError(.invalidNumber) }
                return try parseNumber(positive: positive, significand: 0)
            case UInt8(ascii: "1")...UInt8(ascii: "9"):
                var significand = UInt64(first - UInt8(ascii: "0"))
                while true {
                    let byte = peekOrNull()
                    guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else {
                        return try parseNumber(positive: positive, significand: significand)
                    }
                    let digit = UInt64(byte - UInt8(ascii: "0"))
                    let (scaled, overflow1) = significand.multipliedReportingOverflow(by: 10)
                    let (total, overflow2) = scaled.addingReportingOverflow(digit)
                    if overflow1 || overflow2 {
                        return .float(try parseLongInteger(positive: positive, significand: significand))
                    }
                    index += 1
                    significand = total
                }
            default:
                throw error(.invalidNumber)
            }
        }

        private mutating func parseNumber(positive: Bool, significand: UInt64) throws -> Number {
            switch peekOrNull() {
            case UInt8(ascii: "."): return .float(try parseDecimal(positive: positive, significand: significand, exponent: 0))
            case UInt8(ascii: "e"), UInt8(ascii: "E"): return .float(try parseExponent(positive: positive, significand: significand, exponent: 0))
            default:
                if positive { return .unsigned(significand) }
                let negated = 0 &- Int64(bitPattern: significand)
                // A float on underflow, and for -0.
                if negated >= 0 { return .float(-Double(significand)) }
                return .signed(negated)
            }
        }

        private mutating func parseDecimal(positive: Bool, significand: UInt64, exponent before: Int32) throws -> Double {
            var significand = significand
            index += 1
            var after: Int32 = 0
            while (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(peekOrNull()) {
                let digit = UInt64(peekOrNull() - UInt8(ascii: "0"))
                let (scaled, overflow1) = significand.multipliedReportingOverflow(by: 10)
                let (total, overflow2) = scaled.addingReportingOverflow(digit)
                if overflow1 || overflow2 {
                    return try parseDecimalOverflow(positive: positive, significand: significand, exponent: before + after)
                }
                index += 1
                significand = total
                after -= 1
            }
            // At least one digit must follow the decimal point.
            if after == 0 {
                throw peek() != nil ? peekError(.invalidNumber) : peekError(.eofValue)
            }
            let exponent = before + after
            switch peekOrNull() {
            case UInt8(ascii: "e"), UInt8(ascii: "E"): return try parseExponent(positive: positive, significand: significand, exponent: exponent)
            default: return try float(positive: positive, significand: significand, exponent: exponent)
            }
        }

        private mutating func parseExponent(positive: Bool, significand: UInt64, exponent start: Int32) throws -> Double {
            index += 1
            var positiveExponent = true
            switch peekOrNull() {
            case UInt8(ascii: "+"): index += 1
            case UInt8(ascii: "-"): index += 1; positiveExponent = false
            default: break
            }
            guard let next = next() else { throw error(.eofValue) }
            guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(next) else { throw error(.invalidNumber) }
            var exponent = Int32(next - UInt8(ascii: "0"))
            while (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(peekOrNull()) {
                let digit = Int32(peekOrNull() - UInt8(ascii: "0"))
                index += 1
                let (scaled, overflow1) = exponent.multipliedReportingOverflow(by: 10)
                let (total, overflow2) = scaled.addingReportingOverflow(digit)
                if overflow1 || overflow2 {
                    return try parseExponentOverflow(positive: positive, zeroSignificand: significand == 0, positiveExponent: positiveExponent)
                }
                exponent = total
            }
            let final: Int32
            if positiveExponent {
                let (sum, overflow) = start.addingReportingOverflow(exponent)
                final = overflow ? Int32.max : sum
            } else {
                let (difference, overflow) = start.subtractingReportingOverflow(exponent)
                final = overflow ? Int32.min : difference
            }
            return try float(positive: positive, significand: significand, exponent: final)
        }

        private mutating func parseLongInteger(positive: Bool, significand: UInt64) throws -> Double {
            var exponent: Int32 = 0
            while true {
                switch peekOrNull() {
                case UInt8(ascii: "0")...UInt8(ascii: "9"):
                    index += 1
                    exponent += 1
                case UInt8(ascii: "."): return try parseDecimal(positive: positive, significand: significand, exponent: exponent)
                case UInt8(ascii: "e"), UInt8(ascii: "E"): return try parseExponent(positive: positive, significand: significand, exponent: exponent)
                default: return try float(positive: positive, significand: significand, exponent: exponent)
                }
            }
        }

        private mutating func parseDecimalOverflow(positive: Bool, significand: UInt64, exponent: Int32) throws -> Double {
            // The next multiply and add would overflow: ignore all further digits.
            while (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(peekOrNull()) { index += 1 }
            switch peekOrNull() {
            case UInt8(ascii: "e"), UInt8(ascii: "E"): return try parseExponent(positive: positive, significand: significand, exponent: exponent)
            default: return try float(positive: positive, significand: significand, exponent: exponent)
            }
        }

        private mutating func parseExponentOverflow(positive: Bool, zeroSignificand: Bool, positiveExponent: Bool) throws -> Double {
            if !zeroSignificand && positiveExponent { throw error(.numberOutOfRange) }
            while (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(peekOrNull()) { index += 1 }
            return positive ? 0.0 : -0.0
        }

        private static let powers: [Double] = [
            1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21,
            1e22, 1e23, 1e24, 1e25, 1e26, 1e27, 1e28, 1e29, 1e30, 1e31, 1e32, 1e33, 1e34, 1e35, 1e36, 1e37, 1e38, 1e39, 1e40, 1e41,
            1e42, 1e43, 1e44, 1e45, 1e46, 1e47, 1e48, 1e49, 1e50, 1e51, 1e52, 1e53, 1e54, 1e55, 1e56, 1e57, 1e58, 1e59, 1e60, 1e61,
            1e62, 1e63, 1e64, 1e65, 1e66, 1e67, 1e68, 1e69, 1e70, 1e71, 1e72, 1e73, 1e74, 1e75, 1e76, 1e77, 1e78, 1e79, 1e80, 1e81,
            1e82, 1e83, 1e84, 1e85, 1e86, 1e87, 1e88, 1e89, 1e90, 1e91, 1e92, 1e93, 1e94, 1e95, 1e96, 1e97, 1e98, 1e99, 1e100, 1e101,
            1e102, 1e103, 1e104, 1e105, 1e106, 1e107, 1e108, 1e109, 1e110, 1e111, 1e112, 1e113, 1e114, 1e115, 1e116, 1e117, 1e118,
            1e119, 1e120, 1e121, 1e122, 1e123, 1e124, 1e125, 1e126, 1e127, 1e128, 1e129, 1e130, 1e131, 1e132, 1e133, 1e134, 1e135,
            1e136, 1e137, 1e138, 1e139, 1e140, 1e141, 1e142, 1e143, 1e144, 1e145, 1e146, 1e147, 1e148, 1e149, 1e150, 1e151, 1e152,
            1e153, 1e154, 1e155, 1e156, 1e157, 1e158, 1e159, 1e160, 1e161, 1e162, 1e163, 1e164, 1e165, 1e166, 1e167, 1e168, 1e169,
            1e170, 1e171, 1e172, 1e173, 1e174, 1e175, 1e176, 1e177, 1e178, 1e179, 1e180, 1e181, 1e182, 1e183, 1e184, 1e185, 1e186,
            1e187, 1e188, 1e189, 1e190, 1e191, 1e192, 1e193, 1e194, 1e195, 1e196, 1e197, 1e198, 1e199, 1e200, 1e201, 1e202, 1e203,
            1e204, 1e205, 1e206, 1e207, 1e208, 1e209, 1e210, 1e211, 1e212, 1e213, 1e214, 1e215, 1e216, 1e217, 1e218, 1e219, 1e220,
            1e221, 1e222, 1e223, 1e224, 1e225, 1e226, 1e227, 1e228, 1e229, 1e230, 1e231, 1e232, 1e233, 1e234, 1e235, 1e236, 1e237,
            1e238, 1e239, 1e240, 1e241, 1e242, 1e243, 1e244, 1e245, 1e246, 1e247, 1e248, 1e249, 1e250, 1e251, 1e252, 1e253, 1e254,
            1e255, 1e256, 1e257, 1e258, 1e259, 1e260, 1e261, 1e262, 1e263, 1e264, 1e265, 1e266, 1e267, 1e268, 1e269, 1e270, 1e271,
            1e272, 1e273, 1e274, 1e275, 1e276, 1e277, 1e278, 1e279, 1e280, 1e281, 1e282, 1e283, 1e284, 1e285, 1e286, 1e287, 1e288,
            1e289, 1e290, 1e291, 1e292, 1e293, 1e294, 1e295, 1e296, 1e297, 1e298, 1e299, 1e300, 1e301, 1e302, 1e303, 1e304, 1e305,
            1e306, 1e307, 1e308,
        ]

        /// serde_json's own float assembly (without `float_roundtrip`): a power-of-ten scaling, so
        /// long inputs can end up one step from the nearest double, as they do there.
        private func float(positive: Bool, significand: UInt64, exponent start: Int32) throws -> Double {
            var value = Double(significand)
            var exponent = start
            while true {
                let magnitude = exponent == Int32.min ? Int(Int32.max) + 1 : Int(abs(exponent))
                if magnitude < Self.powers.count {
                    let power = Self.powers[magnitude]
                    if exponent >= 0 {
                        value *= power
                        if value.isInfinite { throw error(.numberOutOfRange) }
                    } else {
                        value /= power
                    }
                    break
                }
                if value == 0 { break }
                if exponent >= 0 { throw error(.numberOutOfRange) }
                value /= 1e308
                exponent += 308
            }
            return positive ? value : -value
        }
    }
}
