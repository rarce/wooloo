import Foundation

/// A byte pipe to a core: `hc connect` over a process's stdio, locally or through SSH, or an
/// in-memory server in tests. `read` blocks and returns empty data at the end.
protocol CoreTransport: AnyObject, Sendable {
    func read() throws -> Data
    func write(_ data: Data) throws
    func close()
    /// Whether `read` has something to return, its end included, waiting at most `seconds` for it.
    func hasInput(within seconds: TimeInterval) -> Bool
}

extension CoreTransport {
    /// A transport that cannot tell says no: the connection then credits everything before each read.
    func hasInput(within seconds: TimeInterval) -> Bool { false }
}

/// `hc connect` (or another command that ends in it, such as `ssh host … hc connect`), with
/// the protocol on its stdin and stdout.
final class ProcessCoreTransport: CoreTransport, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var closed = false

    init(executable: String, arguments: [String], environment: [String: String]? = nil) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    func read() throws -> Data { output.fileHandleForReading.availableData }

    /// The pipe's end and its errors count as input: `read` is what reports them.
    func hasInput(within seconds: TimeInterval) -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, seconds) * 1_000_000_000)
        var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            // Rounded up, so that the last fraction of a millisecond is not spent asking again and again.
            let left = now < deadline ? Int32(clamping: (deadline - now + 999_999) / 1_000_000) : 0
            let ready = poll(&descriptor, 1, left)
            if ready == 0 { return false }
            guard ready < 0, errno == EINTR else { return true }
            // A signal cut the wait short: only what is left of it goes on.
            if DispatchTime.now().uptimeNanoseconds >= deadline { return false }
        }
    }

    func write(_ data: Data) throws {
        guard lock.withLock({ !closed }) else { throw CoreProtocolError.closed }
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func close() {
        guard lock.withLock({ () -> Bool in defer { closed = true }; return !closed }) else { return }
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }
}

/// One framed connection to a core. Calls on channel 0 run side by side; every stream byte
/// handed to a route is credited back, so a slow reader never stalls channel 0 or other streams.
/// Credit is gathered per channel rather than sent once per frame, since it shares the way out
/// with what the person types (#471).
/// A reader thread owns the transport's input; writes are serialized under a lock.
final class CoreConnection: @unchecked Sendable {
    private let transport: CoreTransport
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var nextID = 1
    private var channelGenerations: [UInt32: UUID] = [:]
    private var retiredInputGenerations: Set<UUID> = []
    func channelGeneration(_ channel: UInt32) -> UUID? { lock.withLock { channelGenerations[channel] } }
    var retiredInputGenerationCount: Int { lock.withLock { retiredInputGenerations.count } }
    func retireInput(generation: UUID?) {
        guard let generation else { return }
        lock.withLock {
            if channelGenerations.values.contains(generation) {
                retiredInputGenerations.insert(generation)
            }
        }
    }
    /// The replies nobody has taken yet, each with the generation of the stream it opened, if any.
    private var replies: [Int: (payload: Data, opened: UUID?)] = [:]
    /// Who is told when the reply to a call is there, or that there will be none.
    private var waiting: [Int: @Sendable () -> Void] = [:]
    private var streams: [UInt32: (Data) -> Void] = [:]
    private var closers: [UInt32: () -> Void] = [:]
    private var resizers: [UInt32: (Int, Int) -> Void] = [:]
    /// What a stream channel sent before anyone routed it: the reader thread goes on with the
    /// frames that follow a reply while the caller is still reading that reply, so an attach's
    /// replay can arrive first. `route` hands it over. Those bytes are credited only once handed
    /// over, so Core holds the rest (or repaints): nothing is dropped, and memory stays within
    /// the stream's initial credit.
    private var early: [UInt32: EarlyStream] = [:]
    /// Streams closed before anyone routed them: what they still send is dropped.
    private var discarded: Set<UInt32> = []
    private var presentationChannels: [UInt32: UUID] = [:]
    private var streamBytes: [UInt32: Int] = [:]
    /// Bytes handed over and not credited yet, by channel, with the generation they belong to:
    /// what a closed stream was still owed is never given to the one that takes its number.
    private var owed: [UInt32: (generation: UUID, bytes: Int)] = [:]
    /// What Core sends on a stream ahead of its credit (docs/herdr-core.md; measured on 0.1.23).
    static let streamWindow = 256 * 1024
    /// A stream is credited as soon as it is owed this much. A smaller debt is paid once the whole connection has
    /// been quiet for `quietWait`, so the reader never waits without limit while it owes anything.
    ///
    /// That holds only when the whole connection goes quiet. While another stream goes on without a pause, a debt
    /// under the threshold is kept for as long as it does. What keeps its stream from stalling then is the window,
    /// not the wait: Core still has over seven eighths of it to send, which takes the debt to the threshold.
    static let creditThreshold = streamWindow / 8
    /// Longer than the pauses inside a burst, in which the reader catches up with Core after nearly every frame (#471).
    static let quietWait: TimeInterval = 0.005

