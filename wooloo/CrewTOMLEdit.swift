import Foundation

/// Sets, adds and removes keys of a TOML document by replacing the byte ranges `CrewTOML` kept, as
/// `CrewManifestEditor` does for roles: comments, layout and everything that is not edited stay
/// byte for byte. It is the writer of both `.herdr/crew.toml`'s fields and `.herdr/wooloo-crew.toml`.
///
/// Every change is computed against the document as it was parsed, so the spans stay valid; the
/// caller reads the result back to confirm it says what was meant.
struct CrewTOMLEdit {
    private struct Edit {
        let span: Range<Int>
        let text: String
        let order: Int
    }

    let bytes: [UInt8]
    let newline: String
    private var edits: [Edit] = []

    init(_ text: String) {
        let source = Array(text.utf8)
        let first = source.firstIndex(of: UInt8(ascii: "\n"))
        newline = first.map { $0 > 0 && source[$0 - 1] == UInt8(ascii: "\r") } == true ? "\r\n" : "\n"
        bytes = source
    }

    private static func refused(_ why: String) -> CrewSaveError {
        .refused("wooloo can’t make this change without altering other parts of the file: \(why). Edit the file by hand.")
    }

    // MARK: Text

    private var byteOrderMark: Int { bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0 }

    func lineStart(_ offset: Int) -> Int {
        var index = offset
        while index > byteOrderMark, bytes[index - 1] != UInt8(ascii: "\n") { index -= 1 }
        return index
    }

    /// Past the newline that ends the line of the byte before `offset`.
    func lineEnd(_ offset: Int) -> Int {
        if offset > 0, bytes[offset - 1] == UInt8(ascii: "\n") { return offset }
        guard let newline = bytes[offset...].firstIndex(of: UInt8(ascii: "\n")) else { return bytes.count }
        return newline + 1
    }

