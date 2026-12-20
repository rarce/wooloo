import Foundation
import WoolooTerminalEngine

/// Picks the bytes of a terminal's output that decide which kitty images exist: kitty graphics
/// commands (`ESC _ G ... ST`), and, once the stream's own paint is over, the screen switches
/// (`?47`, `?1047`, `?1049`), a full reset (`ESC c`) and erase display (`CSI 2 J`). Everything
/// else is dropped. libghostty-vt keeps the semantics (chunking, retransmission, deletes,
/// eviction), so what is forwarded must reach it as the program wrote it: a command that the
/// stream aborts is aborted again with CAN.
///
/// The parser follows libghostty's: an APC ends with `ESC \` or the C1 string terminator
/// (0x9C), and is cancelled by CAN, SUB, another C1 string introducer, or an ESC that does not
/// begin `ESC \`. C1 bytes only count inside an APC: outside one they are UTF-8 continuation
/// bytes. State carries across chunks, so a command may be split at any byte.
struct CoreImageScanner {
    private enum State { case ground, escape, apcStart, apc, apcEscape, csi }
    private var state = State.ground
    private var parameters: [UInt8] = []
    private static let maximumParameters = 32

    /// Forwards the screen switches, `ESC c` and `CSI 2 J`. A stream's paint is scanned with it off:
    /// Core's first paint of a terminal switches screens and resets the emulator to describe the
    /// screen as it is, which must not wipe images the watcher was seeded with.
    var forwardsScreenControls = false
    /// Payload bytes of the kitty commands forwarded so far (base64 as sent, headers included).
    private(set) var commandBytes = 0
    /// Whether the last screen switch seen, forwarded or not, entered the alternate screen.
    private(set) var alternateScreen = false

    /// Appends the bytes `data` contributes to `out`. `out` keeps its capacity between calls.
    mutating func scan(_ data: Data, into out: inout [UInt8]) {
        data.withUnsafeBytes { raw in scan(raw.bindMemory(to: UInt8.self), into: &out) }
    }

    mutating func scan(_ bytes: UnsafeBufferPointer<UInt8>, into out: inout [UInt8]) {
        guard let base = bytes.baseAddress else { return }
        let count = bytes.count
        var index = 0
        while index < count {
            if state == .ground {
                // Nothing matters until the next ESC, which memchr finds faster than a byte loop.
                guard let found = memchr(base + index, 0x1b, count - index) else { return }
                index = UnsafeRawPointer(found) - UnsafeRawPointer(base) + 1
                state = .escape
                continue
            }
            let byte = base[index]
            switch state {
            case .ground:
                break
            case .escape:
                switch byte {
                case 0x5f: state = .apcStart
                case 0x5b: state = .csi; parameters.removeAll(keepingCapacity: true)
                case 0x63:
                    if forwardsScreenControls { out.append(0x1b); out.append(0x63) }
                    state = .ground
                case 0x1b: break
                default: state = .ground
                }
            case .apcStart:
                switch byte {
                case 0x47:
                    out.append(0x1b); out.append(0x5f); out.append(0x47)
                    commandBytes += 3
                    state = .apc
                case 0x1b: state = .escape
                default: state = .ground
                }
            case .apc:
                switch byte {
                case 0x1b: state = .apcEscape
                case 0x18, 0x1a, 0x90, 0x9d:
                    out.append(0x18)
                    state = .ground
                case 0x9c:
                    out.append(0x9c)
                    state = .ground
                default:
                    out.append(byte)
                    commandBytes += 1
                }
            case .apcEscape:
                switch byte {
                case 0x5c:
                    out.append(0x1b); out.append(0x5c)
                    state = .ground
                case 0x1b:
                    break
                case 0x18, 0x1a:
                    out.append(0x18)
                    state = .ground
                default:
                    // The ESC began something else: the command is cancelled and this byte starts over.
                    out.append(0x18)
                    state = .escape
                    continue
                }
            case .csi:
                switch byte {
                case 0x40...0x7e:
                    let switched = Self.screenSwitch(parameters, final: byte)
                    if let switched { alternateScreen = switched }
                    if forwardsScreenControls, switched != nil || (byte == 0x4a && parameters == [0x32]) {
                        out.append(0x1b); out.append(0x5b)
                        out.append(contentsOf: parameters)
                        out.append(byte)
                    }
                    state = .ground
                case 0x1b: state = .escape
                case 0x18, 0x1a: state = .ground
                default:
                    if parameters.count < Self.maximumParameters { parameters.append(byte) } else { state = .ground }
                }
            }
            index += 1
        }
    }

    /// For a `?47`, `?1047` or `?1049` set (true) or reset (false), possibly among other modes of
    /// the same sequence; nil for anything else.
    private static func screenSwitch(_ parameters: [UInt8], final: UInt8) -> Bool? {
        guard final == 0x68 || final == 0x6c, parameters.first == 0x3f else { return nil }
        let modes = parameters.dropFirst().split(separator: 0x3b).map { Int(String(decoding: $0, as: UTF8.self)) }
        guard modes.contains(where: { $0 == 47 || $0 == 1047 || $0 == 1049 }) else { return nil }
        return final == 0x68
    }
}

/// Keeps the kitty images of a terminal this window left, for 30 minutes, by watching its output
/// with an observer attach and feeding only the image commands to a headless emulator seeded with
/// the images the window had (docs/proposals/herdr-core-backend.md). Core's first paint of a
/// terminal carries no images, so what arrives while nobody is attached is otherwise lost.
///
/// Two byte sources feed the same emulator, each with its own scanner (a command may be split
/// across their chunks independently): the observer stream, from the connection's reader thread,
/// and the bytes the window's own, closing stream still delivers after the snapshot (`feedTail`).
/// Both run under this object's lock and nothing else: never the presentation's lock, and they
/// return as soon as they have scanned, so the connection credits the bytes back at once.
final class CoreImageWatcher: @unchecked Sendable {
    /// More than this many bytes a second, for this long, and the terminal is not worth watching.
    static let maximumRate = 1_000_000.0
    static let rateWindow: TimeInterval = 2
    private static let sampleInterval: TimeInterval = 0.25

