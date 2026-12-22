import Foundation
#if canImport(os)
import os
#endif

// herdr-core's client protocol, generation 1 (docs/herdr-core.md; Core `schema/README.md`):
// newline-delimited JSON-RPC 2.0 until `hello` with `framed: true`, then frames of
// `[channel u32 LE][kind u8][len u32 LE][payload]`. Channel 0 carries JSON-RPC; others carry
// streams (events as JSON lines, terminals as raw bytes) with byte credit.

enum CoreFrameKind: UInt8, Sendable {
    case data = 0
    case credit = 1
    case close = 2
    case resize = 3
    case focus = 4
    case facts = 5
    case automaticInput = 6
}

struct CoreFrame: Equatable, Sendable {
    static let headerLength = 9
    static let maximumPayload = 16 * 1024 * 1024

    let channel: UInt32
    let kind: CoreFrameKind
    let payload: Data

    func encoded() -> Data {
        var data = Data(capacity: Self.headerLength + payload.count)
        withUnsafeBytes(of: channel.littleEndian) { data.append(contentsOf: $0) }
        data.append(kind.rawValue)
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    static func resize(cols: Int, rows: Int, channel: UInt32) -> CoreFrame {
        var payload = Data()
        withUnsafeBytes(of: UInt16(clamping: cols).littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(clamping: rows).littleEndian) { payload.append(contentsOf: $0) }
        return CoreFrame(channel: channel, kind: .resize, payload: payload)
    }

    static func credit(_ bytes: Int, channel: UInt32) -> CoreFrame {
        var payload = Data()
        withUnsafeBytes(of: UInt32(clamping: bytes).littleEndian) { payload.append(contentsOf: $0) }
        return CoreFrame(channel: channel, kind: .credit, payload: payload)
    }
}

/// Splits a byte stream into frames, keeping a partial frame until the rest arrives.
struct CoreFrameDecoder {
    private var buffer = Data()

    mutating func append(_ data: Data) { buffer.append(data) }

    mutating func next() throws -> CoreFrame? {
        guard buffer.count >= CoreFrame.headerLength else { return nil }
        let start = buffer.startIndex
        let channel = UInt32(littleEndianBytes: buffer[start..<start + 4])
        let rawKind = buffer[start + 4]
        let length = Int(UInt32(littleEndianBytes: buffer[start + 5..<start + 9]))
        guard length <= CoreFrame.maximumPayload else { throw CoreProtocolError.frameTooLarge(length) }
        guard buffer.count >= CoreFrame.headerLength + length else { return nil }
        guard let kind = CoreFrameKind(rawValue: rawKind) else { throw CoreProtocolError.unknownFrameKind(rawKind) }
        let payload = Data(buffer[start + 9..<start + 9 + length])
        buffer = Data(buffer[(start + 9 + length)...])
        return CoreFrame(channel: channel, kind: kind, payload: payload)
    }
}

private extension UInt32 {
    init(littleEndianBytes bytes: Data) {
        var value: UInt32 = 0
        for (offset, byte) in bytes.enumerated() { value |= UInt32(byte) << (8 * offset) }
        self = value
    }
}

enum CoreProtocolError: LocalizedError, Equatable {
    case frameTooLarge(Int)
    case unknownFrameKind(UInt8)
    case handshake(String)
    case unsupportedCore(version: String, missing: [String])
    case remote(kind: String?, message: String)
    case closed
    case timedOut(String)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .frameTooLarge(let length): return "herdr-core sent a frame of \(length) bytes, over the 16 MiB limit."
        case .unknownFrameKind(let kind): return "herdr-core sent an unknown frame kind (\(kind))."
        case .handshake(let detail): return "Could not start talking to herdr-core: \(detail)"
        case let .unsupportedCore(version, missing):
            let needs = missing.isEmpty ? "" : " It lacks \(missing.joined(separator: ", "))."
            return "herdr-core \(version) is too old for wooloo, which needs \(CoreProtocol.minimumVersion) or later.\(needs) Run `hc update`."
        case let .remote(_, message): return message
        case .closed: return "The connection to herdr-core ended."
        case .timedOut(let method): return "herdr-core did not answer \(method) in time."
        case .unsupported(let action): return "herdr-core connections cannot \(action) yet."
        }
    }
}

