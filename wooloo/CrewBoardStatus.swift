import Foundation

/// What the board model needs to know of a crew manifest: its writer and how its sessions are
/// named and ordered. `CrewManifest` adopts it; the board does not depend on anything else of it.
protocol CrewBoardPolicy: Sendable {
    var boardWriter: String { get }
    var isTree: Bool { get }
    /// A session's place: its role's index and instance number, nil when it is not a role or an extra.
    func boardSessionOrder(_ name: String) -> (index: Int, instance: Int)?
}

/// `status.json` and `now.md` as herdr-crew's `board::model` validates them (design §5.1): the
/// same errors, in the same order, with serde's wording.
enum CrewBoardStatus {
    enum State: String, Sendable { case working, waiting, idle, blocked }

    struct Session: Equatable, Sendable {
        let role: String
        let state: State
        let now: String
        let next: [String]
        let note: String?
        let updatedAt: CrewBoardTimestamp?
    }

    struct Owner: Equatable, Sendable {
        let urgent: [String]
        let beforeMain: [String]
        let optional: [String]
    }

    struct Recent: Equatable, Sendable {
        let at: CrewBoardTimestamp
        let text: String
    }

    struct Status: Equatable, Sendable {
        let updatedAt: CrewBoardTimestamp
        let updatedBy: String
        let sessions: [Session]
        let owner: Owner
        let recent: [Recent]
    }

    /// Why the board cannot be drawn.
    enum Unavailable: Error, Equatable, Sendable {
        case json(String)
        case schema([String])

        /// The text the board shows.
        var message: String {
            switch self {
            case .json(let text): return text
            case .schema(let errors): return errors.joined(separator: "\n")
            }
        }
    }

    // MARK: Loading

    /// `load`: `status.json`.
    static func load(_ bytes: [UInt8], policy: some CrewBoardPolicy) throws -> Status {
        let value: CrewJSON
        do { value = try CrewJSON.parse(bytes) } catch { throw Unavailable.json("\(error)") }
        return try load(value: value, policy: policy)
    }

    /// `load_markdown`: `now.md`, with `recent` filled from `log.md` when the frontmatter has none.
    static func loadMarkdown(
        now: [UInt8], log: [UInt8]?, policy: some CrewBoardPolicy, timeZone: TimeZone
    ) throws -> Status {
        let valid = CrewJSON.validUTF8Prefix(now)
        if valid < now.count {
            throw Unavailable.schema(["frontmatter: invalid UTF-8: \(utf8Message(now, validUpTo: valid))"])
        }
        let parsed: CrewJSON
        do { parsed = try CrewBoardFrontmatter.parse(String(decoding: now, as: UTF8.self)).value } catch {
            throw Unavailable.schema(["frontmatter: \(error)"])
        }
        var status = try load(value: parsed, policy: policy)
        if status.recent.isEmpty, let log, CrewJSON.isValidUTF8(log) {
            let entries = CrewBoardLog.entries(String(decoding: log, as: UTF8.self), timeZone: timeZone)
            let newest = entries.sorted {
                $0.at != $1.at ? $0.at > $1.at : $0.line < $1.line
            }
            status = Status(
                updatedAt: status.updatedAt, updatedBy: status.updatedBy, sessions: status.sessions, owner: status.owner,
                recent: newest.prefix(5).map { Recent(at: $0.at, text: "[\($0.kind)] \($0.title)") })
        }
        return status
    }

    /// `Utf8Error`'s display: where the invalid sequence starts and how long it is.
    private static func utf8Message(_ bytes: [UInt8], validUpTo: Int) -> String {
        // The length of the bad sequence, as `error_len` reports it; none at the end of the input.
        func continuation(_ at: Int, _ range: ClosedRange<UInt8> = 0x80...0xBF) -> Bool? {
            at < bytes.count ? range.contains(bytes[at]) : nil
        }
        let first = bytes[validUpTo]
        var length: Int?
        switch first {
        case 0xC2...0xDF: length = continuation(validUpTo + 1) == false ? 1 : nil
        case 0xE0, 0xE1...0xEC, 0xEE...0xEF, 0xED:
            let range: ClosedRange<UInt8> = first == 0xE0 ? 0xA0...0xBF : first == 0xED ? 0x80...0x9F : 0x80...0xBF
            switch continuation(validUpTo + 1, range) {
            case false: length = 1
            case nil: length = nil
            case true:
                length = continuation(validUpTo + 2) == false ? 2 : nil
            }
        case 0xF0...0xF4:
            let range: ClosedRange<UInt8> = first == 0xF0 ? 0x90...0xBF : first == 0xF4 ? 0x80...0x8F : 0x80...0xBF
            switch continuation(validUpTo + 1, range) {
            case false: length = 1
            case nil: length = nil
            case true:
                switch continuation(validUpTo + 2) {
                case false: length = 2
                case nil: length = nil
                case true: length = continuation(validUpTo + 3) == false ? 3 : nil
                }
            }
        default: length = 1
        }
        if let length {
            return "invalid utf-8 sequence of \(length) bytes from index \(validUpTo)"
        }
        return "incomplete utf-8 byte sequence from index \(validUpTo)"
    }