    /// What a stream that nobody sees yet is owed and not given (#561): Core then never has more than the rest of the window,
    /// 64 KiB, to send ahead, and what is typed waits behind that at most. Half of the rest is the threshold, so it never stalls.
    static let heldBack = streamWindow * 3 / 4
    /// The streams held back, by channel, with what each is owed so far of that.
    private var withheld: [UInt32: (generation: UUID, bytes: Int)] = [:]

    private var presentationRequests: Set<Int> = []
    private var measuredBytes = 0
    private var drainedBytes = 0
    var presentationBytesDrained: Int { lock.withLock { drainedBytes } }
    func presentationGeneration(channel: UInt32) -> UUID? {
        lock.withLock { presentationChannels[channel] ?? early[channel]?.presentationGeneration }
    }
    func recordPresentationDrain(_ bytes: Int, channel: UInt32, generation: UUID?) {
        lock.withLock { drainedBytes += bytes }
        TerminalPipelineMetrics.shared?.record("pty-drained", fields: ["bytes": String(bytes), "channel": String(channel), "generation": generation?.uuidString ?? "unknown"])
    }
    var presentationBytesReceived: Int { lock.withLock { measuredBytes } }

    /// Runs under the reader lock before waking the RPC caller. This also attributes any
    /// EarlyStream bytes, without ever counting them again when route delivers them.
    private func measurePresentation(channel: UInt32) {
        let generation = UUID()
        presentationChannels[channel] = generation
        if early[channel] != nil { early[channel]?.presentationGeneration = generation }
        let bytes = streamBytes.removeValue(forKey: channel) ?? 0
        measuredBytes += bytes
        TerminalPipelineMetrics.shared?.record("pty-received", fields: [
            "channel": String(channel), "generation": generation.uuidString, "bytes": String(bytes)])
    }

    private var ended = false
    private var lastFrame = Date()
    private var leftover = Data()

    private(set) var hello: CoreHello?

    init(transport: CoreTransport) { self.transport = transport }

    var isClosed: Bool { lock.withLock { ended } }
    /// When the core last sent anything; the heartbeat guarantees something every 15 s.
    var lastActivity: Date { lock.withLock { lastFrame } }