    private func isBlank(_ range: Range<Int>) -> Bool {
        bytes[range].allSatisfy { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") || $0 == UInt8(ascii: "\r") || $0 == UInt8(ascii: "\n") }
    }

    private func hasComment(_ range: Range<Int>) -> Bool { bytes[range].contains(UInt8(ascii: "#")) }

    /// A key as TOML writes it: bare when it can be, quoted otherwise.
    static func key(_ name: String) -> String {
        let bare = !name.isEmpty && name.utf8.allSatisfy {
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F || $0 == 0x2D
        }
        return bare ? name : CrewManifestEditor.encode(name, singleLine: true)
    }

    /// A string as TOML writes it: in a line of its own, or inside a table or an array.
    func string(_ value: String, singleLine: Bool) -> String {
        CrewManifestEditor.encode(value, newline: newline, singleLine: singleLine)
    }

    /// A list of strings on one line.
    static func list(_ values: [String]) -> String {
        "[" + values.map { CrewManifestEditor.encode($0, singleLine: true) }.joined(separator: ", ") + "]"
    }

    // MARK: Edits

    mutating func replace(_ span: Range<Int>, with text: String) {
        edits.append(Edit(span: span, text: text, order: edits.count))
    }

    mutating func insert(_ text: String, at offset: Int) { replace(offset..<offset, with: text) }

    /// The document with every edit applied. Two edits that touch the same bytes are refused.
    func result() throws -> String {
        var out: [UInt8] = []
        var from = 0
        // An insertion where a removal starts goes before it.
        func key(_ edit: Edit) -> [Int] { [edit.span.lowerBound, edit.span.isEmpty ? 0 : 1, edit.order] }
        for edit in edits.sorted(by: { $0.span.lowerBound != $1.span.lowerBound ? $0.span.lowerBound < $1.span.lowerBound : key($0).lexicographicallyPrecedes(key($1)) }) {
            guard edit.span.lowerBound >= from else { throw Self.refused("two changes overlap") }
            out += bytes[from..<edit.span.lowerBound]
            out += Array(edit.text.utf8)
            from = edit.span.upperBound
        }
        out += bytes[from...]
        return String(decoding: out, as: UTF8.self)
    }

    /// A newline first when the text at `offset` would otherwise continue a line.
    private func lead(at offset: Int) -> String {
        offset > 0 && offset <= bytes.count && bytes[offset - 1] != UInt8(ascii: "\n") ? newline : ""
    }

    // MARK: Tables

    /// One table to edit: what the parser made of it, and where it is written.
    struct Target {
        let table: CrewTOML.Table
        /// The `{ … }` of an inline table; unused for the others.
        let span: Range<Int>

        init(_ item: CrewTOML.Item) throws {
            guard let table = item.table else { throw CrewTOMLEdit.refused("a value is not a table") }
            self.table = table
            span = item.span
        }

        init(document: CrewTOML.Table) {
            table = document
            span = 0..<0
        }
    }

    /// Where the lines a header table owns end: past its last value, before its subtables.
    private func valueEnd(_ table: CrewTOML.Table) -> Int {
        let end = CrewManifestEditor.valueEnd(table)
        return table.kind == .root ? end : max(table.header?.upperBound ?? 0, end)
    }

    /// Past the last line of the table's own values (and its header).
    func bodyEnd(_ target: Target) -> Int {
        let end = valueEnd(target.table)
        return target.table.kind == .root && end == 0 ? byteOrderMark : lineEnd(end)
    }

    /// Sets each key of `changes` to the TOML source given, and removes those given nil. A key
    /// that is not there yet is added after the table's last value, in the order given. A change
    /// to a table that is only implied, or built from dotted keys, is refused rather than guessed.
    mutating func apply(_ changes: [(key: String, value: String?)], to target: Target) throws {
        let table = target.table
        var added: [(String, String)] = []
        for (name, value) in changes {
            guard let entry = table.entry(name) else {
                if let value { added.append((name, value)) }
                continue
            }
            if let value {
                if case .table = entry.item.value { throw Self.refused("\(name) is a table") }
                replace(entry.item.span, with: value)
            } else {
                try remove(entry, from: target)
            }
        }
        guard !added.isEmpty else { return }
        switch table.kind {
        case .root, .header:
            let offset = bodyEnd(target)
            insert(lead(at: offset) + added.map { "\(Self.key($0.0)) = \($0.1)" + newline }.joined(), at: offset)
        case .inline:
            let entries = added.map { "\(Self.key($0.0)) = \($0.1)" }.joined(separator: ", ")
            if let last = table.entries.max(by: { $0.item.span.upperBound < $1.item.span.upperBound }) {
                insert(", " + entries, at: last.item.span.upperBound)
            } else {
                // `{}`, or `{ }`: its inside becomes the entries.
                replace((target.span.lowerBound + 1)..<(target.span.upperBound - 1), with: " \(entries) ")
            }
        case .implicit, .dotted:
            throw Self.refused("the table is written with dotted keys")
        }
    }

    /// Removes the entry `name` of a table, whatever it holds but a table with a header of its own
    /// (see `removeTable`).
    mutating func remove(_ name: String, from target: Target) throws {
        if let entry = target.table.entry(name) { try remove(entry, from: target) }
    }

    private mutating func remove(_ entry: CrewTOML.Entry, from target: Target) throws {
        if case .table(let child) = entry.item.value, child.header != nil { throw Self.refused("\(entry.key.name) is a table") }
        if case .array(let array) = entry.item.value, array.isArrayOfTables { throw Self.refused("\(entry.key.name) is a table") }
        switch target.table.kind {
        case .root, .header:
            let start = lineStart(entry.key.span.lowerBound)
            let end = lineEnd(entry.item.span.upperBound)
            guard isBlank(start..<entry.key.span.lowerBound) else { throw Self.refused("\(entry.key.name) shares its line") }
            let rest = bytes[entry.item.span.upperBound..<end].drop { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
            guard rest.isEmpty || rest.first == UInt8(ascii: "#") || rest.first == UInt8(ascii: "\r") || rest.first == UInt8(ascii: "\n") else {
                throw Self.refused("\(entry.key.name) shares its line")
            }
            replace(start..<end, with: "")
        case .inline:
            // `entries` are in key order; the commas follow the source's.
            let entries = target.table.entries.sorted { $0.key.span.lowerBound < $1.key.span.lowerBound }
            guard let index = entries.firstIndex(where: { $0.key.span == entry.key.span }) else { return }
            if hasComment(target.span) { throw Self.refused("an inline table has a comment") }
            if index + 1 < entries.count {
                replace(entry.key.span.lowerBound..<entries[index + 1].key.span.lowerBound, with: "")
            } else if index > 0 {
                replace(entries[index - 1].item.span.upperBound..<entry.item.span.upperBound, with: "")
            } else {
                replace((target.span.lowerBound + 1)..<(target.span.upperBound - 1), with: "")
            }
        case .implicit, .dotted:
            throw Self.refused("the table is written with dotted keys")
        }
    }

    /// The comment lines directly above `offset`'s line, without a blank line between: where they begin,
    /// or the line's own start when there are none.
    func commentStart(above offset: Int) -> Int {
        var start = lineStart(offset)
        while start > byteOrderMark {
            let before = lineStart(start - 1)
            let first = bytes[before..<start].first { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }
            guard first == UInt8(ascii: "#") else { break }
            start = before
        }
        return start
    }

    /// Whether the whole of a header table can go: nothing but its own values, none of them
    /// commented, no comment right above it, and no subtable with a header of its own.
    func isRemovable(_ target: Target) -> Bool {
        let table = target.table
        guard table.kind == .header, let header = table.header else { return false }
        for entry in table.entries {
            if case .table(let child) = entry.item.value, child.header != nil { return false }
            if case .array(let array) = entry.item.value, array.isArrayOfTables { return false }
        }
        return !hasComment(lineStart(header.lowerBound)..<bodyEnd(target))
            && commentStart(above: header.lowerBound) == lineStart(header.lowerBound)
    }

    /// Removes a header table, the comments right above it when `withComments`, and the blank line
    /// that set it apart from what is above.
    mutating func removeTable(_ target: Target, withComments: Bool = false) {
        guard let header = target.table.header else { return }
        var start = withComments ? commentStart(above: header.lowerBound) : lineStart(header.lowerBound)
        let end = bodyEnd(target)
        if start > byteOrderMark {
            let before = lineStart(start - 1)
            if before < start, isBlank(before..<start) { start = before }
        }
        replace(start..<end, with: "")
    }

    /// The text of a new table: its header and `entries`, one per line.
    func table(_ header: String, _ entries: [(String, String)]) -> String {
        header + newline + entries.map { "\(Self.key($0.0)) = \($0.1)" + newline }.joined()
    }

    /// Adds new tables at the end of the document, each set apart from what is above by a blank line.
    mutating func append(_ blocks: [String]) {
        guard !blocks.isEmpty else { return }
        // What the document ends with once the lines already added there are in.
        var tail = bytes
        for edit in edits.sorted(by: { $0.order < $1.order }) where edit.span == bytes.count..<bytes.count {
            tail += Array(edit.text.utf8)
        }
        var text = tail.isEmpty || tail.last == UInt8(ascii: "\n") ? "" : newline
        if !tail.isEmpty, !Self.endsWithBlankLine(tail) { text += newline }
        text += blocks.joined(separator: newline)
        insert(text, at: bytes.count)
    }

    /// Adds a new table before the first line of the document that is `offset`'s or above it: right
    /// before the comment lines that sit directly above it, so a comment stays with its table.
    mutating func insert(table text: String, above offset: Int) {
        insert(text + newline, at: commentStart(above: offset))
    }

    private static func endsWithBlankLine(_ tail: [UInt8]) -> Bool {
        guard tail.last == UInt8(ascii: "\n") else { return false }
        var start = tail.count - 1
        while start > 0, tail[start - 1] != UInt8(ascii: "\n") { start -= 1 }
        return tail[start..<(tail.count - 1)].allSatisfy { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") || $0 == UInt8(ascii: "\r") }
    }
}