    // MARK: Validation

    private struct Failure: Error { let message: String }

    private static func serde(_ message: String) -> Failure { Failure(message: message) }

    private static func invalidType(_ value: CrewJSON, _ expected: String) -> Failure {
        serde("invalid type: \(value.unexpected), expected \(expected)")
    }

    private static func string(_ value: CrewJSON) throws -> String {
        guard case .string(let text) = value else { throw invalidType(value, "a string") }
        return text
    }

    private static func strings(_ value: CrewJSON) throws -> [String] {
        guard case .array(let items) = value else { throw invalidType(value, "a sequence") }
        return try items.map(string)
    }

    private static func sequence(_ value: CrewJSON) throws -> [CrewJSON] {
        guard case .array(let items) = value else { throw invalidType(value, "a sequence") }
        return items
    }

    /// `serde_json::from_value` into a struct that denies unknown fields: the entries of an
    /// object in key order, each read as soon as it is met, then the missing fields in
    /// declaration order; an array is read by position.
    private static func fields(
        _ value: CrewJSON, name: String, _ names: [String], defaults: Set<String> = [],
        read: (Int, CrewJSON) throws -> Void
    ) throws {
        switch value {
        case .object(let object):
            var seen = Set<Int>()
            for (key, entry) in object.entries {
                guard let index = names.firstIndex(where: { CrewBoardText.same($0, key) }) else {
                    let quoted = names.map { "`\($0)`" }
                    let expected = quoted.count == 1 ? quoted[0]
                        : quoted.count == 2 ? quoted[0] + " or " + quoted[1] : "one of " + quoted.joined(separator: ", ")
                    throw serde("unknown field `\(key)`, expected \(expected)")
                }
                try read(index, entry)
                seen.insert(index)
            }
            for (index, field) in names.enumerated() where !seen.contains(index) && !defaults.contains(field) {
                throw serde("missing field `\(field)`")
            }
        case .array(let items):
            for (index, field) in names.enumerated() {
                if index < items.count {
                    try read(index, items[index])
                } else if !defaults.contains(field) {
                    throw serde("invalid length \(index), expected struct \(name) with \(names.count) elements")
                }
            }
            if items.count > names.count {
                throw serde("invalid length \(items.count), expected fewer elements in array")
            }
        default:
            throw invalidType(value, "struct \(name)")
        }
    }

    private static func state(_ value: CrewJSON) throws -> State {
        let variant: String
        switch value {
        case .string(let text): variant = text
        case .object(let object):
            guard object.count == 1, let entry = object.entries.first else {
                throw serde("invalid value: map, expected map with a single key")
            }
            variant = entry.key
            guard let known = State(rawValue: variant) else { throw unknownVariant(variant) }
            if entry.value != .null { throw invalidType(entry.value, "unit") }
            return known
        default: throw invalidType(value, "string or map")
        }
        guard let known = State(rawValue: variant) else { throw unknownVariant(variant) }
        return known
    }

    private static func unknownVariant(_ variant: String) -> Failure {
        serde("unknown variant `\(variant)`, expected one of `working`, `waiting`, `idle`, `blocked`")
    }

    private struct RawSession {
        var role: String?, state: State?, now: String?, next: [String]?, note: String?, updatedAt: String?
    }

    private static func rawSession(_ value: CrewJSON) throws -> RawSession {
        var raw = RawSession()
        try fields(value, name: "RawSession", ["role", "state", "now", "next", "note", "updatedAt"], defaults: ["note", "updatedAt"]) {
            switch $0 {
            case 0: raw.role = try string($1)
            case 1: raw.state = try state($1)
            case 2: raw.now = try string($1)
            case 3: raw.next = try strings($1)
            case 4: raw.note = try string($1)
            default: raw.updatedAt = try string($1)
            }
        }
        return raw
    }

    private static func owner(_ value: CrewJSON) throws -> Owner {
        var urgent: [String]?, beforeMain: [String]?, optional: [String]?
        try fields(value, name: "Owner", ["urgent", "beforeMain", "optional"]) {
            switch $0 {
            case 0: urgent = try strings($1)
            case 1: beforeMain = try strings($1)
            default: optional = try strings($1)
            }
        }
        return Owner(urgent: urgent ?? [], beforeMain: beforeMain ?? [], optional: optional ?? [])
    }