    let terminal: String
    let core: String
    /// When the window left the terminal: images are kept for `CoreImageStore.retention` from here.
    let detachedAt: TimeInterval

    private let lock = NSLock()
    private let emulator: VTTerminal
    private var tail = CoreImageScanner()
    private var stream = CoreImageScanner()
    private var paint = CoreInitialPaintScanner()
    private var forwarded: [UInt8] = []
    private var seededBytes: Int
    // Rate guard.
    private var sampleStart: TimeInterval?
    private var sampleBytes = 0
    private var overSince: TimeInterval?
    private var tooBusy = false
    // State.
    private var finishedImages: TerminalImageSet?
    private var isClosed = false
    private var channelInfo: (channel: UInt32, generation: UUID?)?
    private let clock: @Sendable () -> TimeInterval

    init(terminal: String, core: String, cols: Int, rows: Int, cellWidth: Int, cellHeight: Int,
         seed: TerminalImageSet, detachedAt: TimeInterval,
         clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        self.terminal = terminal
        self.core = core
        self.detachedAt = detachedAt
        self.clock = clock
        let emulator = try VTTerminal(cols: cols, rows: rows)
        try emulator.resize(cols: cols, rows: rows, cellWidth: cellWidth, cellHeight: cellHeight)
        // Alternate-screen images cannot survive the attach: Core's paint wipes that screen here.
        emulator.restoreImages(TerminalImageSet(images: seed.images.filter { !$0.alternateScreen }))
        tail.forwardsScreenControls = true
        self.emulator = emulator
        self.seededBytes = seed.byteCount
    }

    // MARK: Byte sources

    /// Output of the observer stream, on the connection's reader thread.
    func receive(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.withLock {
            guard !isClosed else { return }
            let now = clock()
            forwarded.removeAll(keepingCapacity: true)
            if paint.isComplete {
                stream.scan(data, into: &forwarded)
                guardRate(data.count, now: now)
            } else if let end = paint.append(data) {
                // The paint's own switches and resets describe the screen; only commands count.
                stream.scan(data.prefix(end), into: &forwarded)
                stream.forwardsScreenControls = true
                // A program on the alternate screen when the paint ended draws there from now on.
                if stream.alternateScreen { forwarded.append(contentsOf: Array("\u{1b}[?47h".utf8)) }
                stream.scan(data.dropFirst(end), into: &forwarded)
                sampleStart = now
                sampleBytes = 0
            } else {
                stream.scan(data, into: &forwarded)
            }
            flush()
        }
    }

    /// Output the window's own stream delivered after its images were taken, until it closed.
    func feedTail(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.withLock {
            guard !isClosed else { return }
            forwarded.removeAll(keepingCapacity: true)
            tail.scan(data, into: &forwarded)
            flush()
        }
    }

    private func flush() {
        guard !forwarded.isEmpty else { return }
        let bytes = Data(forwarded)
        emulator.withoutReplies { emulator.write(bytes) }
    }

    private func guardRate(_ bytes: Int, now: TimeInterval) {
        guard let start = sampleStart else { sampleStart = now; sampleBytes = bytes; return }
        sampleBytes += bytes
        let elapsed = now - start
        guard elapsed >= Self.sampleInterval else { return }
        if Double(sampleBytes) / elapsed > Self.maximumRate {
            let since = overSince ?? start
            overSince = since
            if now - since >= Self.rateWindow { tooBusy = true }
        } else {
            overSince = nil
        }
        sampleStart = now
        sampleBytes = 0
    }

    // MARK: Lifecycle

    /// Whether the terminal sustained more than ~1 MB/s for ~2 s: it is not worth watching.
    var isOverloaded: Bool { lock.withLock { tooBusy } }

    /// The stream the observer attach opened, once it is routed.
    var attachedChannel: (channel: UInt32, generation: UUID?)? {
        get { lock.withLock { channelInfo } }
        set { lock.withLock { channelInfo = newValue } }
    }

    /// An upper bound of the decoded bytes this watcher holds: the seed and the commands it saw,
    /// at most what the emulator keeps.
    var estimatedBytes: Int {
        lock.withLock {
            guard !isClosed else { return 0 }
            return min(Int(KittyImageBudget.storageLimit),
                       seededBytes + (tail.commandBytes + stream.commandBytes) * 3 / 4)
        }
    }

    /// The images now, as the headless emulator has them.
    func images() -> TerminalImageSet {
        lock.withLock {
            if let finishedImages { return finishedImages }
            return emulator.snapshotImages().trimmed(toBytes: Int(KittyImageBudget.storageLimit))
        }
    }

    /// Ends the watch and returns the images, as of the bytes scanned so far. Later bytes are
    /// ignored. `handedOver` says the images go elsewhere (or nowhere): they are not stored again.
    @discardableResult
    func finish(handedOver: Bool = false) -> TerminalImageSet {
        lock.withLock {
            if handedOver { givenAway = true }
            if let finishedImages { return finishedImages }
            let set = emulator.snapshotImages().trimmed(toBytes: Int(KittyImageBudget.storageLimit))
            finishedImages = set
            isClosed = true
            return set
        }
    }

    var isHandedOver: Bool { lock.withLock { givenAway } }
    private var givenAway = false

    var isFinished: Bool { lock.withLock { isClosed } }
}
