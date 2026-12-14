import Foundation

/// A TOML reader for `.herdr/crew.toml` that keeps the byte range of every key, value and table
/// header, so that the manifest can later be edited in place without touching the rest.
///
/// It follows the reader herdr-crew uses (the `toml` 1.1 crate on `toml_parser`), TOML 1.1
/// included (newlines and a trailing comma in inline tables, `\e` and `\xHH` escapes), and reads
/// in the same two passes: the syntax of the whole file first, then keys, values and tables. Only
/// the first problem is reported, with the message and byte offset herdr-crew gives it, so that
/// both report the same line and column.
enum CrewTOML {
    /// The first problem in a document: herdr-crew's message and the byte offset it points at.
    struct ParseError: Error, Equatable, Sendable, CustomStringConvertible {
        let message: String
        /// Byte offset of the problem; nil where toml reports none, as for a key too long.
        let offset: Int?

        var description: String { message }
    }

    /// A key as written: its decoded name and the byte range of its source (quotes included).
    struct Key: Equatable, Sendable {
        let name: String
        let span: Range<Int>
    }

    /// An integer as decoded: its digits without `_` (with the sign of a decimal number), the
    /// radix, and its value when it fits in 64 bits.
    struct Integer: Equatable, Sendable {
        let digits: String
        let radix: Int
        let value: Int64?
    }

    /// A float as decoded, without `_`.
    struct Float: Equatable, Sendable {
        let text: String
        let value: Double

        static func == (lhs: Float, rhs: Float) -> Bool { lhs.text == rhs.text }
    }

    struct ArrayValue: Equatable, Sendable {
        let items: [Item]
        /// Made of `[[name]]` headers rather than written as `[ ... ]`.
        let isArrayOfTables: Bool
    }

    enum Value: Equatable, Sendable {
        case string(String)
        case integer(Integer)
        case float(Float)
        case boolean(Bool)
        /// Kept as written: nothing in a crew manifest reads a date.
        case datetime(String)
        case array(ArrayValue)
        case table(Table)

        /// The name herdr-crew's reader uses in its messages.
        var typeName: String {
            switch self {
            case .string: "string"
            case .integer: "integer"
            case .float: "float"
            case .boolean: "boolean"
            case .datetime: "datetime"
            case .array: "array"
            case .table: "table"
            }
        }
    }

    /// A value and the byte range it covers: its source for a scalar, an array or an inline
    /// table; the `[name]` header for a table; the key for a table only implied by a longer key.
    struct Item: Equatable, Sendable {
        let value: Value
        let span: Range<Int>

        var string: String? { if case .string(let text) = value { text } else { nil } }
        var table: Table? { if case .table(let table) = value { table } else { nil } }
        var array: ArrayValue? { if case .array(let array) = value { array } else { nil } }
    }

    struct Entry: Equatable, Sendable {
        let key: Key
        let item: Item
    }

    struct Table: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            /// The document itself.
            case root
            /// Opened by a `[name]` or `[[name]]` header.
            case header
            /// Only named by a longer header or dotted key, such as `a` in `[a.b]`.
            case implicit
            /// Made by dotted keys, such as `a` in `a.b = 1`.
            case dotted
            /// Written inline as `{ ... }`.
            case inline
        }

        let kind: Kind
        /// Entries in the order herdr-crew's reader keeps them: by key, byte by byte.
        let entries: [Entry]
        /// The `[name]` or `[[name]]` header of a header table.
        let header: Range<Int>?
        /// For a header table, from its header to the next header or the end of the document.
        let section: Range<Int>?

        subscript(name: String) -> Item? { entries.first { $0.key.name == name }?.item }
        func entry(_ name: String) -> Entry? { entries.first { $0.key.name == name } }
        var keys: [String] { entries.map(\.key.name) }
    }

    /// Parses `text` into its root table.
    static func parse(_ text: String) -> Result<Table, ParseError> {
        let bytes = Array(text.utf8)
        do {
            var syntax = SyntaxParser(bytes: bytes, tokens: lex(bytes))
            try syntax.document()
            var builder = Builder(bytes: bytes, events: syntax.events)
            return .success(try builder.document())
        } catch let error as ParseError {
            return .failure(error)
        } catch {
            return .failure(ParseError(message: "\(error)", offset: 0))
        }
    }

    /// 1-based line and column of a byte offset, counted as herdr-crew does: lines by `\n`, columns
    /// in Unicode scalar values.
    static func lineColumn(in text: String, offset: Int) -> (line: Int, column: Int) {
        let bytes = Array(text.utf8)
        let end = min(max(offset, 0), bytes.count)
        var line = 1
        var lineStart = 0
        for index in 0..<end where bytes[index] == UInt8(ascii: "\n") {
            line += 1
            lineStart = index + 1
        }
        // Count scalar starts: every byte that is not a UTF-8 continuation byte.
        let column = bytes[lineStart..<end].reduce(0) { $0 + ($1 & 0xC0 == 0x80 ? 0 : 1) }
        return (line, column + 1)
    }
}

// MARK: - Messages

private enum Expect {
    case literal(String)
    case description(String)
}

private func failure(_ description: String, _ expected: [Expect]?, at offset: Int) -> CrewTOML.ParseError {
    var message = description
    if let expected {
        message += ", expected "
        if expected.isEmpty {
            message += "nothing"
        } else {
            message += expected.map { item -> String in
                switch item {
                case .literal("\n"): "newline"
                case .literal("`"): "'`'"
                case .literal(let text): "`\(text)`"
                case .description(let text): text
                }
            }.joined(separator: ", ")
        }
    }
    return CrewTOML.ParseError(message: message, offset: offset)
}

// MARK: - Lexer

private enum TokenKind: Equatable {
    case dot, equals, comma, leftBracket, rightBracket, leftBrace, rightBrace
    case whitespace, newline, comment
    case literalString, basicString, mlLiteralString, mlBasicString, atom, eof

    var encoding: Encoding? {
        switch self {
        case .literalString: .literal
        case .basicString: .basic
        case .mlLiteralString: .mlLiteral
        case .mlBasicString: .mlBasic
        default: nil
        }
    }

    var isString: Bool { encoding != nil }
}

private enum Encoding {
    case literal, basic, mlLiteral, mlBasic
}

private struct Token {
    let kind: TokenKind
    let start: Int
    let end: Int
}

private extension UInt8 {
    static let quote = UInt8(ascii: "\"")
    static let apostrophe = UInt8(ascii: "'")
    static let backslash = UInt8(ascii: "\\")
    static let newline = UInt8(ascii: "\n")
    static let carriageReturn = UInt8(ascii: "\r")
    static let space = UInt8(ascii: " ")
    static let tab = UInt8(ascii: "\t")
    static let underscore = UInt8(ascii: "_")

    var isDigit: Bool { self >= 0x30 && self <= 0x39 }
    var isHexDigit: Bool { isDigit || (self >= 0x41 && self <= 0x46) || (self >= 0x61 && self <= 0x66) }
    var isWhitespace: Bool { self == .space || self == .tab }
}

private func starts(_ bytes: [UInt8], at index: Int, with pattern: [UInt8]) -> Bool {
    guard index + pattern.count <= bytes.count else { return false }
    for offset in 0..<pattern.count where bytes[index + offset] != pattern[offset] { return false }
    return true
}