    private static func load(value: CrewJSON, policy: some CrewBoardPolicy) throws -> Status {
        var version: CrewJSON?, updatedAt: String?, updatedBy: String?, sessionValues: [CrewJSON]?, ownerValue: CrewJSON?
        var recentValues: [CrewJSON] = []
        do {
            try fields(
                value, name: "RawStatus", ["$schema", "version", "updatedAt", "updatedBy", "sessions", "owner", "recent"],
                defaults: ["$schema", "recent"]
            ) {
                switch $0 {
                case 0: _ = try string($1)
                case 1: version = $1
                case 2: updatedAt = try string($1)
                case 3: updatedBy = try string($1)
                case 4: sessionValues = try sequence($1)
                case 5: ownerValue = $1
                default: recentValues = try sequence($1)
                }
            }
        } catch let failure as Failure {
            throw Unavailable.schema(["(root): \(failure.message)"])
        }
        // `fields` throws for each field that is missing, so all of them are there.
        guard let version, let updatedAt, let updatedBy, let sessionValues, let ownerValue else {
            throw Unavailable.schema(["(root): missing field"])
        }
        var errors: [String] = []

        // JSON Schema compares numbers by value, so `1.0` is the `const` 1 too.
        var isOne = false
        if case .number(let number) = version { isOne = number.asDouble == 1.0 }
        if !isOne { errors.append("version: must be 1, not \(version.compact)") }
        let boardUpdatedAt = date(&errors, "updatedAt", updatedAt)
        if !CrewBoardText.same(updatedBy, policy.boardWriter) {
            errors.append("updatedBy: must be \"\(policy.boardWriter)\", not \"\(updatedBy)\"")
        }

        var sessions: [Session] = []
        for (i, entry) in sessionValues.enumerated() {
            let path = "sessions[\(i)]"
            let raw: RawSession
            do { raw = try rawSession(entry) } catch let failure as Failure {
                errors.append("\(path): \(failure.message)")
                continue
            }
            let role = raw.role ?? "", now = raw.now ?? "", next = raw.next ?? []
            let validRole = policy.boardSessionOrder(role) != nil || (policy.isTree && CrewBoardText.isAgentName(role))
            if !validRole {
                if policy.isTree {
                    errors.append("\(path).role: \"\(role)\" must be the coordinator role or a valid worker name ([a-z][a-z0-9_-]{0,31})")
                } else {
                    errors.append("\(path).role: \"\(role)\" is not a role or an extra instance of roles[]")
                }
            } else if sessions.contains(where: { CrewBoardText.same($0.role, role) }) {
                errors.append("\(path).role: \"\(role)\" is repeated")
            }
            nonEmpty(&errors, "\(path).now", now)
            for (j, item) in next.enumerated() { nonEmpty(&errors, "\(path).next[\(j)]", item) }
            let sessionDate = raw.updatedAt.flatMap { date(&errors, "\(path).updatedAt", $0) }
            sessions.append(Session(
                role: role, state: raw.state ?? .idle, now: now, next: next, note: raw.note, updatedAt: sessionDate))
        }

        var board: Owner?
        do { board = try owner(ownerValue) } catch let failure as Failure {
            errors.append("owner: \(failure.message)")
        }
        if let board {
            for (key, list) in [("urgent", board.urgent), ("beforeMain", board.beforeMain), ("optional", board.optional)] {
                for (j, item) in list.enumerated() { nonEmpty(&errors, "owner.\(key)[\(j)]", item) }
            }
        }

        var recent: [Recent] = []
        for (i, entry) in recentValues.enumerated() {
            var at: String?, text: String?
            do {
                try fields(entry, name: "RawRecent", ["at", "text"]) {
                    if $0 == 0 { at = try string($1) } else { text = try string($1) }
                }
            } catch let failure as Failure {
                errors.append("recent[\(i)]: \(failure.message)")
                continue
            }
            nonEmpty(&errors, "recent[\(i)].text", text ?? "")
            if let parsed = date(&errors, "recent[\(i)].at", at ?? "") { recent.append(Recent(at: parsed, text: text ?? "")) }
        }

        guard errors.isEmpty, let boardUpdatedAt, let board else { throw Unavailable.schema(errors) }
        // Stable, by role order; tree workers, which are no role, follow in the order listed.
        let order = sessions.enumerated().map { ($0.offset, policy.boardSessionOrder($0.element.role) ?? (Int.max, 0)) }
        let sorted = order.sorted { a, b in
            (a.1.0, a.1.1) != (b.1.0, b.1.1) ? (a.1.0, a.1.1) < (b.1.0, b.1.1) : a.0 < b.0
        }
        return Status(
            updatedAt: boardUpdatedAt, updatedBy: updatedBy, sessions: sorted.map { sessions[$0.0] }, owner: board,
            recent: recent)
    }

