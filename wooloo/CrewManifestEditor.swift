import Foundation

/// Writes the role editor's draft into `.herdr/crew.toml` as herdr-crew's `wooloo_edit.rs` does,
/// but by replacing the byte ranges `CrewTOML` kept: comments, layout and everything the draft
/// does not edit stay byte for byte. Changed strings are written as `toml_edit` writes them.
enum CrewManifestEditor {
    struct Rendering: Equatable, Sendable {
        let text: String
        let manifest: CrewManifest
        /// The manifest the draft was rendered over; nil for a new one.
        let previous: CrewManifest?
    }

    /// The first message of a new crew, and the tab of its board.
    static let defaultStartMessage = "Confirm your role in one line and wait for an explicit task before changing files."
    static let defaultBoardTab = "crew-status"

    /// The manifest that saving `draft` over `text` writes; `text` is nil when there is none yet.
    /// `root` is the project's main checkout. The result is validated, but nothing is read from
    /// or written to disk: see `CrewManifestStore`.
    static func render(_ draft: CrewDraft, over text: String?, root: String) throws -> Rendering {
        let writer = draft.roles.first { $0.id == draft.writer }?.name ?? ""
        let old = try text.map { try manifest($0, root: root) }
        if let reason = old?.readOnlyReason { throw CrewSaveError.refused(reason) }
        let originals = try originalIndices(draft.roles, in: old)
        let updated: String
        if let text, let old {
            updated = rewrite(text, old, draft.roles, originals, writer: writer)
        } else {
            updated = newManifest(root: root, draft.roles, writer: writer)
        }
        let new = try manifest(updated, root: root)
        try verify(new, from: old, draft.roles, originals, writer: writer)
        guard draft.editsFields else { return Rendering(text: updated, manifest: new, previous: old) }
        // The fields are written over the roles as just saved, whose order is the draft's.
        let withFields = try CrewManifestFields.apply(draft, to: updated, manifest: new)
        let final = try manifest(withFields, root: root)
        try verifyFields(final, from: new, draft)
        return Rendering(text: withFields, manifest: final, previous: old)
    }

    /// A string value as `toml_writer` writes it by default. With `singleLine`, as inside an
    /// inline table, a newline is escaped instead of opening a multi-line string.
    static func encode(_ value: String, newline: String = "\n", singleLine: Bool = false) -> String {
        var singles = 0, doubles = 0, maxSingles = 0, maxDoubles = 0
        var needsCodes = false, backslash = false, multiline = false
        for byte in value.utf8 {
            singles = byte == UInt8(ascii: "'") ? singles + 1 : 0
            doubles = byte == UInt8(ascii: "\"") ? doubles + 1 : 0
            maxSingles = max(maxSingles, singles)
            maxDoubles = max(maxDoubles, doubles)
            switch byte {
            case UInt8(ascii: "\\"): backslash = true
            case UInt8(ascii: "\t"): break
            case UInt8(ascii: "\n"): multiline = true
            case 0...0x1F, 0x7F: needsCodes = true
            default: break
            }
        }
        func basic(_ quotes: Int) -> String {
            let delimiter = String(repeating: "\"", count: quotes)
            var out = delimiter + (quotes == 3 && multiline ? newline : "")
            var run = 0
            for scalar in value.unicodeScalars {
                if scalar == "\"" {
                    run += 1
                    if run > (quotes == 3 ? 2 : 0) {
                        out += "\\\""
                        run = 0
                    } else {
                        out += "\""
                    }
                    continue
                }
                run = 0
                switch scalar {
                case "\u{8}": out += "\\b"
                case "\t": out += "\\t"
                case "\n": out += quotes == 3 ? "\n" : "\\n"
                case "\u{C}": out += "\\f"
                case "\r": out += "\\r"
                case "\\": out += "\\\\"
                default:
                    if scalar.value <= 0x1F || scalar.value == 0x7F {
                        let hex = String(scalar.value, radix: 16, uppercase: true)
                        out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                    } else {
                        out.unicodeScalars.append(scalar)
                    }
                }
            }
            return out + delimiter
        }
        func literal(_ quotes: Int) -> String {
            let delimiter = String(repeating: "'", count: quotes)
            return delimiter + (quotes == 3 && multiline ? newline : "") + value + delimiter
        }
        if !needsCodes && !backslash && maxDoubles == 0 && !multiline { return basic(1) }
        if !needsCodes && maxSingles == 0 && !multiline { return literal(1) }
        if singleLine && multiline { return basic(1) }
        if !needsCodes && !backslash && maxDoubles <= 2 { return basic(3) }
        if !needsCodes && maxSingles <= 2 { return literal(3) }
        return basic(multiline ? 3 : 1)
    }