private let tripleApostrophe = Array("'''".utf8)
private let tripleQuote = Array("\"\"\"".utf8)

/// Splits the document into tokens as `toml_parser`'s lexer does: bare words, numbers and dates
/// are one `atom` up to the next punctuation, and an unterminated string ends at its line.
private func lex(_ bytes: [UInt8]) -> [Token] {
    var tokens: [Token] = []
    var position = starts(bytes, at: 0, with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
    let count = bytes.count
    func add(_ kind: TokenKind, _ start: Int) { tokens.append(Token(kind: kind, start: start, end: position)) }
    while position < count {
        let start = position
        switch bytes[position] {
        case UInt8(ascii: "."): position += 1; add(.dot, start)
        case UInt8(ascii: "="): position += 1; add(.equals, start)
        case UInt8(ascii: ","): position += 1; add(.comma, start)
        case UInt8(ascii: "["): position += 1; add(.leftBracket, start)
        case UInt8(ascii: "]"): position += 1; add(.rightBracket, start)
        case UInt8(ascii: "{"): position += 1; add(.leftBrace, start)
        case UInt8(ascii: "}"): position += 1; add(.rightBrace, start)
        case .space, .tab:
            while position < count, bytes[position].isWhitespace { position += 1 }
            add(.whitespace, start)
        case UInt8(ascii: "#"):
            while position < count, bytes[position] != .newline, bytes[position] != .carriageReturn { position += 1 }
            add(.comment, start)
        case .carriageReturn:
            position += position + 1 < count && bytes[position + 1] == .newline ? 2 : 1
            add(.newline, start)
        case .newline:
            position += 1
            add(.newline, start)
        case .apostrophe where starts(bytes, at: position, with: tripleApostrophe):
            position += 3
            while position < count, !starts(bytes, at: position, with: tripleApostrophe) { position += 1 }
            position = min(position + 3, count)
            for _ in 0..<2 where position < count && bytes[position] == .apostrophe { position += 1 }
            add(.mlLiteralString, start)
        case .apostrophe:
            position += 1
            while position < count, bytes[position] != .apostrophe, bytes[position] != .newline { position += 1 }
            if position < count, bytes[position] == .apostrophe { position += 1 }
            add(.literalString, start)
        case .quote where starts(bytes, at: position, with: tripleQuote):
            position += 3
            var closed = false
            while position < count {
                if starts(bytes, at: position, with: tripleQuote) {
                    position += 3
                    closed = true
                    break
                }
                if bytes[position] == .backslash {
                    position += 1
                    if position < count, bytes[position] == .backslash || bytes[position] == .quote { position += 1 }
                    continue
                }
                position += 1
            }
            if closed {
                for _ in 0..<2 where position < count && bytes[position] == .quote { position += 1 }
            }
            add(.mlBasicString, start)
        case .quote:
            position += 1
            while position < count {
                let byte = bytes[position]
                if byte == .quote {
                    position += 1
                    break
                } else if byte == .backslash {
                    position += 1
                    if position < count, bytes[position] == .backslash || bytes[position] == .quote { position += 1 }
                } else if byte == .newline {
                    break
                } else {
                    position += 1
                }
            }
            add(.basicString, start)
        default:
            let stops = Set(".=,[]{} \t#\r\n".utf8)
            while position < count, !stops.contains(bytes[position]) { position += 1 }
            add(.atom, start)
        }
    }
    tokens.append(Token(kind: .eof, start: count, end: count))
    return tokens
}

// MARK: - Syntax: tokens to events

private enum EventKind: Equatable {
    case stdTableOpen, stdTableClose, arrayTableOpen, arrayTableClose
    case inlineTableOpen, inlineTableClose, arrayOpen, arrayClose
    case simpleKey, keySep, keyValSep, scalar, valueSep
    case whitespace, comment, newline
}

private struct Event {
    let kind: EventKind
    let start: Int
    let end: Int
    var encoding: Encoding?
}

/// The first pass, a port of `toml_parser::parser::document`: checks the order of tokens and
/// turns them into events. Where it recovers without a message, such as a key missing before `=`,
/// it emits an empty key or value that the second pass rejects.
private struct SyntaxParser {
    let bytes: [UInt8]
    let tokens: [Token]
    var index = 0
    var events: [Event] = []
    /// `toml_parser` 1.1.5's `RecursionGuard` with toml's limit: arrays and inline tables nest
    /// at most 80 deep. Deeper input is refused before it can recurse, so a few kilobytes of
    /// brackets cannot exhaust a thread's stack.
    static let recursionLimit = 80
    private var depth = 0

    init(bytes: [UInt8], tokens: [Token]) {
        self.bytes = bytes
        self.tokens = tokens
    }

    private mutating func next() -> Token? {
        guard index < tokens.count else { return nil }
        defer { index += 1 }
        return tokens[index]
    }

    private var first: Token? { index < tokens.count ? tokens[index] : nil }

    private mutating func next(if kind: TokenKind) -> Token? {
        guard let token = first, token.kind == kind else { return nil }
        index += 1
        return token
    }

    private mutating func back() { index = max(index - 1, 0) }

    private mutating func emit(_ kind: EventKind, _ start: Int, _ end: Int, _ encoding: Encoding? = nil) {
        events.append(Event(kind: kind, start: start, end: end, encoding: encoding))
    }

    /// Enters an array or inline table opened at `open`, refusing one nested too deep.
    private mutating func enterNested(_ open: Token) throws {
        depth += 1
        if depth > Self.recursionLimit { throw recursionFailure(at: open.start) }
    }

    private func recursionFailure(at offset: Int) -> CrewTOML.ParseError {
        failure("cannot recurse further; max recursion depth met", nil, at: offset)
    }

    /// The last token before the current one that is not blank, a comment, a newline or the end.
    private func previousContent() -> Token? {
        var position = index - 1
        while position >= 0 {
            switch tokens[position].kind {
            case .whitespace, .comment, .newline, .eof: position -= 1
            default: return tokens[position]
            }
        }
        return nil
    }

    private mutating func whitespace(_ token: Token) { emit(.whitespace, token.start, token.end) }

    private mutating func newline(_ token: Token) throws {
        if token.end - token.start == 1, bytes[token.start] == .carriageReturn {
            throw failure("carriage return must be followed by newline", [.literal("\n")], at: token.end)
        }
        emit(.newline, token.start, token.end)
    }

    private mutating func comment(_ token: Token) throws {
        for position in token.start..<token.end {
            let byte = bytes[position]
            if !(byte == .tab || (byte >= 0x20 && byte <= 0x7E) || byte >= 0x80) {
                throw failure("invalid comment character", [.description("printable characters")], at: position)
            }
        }
        emit(.comment, token.start, token.end)
        guard let following = next() else { return }
        switch following.kind {
        case .newline: try newline(following)
        case .eof: break
        default:
            throw failure("unexpected content between comment and newline", [.literal("\n")], at: following.start)
        }
    }

    private mutating func optionalWhitespace() {
        if let token = next(if: .whitespace) { whitespace(token) }
    }

    mutating func document() throws {
        while let token = next() {
            switch token.kind {
            case .leftBracket: try table(open: token)
            case .rightBracket:
                throw failure("missing table open", [.literal("[")], at: token.start)
            case .literalString, .basicString, .mlLiteralString, .mlBasicString, .atom:
                try expressionKey(token)
            case .equals:
                emit(.simpleKey, token.start, token.start)
                try keyValue(equals: token)
            case .dot:
                try expressionDot(token)
            case .comma, .rightBrace, .leftBrace:
                throw failure("invalid key-value pair", [.description("key")], at: token.start)
            case .whitespace: whitespace(token)
            case .newline: try newline(token)
            case .comment: try comment(token)
            case .eof: return
            }
        }
    }

    private mutating func table(open: Token) throws {
        let isArray: Bool
        if let second = next(if: .leftBracket) {
            emit(.arrayTableOpen, open.start, second.end)
            isArray = true
        } else {
            emit(.stdTableOpen, open.start, open.end)
            isArray = false
        }
        optionalWhitespace()
        let validKey = try key()
        optionalWhitespace()
        var success = false
        if let close = next(if: .rightBracket) {
            if isArray {
                if let second = next(if: .rightBracket) {
                    emit(.arrayTableClose, close.start, second.end)
                    success = true
                } else {
                    throw failure("unclosed array table", [.literal("]")], at: close.end)
                }
            } else {
                emit(.stdTableClose, close.start, close.end)
                success = true
            }
        } else if validKey {
            var position = index - 1
            while position >= 0, tokens[position].kind == .whitespace { position -= 1 }
            let last = position >= 0 ? tokens[position] : open
            throw isArray ? failure("unclosed array table", [.literal("]]")], at: last.end)
                : failure("unclosed table", [.literal("]")], at: last.end)
        }
        if success { try whitespaceCommentNewline() } else { try ignoreToNewline() }
    }

    /// A simple or dotted key; false when it is missing, after emitting an empty key in its place.
    private mutating func key() throws -> Bool {
        while let token = next() {
            switch token.kind {
            case .rightBracket, .comment, .equals, .comma, .leftBracket, .leftBrace, .rightBrace, .newline, .eof:
                emit(.simpleKey, token.start, token.start)
                back()
                return false
            case .whitespace:
                whitespace(token)
            case .dot:
                emit(.simpleKey, token.start, token.start)
                emit(.keySep, token.start, token.end)
            case .literalString, .basicString, .mlLiteralString, .mlBasicString, .atom:
                emit(.simpleKey, token.start, token.end, token.kind.encoding)
                return try dottedKeys()
            }
        }
        return false
    }

    private mutating func dottedKeys() throws -> Bool {
        optionalWhitespace()
        var success = true
        dots: while let dot = next(if: .dot) {
            emit(.keySep, dot.start, dot.end)
            while let token = next() {
                switch token.kind {
                case .equals, .comma, .leftBracket, .rightBracket, .leftBrace, .rightBrace, .comment, .newline, .eof:
                    emit(.simpleKey, token.start, token.start)
                    back()
                    success = false
                    break dots
                case .whitespace:
                    whitespace(token)
                case .dot:
                    emit(.simpleKey, token.start, token.start)
                    emit(.keySep, token.start, token.end)
                case .literalString, .basicString, .mlLiteralString, .mlBasicString, .atom:
                    emit(.simpleKey, token.start, token.end, token.kind.encoding)
                    optionalWhitespace()
                    continue dots
                }
            }
            emit(.simpleKey, dot.end, dot.end)
        }
        return success
    }

    private mutating func expressionKey(_ token: Token) throws {
        emit(.simpleKey, token.start, token.end, token.kind.encoding)
        _ = try dottedKeys()
        optionalWhitespace()
        guard let equals = next(if: .equals) else {
            if let following = first {
                throw failure("key with no value", [.literal("=")], at: following.start)
            }
            return
        }
        try keyValue(equals: equals)
    }

    private mutating func expressionDot(_ dot: Token) throws {
        emit(.simpleKey, dot.start, dot.start)
        back()
        _ = try dottedKeys()
        optionalWhitespace()
        guard let equals = next(if: .equals) else {
            if let following = first {
                throw failure("missing value for key", [.literal("=")], at: following.start)
            }
            return
        }
        try keyValue(equals: equals)
    }

    private mutating func keyValue(equals: Token) throws {
        emit(.keyValSep, equals.start, equals.end)
        optionalWhitespace()
        try value()
        try whitespaceCommentNewline()
    }

    private mutating func value() throws {
        guard let token = next() else {
            throw failure("missing value", [.description("value")], at: previousContent()?.end ?? 0)
        }
        switch token.kind {
        case .comment, .comma, .newline, .eof, .whitespace:
            emit(.scalar, token.start, token.start)
            back()
        case .equals:
            throw failure("extra `=`", [], at: token.start)
        case .leftBrace:
            try inlineTable(open: token)
        case .rightBrace:
            throw failure("missing inline table opening", [.literal("{")], at: token.start)
        case .leftBracket:
            try array(open: token)
        case .rightBracket:
            throw failure("missing array opening", [.literal("[")], at: token.start)
        case .literalString, .basicString, .mlLiteralString, .mlBasicString, .dot, .atom:
            scalar(token)
        }
    }

    /// A value token; bare words, dots and a space followed by another word join into one, so
    /// `3.14` and `1979-05-27 07:32:00` are each one scalar.
    private mutating func scalar(_ token: Token) {
        if let encoding = token.kind.encoding {
            emit(.scalar, token.start, token.end, encoding)
            return
        }
        var end = token.end
        while let following = first {
            switch following.kind {
            case .whitespace:
                if index + 1 < tokens.count, tokens[index + 1].kind == .atom {
                    end = tokens[index + 1].end
                    index += 2
                    continue
                }
            case .dot, .atom:
                end = following.end
                index += 1
                continue
            default:
                break
            }
            break
        }
        emit(.scalar, token.start, end)
    }

    private mutating func array(open: Token) throws {
        try enterNested(open)
        defer { depth -= 1 }
        emit(.arrayOpen, open.start, open.end)
        var needsComma = false
        while let token = next() {
            switch token.kind {
            case .comment: try comment(token)
            case .whitespace: whitespace(token)
            case .newline: try newline(token)
            case .eof:
                let end = previousContent()?.end ?? 0
                throw failure("unclosed array", [.literal("]")], at: end)
            case .comma:
                guard needsComma else {
                    throw failure("extra comma in array", [.description("value")], at: token.start)
                }
                emit(.valueSep, token.start, token.end)
                needsComma = false
            case .equals:
                throw failure("unexpected `=` in array", [.description("value"), .literal("]")], at: token.start)
            case .leftBrace, .rightBrace, .leftBracket, .literalString, .basicString, .mlLiteralString,
                 .mlBasicString, .dot, .atom:
                if needsComma {
                    throw failure("missing comma between array elements", [.literal(",")], at: token.start)
                }
                switch token.kind {
                case .leftBrace: try inlineTable(open: token)
                case .rightBrace:
                    throw failure("missing inline table opening", [.literal("{")], at: token.start)
                case .leftBracket: try array(open: token)
                default: scalar(token)
                }
                needsComma = true
            case .rightBracket:
                emit(.arrayClose, token.start, token.end)
                return
            }
        }
    }

    private enum InlineState {
        case needsKey, needsEquals, needsValue, needsComma

        var expected: [Expect] {
            switch self {
            case .needsKey: [.description("key")]
            case .needsEquals: [.literal("=")]
            case .needsValue: [.description("value")]
            case .needsComma: [.literal(",")]
            }
        }
    }

    private mutating func inlineTable(open: Token) throws {
        try enterNested(open)
        defer { depth -= 1 }
        emit(.inlineTableOpen, open.start, open.end)
        var state = InlineState.needsKey
        while let token = next() {
            switch token.kind {
            case .comment: try comment(token)
            case .whitespace: whitespace(token)
            case .newline: try newline(token)
            case .eof:
                let end = previousContent()?.end ?? 0
                throw failure("unclosed inline table", [.literal("}")], at: end)
            case .comma:
                guard state == .needsComma else {
                    throw failure("extra comma in inline table", state.expected, at: token.start)
                }
                emit(.valueSep, token.start, token.end)
                state = .needsKey
            case .equals:
                switch state {
                case .needsKey:
                    emit(.simpleKey, token.start, token.start)
                    emit(.keyValSep, token.start, token.end)
                    state = .needsValue
                case .needsEquals:
                    emit(.keyValSep, token.start, token.end)
                    state = .needsValue
                case .needsValue, .needsComma:
                    throw failure("extra assignment between key-value pairs", state.expected, at: token.start)
                }
            case .leftBrace, .leftBracket:
                switch state {
                case .needsKey, .needsComma:
                    throw failure("missing key for inline table element", state.expected, at: token.start)
                case .needsEquals:
                    throw failure("missing assignment between key-value pairs", state.expected, at: token.start)
                case .needsValue:
                    if token.kind == .leftBrace { try inlineTable(open: token) } else { try array(open: token) }
                    state = .needsComma
                }
            case .rightBrace:
                switch state {
                case .needsEquals:
                    emit(.keyValSep, token.start, token.start)
                    emit(.scalar, token.start, token.start, .literal)
                case .needsValue:
                    emit(.scalar, token.start, token.start, .literal)
                case .needsKey, .needsComma:
                    break
                }
                emit(.inlineTableClose, token.start, token.end)
                return
            case .rightBracket:
                if state == .needsValue {
                    throw failure("missing array opening", [.literal("[")], at: token.start)
                }
                throw failure("invalid inline table element", state.expected, at: token.start)
            case .literalString, .basicString, .mlLiteralString, .mlBasicString, .dot, .atom:
                switch state {
                case .needsKey:
                    if token.kind == .dot {
                        emit(.simpleKey, token.start, token.start)
                        back()
                    } else {
                        emit(.simpleKey, token.start, token.end, token.kind.encoding)
                    }
                    _ = try dottedKeys()
                    state = .needsEquals
                case .needsEquals:
                    throw failure("missing assignment between key-value pairs", state.expected, at: token.start)
                case .needsValue:
                    scalar(token)
                    state = .needsComma
                case .needsComma:
                    throw failure("missing comma between key-value pairs", state.expected, at: token.start)
                }
            }
        }
    }

    private mutating func whitespaceCommentNewline() throws {
        while let token = next() {
            switch token.kind {
            case .dot, .equals, .comma, .leftBracket, .rightBracket, .leftBrace, .rightBrace,
                 .literalString, .basicString, .mlLiteralString, .mlBasicString, .atom:
                throw failure("unexpected key or value", [.literal("\n"), .literal("#")], at: token.start)
            case .comment:
                try comment(token)
                return
            case .whitespace:
                whitespace(token)
            case .newline:
                try newline(token)
                return
            case .eof:
                return
            }
        }
    }

    private mutating func ignoreToNewline() throws {
        while let token = next() {
            switch token.kind {
            case .comment:
                try comment(token)
                return
            case .whitespace: whitespace(token)
            case .newline:
                try newline(token)
                return
            case .eof: return
            default: continue
            }
        }
    }
}

// MARK: - Values: events to tables

/// Mutable nodes while tables are assembled; frozen into `CrewTOML.Item` at the end.
private final class Node {
    var span: Range<Int>
    var scalar: CrewTOML.Value?
    var table: TableNode?
    var array: ArrayNode?

    init(span: Range<Int>, scalar: CrewTOML.Value) {
        self.span = span
        self.scalar = scalar
    }

    init(span: Range<Int>, table: TableNode) {
        self.span = span
        self.table = table
    }

    init(span: Range<Int>, array: ArrayNode) {
        self.span = span
        self.array = array
    }

    var typeName: String {
        if table != nil { return "table" }
        if array != nil { return "array" }
        return scalar?.typeName ?? "integer"
    }

    func frozen(sections: [Int: Range<Int>]) -> CrewTOML.Item {
        if let table { return CrewTOML.Item(value: .table(table.frozen(sections: sections)), span: span) }
        if let array {
            let items = array.items.map { $0.frozen(sections: sections) }
            return CrewTOML.Item(value: .array(CrewTOML.ArrayValue(items: items, isArrayOfTables: array.ofTables)), span: span)
        }
        return CrewTOML.Item(value: scalar ?? .boolean(false), span: span)
    }
}

private final class TableNode {
    var keys: [CrewTOML.Key] = []
    var values: [String: Node] = [:]
    var implicit = false
    var dotted = false
    var inline = false
    var isRoot = false
    var header: Range<Int>?

    func get(_ name: String) -> Node? { values[name] }

    func key(_ name: String) -> CrewTOML.Key? { keys.first { $0.name == name } }

    func insert(_ key: CrewTOML.Key, _ node: Node) {
        if values[key.name] == nil { keys.append(key) } else { keys = keys.map { $0.name == key.name ? key : $0 } }
        values[key.name] = node
    }

    func remove(_ name: String) -> (CrewTOML.Key, Node)? {
        guard let node = values.removeValue(forKey: name), let index = keys.firstIndex(where: { $0.name == name }) else { return nil }
        return (keys.remove(at: index), node)
    }

    func frozen(sections: [Int: Range<Int>]) -> CrewTOML.Table {
        let kind: CrewTOML.Table.Kind = isRoot ? .root : header != nil ? .header : inline && !dotted ? .inline
            : dotted ? .dotted : .implicit
        // herdr-crew's tables are ordered maps sorted by key; its type checks follow that order.
        let sorted = keys.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
        let entries = sorted.map { CrewTOML.Entry(key: $0, item: values[$0.name]!.frozen(sections: sections)) }
        return CrewTOML.Table(kind: kind, entries: entries, header: header,
                              section: header.flatMap { sections[$0.lowerBound] })
    }
}

private final class ArrayNode {
    var items: [Node] = []
    var ofTables = false
}

/// The second pass, a port of `toml::de::parser`: decodes keys and values and assembles tables,
/// rejecting duplicate keys and tables as herdr-crew does.
private struct Builder {
    let bytes: [UInt8]
    let events: [Event]
    var index = 0

    private struct Header {
        let path: [CrewTOML.Key]
        let key: CrewTOML.Key?
        let span: Range<Int>
        let isArray: Bool
    }

    private var root = TableNode()
    private var current = TableNode()
    private var header: Header?
    private var rootAssigned = false

    init(bytes: [UInt8], events: [Event]) {
        self.bytes = bytes
        self.events = events
    }

    private mutating func next() -> Event? {
        guard index < events.count else { return nil }
        defer { index += 1 }
        return events[index]
    }

    private var first: Event? { index < events.count ? events[index] : nil }

    mutating func document() throws -> CrewTOML.Table {
        var headerStarts: [Int] = []
        loop: while let event = next() {
            switch event.kind {
            case .stdTableOpen, .arrayTableOpen:
                headerStarts.append(event.start)
                try finishTable()
                let header = try tableHeader(open: event)
                try startTable(header)
            case .simpleKey:
                let (path, key) = try readKey(event)
                guard let key, var separator = next() else { break loop }
                if separator.kind == .whitespace {
                    guard let following = next() else { break loop }
                    separator = following
                }
                guard separator.kind == .keyValSep else { break loop }
                if first?.kind == .whitespace { index += 1 }
                let value = try value()
                try captureKeyValue(path: path, key: key, value: value)
            default:
                continue
            }
        }
        try finishTable()
        if !rootAssigned { root = current }
        root.isRoot = true
        var sections: [Int: Range<Int>] = [:]
        for (position, start) in headerStarts.enumerated() {
            sections[start] = start..<(position + 1 < headerStarts.count ? headerStarts[position + 1] : bytes.count)
        }
        let rootNode = Node(span: 0..<0, table: root)
        guard case .table(let table) = rootNode.frozen(sections: sections).value else { return CrewTOML.Table(kind: .root, entries: [], header: nil, section: nil) }
        return table
    }

    private mutating func tableHeader(open: Event) throws -> Header {
        var path: [CrewTOML.Key] = []
        var key: CrewTOML.Key?
        var span = open.start..<open.end
        while let event = next() {
            switch event.kind {
            case .arrayTableClose, .stdTableClose:
                span = span.lowerBound..<event.end
                return Header(path: path, key: key, span: span, isArray: open.kind == .arrayTableOpen)
            case .simpleKey:
                (path, key) = try readKey(event)
            default:
                continue
            }
        }
        return Header(path: path, key: key, span: span, isArray: open.kind == .arrayTableOpen)
    }

    /// A simple or dotted key starting at `event`: the leading keys and the last one.
    private mutating func readKey(_ event: Event) throws -> ([CrewTOML.Key], CrewTOML.Key?) {
        var path: [CrewTOML.Key] = []
        var last: CrewTOML.Key?
        var pending: Event? = event
        func moreKey(_ builder: Builder) -> Bool {
            let first = builder.first?.kind
            let second = builder.index + 1 < builder.events.count ? builder.events[builder.index + 1].kind : nil
            return first == .keySep || (first == .whitespace && second == .keySep)
        }
        func close(_ builder: Builder) throws {
            guard let current = pending else { return }
            pending = nil
            let key = CrewTOML.Key(name: try builder.decodeKey(current), span: current.start..<current.end)
            if let previous = last { path.append(previous) }
            last = key
        }
        if moreKey(self) {
            while let event = next() {
                switch event.kind {
                case .simpleKey:
                    pending = event
                    if !moreKey(self) { break }
                    continue
                case .keySep:
                    try close(self)
                    continue
                default:
                    continue
                }
                break
            }
        }
        try close(self)
        // toml's `key::on_key`: a key whose leading parts reach the recursion limit is refused,
        // with no position. Only the parts before the last one count.
        if path.count >= SyntaxParser.recursionLimit {
            throw CrewTOML.ParseError(message: "recursion limit", offset: nil)
        }
        return (path, last)
    }

    private mutating func value() throws -> Node {
        guard let event = next() else { return Node(span: 0..<0, scalar: .boolean(false)) }
        switch event.kind {
        case .inlineTableOpen: return try inlineTable(open: event)
        case .arrayOpen: return try array(open: event)
        case .scalar: return Node(span: event.start..<event.end, scalar: try decodeScalar(event))
        default: return Node(span: 0..<0, scalar: .integer(CrewTOML.Integer(digits: "0", radix: 10, value: 0)))
        }
    }

    private mutating func array(open: Event) throws -> Node {
        let array = ArrayNode()
        var closeEnd = open.end
        var pending: Node?
        loop: while let event = next() {
            closeEnd = event.end
            switch event.kind {
            case .inlineTableOpen: pending = try inlineTable(open: event)
            case .arrayOpen: pending = try self.array(open: event)
            case .scalar: pending = Node(span: event.start..<event.end, scalar: try decodeScalar(event))
            case .valueSep:
                if let value = pending { array.items.append(value) }
                pending = nil
            case .arrayClose:
                if let value = pending { array.items.append(value) }
                break loop
            case .whitespace, .comment, .newline:
                continue
            default:
                break loop
            }
        }
        return Node(span: open.start..<closeEnd, array: array)
    }

    private mutating func inlineTable(open: Event) throws -> Node {
        let table = TableNode()
        table.inline = true
        var closeEnd = open.end
        var pendingKey: ([CrewTOML.Key], CrewTOML.Key)?
        var pendingValue: Node?
        func finish() throws {
            defer { pendingKey = nil; pendingValue = nil }
            guard let (path, key) = pendingKey, let value = pendingValue else { return }
            let target = try descendInline(table, path)
            if target.dotted == path.isEmpty {
                throw failure("duplicate key", nil, at: key.span.lowerBound)
            }
            if target.get(key.name) != nil {
                throw failure("duplicate key", nil, at: key.span.lowerBound)
            }
            target.insert(key, value)
        }
        loop: while let event = next() {
            closeEnd = event.end
            switch event.kind {
            case .simpleKey:
                let (path, key) = try readKey(event)
                if let key { pendingKey = (path, key) }
            case .keyValSep, .whitespace, .comment, .newline:
                continue
            case .inlineTableOpen: pendingValue = try inlineTable(open: event)
            case .arrayOpen: pendingValue = try array(open: event)
            case .scalar: pendingValue = Node(span: event.start..<event.end, scalar: try decodeScalar(event))
            case .valueSep:
                try finish()
            case .inlineTableClose:
                try finish()
                break loop
            default:
                break loop
            }
        }
        return Node(span: open.start..<closeEnd, table: table)
    }

    private func descendInline(_ start: TableNode, _ path: [CrewTOML.Key]) throws -> TableNode {
        var table = start
        for key in path {
            if let existing = table.get(key.name) {
                guard let child = existing.table else {
                    throw failure("cannot extend value of type \(existing.typeName) with a dotted key", nil, at: key.span.lowerBound)
                }
                if !child.implicit {
                    throw failure("duplicate key", nil, at: key.span.lowerBound)
                }
                table = child
            } else {
                let child = TableNode()
                child.implicit = true
                child.dotted = true
                child.inline = true
                table.insert(key, Node(span: key.span, table: child))
                table = child
            }
        }
        return table
    }

    private func descend(_ start: TableNode, _ path: [CrewTOML.Key], dotted: Bool) throws -> TableNode {
        var table = start
        for key in path {
            guard let existing = table.get(key.name) else {
                let child = TableNode()
                child.implicit = true
                child.dotted = dotted
                table.insert(key, Node(span: key.span, table: child))
                table = child
                continue
            }
            if let array = existing.array {
                guard array.ofTables else {
                    throw failure("cannot extend value of type array with a dotted key", nil, at: key.span.lowerBound)
                }
                guard let last = array.items.last, let child = last.table else {
                    let type = array.items.last?.typeName ?? "array"
                    throw failure("cannot extend value of type \(type) with a dotted key", nil, at: key.span.lowerBound)
                }
                table = child
            } else if let child = existing.table {
                if child.inline {
                    throw failure("cannot extend value of type inline table with a dotted key", nil, at: key.span.lowerBound)
                }
                if dotted && child.implicit { child.dotted = true }
                if dotted && !child.implicit {
                    throw failure("duplicate key", nil, at: key.span.lowerBound)
                }
                table = child
            } else {
                throw failure("cannot extend value of type \(existing.typeName) with a dotted key", nil, at: key.span.lowerBound)
            }
        }
        return table
    }

    private mutating func captureKeyValue(path: [CrewTOML.Key], key: CrewTOML.Key, value: Node) throws {
        let dotted = !path.isEmpty
        let parent = try descend(current, path, dotted: dotted)
        if dotted && !parent.implicit {
            throw failure("duplicate key", nil, at: key.span.lowerBound)
        }
        if parent.get(key.name) != nil {
            throw failure("duplicate key", nil, at: key.span.lowerBound)
        }
        parent.insert(key, value)
    }

    private mutating func finishTable() throws {
        let previous = current
        current = TableNode()
        guard let header else {
            if !rootAssigned {
                root = previous
                rootAssigned = true
            }
            return
        }
        self.header = nil
        guard let key = header.key else { return }
        previous.header = header.span
        let node = Node(span: header.span, table: previous)
        let parent = try descend(root, header.path, dotted: false)
        if header.isArray {
            if let existing = parent.get(key.name) {
                guard let array = existing.array, array.ofTables else {
                    throw failure("duplicate key", nil, at: key.span.lowerBound)
                }
                array.items.append(node)
            } else {
                let array = ArrayNode()
                array.ofTables = true
                array.items.append(node)
                parent.insert(key, Node(span: header.span, array: array))
            }
        } else {
            parent.insert(key, node)
        }
    }

    private mutating func startTable(_ header: Header) throws {
        if !header.isArray, let key = header.key {
            let parent = try descend(root, header.path, dotted: false)
            if let (_, old) = parent.remove(key.name) {
                if let table = old.table, table.implicit, !table.dotted {
                    current = table
                } else {
                    throw failure("duplicate key", nil, at: key.span.lowerBound)
                }
            }
        }
        current.implicit = false
        current.dotted = false
        self.header = header
    }

    // MARK: Decoding

    private func decodeKey(_ event: Event) throws -> String {
        let raw = Array(bytes[event.start..<event.end])
        let decoder = Decoder(raw: raw, base: event.start)
        switch event.encoding {
        case .literal: return try decoder.literalString()
        case .basic: return try decoder.basicString()
        case .mlLiteral:
            throw failure("keys cannot be multi-line literal strings",
                          [.description("basic string"), .description("literal string")], at: event.start)
        case .mlBasic:
            throw failure("keys cannot be multi-line basic strings",
                          [.description("basic string"), .description("literal string")], at: event.start)
        case nil: return try decoder.unquotedKey()
        }
    }

    private func decodeScalar(_ event: Event) throws -> CrewTOML.Value {
        let raw = Array(bytes[event.start..<event.end])
        let decoder = Decoder(raw: raw, base: event.start)
        switch event.encoding {
        case .literal: return .string(try decoder.literalString())
        case .basic: return .string(try decoder.basicString())
        case .mlLiteral: return .string(try decoder.mlLiteralString())
        case .mlBasic: return .string(try decoder.mlBasicString())
        case nil: return try decoder.unquotedScalar()
        }
    }
}

/// Decodes one key or value token, a port of `toml_parser::decoder`. Offsets in errors are
/// absolute: `base` is where `raw` starts in the document.
private struct Decoder {
    let raw: [UInt8]
    let base: Int

    private func fail(_ description: String, _ expected: [Expect]?, _ offset: Int) -> CrewTOML.ParseError {
        failure(description, expected, at: base + offset)
    }

    private func text(_ range: Range<Int>) -> String { String(decoding: raw[range], as: UTF8.self) }

    private static func isLiteralChar(_ byte: UInt8) -> Bool {
        byte == .tab || (byte >= 0x20 && byte <= 0x26) || (byte >= 0x28 && byte <= 0x7E) || byte >= 0x80
    }

    private static func isBasicUnescaped(_ byte: UInt8) -> Bool {
        byte.isWhitespace || byte == 0x21 || (byte >= 0x23 && byte <= 0x5B) || (byte >= 0x5D && byte <= 0x7E) || byte >= 0x80
    }

    func literalString() throws -> String {
        let invalid = "invalid literal string"
        guard raw.first == .apostrophe else { throw fail(invalid, [.literal("'")], 0) }
        guard raw.count >= 2, raw.last == .apostrophe else { throw fail(invalid, [.literal("'")], raw.count) }
        for position in 1..<(raw.count - 1) where !Self.isLiteralChar(raw[position]) {
            throw fail(invalid, [.description("non-single-quote visible characters")], position)
        }
        return text(1..<(raw.count - 1))
    }

    private func afterOpeningNewline(_ start: Int) -> Int {
        if start < raw.count, raw[start] == .newline { return start + 1 }
        if start + 1 < raw.count, raw[start] == .carriageReturn, raw[start + 1] == .newline { return start + 2 }
        return start
    }

    func mlLiteralString() throws -> String {
        let invalid = "invalid multi-line literal string"
        guard starts(raw, at: 0, with: tripleApostrophe) else { throw fail(invalid, [.literal("'")], 0) }
        let start = afterOpeningNewline(3)
        guard raw.count - start >= 3, raw.suffix(3).elementsEqual(tripleApostrophe) else {
            throw fail(invalid, [.literal("'")], raw.count)
        }
        let end = raw.count - 3
        for position in start..<end {
            let byte = raw[position]
            if byte == .apostrophe || byte == .newline { continue }
            if byte == .carriageReturn {
                if position + 1 >= end || raw[position + 1] != .newline {
                    throw fail("carriage return must be followed by newline", [.literal("\n")], position + 1)
                }
            } else if !Self.isLiteralChar(byte) {
                throw fail(invalid, [.description("non-single-quote characters")], position)
            }
        }
        return text(start..<end)
    }

    func basicString() throws -> String {
        let invalid = "invalid basic string"
        guard raw.first == .quote else { throw fail(invalid, [.literal("\"")], 0) }
        guard raw.count >= 2, raw.last == .quote else { throw fail(invalid, [.literal("\"")], raw.count) }
        var output = [UInt8]()
        var position = 1
        let end = raw.count - 1
        while position < end {
            let byte = raw[position]
            if Self.isBasicUnescaped(byte) {
                output.append(byte)
                position += 1
            } else if byte == .backslash {
                position += 1
                try escape(&position, end: end, into: &output)
            } else {
                throw fail(invalid, [.description("non-double-quote visible characters"), .literal("\\")], position)
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    func mlBasicString() throws -> String {
        let invalid = "invalid multi-line basic string"
        guard starts(raw, at: 0, with: tripleQuote) else { throw fail(invalid, [.literal("\"")], 0) }
        let start = afterOpeningNewline(3)
        guard raw.count - start >= 3, raw.suffix(3).elementsEqual(tripleQuote) else {
            throw fail(invalid, [.literal("\"")], raw.count)
        }
        let end = raw.count - 3
        var output = [UInt8]()
        var position = start
        while position < end {
            let byte = raw[position]
            if Self.isBasicUnescaped(byte) || byte == .quote || byte == .newline {
                output.append(byte)
                position += 1
            } else if byte == .backslash {
                position += 1
                if position < end, raw[position].isWhitespace || raw[position] == .carriageReturn || raw[position] == .newline {
                    try escapedNewline(&position, end: end)
                } else {
                    try escape(&position, end: end, into: &output)
                }
            } else if byte == .carriageReturn {
                guard position + 1 < end, raw[position + 1] == .newline else {
                    throw fail("carriage return must be followed by newline", [.literal("\n")], position + 1)
                }
                output.append(contentsOf: [.carriageReturn, .newline])
                position += 2
            } else {
                throw fail(invalid, [.literal("\\"), .description("characters")], position)
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    /// A line-ending backslash: drops the newline and every blank or newline after it.
    private func escapedNewline(_ position: inout Int, end: Int) throws {
        while position < end, raw[position].isWhitespace { position += 1 }
        if position < end, raw[position] == .newline {
            position += 1
        } else if position < end, raw[position] == .carriageReturn {
            position += 1
            guard position < end, raw[position] == .newline else {
                throw fail("carriage return must be followed by newline", [.literal("\n")], position)
            }
            position += 1
        } else {
            throw fail("invalid multi-line basic string", [.literal("\n")], position)
        }
        while true {
            let before = position
            while position < end, raw[position].isWhitespace || raw[position] == .newline { position += 1 }
            if position < end, raw[position] == .carriageReturn {
                guard position + 1 < end, raw[position + 1] == .newline else {
                    throw fail("carriage return must be followed by newline", [.literal("\n")], position + 1)
                }
                position += 2
            }
            if position == before { break }
        }
    }

    private static let escapes: [Expect] = ["b", "e", "f", "n", "r", "\\", "\"", "x", "u", "U"].map { .literal($0) }

    private func escape(_ position: inout Int, end: Int, into output: inout [UInt8]) throws {
        guard position < end else { throw fail("missing escaped value", Self.escapes, position) }
        let byte = raw[position]
        let simple: [UInt8: UInt8] = [UInt8(ascii: "b"): 0x08, UInt8(ascii: "e"): 0x1B, UInt8(ascii: "f"): 0x0C,
                                      UInt8(ascii: "n"): 0x0A, UInt8(ascii: "r"): 0x0D, UInt8(ascii: "t"): 0x09,
                                      .backslash: .backslash, .quote: .quote]
        if let value = simple[byte] {
            output.append(value)
            position += 1
            return
        }
        let digits: Int
        switch byte {
        case UInt8(ascii: "x"): digits = 2
        case UInt8(ascii: "u"): digits = 4
        case UInt8(ascii: "U"): digits = 8
        default: throw fail("missing escaped value", Self.escapes, position)
        }
        position += 1
        let start = position
        while position < end, position - start < digits, raw[position].isHexDigit { position += 1 }
        guard position - start == digits else {
            throw fail("too few unicode value digits", [.description("unicode hexadecimal value")], position)
        }
        guard let value = UInt32(text(start..<position), radix: 16), let scalar = Unicode.Scalar(value) else {
            throw fail("invalid value", [.description("unicode hexadecimal value")], start)
        }
        output.append(contentsOf: Array(String(Character(scalar)).utf8))
    }

    func unquotedKey() throws -> String {
        let expected: [Expect] = [.description("letters"), .description("numbers"), .literal("-"), .literal("_")]
        if raw.isEmpty { throw fail("unquoted keys cannot be empty", expected, 0) }
        for (position, byte) in raw.enumerated() {
            let valid = (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte.isDigit
                || byte == UInt8(ascii: "-") || byte == .underscore
            if !valid { throw fail("invalid unquoted key", expected, position) }
        }
        return text(0..<raw.count)
    }

    // MARK: Unquoted scalars

    private enum Kind {
        case float, integer(Int), datetime, boolean(Bool)

        var invalid: String {
            switch self {
            case .float: "invalid float"
            case .integer(16): "invalid hexadecimal number"
            case .integer(8): "invalid octal number"
            case .integer(2): "invalid binary number"
            case .integer: "invalid integer number"
            case .datetime: "invalid date-time"
            case .boolean: "invalid boolean"
            }
        }
    }

    func unquotedScalar() throws -> CrewTOML.Value {
        guard let first = raw.first else { return try invalidScalar() }
        if !first.isDigit && raw.contains(.space) { return try invalidScalar() }
        switch first {
        case UInt8(ascii: "+"), UInt8(ascii: "-"): return try signPrefix()
        case .underscore: return try datetimeFloatOrInteger(from: 0)
        case UInt8(ascii: "0"): return try zeroPrefix(from: 0, signed: false)
        case UInt8(ascii: "1")...UInt8(ascii: "9"): return try datetimeFloatOrInteger(from: 0)
        case UInt8(ascii: "."):
            try ensureFloat(from: 0)
            return try number(from: 0, kind: .float)
        case UInt8(ascii: "t"), UInt8(ascii: "T"): return try symbol("true", .boolean(true))
        case UInt8(ascii: "f"), UInt8(ascii: "F"): return try symbol("false", .boolean(false))
        case UInt8(ascii: "i"), UInt8(ascii: "I"): return try symbol("inf", .float)
        case UInt8(ascii: "n"), UInt8(ascii: "N"): return try symbol("nan", .float)
        default: return try invalidScalar()
        }
    }

    private func symbol(_ symbol: String, _ kind: Kind) throws -> CrewTOML.Value {
        if text(0..<raw.count) != symbol {
            if raw.contains(.space) { return try invalidScalar() }
            throw fail(kind.invalid, [.literal(symbol)], 0)
        }
        if case .boolean(let value) = kind { return .boolean(value) }
        return .float(CrewTOML.Float(text: symbol, value: symbol == "inf" ? .infinity : .nan))
    }

    private func invalidScalar() throws -> CrewTOML.Value {
        let source = text(0..<raw.count)
        if source.hasSuffix("'''") { throw fail("missing opening quote", [.literal("'''")], 0) }
        if source.hasSuffix("\"\"\"") { throw fail("missing opening quote", [.literal("\"\"\"")], 0) }
        if source.hasSuffix("'") { throw fail("missing opening quote", [.literal("'")], 0) }
        if source.hasSuffix("\"") { throw fail("missing opening quote", [.literal("\"")], 0) }
        throw fail("string values must be quoted", [.description("literal string")], 0)
    }

    private func signPrefix() throws -> CrewTOML.Value {
        let start = 1
        while true {
            guard start < raw.count else { return try invalidScalar() }
            guard raw[start] == UInt8(ascii: "+") || raw[start] == UInt8(ascii: "-") else { break }
            throw fail("redundant numeric sign", [], start)
        }
        switch raw[start] {
        case .underscore: return try datetimeFloatOrInteger(from: start)
        case UInt8(ascii: "0"): return try zeroPrefix(from: start, signed: true)
        case UInt8(ascii: "1")...UInt8(ascii: "9"): return try datetimeFloatOrInteger(from: start)
        case UInt8(ascii: "."):
            try ensureFloat(from: 0)
            return try number(from: 0, kind: .float)
        case UInt8(ascii: "i"), UInt8(ascii: "I"), UInt8(ascii: "n"), UInt8(ascii: "N"):
            let symbol = raw[start] | 0x20 == UInt8(ascii: "i") ? "inf" : "nan"
            if text(start..<raw.count) != symbol {
                throw fail("invalid float", [.literal(symbol)], start)
            }
            let negative = raw[0] == UInt8(ascii: "-")
            let value: Double = symbol == "inf" ? (negative ? -.infinity : .infinity) : (negative ? -.nan : .nan)
            return .float(CrewTOML.Float(text: text(0..<raw.count), value: value))
        default:
            return try invalidScalar()
        }
    }

    private func zeroPrefix(from start: Int, signed: Bool) throws -> CrewTOML.Value {
        if raw.count - start == 1 { return try number(from: 0, kind: .integer(10)) }
        let radixByte = raw[start + 1]
        let radix: Int
        switch radixByte {
        case UInt8(ascii: "x"), UInt8(ascii: "X"): radix = 16
        case UInt8(ascii: "o"), UInt8(ascii: "O"): radix = 8
        case UInt8(ascii: "b"), UInt8(ascii: "B"): radix = 2
        case UInt8(ascii: "d"), UInt8(ascii: "D"): radix = 10
        default: return try datetimeFloatOrInteger(from: start)
        }
        if raw[start...].contains(.space) { return try invalidScalar() }
        if signed { throw fail("integers with a radix cannot be signed", [], 0) }
        if radix == 10 { throw fail("redundant integer number prefix", [], 0) }
        if radixByte < 0x61 {
            let prefix = radix == 16 ? "0x" : radix == 8 ? "0o" : "0b"
            throw fail("radix must be lowercase", [.literal(prefix)], start)
        }
        let digitsStart = start + 2
        if digitsStart < raw.count, raw[digitsStart] == UInt8(ascii: "+") || raw[digitsStart] == UInt8(ascii: "-") {
            let sign = raw.firstIndex { $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: "-") } ?? digitsStart
            throw fail("unexpected sign", [], sign)
        }
        for position in digitsStart..<raw.count {
            let byte = raw[position]
            let valid = switch radix {
            case 16: byte.isHexDigit
            case 8: byte >= 0x30 && byte <= 0x37
            default: byte == 0x30 || byte == 0x31
            }
            if !valid && byte != .underscore { throw fail(Kind.integer(radix).invalid, nil, position) }
        }
        return try number(from: digitsStart, kind: .integer(radix))
    }

    private func datetimeFloatOrInteger(from start: Int) throws -> CrewTOML.Value {
        guard let digitEnd = raw[start...].firstIndex(where: { !$0.isDigit }) else {
            if raw[start] == UInt8(ascii: "0") { throw fail("unexpected leading zero", [], start) }
            return try number(from: 0, kind: .integer(10))
        }
        let rest = raw[digitEnd...]
        if rest.first == UInt8(ascii: "-") || rest.first == UInt8(ascii: ":") {
            let source = text(0..<raw.count)
            if let problem = Self.datetimeProblem(source) { throw fail(problem, nil, 0) }
            return .datetime(source)
        }
        if rest.contains(.space) { return try invalidScalar() }
        if rest.contains(UInt8(ascii: ".")) || rest.contains(UInt8(ascii: "e")) || rest.contains(UInt8(ascii: "E")) {
            try ensureFloat(from: start)
            return try number(from: 0, kind: .float)
        }
        if rest.first == .underscore {
            if raw[start] == UInt8(ascii: "0") { throw fail("unexpected leading zero", [], start) }
            return try number(from: 0, kind: .integer(10))
        }
        return try invalidScalar()
    }

    private func ensureFloat(from start: Int) throws {
        var position = start
        try ensureDecimal(&position, zeroPrefix: false, "invalid mantissa")
        if position < raw.count, raw[position] == UInt8(ascii: ".") {
            position += 1
            try ensureDecimal(&position, zeroPrefix: true, "invalid fraction")
        }
        if position < raw.count, raw[position] | 0x20 == UInt8(ascii: "e") {
            position += 1
            if position < raw.count, raw[position] == UInt8(ascii: "+") || raw[position] == UInt8(ascii: "-") { position += 1 }
            try ensureDecimal(&position, zeroPrefix: true, "invalid exponent")
        }
        if position < raw.count { throw fail("invalid float", [], position) }
    }

    private func ensureDecimal(_ position: inout Int, zeroPrefix: Bool, _ description: String) throws {
        let start = position
        var digits = 0
        while position < raw.count, raw[position].isDigit || raw[position] == .underscore {
            if raw[position].isDigit { digits += 1 }
            position += 1
        }
        if digits == 0 { throw fail(description, [.description("digits")], start) }
        if digits > 1, raw[start] == UInt8(ascii: "0"), !zeroPrefix { throw fail("unexpected leading zero", [], start) }
    }

    /// The digits from `start` without `_`, which may only go between digits.
    private func number(from start: Int, kind: Kind) throws -> CrewTOML.Value {
        var digits = [UInt8]()
        for position in start..<raw.count {
            let byte = raw[position]
            guard byte == .underscore else {
                digits.append(byte)
                continue
            }
            func isDigit(_ byte: UInt8) -> Bool {
                if case .float = kind { return byte.isDigit }
                return byte.isHexDigit
            }
            let before = position > start && isDigit(raw[position - 1])
            let after = position + 1 < raw.count && isDigit(raw[position + 1])
            if !before || !after { throw fail("`_` may only go between digits", [], position) }
        }
        let text = String(decoding: digits, as: UTF8.self)
        switch kind {
        case .integer(let radix):
            return .integer(CrewTOML.Integer(digits: text, radix: radix, value: Int64(text, radix: radix)))
        default:
            return .float(CrewTOML.Float(text: text, value: Double(text) ?? .nan))
        }
    }

    /// Why a date or time does not follow TOML 1.1, if it does not, in `toml_datetime`'s words
    /// for out-of-range fields and in general ones for a malformed shape.
    static func datetimeProblem(_ source: String) -> String? {
        let date = #"(\d{4})-(\d{2})-(\d{2})"#
        let time = #"(\d{2}):(\d{2})(:(\d{2})(\.\d+)?)?"#
        let offset = #"([zZ]|[+-]\d{2}:\d{2})"#
        let forms = ["^\(date)$", "^\(date)[Tt ]\(time)\(offset)?$", "^\(time)$"]
        guard let form = forms.firstIndex(where: { source.range(of: $0, options: .regularExpression) != nil }) else {
            if source.range(of: "^\(date)[^Tt ]", options: .regularExpression) != nil {
                return "invalid date-time, expected `T` between date and time"
            }
            return "invalid datetime"
        }
        let numbers = source.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
        var fields = numbers[...]
        if form < 2 {
            let (year, month, day) = (fields[fields.startIndex], fields[fields.startIndex + 1], fields[fields.startIndex + 2])
            fields = fields.dropFirst(3)
            guard (1...12).contains(month) else { return "invalid date, expected month between 01 and 12" }
            let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
            let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
            guard (1...days).contains(day) else { return "invalid date, expected day between 01 and \(days)" }
        }
        if form > 0, let hour = fields.first {
            let minute = fields.dropFirst().first ?? 0
            let second = fields.dropFirst(2).first ?? 0
            if hour > 23 { return "invalid time, expected hour between 00 and 23" }
            if minute > 59 { return "invalid time, expected minute between 00 and 59" }
            if source.filter({ $0 == ":" }).count >= 2 && second > 60 { return "invalid time, expected second between 00 and 60" }
        }
        return nil
    }
}