enum CoreProtocol {
    /// The version Phase 0 measured (docs/proposals/herdr-core-backend.md).
    static let minimumVersion = "0.1.21"
    static let requiredMethods: Set<String> = [
        "terminal.run", "terminal.attach", "terminal.list", "terminal.kill", "terminal.label",
        "terminal.rm", "terminal.keep", "terminal.read", "terminal.keys",
        "events.subscribe", "doc.get", "doc.set",
    ]

    /// Whether dotted version `a` is at least `b`, comparing numeric parts.
    static func version(_ a: String, isAtLeast b: String) -> Bool {
        func parts(_ value: String) -> [Int] {
            value.split(separator: "-").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
        }
        let left = parts(a), right = parts(b)
        for index in 0..<max(left.count, right.count) {
            let x = index < left.count ? left[index] : 0, y = index < right.count ? right[index] : 0
            if x != y { return x > y }
        }
        return true
    }

    /// Checks a `hello` answer: protocol generation, version and the methods wooloo calls.
    static func validate(_ hello: CoreHello) throws {
        guard hello.generation == 1 else { throw CoreProtocolError.handshake("protocol generation \(hello.generation)") }
        guard hello.framed else { throw CoreProtocolError.handshake("framed mode was refused") }
        let missing = requiredMethods.subtracting(hello.methods).sorted()
        guard version(hello.version, isAtLeast: minimumVersion), missing.isEmpty else {
            throw CoreProtocolError.unsupportedCore(version: hello.version, missing: missing)
        }
    }
}

// MARK: - Messages

struct CoreInfo: Codable, Equatable, Sendable {
    let id: String
    let name: String
}

struct CoreHello: Codable, Equatable, Sendable {
    let core: CoreInfo
    let features: [String]
    let framed: Bool
    let generation: Int
    let methods: [String]
    let version: String
}

struct CoreStatus: Codable, Equatable, Sendable {
    let state: String
    let app: String?
    let msg: String?
    let title: String?
    /// What a `blocked` record waits for, when the program said: `permission`, `question` or `auth` (core 0.1.23's list).
    var kind: String? = nil

    enum CodingKeys: String, CodingKey { case state, app, msg, title, kind }

    init(state: String, app: String?, msg: String?, title: String?, kind: String? = nil) {
        self.state = state
        self.app = app
        self.msg = msg
        self.title = title
        self.kind = kind
    }

    /// A `kind` of another shape is no kind: it must not discard the record that says the person is asked (#497).
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        state = try values.decode(String.self, forKey: .state)
        app = try values.decodeIfPresent(String.self, forKey: .app)
        msg = try values.decodeIfPresent(String.self, forKey: .msg)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        kind = (try? values.decodeIfPresent(String.self, forKey: .kind)) ?? nil
    }
}

/// Says that a status or a record was dropped while decoding a terminal, so something that does not show has a trace
/// (#497): once a minute for each terminal and key. Tests replace the sink and the clock.
enum CoreDecodeLog {
    nonisolated(unsafe) static var sink: (String) -> Void = defaultSink
    nonisolated(unsafe) static var now: () -> Date = { Date() }
    static let interval: TimeInterval = 60
    private static let lock = NSLock()
    nonisolated(unsafe) private static var said: [String: Date] = [:]

    static func dropped(address: String, key: String) {
        let at = now()
        let allowed = lock.withLock { () -> Bool in
            let id = "\(address)|\(key)"
            if let last = said[id], at.timeIntervalSince(last) < interval { return false }
            if said.count >= 512 { said.removeAll() }
            said[id] = at
            return true
        }
        if allowed { sink("A status record of terminal \(address) did not decode and was dropped: \(key)") }
    }