    // MARK: Checks

    /// TOML strings are bytes: Swift's `==` would call differently composed text equal.
    static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    private static func manifest(_ text: String, root: String) throws -> CrewManifest {
        switch CrewManifest.parse(text: text, root: root) {
        case .success(let manifest): return manifest
        case .failure(let errors): throw CrewSaveError.refused(errors.description)
        }
    }

    /// Where each draft role was in the manifest; nil for a new one.
    private static func originalIndices(_ roles: [CrewDraft.Role], in old: CrewManifest?) throws -> [Int?] {
        var used = Set<Int>()
        return try roles.map { role in
            guard let original = role.original else { return nil }
            guard let index = old?.roles.firstIndex(where: { same($0.name, original) }), used.insert(index).inserted else {
                throw CrewSaveError.refused("Role changed or referenced twice. Reload the manifest.")
            }
            return index
        }
    }

    /// The edited manifest must read as the draft, and everything the draft has no say in must
    /// read as before.
    private static func verify(_ new: CrewManifest, from old: CrewManifest?, _ roles: [CrewDraft.Role],
                               _ originals: [Int?], writer: String) throws {
        var asDrafted = new.roles.count == roles.count && same(new.board.writer, writer)
            && zip(new.roles, roles).allSatisfy { same($0.name, $1.name) && same($0.prompt, $1.prompt) }
        if let old, asDrafted {
            asDrafted = new.version == old.version && new.kind == old.kind && new.claude == old.claude
                && new.codex == old.codex && new.pi == old.pi && new.agy == old.agy && new.label == old.label
                && new.codexTree == old.codexTree && new.agyTree == old.agyTree && new.board.tab == old.board.tab
                && new.board.file == old.board.file && new.memory == old.memory && new.worktrees == old.worktrees
                && new.commonPrompt == old.commonPrompt && new.startMessage == old.startMessage
                && new.codexWorkers == old.codexWorkers
                && zip(new.roles, originals).allSatisfy { role, index in
                    let before = index.map { old.roles[$0] }
                    return role.worktree == (before?.worktree ?? false) && role.extra == (before?.extra ?? false)
                        && role.startMessage == before?.startMessage
                        && role.claudeOverrides == (before?.claudeOverrides ?? CrewManifest.ClaudeOptions())
                        && (before.map { role.kind == $0.kind && role.claude == $0.claude && role.codex == $0.codex
                            && role.pi == $0.pi && role.agy == $0.agy } ?? (role.kind == .claude))
                }
        }
        guard asDrafted else {
            throw CrewSaveError.refused("wooloo can’t make this change without altering other parts of "
                + "\(CrewManifest.file). Edit the file by hand.")
        }
    }