    /// Sends `hello` in plain mode, switches to framed mode and starts reading. Lines before the
    /// handshake that are not JSON (a remote login's greeting) are skipped until `banner`, when
    /// one is given, or else ignored.
    @discardableResult
    func open(banner: String? = nil, timeout: TimeInterval = 15) throws -> CoreHello {
        let deadline = Date().addingTimeInterval(timeout)
        if let banner { try readLine(until: { $0 == banner }, deadline: deadline) }
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 0, "method": "hello",
                                      "params": ["framed": true, "generation": 1]]
        try transport.write(JSONSerialization.data(withJSONObject: request) + Data([0x0a]))
        var reply: Data?
        try readLine(until: { line in
            guard line.hasPrefix("{") else { return false }
            reply = Data(line.utf8)
            return true
        }, deadline: deadline)
        guard let reply else { throw CoreProtocolError.handshake("no answer") }
        let hello = try Self.result(CoreHello.self, from: reply)
        try CoreProtocol.validate(hello)
        self.hello = hello
        let thread = Thread { [self] in readFrames() }
        thread.name = "dev.wooloo.core-reader"
        thread.qualityOfService = .userInitiated
        thread.start()
        return hello
    }

    private func readLine(until done: (String) -> Bool, deadline: Date) throws {
        while true {
            while let newline = leftover.firstIndex(of: 0x0a) {
                let line = String(decoding: leftover[leftover.startIndex..<newline], as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                leftover = Data(leftover[(newline + 1)...])
                if done(line) { return }
            }
            guard Date() < deadline else { throw CoreProtocolError.handshake("timed out") }
            let data = try transport.read()
            guard !data.isEmpty else { throw CoreProtocolError.handshake("the connection closed") }
            leftover.append(data)
        }
    }

    private func readFrames() {
        var decoder = CoreFrameDecoder()
        decoder.append(leftover)
        leftover = Data()
        do {
            while true {
                // This thread lives until EOF. Drain each batch before blocking again.
                try autoreleasepool {
                    while let frame = try decoder.next() { try handle(frame) }
                    // The read below can wait for ever, and Core may be waiting for this credit to send anything.
                    if owesCredit, !transport.hasInput(within: Self.quietWait) { sendOwedCredit() }
                }
                let data = try autoreleasepool { try transport.read() }
                if data.isEmpty { break }
                decoder.append(data)
            }
        } catch {}
        finish()
    }

    private func handle(_ frame: CoreFrame) throws {
        lock.withLock { lastFrame = Date() }
        switch (frame.channel, frame.kind) {
        case (0, .data):
            guard let object = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any],
                  let id = object["id"] as? Int else { return }
            let answered = lock.withLock { () -> (@Sendable () -> Void)? in
                var opened: UUID?
                if let channel = Self.channel(in: frame.payload) {
                    opened = UUID()
                    channelGenerations[channel] = opened
                    discarded.remove(channel)
                    // What a closed stream with this number left was not taken by anyone.
                    early[channel] = nil
                }
                guard let answered = waiting.removeValue(forKey: id) else { return nil }
                if presentationRequests.remove(id) != nil, let channel = Self.channel(in: frame.payload) {
                    measurePresentation(channel: channel)
                }
                replies[id] = (frame.payload, opened)
                return answered
            }
            guard let answered else {
                // Nobody waits for this reply any more: its call timed out. A stream it opened
                // would never be read, so it is closed.
                if let channel = Self.channel(in: frame.payload) { discard(channel: channel) }
                return
            }
            answered()
        case (_, .data):
            let (handler, generation) = lock.withLock { () -> (((Data) -> Void)?, UUID?) in
                if let generation = presentationChannels[frame.channel] {
                    measuredBytes += frame.payload.count
                    TerminalPipelineMetrics.shared?.record("pty-received", fields: [
                        "channel": String(frame.channel), "generation": generation.uuidString,
                        "bytes": String(frame.payload.count)])
                }
                if streams[frame.channel] == nil, presentationChannels[frame.channel] == nil, !discarded.contains(frame.channel) {
                    streamBytes[frame.channel, default: 0] += frame.payload.count
                }
                if let handler = streams[frame.channel] { return (handler, channelGenerations[frame.channel]) }
                if !discarded.contains(frame.channel) { early[frame.channel, default: EarlyStream()].append(data: frame.payload) }
                return (nil, nil)
            }
            guard let handler else { return }
            handler(frame.payload)
            if let generation { credit(frame.payload.count, channel: frame.channel, generation: generation) }
        case (_, .resize):
            guard frame.payload.count >= 4 else { return }
            let bytes = [UInt8](frame.payload.prefix(4))
            let cols = Int(bytes[0]) | Int(bytes[1]) << 8, rows = Int(bytes[2]) | Int(bytes[3]) << 8
            guard cols > 0, rows > 0 else { return }
            let resizer = lock.withLock { () -> ((Int, Int) -> Void)? in
                if streams[frame.channel] == nil, !discarded.contains(frame.channel) {
                    early[frame.channel, default: EarlyStream()].events.append(.resize(cols, rows))
                }
                return resizers[frame.channel]
            }
            resizer?(cols, rows)
        case (_, .close):
            writeLock.lock()
            let closer = lock.withLock { () -> (() -> Void)? in
                if discarded.remove(frame.channel) == nil, streams[frame.channel] == nil {
                    early[frame.channel, default: EarlyStream()].closed = true
                    if let generation = presentationChannels[frame.channel] {
                        early[frame.channel]?.presentationGeneration = generation
                    }
                }
                if let removed = channelGenerations.removeValue(forKey: frame.channel) {
                    retiredInputGenerations.remove(removed)
                }
                presentationChannels[frame.channel] = nil
                streamBytes[frame.channel] = nil
                streams[frame.channel] = nil
                resizers[frame.channel] = nil
                return closers.removeValue(forKey: frame.channel)
            }
            writeLock.unlock()
            closer?()
        default:
            break
        }
    }

    private func finish() {
        let (unanswered, closing) = lock.withLock { () -> ([@Sendable () -> Void], [() -> Void]) in
            ended = true
            let unanswered = Array(waiting.values)
            waiting = [:]
            let closing = Array(closers.values)
            closers = [:]
            streams = [:]
            resizers = [:]
            early = [:]
            streamBytes = [:]
            presentationChannels = [:]
            presentationRequests = []
            retiredInputGenerations = []
            discarded = []
            owed = [:]
            return (unanswered, closing)
        }
        unanswered.forEach { $0() }
        closing.forEach { $0() }
        transport.close()
    }

    /// Counts as closed from here on, so that nobody takes it for an open one until the thread that reads the transport
    /// sees its end. That thread's `finish` still ends the waiting calls and the streams, once.
    func close() {
        lock.withLock { ended = true }
        transport.close()
    }

    /// Closes a stream that will never be routed, such as one whose attach failed after Core
    /// opened it, and drops what it sent or still sends.
    @discardableResult
    func discard(channel: UInt32, ifActiveGeneration generation: UUID? = nil) -> Data {
        writeLock.lock()
        defer { writeLock.unlock() }
        var unroutedData = Data()
        let open = lock.withLock { () -> Bool in
            if let generation, channelGenerations[channel] != generation { return false }
            let unrouted = early.removeValue(forKey: channel)
            if (presentationChannels[channel] ?? unrouted?.presentationGeneration) != nil, let unrouted {
                for event in unrouted.events {
                    if case .data(let chunk) = event { unroutedData.append(chunk) }
                }
            }
            let wasClosed = unrouted?.closed == true
            let removed = channelGenerations.removeValue(forKey: channel)
            if let removed { retiredInputGenerations.remove(removed) }
            let active = removed != nil
            presentationChannels[channel] = nil
            streamBytes[channel] = nil
            streams[channel] = nil
            closers[channel] = nil
            resizers[channel] = nil
            discarded.insert(channel)
            return active && !wasClosed
        }
        if open { try? transport.write(CoreFrame(channel: channel, kind: .close, payload: Data()).encoded()) }
        return unroutedData
    }

    /// The generation check and write share the lock used by close/discard. A recycled
    /// channel can never receive input or automatic replies extracted for its predecessor.
    func send(_ frame: CoreFrame, ifActiveGeneration generation: UUID) throws {
        let start = TerminalPipelineMetrics.now()
        writeLock.lock()
        defer { writeLock.unlock() }
        let allowed = lock.withLock { () -> Bool in
            guard channelGenerations[frame.channel] == generation else { return false }
            if frame.kind == .data && retiredInputGenerations.contains(generation) { return false }
            if frame.kind == .close {
                channelGenerations[frame.channel] = nil
                retiredInputGenerations.remove(generation)
                streams[frame.channel] = nil; closers[frame.channel] = nil; resizers[frame.channel] = nil
                presentationChannels[frame.channel] = nil
                discarded.insert(frame.channel)
            }
            return true
        }
        guard allowed else { throw CoreProtocolError.closed }
        let acquired = TerminalPipelineMetrics.now()
        let encoded = frame.encoded()
        let encodedAt = TerminalPipelineMetrics.now()
        try transport.write(encoded)
        TerminalPipelineMetrics.shared?.interval("core-write-lock", start: start, end: acquired)
        TerminalPipelineMetrics.shared?.interval("core-frame-encode", start: acquired, end: encodedAt)
        TerminalPipelineMetrics.shared?.interval("core-write", start: encodedAt, end: TerminalPipelineMetrics.now())
    }

    func send(_ frame: CoreFrame) throws {
        let start = TerminalPipelineMetrics.now()
        writeLock.lock()
        defer { writeLock.unlock() }
        if frame.channel != 0 {
            let valid = lock.withLock { () -> Bool in
                if frame.kind == .close {
                    if let removed = channelGenerations.removeValue(forKey: frame.channel) {
                        retiredInputGenerations.remove(removed)
                    }
                    streams[frame.channel] = nil; closers[frame.channel] = nil; resizers[frame.channel] = nil
                    discarded.insert(frame.channel)
                    return true
                }
                return channelGenerations[frame.channel] != nil
            }
            guard valid else { return }
        }
        let acquired = TerminalPipelineMetrics.now()
        let encoded = frame.encoded()
        let encodedAt = TerminalPipelineMetrics.now()
        try transport.write(encoded)
        TerminalPipelineMetrics.shared?.interval("core-write-lock", start: start, end: acquired)
        TerminalPipelineMetrics.shared?.interval("core-frame-encode", start: acquired, end: encodedAt)
        TerminalPipelineMetrics.shared?.interval("core-write", start: encodedAt, end: TerminalPipelineMetrics.now())
    }

    /// Calls `method` and decodes its result. A reply this build cannot read may still have
    /// opened a stream (`terminal.attach`, `events.subscribe`); nothing would read it, so it is closed.
    func call<Result: Decodable>(_ method: String, _ params: [String: Any] = [:], as type: Result.Type = Result.self,
                                 timeout: TimeInterval = 10, presentation: Bool = false) throws -> Result {
        try open(method, params, as: type, timeout: timeout, presentation: presentation).result
    }

    /// As `call`, with the generation of the stream the reply opened. Core may end that stream and give its number to another
    /// one before the caller looks, so whoever sends to it or closes it goes by this generation, never by the number alone.
    func open<Result: Decodable>(_ method: String, _ params: [String: Any], as type: Result.Type = Result.self,
                                 timeout: TimeInterval = 10, presentation: Bool = false) throws -> (result: Result, generation: UUID?) {
        try opened(type, by: answer(method, params, timeout: timeout, cancelling: nil, presentation: presentation))
    }

    private func opened<Result: Decodable>(_ type: Result.Type, by reply: (payload: Data, opened: UUID?)) throws -> (result: Result, generation: UUID?) {
        do {
            return (try Self.result(type, from: reply.payload), reply.opened)
        } catch {
            if let channel = Self.channel(in: reply.payload) { discard(channel: channel, ifActiveGeneration: reply.opened) }
            throw error
        }
    }

    /// A call whose reply is taken later: several go side by side, and nobody waits.
    struct PendingCall: Sendable {
        let id: Int
        fileprivate let method: String
        /// When the wait for its reply is over.
        let deadline: TimeInterval
    }

    /// Sends the call and returns. `onReply` is called, on the reader's thread, once `take` has something to say.
    func begin(_ method: String, _ params: [String: Any], timeout: TimeInterval = 10, presentation: Bool = false,
               onReply: @escaping @Sendable () -> Void) throws -> PendingCall {
        PendingCall(id: try ask(method, params, presentation: presentation, onReply: onReply), method: method,
                    deadline: ProcessInfo.processInfo.systemUptime + timeout)
    }

    /// What `open` returns, for a call that was begun; nil while there is no reply. Throws as `open` does.
    func take<Result: Decodable>(_ call: PendingCall, as type: Result.Type = Result.self) throws -> (result: Result, generation: UUID?)? {
        let (reply, isOver) = lock.withLock { () -> ((payload: Data, opened: UUID?)?, Bool) in
            if let reply = replies.removeValue(forKey: call.id) { return (reply, true) }
            guard ended || ProcessInfo.processInfo.systemUptime >= call.deadline else { return (nil, false) }
            // Nobody is told any more: a stream that a late reply opens is closed.
            waiting[call.id] = nil
            presentationRequests.remove(call.id)
            return (nil, true)
        }
        if let reply { return try opened(type, by: reply) }
        if isOver { throw isClosed ? CoreProtocolError.closed : CoreProtocolError.timedOut(call.method) }
        return nil
    }

    private func ask(_ method: String, _ params: [String: Any], presentation: Bool, onReply: @escaping @Sendable () -> Void) throws -> Int {
        let id = try lock.withLock { () throws -> Int in
            guard !ended else { throw CoreProtocolError.closed }
            defer { nextID += 1 }
            waiting[nextID] = onReply
            if presentation { presentationRequests.insert(nextID) }
            return nextID
        }
        let request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        do {
            try send(CoreFrame(channel: 0, kind: .data, payload: JSONSerialization.data(withJSONObject: request)))
        } catch {
            lock.withLock { waiting[id] = nil; presentationRequests.remove(id) }
            throw error
        }
        return id
    }

    /// Calls `method` and returns the whole reply. With `cancelling`, a call not answered in `timeout`
    /// is cancelled (`$/cancelRequest`, which herdr-core 0.1.21 and later honour for `terminal.send`) and
    /// its answer is awaited `cancelling` seconds more: core replies to a cancelled send as it would
    /// have, or with the error `cancelled` when it had not typed anything.
    func callRaw(_ method: String, _ params: [String: Any] = [:], timeout: TimeInterval = 10, cancelling grace: TimeInterval? = nil,
                 presentation: Bool = false) throws -> Data {
        try answer(method, params, timeout: timeout, cancelling: grace, presentation: presentation).payload
    }

    private func answer(_ method: String, _ params: [String: Any], timeout: TimeInterval, cancelling grace: TimeInterval?,
                        presentation: Bool) throws -> (payload: Data, opened: UUID?) {
        let semaphore = DispatchSemaphore(value: 0)
        let id = try ask(method, params, presentation: presentation) { semaphore.signal() }
        var answered = semaphore.wait(timeout: .now() + timeout) == .success
        if !answered, let grace {
            let cancel: [String: Any] = ["jsonrpc": "2.0", "method": "$/cancelRequest", "params": ["id": id]]
            if let payload = try? JSONSerialization.data(withJSONObject: cancel) {
                try? send(CoreFrame(channel: 0, kind: .data, payload: payload))
            }
            answered = semaphore.wait(timeout: .now() + grace) == .success
        }
        let reply = lock.withLock { () -> (payload: Data, opened: UUID?)? in
            waiting[id] = nil
            presentationRequests.remove(id)
            return replies.removeValue(forKey: id)
        }
        guard let reply else { throw answered ? CoreProtocolError.closed : CoreProtocolError.timedOut(method) }
        return reply
    }

    /// Routes a stream channel's bytes to `onData` (credited after it returns), its end to
    /// `onClose`, and the terminal's size to `onResize` when Core sends one, as it does to
    /// observers that asked for `resize_notifications`. Cores send the reply that names the
    /// channel first and its data right after, often before the caller gets here: what came
    /// meanwhile is delivered now, in order, before anything newer. With `ifActiveGeneration`, a stream that another thread
    /// discarded meanwhile is not routed, and only `onClose` is called: its number may be another stream's by then.
    func route(channel: UInt32, ifActiveGeneration active: UUID? = nil, onData: @escaping (Data) -> Void, onClose: @escaping () -> Void,
               onResize: ((Int, Int) -> Void)? = nil) {
        let generation = active ?? channelGeneration(channel)
        // The handler goes in only once nothing is waiting, so the reader never hands
        // `onData` newer bytes before older ones.
        while true {
            let step = lock.withLock { () -> (ended: Bool, held: EarlyStream?) in
                guard !ended else { return (true, nil) }
                if let active, channelGenerations[channel] != active, early[channel]?.closed != true { return (true, nil) }
                if let held = early.removeValue(forKey: channel) { return (false, held) }
                streams[channel] = onData
                closers[channel] = onClose
                resizers[channel] = onResize
                return (false, nil)
            }
            if step.ended { onClose(); return }
            guard let held = step.held else { return }
            // In the order they came: a resize applies to the bytes after it, not before.
            for event in held.events {
                switch event {
                case .data(let data):
                    onData(data)
                    if !held.closed, let generation { credit(data.count, channel: channel, generation: generation) }
                case .resize(let cols, let rows):
                    onResize?(cols, rows)
                }
            }
            if held.closed { onClose(); return }
            // The reader may already be waiting for more, so it would not send this.
            sendOwedCredit(channel: channel)
        }
    }

    /// Counts bytes a route has taken as owed to their stream, and credits them once they reach `creditThreshold`.
    private func credit(_ bytes: Int, channel: UInt32, generation: UUID) {
        let due = lock.withLock { () -> Bool in
            guard channelGenerations[channel] == generation else { return false }
            var bytes = bytes
            if let kept = withheld[channel], kept.generation == generation, kept.bytes < Self.heldBack {
                let more = min(bytes, Self.heldBack - kept.bytes)
                withheld[channel]?.bytes += more
                bytes -= more
                if bytes == 0 { return false }
            }
            let before = owed[channel].map { $0.generation == generation ? $0.bytes : 0 } ?? 0
            owed[channel] = (generation, before + bytes)
            return before + bytes >= Self.creditThreshold
        }
        if due { sendOwedCredit(channel: channel) }
    }

    /// Keeps the first `heldBack` bytes that the stream is owed, until `payHeldBack`. Call it before `route`.
    func holdBack(channel: UInt32, generation: UUID?) {
        lock.withLock {
            guard let generation, channelGenerations[channel] == generation, withheld[channel]?.generation != generation else { return }
            withheld = withheld.filter { channelGenerations[$0.key] == $0.value.generation }
            withheld[channel] = (generation, 0)
        }
    }

    /// The stream is shown now: it gets what was kept, at once, and is credited as any other from here on.
    func payHeldBack(channel: UInt32, generation: UUID?) {
        let due = lock.withLock { () -> Bool in
            guard let kept = withheld[channel], kept.generation == generation else { return false }
            withheld[channel] = nil
            guard kept.bytes > 0, channelGenerations[channel] == kept.generation else { return false }
            let before = owed[channel].map { $0.generation == kept.generation ? $0.bytes : 0 } ?? 0
            owed[channel] = (kept.generation, before + kept.bytes)
            return true
        }
        if due { sendOwedCredit(channel: channel) }
    }

    private var owesCredit: Bool { lock.withLock { !owed.isEmpty } }

    /// Sends what is owed to `channel`, or to every stream, in one write. As in `send(_:ifActiveGeneration:)`, the
    /// generation check and the write share the lock used by close and discard.
    private func sendOwedCredit(channel: UInt32? = nil) {
        guard lock.withLock({ channel.map { owed[$0] != nil } ?? !owed.isEmpty }) else { return }
        let start = TerminalPipelineMetrics.now()
        writeLock.lock()
        defer { writeLock.unlock() }
        let acquired = TerminalPipelineMetrics.now()
        let frames = lock.withLock { () -> Data in
            var frames = Data()
            for channel in channel.map({ [$0] }) ?? Array(owed.keys) {
                guard let due = owed.removeValue(forKey: channel), channelGenerations[channel] == due.generation else { continue }
                frames.append(CoreFrame.credit(due.bytes, channel: channel).encoded())
            }
            return frames
        }
        guard !frames.isEmpty else { return }
        let encodedAt = TerminalPipelineMetrics.now()
        try? transport.write(frames)
        TerminalPipelineMetrics.shared?.interval("core-write-lock", start: start, end: acquired)
        TerminalPipelineMetrics.shared?.interval("core-frame-encode", start: acquired, end: encodedAt)
        TerminalPipelineMetrics.shared?.interval("core-write", start: encodedAt, end: TerminalPipelineMetrics.now())
    }

    /// The stream channel a reply opened, if it names one.
    static func channel(in reply: Data) -> UInt32? {
        guard let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
              let result = object["result"] as? [String: Any],
              let channel = (result["channel"] as? NSNumber)?.uint32Value, channel != 0 else { return nil }
        return channel
    }

    static func result<Result: Decodable>(_ type: Result.Type, from reply: Data) throws -> Result {
        if let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
           let error = object["error"] as? [String: Any] {
            let message = error["message"] as? String ?? "herdr-core refused the request"
            let data = error["data"] as? [String: Any]
            throw CoreProtocolError.remote(kind: data?["kind"] as? String, message: message)
        }
        return try JSONDecoder().decode(CoreReply<Result>.self, from: reply).result
    }
}