    private static func date(_ errors: inout [String], _ path: String, _ value: String) -> CrewBoardTimestamp? {
        if let timestamp = CrewBoardTimestamp(parsing: value) { return timestamp }
        errors.append("\(path): \"\(value)\" is not an RFC 3339 date with an offset")
        return nil
    }

    private static func nonEmpty(_ errors: inout [String], _ path: String, _ value: String) {
        if value.isEmpty { errors.append("\(path): must not be empty") }
    }
}

/// `log.md`: the structured entries of a wiki crew's activity log.
enum CrewBoardLog {
    struct Entry: Equatable, Sendable {
        let line: Int
        let at: CrewBoardTimestamp
        let kind: String
        let title: String
    }

    /// `parse_log_entries`: every valid `## [<timestamp>] <type> | <title>` header outside code fences.
    static func entries(_ text: String, timeZone: TimeZone) -> [Entry] {
        var entries: [Entry] = []
        var fence: (character: UInt8, length: Int)?
        for (index, rawLine) in rustLines(text).enumerated() {
            var line = rawLine
            if line.last == 0x0D { line.removeLast() }
            if updateFence(line, &fence) || fence != nil { continue }
            guard line.starts(with: "## [".utf8), let header = header(String(decoding: line, as: UTF8.self), timeZone) else { continue }
            entries.append(Entry(line: index + 1, at: header.at, kind: header.kind, title: header.title))
        }
        return entries
    }

    /// `str::lines`: split at `\n`, no final empty line.
    private static func rustLines(_ text: String) -> [[UInt8]] {
        var lines = Array(text.utf8).split(separator: 0x0A, omittingEmptySubsequences: false).map(Array.init)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    private static func updateFence(_ line: [UInt8], _ fence: inout (character: UInt8, length: Int)?) -> Bool {
        let trimmed = CrewBoardFrontmatter.trimStartUnicode(line)
        guard let first = trimmed.first, first == UInt8(ascii: "`") || first == UInt8(ascii: "~") else { return false }
        let length = trimmed.prefix { $0 == first }.count
        if length < 3 { return false }
        let rest = Array(trimmed.dropFirst(length))
        if let open = fence {
            if first == open.character, length >= open.length, CrewBoardFrontmatter.trimUnicode(rest).isEmpty {
                fence = nil
                return true
            }
            return false
        }
        if rest.contains(first) { return false }
        fence = (first, length)
        return true
    }

    private static func header(_ line: String, _ timeZone: TimeZone) -> (at: CrewBoardTimestamp, kind: String, title: String)? {
        let rest = line.dropFirst(4)
        guard let close = rest.firstIndex(of: "]") else { return nil }
        let raw = trim(String(rest[..<close]))
        guard let at = timestamp(raw, timeZone) else { return nil }
        let after = trim(String(rest[rest.index(after: close)...]))
        guard let bar = after.firstIndex(of: "|") else { return nil }
        let kind = trim(String(after[..<bar])), title = trim(String(after[after.index(after: bar)...]))
        if kind.isEmpty || title.isEmpty { return nil }
        return (at, kind, title)
    }

    private static func trim(_ text: String) -> String {
        String(decoding: CrewBoardFrontmatter.trimUnicode(Array(text.utf8)), as: UTF8.self)
    }

    /// RFC 3339 with an offset, or `YYYY-MM-DD HH:MM` (and `:SS`) in `timeZone`.
    private static func timestamp(_ raw: String, _ timeZone: TimeZone) -> CrewBoardTimestamp? {
        if let parsed = CrewBoardTimestamp(parsing: raw) { return parsed }
        let bytes = Array(raw.utf8)
        let candidate: String
        if bytes.count == 16, bytes[10] == 0x20 {
            candidate = String(decoding: bytes[..<10], as: UTF8.self) + "T" + String(decoding: bytes[11...], as: UTF8.self) + ":00"
        } else if bytes.count == 19, bytes[10] == 0x20 {
            candidate = String(decoding: bytes[..<10], as: UTF8.self) + "T" + String(decoding: bytes[11...], as: UTF8.self)
        } else {
            return nil
        }
        guard let local = CrewBoardTimestamp.civilSeconds(parsing: candidate) else { return nil }
        return CrewBoardTimestamp.resolve(localSeconds: local.seconds, nanoseconds: local.nanoseconds, in: timeZone)
    }
}