    static func reset() {
        sink = defaultSink
        now = { Date() }
        lock.withLock { said = [:] }
    }

    private static func defaultSink(_ message: String) {
        #if canImport(os)
        Logger(subsystem: "dev.wooloo", category: "core-status").notice("\(message, privacy: .public)")
        #endif
    }
}

/// A status record that may not decode: it is dropped, never the terminal it belongs to (#497).
private struct LossyCoreStatus: Decodable {
    let value: CoreStatus?
    init(from decoder: Decoder) throws { value = try? CoreStatus(from: decoder) }
}

struct CoreTerminal: Codable, Equatable, Sendable {
    let address: String
    let argv: [String]
    let cols: Int
    let rows: Int
    struct Foreground: Codable, Equatable, Sendable {
        let cwd: String?
        var argv: [String]? = nil
        /// The foreground process's pid; the shell's own is `CoreTerminal.pid`.
        var pid: Int64? = nil
    }

    let cwd: String
    var foreground: Foreground? = nil
    var currentDirectory: String {
        guard let path = foreground?.cwd, path.hasPrefix("/") else { return cwd }
        return path
    }
    let labels: [String: String]
    let name: String?
    let state: String
    let status: CoreStatus?
    let title: String?
    let turn: UInt64?
    /// Why a finished terminal ended, such as `exited`, `killed` or `holder_lost`.
    var reason: String? = nil
    /// Whether the core starts a new shell at this address when the program is lost.
    var keep: Bool? = nil
    var createdMs: UInt64? = nil
    /// The shell's pid, when the core says it.
    var pid: Int64? = nil
    /// The other OSC 7501 records by id (core 0.1.23's `records`; a program reporting on several things, such as a
    /// subagent or a startup dialog). Empty from a core that does not list them.
    var records: [String: CoreStatus] = [:]

    enum CodingKeys: String, CodingKey {
        case address, argv, cols, rows, cwd, foreground, labels, name, state, status, title, turn, reason, keep, records, pid
        case createdMs = "created_ms"
    }

    init(address: String, argv: [String] = [], cols: Int = 80, rows: Int = 24, cwd: String = "/",
         labels: [String: String] = [:], name: String? = nil, state: String = "live",
         status: CoreStatus? = nil, title: String? = nil, turn: UInt64? = 0, records: [String: CoreStatus] = [:]) {
        self.address = address
        self.argv = argv
        self.cols = cols
        self.rows = rows
        self.cwd = cwd
        self.labels = labels
        self.name = name
        self.state = state
        self.status = status
        self.title = title
        self.turn = turn
        self.records = records
    }

    /// Records may leave out fields the schema gives defaults for.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        address = try values.decode(String.self, forKey: .address)
        argv = try values.decodeIfPresent([String].self, forKey: .argv) ?? []
        cols = try values.decodeIfPresent(Int.self, forKey: .cols) ?? 0
        rows = try values.decodeIfPresent(Int.self, forKey: .rows) ?? 0
        cwd = try values.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        foreground = try values.decodeIfPresent(Foreground.self, forKey: .foreground)
        labels = try values.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        name = try values.decodeIfPresent(String.self, forKey: .name)
        state = try values.decodeIfPresent(String.self, forKey: .state) ?? "live"
        // A status that does not decode reads as absent: the terminal and its pane stay (#497), with a trace.
        status = (try? values.decode(LossyCoreStatus.self, forKey: .status))?.value
        if status == nil, values.contains(.status), (try? values.decodeNil(forKey: .status)) == false {
            CoreDecodeLog.dropped(address: address, key: "status")
        }
        if let raw = try? values.decode([String: LossyCoreStatus].self, forKey: .records) {
            records = raw.compactMapValues(\.value)
            for key in raw.keys.sorted() where raw[key]?.value == nil { CoreDecodeLog.dropped(address: address, key: key) }
        } else {
            records = [:]
            if values.contains(.records), (try? values.decodeNil(forKey: .records)) == false {
                CoreDecodeLog.dropped(address: address, key: "records")
            }
        }
        title = try values.decodeIfPresent(String.self, forKey: .title)
        turn = try values.decodeIfPresent(UInt64.self, forKey: .turn)
        reason = try values.decodeIfPresent(String.self, forKey: .reason)
        keep = try values.decodeIfPresent(Bool.self, forKey: .keep)
        createdMs = try values.decodeIfPresent(UInt64.self, forKey: .createdMs)
        pid = try values.decodeIfPresent(Int64.self, forKey: .pid)
    }
}