/// A stream channel's frames that arrived before `route` registered it, in order.
private struct EarlyStream {
    enum Event {
        case data(Data)
        case resize(Int, Int)
    }

    var events: [Event] = []
    var closed = false
    var presentationGeneration: UUID?

    mutating func append(data: Data) {
        if case .data(var held)? = events.last {
            // Taken out first, so the buffer is not shared and grows in place.
            events.removeLast()
            held.append(data)
            events.append(.data(held))
        } else {
            events.append(.data(data))
        }
    }
}

private struct CoreReply<Result: Decodable>: Decodable {
    let result: Result
}

/// Splits an events channel's bytes into JSON lines.
struct CoreEventLines {
    private var buffer = Data()

    mutating func append(_ data: Data) -> [CoreEvent] {
        buffer.append(data)
        var events: [CoreEvent] = []
        while let newline = buffer.firstIndex(of: 0x0a) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer = Data(buffer[(newline + 1)...])
            struct Notification: Decodable { let method: String?; let params: CoreEvent }
            if let notification = try? JSONDecoder().decode(Notification.self, from: line) {
                let event = notification.params
                let kind = notification.method.flatMap { ["lost", "restarted", "finished", "missed"].contains($0) ? $0 : nil }
                events.append(CoreEvent(seq: event.seq, type: event.type ?? kind, terminal: event.terminal, data: event.data))
            }
        }
        return events
    }
}