    /// The manifest with the draft's fields must read as the draft in them, and as before in all else.
    private static func verifyFields(_ new: CrewManifest, from old: CrewManifest, _ draft: CrewDraft) throws {
        func sameText(_ a: String?, _ b: String?) -> Bool { a.map { a in b.map { same(a, $0) } ?? false } ?? (b == nil) }
        let fields = new.roles.count == old.roles.count && new.roles.count == draft.roles.count
            && sameText(new.commonPrompt, draft.commonPrompt) && sameText(new.startMessage, draft.startMessage)
            && new.claude == draft.defaults.manifestOptions
            && zip(new.roles, draft.roles).allSatisfy { role, drafted in
                role.worktree == drafted.worktree && role.extra == drafted.extra
                    && sameText(role.startMessage, drafted.startMessage)
                    && role.claudeOverrides == drafted.claude.manifestOptions
            }
        let rest = new.version == old.version && new.kind == old.kind && new.codex == old.codex && new.pi == old.pi
            && new.agy == old.agy && new.label == old.label && new.codexTree == old.codexTree
            && new.agyTree == old.agyTree && new.board == old.board && new.memory == old.memory
            && new.worktrees == old.worktrees && new.codexWorkers == old.codexWorkers
            && zip(new.roles, old.roles).allSatisfy { role, before in
                same(role.name, before.name) && same(role.prompt, before.prompt) && role.kind == before.kind
                    && role.codex == before.codex && role.pi == before.pi && role.agy == before.agy
            }
        guard fields && rest else {
            throw CrewSaveError.refused("wooloo can’t make this change without altering other parts of "
                + "\(CrewManifest.file). Edit the file by hand.")
        }
    }

    // MARK: A new manifest

    private static func roleBlock(_ role: CrewDraft.Role, kind: Bool, newline: String) -> String {
        var lines = ["[[roles]]"]
        if kind { lines.append("kind = \"claude\"") }
        lines.append("name = " + encode(role.name, newline: newline))
        lines.append("prompt = " + encode(role.prompt, newline: newline))
        return lines.joined(separator: newline) + newline
    }

    private static func newManifest(root: String, _ roles: [CrewDraft.Role], writer: String) -> String {
        let folder = (root as NSString).lastPathComponent
        let label = folder.isEmpty || folder == "/" ? "crew" : folder
        var text = """
        version = 1
        start_message = \(encode(defaultStartMessage))

        [workspace]
        label = \(encode(label))

        [board]
        tab = \(encode(defaultBoardTab))
        writer = \(encode(writer))

        """
        for role in roles { text += "\n" + roleBlock(role, kind: false, newline: "\n") }
        return text
    }

    // MARK: Editing in place

    /// The source and the values to replace in it.
    private struct Source {
        let bytes: [UInt8]
        let newline: String
        var edits: [(span: Range<Int>, text: String)] = []

        init(_ text: String) {
            let source = Array(text.utf8)
            let first = source.firstIndex(of: UInt8(ascii: "\n"))
            newline = first.map { $0 > 0 && source[$0 - 1] == UInt8(ascii: "\r") } == true ? "\r\n" : "\n"
            bytes = source
        }

        /// The bytes of `range` with its edits applied.
        func slice(_ range: Range<Int>) -> [UInt8] {
            var out: [UInt8] = []
            var from = range.lowerBound
            for edit in edits.sorted(by: { $0.span.lowerBound < $1.span.lowerBound })
            where edit.span.lowerBound >= range.lowerBound && edit.span.upperBound <= range.upperBound {
                out += bytes[from..<edit.span.lowerBound]
                out += Array(edit.text.utf8)
                from = edit.span.upperBound
            }
            out += bytes[from..<range.upperBound]
            return out
        }

        var byteOrderMark: Int { bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0 }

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

        func hasComment(_ range: Range<Int>) -> Bool { bytes[range].contains(UInt8(ascii: "#")) }

        /// Where the comment lines that sit right above `range`'s end begin; its end if none do.
        func commentStart(_ range: Range<Int>) -> Int {
            var position = range.upperBound
            while position > range.lowerBound {
                let start = max(lineStart(position - 1), range.lowerBound)
                let first = bytes[start..<position].first { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }
                guard first == UInt8(ascii: "#") else { break }
                position = start
            }
            return position
        }

        /// The first comma of `range` outside a comment.
        func comma(in range: Range<Int>) -> Int? {
            var comment = false
            for index in range {
                switch bytes[index] {
                case UInt8(ascii: "#"): comment = true
                case UInt8(ascii: "\n"): comment = false
                case UInt8(ascii: ",") where !comment: return index
                default: break
                }
            }
            return nil
        }
    }