struct CoreListResult: Codable, Sendable {
    let terminals: [CoreTerminal]
}

/// The terminals of a reply of `terminal.list` or `events.subscribe`, for what must not fail because of a machine. A row that cannot be read is an
/// error, since it may be the very terminal that is looked for, unless a machine wrote it or it has ended, and claims nothing: that one is dropped, and
/// the others are read.
struct CoreTerminalRows<Terminal: Decodable>: Decodable {
    let terminals: [Terminal]

    private struct Row: Decodable {
        let terminal: Terminal?
        init(from decoder: Decoder) throws {
            do { terminal = try Terminal(from: decoder) } catch {
                let values = try decoder.container(keyedBy: CoreTerminal.CodingKeys.self)
                guard try values.decode(String.self, forKey: .address).contains("/") || (try? values.decode(String.self, forKey: .state)) == "finished" else { throw error }
                terminal = nil
            }
        }
    }

    private enum CodingKeys: String, CodingKey { case terminals }

    init(from decoder: Decoder) throws {
        terminals = try decoder.container(keyedBy: CodingKeys.self).decode([Row].self, forKey: .terminals).compactMap(\.terminal)
    }
}

struct CoreSubscribeResult: Codable, Sendable {
    let channel: UInt32?
    let seq: UInt64
    let terminals: [CoreTerminal]
}

struct CoreReadResult: Codable, Sendable {
    let text: String
}

struct CoreAttachResult: Codable, Sendable {
    let channel: UInt32
    let terminal: CoreTerminal
    /// Whether the whole path accepts AUTOMATIC_INPUT frames; absent means send DATA.
    let automaticInput: Bool?
    /// Whether an observer gets RESIZE frames; absent or false means it follows `size` events.
    var resizeNotifications: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case channel, terminal
        case automaticInput = "automatic_input"
        case resizeNotifications = "resize_notifications"
    }
}

/// One notification on an events channel. `type` is nil for a heartbeat, which only carries
/// the current sequence.
struct CoreEvent: Codable, Equatable, Sendable {
    let seq: UInt64?
    let type: String?
    let terminal: String?
    /// The event's details; only what wooloo reads is decoded, such as a `size` event's size.
    var data: Details? = nil

    struct Details: Codable, Equatable, Sendable {
        let cols: Int?
        let rows: Int?

        init(cols: Int?, rows: Int?) {
            self.cols = cols
            self.rows = rows
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            cols = try? container.decodeIfPresent(Int.self, forKey: .cols)
            rows = try? container.decodeIfPresent(Int.self, forKey: .rows)
        }
    }
}

extension CoreEvent {
    /// Details of an unexpected shape are left out, never the event: an event that fails to
    /// decode would be dropped, and with it the tree read it asks for. A `type` that is not a
    /// string is still a change, not a heartbeat, so it reads as `unknown`.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        seq = try? container.decodeIfPresent(UInt64.self, forKey: .seq)
        do {
            type = try container.decodeIfPresent(String.self, forKey: .type)
        } catch {
            type = "unknown"
        }
        terminal = try? container.decodeIfPresent(String.self, forKey: .terminal)
        data = try? container.decodeIfPresent(Details.self, forKey: .data)
    }
}