    private static func rewrite(_ text: String, _ old: CrewManifest, _ roles: [CrewDraft.Role],
                                _ originals: [Int?], writer: String) -> String {
        var source = Source(text)
        let document = old.document
        if let item = document["board"]?.table?["writer"], !same(item.string ?? "", writer) {
            source.edits.append((item.span, encode(writer, newline: source.newline, singleLine: true)))
        }
        guard let rolesItem = document["roles"], let array = rolesItem.array else { return text }
        for (role, index) in zip(roles, originals) {
            guard let index, let table = array.items[index].table else { continue }
            for (key, value) in [("name", role.name), ("prompt", role.prompt)] {
                guard let item = table[key], !same(item.string ?? "", value) else { continue }
                source.edits.append((item.span, encode(value, newline: source.newline, singleLine: table.header == nil)))
            }
        }
        let bytes: [UInt8]
        if originals == array.items.indices.map(Optional.some) {
            bytes = source.slice(0..<source.bytes.count)
        } else if array.isArrayOfTables {
            bytes = rewriteTables(source, document, roles, originals, kind: old.kind != .claude)
        } else {
            let span = rolesItem.span
            let assembled = rewriteArray(source, span, array.items, roles, originals, kind: old.kind != .claude)
            source.edits.removeAll { $0.span.lowerBound >= span.lowerBound && $0.span.upperBound <= span.upperBound }
            source.edits.append((span, String(decoding: assembled, as: UTF8.self)))
            bytes = source.slice(0..<source.bytes.count)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: [[roles]] tables

    /// One table of the document: its lines from its header to its last value, and what
    /// separates it from the table before.
    private struct Piece {
        /// The role it belongs to: its `[[roles]]` table or one of that table's subtables.
        let role: Int?
        let isRoleHeader: Bool
        let gap: Range<Int>
        let body: Range<Int>
    }

    /// Where the values that `table` holds outside tables with headers of their own end.
    static func valueEnd(_ table: CrewTOML.Table) -> Int {
        table.entries.reduce(0) { end, entry in
            switch entry.item.value {
            case .table(let child):
                if child.header != nil { return end }
                return max(end, child.kind == .implicit ? 0 : entry.item.span.upperBound, valueEnd(child))
            case .array(let array):
                return array.isArrayOfTables ? end : max(end, entry.item.span.upperBound)
            default:
                return max(end, entry.item.span.upperBound)
            }
        }
    }

    private static func pieces(_ source: Source, _ document: CrewTOML.Table) -> (rootEnd: Int, pieces: [Piece], end: Int) {
        var tables: [(table: CrewTOML.Table, header: Range<Int>, role: Int?, isRoleHeader: Bool)] = []
        func collect(_ item: CrewTOML.Item, role: Int?, isRoleHeader: Bool = false) {
            if let table = item.table {
                if let header = table.header { tables.append((table, header, role, isRoleHeader)) }
                for entry in table.entries { collect(entry.item, role: role) }
            } else if let array = item.array {
                for element in array.items { collect(element, role: role) }
            }
        }
        for entry in document.entries {
            if entry.key.name == "roles", let array = entry.item.array {
                for (index, element) in array.items.enumerated() { collect(element, role: index, isRoleHeader: true) }
            } else {
                collect(entry.item, role: nil)
            }
        }
        tables.sort { $0.header.lowerBound < $1.header.lowerBound }
        let last = valueEnd(document)
        let rootEnd = last == 0 ? source.byteOrderMark : source.lineEnd(last)
        var previous = rootEnd
        let pieces = tables.map { entry in
            let start = source.lineStart(entry.header.lowerBound)
            let end = source.lineEnd(max(entry.header.upperBound, valueEnd(entry.table)))
            defer { previous = end }
            return Piece(role: entry.role, isRoleHeader: entry.isRoleHeader, gap: previous..<start, body: start..<end)
        }
        return (rootEnd, pieces, previous)
    }

    /// Moves, removes and adds `[[roles]]` blocks. A block is a role's table and subtables, with
    /// the comments right above its header. Blank lines, comments set apart by one and the other
    /// tables stay where they are.
    private static func rewriteTables(_ source: Source, _ document: CrewTOML.Table, _ roles: [CrewDraft.Role],
                                      _ originals: [Int?], kind: Bool) -> [UInt8] {
        let (rootEnd, pieces, end) = pieces(source, document)
        let newline = Array(source.newline.utf8)
        var out = source.slice(0..<rootEnd)
        func append(_ piece: [UInt8], to out: inout [UInt8]) {
            guard !piece.isEmpty else { return }
            if let last = out.last, last != UInt8(ascii: "\n") { out += newline }
            out += piece
        }
        /// A role's lines, its subtables gathered after its header.
        func block(_ role: Int) -> [UInt8] {
            var out: [UInt8] = []
            for piece in pieces where piece.role == role {
                let start = piece.isRoleHeader ? source.commentStart(piece.gap) : piece.gap.lowerBound
                append(source.slice(start..<piece.body.upperBound), to: &out)
            }
            return out
        }

        // The surviving roles take each other's places when their order changes.
        let survivors = originals.compactMap { $0 }
        let places = survivors.sorted()
        let moved = Dictionary(uniqueKeysWithValues: zip(places, survivors))
        // New roles follow the survivor that precedes them in the draft, or lead the first one.
        var leading: [[UInt8]] = []
        var following: [Int: [[UInt8]]] = [:]
        var seen = 0
        for (role, original) in zip(roles, originals) {
            if original != nil {
                seen += 1
                continue
            }
            let added = Array(roleBlock(role, kind: kind, newline: source.newline).utf8)
            if seen == 0 { leading.append(added) } else { following[places[seen - 1], default: []].append(added) }
        }
        let first = places.first ?? 0

        /// The role of the piece before, to tell a subtable within its role's block from one set apart.
        var previous: Int?
        for piece in pieces {
            defer { previous = piece.role }
            guard let role = piece.role else {
                append(source.slice(piece.gap.lowerBound..<piece.body.upperBound), to: &out)
                continue
            }
            let apart = piece.gap.lowerBound..<source.commentStart(piece.gap)
            if !piece.isRoleHeader {
                // A removed role's subtable set apart from it goes, but not the comments above it,
                // which follow another table.
                if !survivors.contains(role), previous != role, source.hasComment(apart) {
                    append(source.slice(apart), to: &out)
                }
            } else if let other = moved[role] {
                append(source.slice(apart), to: &out)
                if role == first {
                    for added in leading {
                        append(added, to: &out)
                        append(newline, to: &out)
                    }
                }
                append(block(other), to: &out)
                for added in following[role] ?? [] {
                    append(newline, to: &out)
                    append(added, to: &out)
                }
            } else if survivors.isEmpty && role == first {
                // Every role is new: they take the first old one's place.
                append(source.slice(apart), to: &out)
                for (index, added) in leading.enumerated() {
                    if index > 0 { append(newline, to: &out) }
                    append(added, to: &out)
                }
            } else if source.hasComment(apart) {
                append(source.slice(apart), to: &out)
            }
        }
        append(source.slice(end..<source.bytes.count), to: &out)
        return out
    }

    // MARK: roles = [ … ]

    /// One inline role and what travels with it.
    private struct Element {
        var comments: [UInt8] = []
        var core: [UInt8]
        /// Between the value and its comma.
        var tail: [UInt8] = []
        /// A comment after the comma, on the same line.
        var note: [UInt8] = []
    }

    /// The whitespace and comments set apart before the element at a position, and its indent.
    private struct Slot {
        var gap: [UInt8]
        var indent: [UInt8]
    }

    /// The new source of an inline `roles = [ … ]`, which covers `span`.
    private static func rewriteArray(_ source: Source, _ span: Range<Int>, _ items: [CrewTOML.Item],
                                     _ roles: [CrewDraft.Role], _ originals: [Int?], kind: Bool) -> [UInt8] {
        var elements = items.map { Element(core: source.slice($0.span)) }
        var slots: [Slot] = []
        var comments: [[UInt8]] = []

        func lead(_ range: Range<Int>) {
            let indent = max(source.lineStart(range.upperBound), range.lowerBound)
            let comment = source.commentStart(range.lowerBound..<indent)
            slots.append(Slot(gap: Array(source.bytes[range.lowerBound..<comment]),
                              indent: Array(source.bytes[indent..<range.upperBound])))
            comments.append(Array(source.bytes[comment..<indent]))
        }
        /// Splits a comment on the comma's line off what follows the comma.
        func note(_ range: Range<Int>) -> (note: [UInt8], rest: Range<Int>) {
            var end = source.bytes[range].firstIndex(of: UInt8(ascii: "\n")) ?? range.upperBound
            guard source.hasComment(range.lowerBound..<end) else { return ([], range) }
            if source.bytes[end - 1] == UInt8(ascii: "\r") { end -= 1 }
            return (Array(source.bytes[range.lowerBound..<end]), end..<range.upperBound)
        }

        // A comment on the bracket's line stays with the bracket.
        let opening = note((span.lowerBound + 1)..<(items.first?.span.lowerBound ?? span.lowerBound + 1))
        var previous = span.lowerBound + 1
        for (index, item) in items.enumerated() {
            var start = index == 0 ? opening.rest.lowerBound : previous
            if index > 0 {
                let comma = source.comma(in: previous..<item.span.lowerBound) ?? previous
                elements[index - 1].tail = Array(source.bytes[previous..<comma])
                let split = note(min(comma + 1, item.span.lowerBound)..<item.span.lowerBound)
                elements[index - 1].note = split.note
                start = split.rest.lowerBound
            }
            lead(start..<item.span.lowerBound)
            previous = item.span.upperBound
        }
        var closing = previous..<(span.upperBound - 1)
        let comma = source.comma(in: closing)
        if let comma {
            elements[items.count - 1].tail = Array(source.bytes[previous..<comma])
            closing = (comma + 1)..<closing.upperBound
        }
        let split = note(closing)
        elements[items.count - 1].note = split.note
        closing = split.rest
        for index in elements.indices { elements[index].comments = comments[index] }

        let newline = Array(source.newline.utf8)
        func slot(_ position: Int) -> Slot {
            if position < slots.count { return slots[position] }
            var last = slots[slots.count - 1]
            if last.gap.contains(UInt8(ascii: "#")) { last.gap = newline }
            if slots.count == 1 && !(last.gap + last.indent).contains(UInt8(ascii: "\n")) {
                return Slot(gap: [], indent: Array(" ".utf8))
            }
            return last
        }
        let ordered = zip(roles, originals).map { role, original -> Element in
            if let original { return elements[original] }
            let fields = (kind ? ["kind = \"claude\""] : [])
                + ["name = " + encode(role.name, singleLine: true), "prompt = " + encode(role.prompt, singleLine: true)]
            return Element(core: Array("{ \(fields.joined(separator: ", ")) }".utf8))
        }

        var out = Array("[".utf8) + opening.note
        var commented = !opening.note.isEmpty
        /// Keeps a comment from swallowing what follows it.
        func add(_ piece: [UInt8]) {
            guard !piece.isEmpty else { return }
            if commented && piece.first != UInt8(ascii: "\n") && piece.first != UInt8(ascii: "\r") { out += newline }
            commented = false
            out += piece
        }
        for (position, element) in ordered.enumerated() {
            let place = slot(position)
            add(place.gap)
            add(element.comments)
            add(place.indent)
            add(element.core)
            add(element.tail)
            if position < ordered.count - 1 || comma != nil { add(Array(",".utf8)) }
            add(element.note)
            commented = element.note.contains(UInt8(ascii: "#"))
        }
        for place in slots.dropFirst(ordered.count) where place.gap.contains(UInt8(ascii: "#")) { add(place.gap) }
        add(Array(source.bytes[closing]))
        add(Array("]".utf8))
        return out
    }
}
