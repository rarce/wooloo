import os
import XCTest
@testable import wooloo

/// The herdr-core client: frames, the handshake, calls, streams with credit, and the session
/// backend built on them, against `FakeCore`. Set WOOLOO_CORE_LIVE_HC to an `hc` executable to
/// also run against a real core, in the session named by HC_SESSION (default `wooloo-ui-test`).
final class CoreConnectionTests: XCTestCase {
    // MARK: Frames

    func testFramesRoundTripThroughThePartialDecoder() throws {
        let frames = [CoreFrame(channel: 0, kind: .data, payload: Data("{\"id\":1}".utf8)),
                      CoreFrame.credit(70_000, channel: 3),
                      CoreFrame(channel: 7, kind: .close, payload: Data())]
        let bytes = frames.map { $0.encoded() }.reduce(Data(), +)
        XCTAssertEqual(Array(bytes.prefix(9)), [0, 0, 0, 0, 0, 8, 0, 0, 0])
        var decoder = CoreFrameDecoder()
        var decoded: [CoreFrame] = []
        for byte in bytes {
            decoder.append(Data([byte]))
            while let frame = try decoder.next() { decoded.append(frame) }
        }
        XCTAssertEqual(decoded, frames)
        XCTAssertEqual(Array(decoded[1].payload), [0x70, 0x11, 0x01, 0x00])
    }

    func testResizeFrameEncodesClampedLittleEndianDimensions() {
        XCTAssertEqual(CoreFrame.resize(cols: 300, rows: 1025, channel: 9),
                       CoreFrame(channel: 9, kind: .resize, payload: Data([44, 1, 1, 4])))
        XCTAssertEqual(CoreFrame.resize(cols: -1, rows: 70000, channel: 2).payload, Data([0, 0, 255, 255]))
    }

    func testOversizedAndUnknownFramesAreRefused() {
        var decoder = CoreFrameDecoder()
        decoder.append(Data([1, 0, 0, 0, 0]) + Data([0, 0, 0, 2]))
        XCTAssertThrowsError(try decoder.next()) { XCTAssertEqual($0 as? CoreProtocolError, .frameTooLarge(32 * 1024 * 1024)) }
        var unknown = CoreFrameDecoder()
        unknown.append(Data([1, 0, 0, 0, 9, 0, 0, 0, 0]))
        XCTAssertThrowsError(try unknown.next()) { XCTAssertEqual($0 as? CoreProtocolError, .unknownFrameKind(9)) }
    }

    func testVersionGate() {
        XCTAssertTrue(CoreProtocol.version("0.1.21", isAtLeast: "0.1.21"))
        XCTAssertTrue(CoreProtocol.version("0.2.0", isAtLeast: "0.1.21"))
        XCTAssertTrue(CoreProtocol.version("0.1.22-dev", isAtLeast: "0.1.21"))
        XCTAssertFalse(CoreProtocol.version("0.1.20", isAtLeast: "0.1.21"))
        XCTAssertFalse(CoreProtocol.version("0.1", isAtLeast: "0.1.21"))
    }

    func testEventLinesSplitAcrossChunks() {
        var lines = CoreEventLines()
        let text = #"{"jsonrpc":"2.0","method":"event","params":{"seq":5,"type":"created","terminal":"t2"}}"# + "\n"
            + #"{"jsonrpc":"2.0","method":"event","params":{"seq":5}}"# + "\n"
        let bytes = Data(text.utf8)
        XCTAssertEqual(lines.append(bytes.prefix(30)), [])
        XCTAssertEqual(lines.append(bytes.dropFirst(30)), [
            CoreEvent(seq: 5, type: "created", terminal: "t2"), CoreEvent(seq: 5, type: nil, terminal: nil),
        ])
    }

    /// An event's details of an unexpected shape are dropped, never the event, which may ask
    /// for a fresh read of the tree.
    func testAnEventWithOddDetailsStillArrives() {
        var lines = CoreEventLines()
        let text = #"{"jsonrpc":"2.0","method":"event","params":{"seq":6,"type":"doc","data":"changed"}}"# + "\n"
            + #"{"jsonrpc":"2.0","method":"event","params":{"seq":7,"type":"size","terminal":"t1","data":{"cols":"x","rows":24}}}"# + "\n"
            + #"{"jsonrpc":"2.0","method":"event","params":{"seq":8,"type":"size","terminal":"t1","data":{"cols":90,"rows":30}}}"# + "\n"
            + #"{"jsonrpc":"2.0","method":"event","params":{"seq":9,"type":{"kind":"exit"},"terminal":"t1"}}"# + "\n"
        XCTAssertEqual(lines.append(Data(text.utf8)), [
            CoreEvent(seq: 6, type: "doc", terminal: nil),
            CoreEvent(seq: 7, type: "size", terminal: "t1", data: .init(cols: nil, rows: 24)),
            CoreEvent(seq: 8, type: "size", terminal: "t1", data: .init(cols: 90, rows: 30)),
            CoreEvent(seq: 9, type: "unknown", terminal: "t1"),
        ])
    }

    // MARK: Connection

    func testHandshakeSkipsALoginGreetingUntilTheBanner() throws {
        let core = FakeCore()
        core.greeting = ["Welcome to box", CoreTarget.banner]
        let connection = CoreConnection(transport: core.connect())
        let hello = try connection.open(banner: CoreTarget.banner)
        defer { connection.close() }
        XCTAssertEqual(hello.core, CoreInfo(id: "0123456789abcdef", name: "box"))
        XCTAssertEqual(core.callsTo("hello").first?.params["framed"] as? Bool, true)
        XCTAssertEqual(core.callsTo("hello").first?.params["generation"] as? Int, 1)
    }

    func testFrameFollowingHelloIsDeliveredBeforeAnotherRead() throws {
        let core = FakeCore()
        let frame = CoreFrame(channel: 7, kind: .data, payload: Data("ready".utf8))
        core.handshakeFrames = [frame]
        let connection = CoreConnection(transport: core.connect())
        try connection.open()
        defer { connection.close() }

        let received = expectation(description: "received bytes buffered by handshake")
        connection.route(channel: frame.channel, onData: { data in
            XCTAssertEqual(data, frame.payload)
            received.fulfill()
        }, onClose: {})
        wait(for: [received], timeout: 5)
    }

    func testOldOrIncompleteCoresAreRefused() {
        let old = FakeCore()
        old.version = "0.1.18"
        XCTAssertThrowsError(try CoreConnection(transport: old.connect()).open()) { error in
            XCTAssertEqual(error as? CoreProtocolError, .unsupportedCore(version: "0.1.18", missing: []))
        }
        let partial = FakeCore()
        partial.methods.removeAll { $0 == "doc.set" }
        XCTAssertThrowsError(try CoreConnection(transport: partial.connect()).open()) { error in
            XCTAssertEqual(error as? CoreProtocolError, .unsupportedCore(version: "0.1.21", missing: ["doc.set"]))
        }
    }

    func testCallsDecodeResultsAndErrors() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", argv: ["/bin/zsh"], cwd: "/src")]
        core.overrides["terminal.keep"] = { _ in nil }
        let connection = CoreConnection(transport: core.connect())
        try connection.open()
        defer { connection.close() }
        XCTAssertEqual(try connection.call("terminal.list", as: CoreListResult.self).terminals.map(\.address), ["t1"])
        XCTAssertThrowsError(try connection.callRaw("terminal.keep", ["terminal": "t1"]).decodedResult()) { error in
            XCTAssertEqual(error as? CoreProtocolError, .remote(kind: "refused", message: "refused terminal.keep"))
        }
    }

    func testStreamBytesAreCreditedAndClosesReported() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        let subscribed = try connection.call("events.subscribe", as: CoreSubscribeResult.self)
        let channel = try XCTUnwrap(subscribed.channel)
        let received = expectation(description: "event")
        let ended = expectation(description: "closed")
        var events: [CoreEvent] = []
        var lines = CoreEventLines()
        let taken = Counter()
        connection.route(channel: channel, onData: { data in
            taken.add(data.count)
            events += lines.append(data)
            if !events.isEmpty { received.fulfill() }
        }, onClose: { ended.fulfill() })
        server.emit(type: "created", terminal: "t2")
        wait(for: [received], timeout: 5)
        // Before the end: a closed stream is not credited what it was still owed.
        let deadline = Date().addingTimeInterval(5)
        while core.lock.withLock({ server.credits[channel] ?? 0 }) < taken.value, Date() < deadline { usleep(2_000) }
        XCTAssertGreaterThan(taken.value, 0)
        XCTAssertEqual(core.lock.withLock { server.credits[channel] }, taken.value)
        server.closeChannel(channel)
        wait(for: [ended], timeout: 5)
        XCTAssertEqual(events.first?.type, "created")
    }

    /// Core sends an attach's replay right after the reply, and the reader may handle it before
    /// the caller routes the channel: those bytes, a size and an end wait for `route`.
    func testStreamFramesBeforeTheRouteAreKeptInOrder() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        let attached = try connection.call("terminal.attach", ["terminal": "t1", "cols": 80, "rows": 24],
                                           as: CoreAttachResult.self, presentation: true)
        server.send(Data("replay ".utf8), on: attached.channel)
        server.sendResize(cols: 100, rows: 30, on: attached.channel)
        server.send(Data("screen".utf8), on: attached.channel)
        // A probe stream's frame comes after them: once it is in, theirs were read.
        let probe = try connection.call("terminal.attach", ["terminal": "t1", "cols": 80, "rows": 24],
                                        as: CoreAttachResult.self)
        let probed = expectation(description: "probe")
        connection.route(channel: probe.channel, onData: { _ in probed.fulfill() }, onClose: {})
        server.send(Data("p".utf8), on: probe.channel)
        wait(for: [probed], timeout: 5)
        XCTAssertNil(core.lock.withLock { server.credits[attached.channel] }, "Bytes nobody took yet are not credited, so Core holds the rest")

        var received = Data()
        var order: [String] = []
        let more = expectation(description: "later bytes")
        connection.route(channel: attached.channel, onData: { data in
            received.append(data)
            order.append(String(decoding: data, as: UTF8.self))
            if received.count == 17 { more.fulfill() }
        }, onClose: {}, onResize: { order.append("\($0)x\($1)") })
        XCTAssertEqual(connection.presentationBytesReceived, 13)
        XCTAssertEqual(order, ["replay ", "100x30", "screen"], "A resize applies between the bytes around it")
        let deadline = Date().addingTimeInterval(5)
        while core.lock.withLock({ server.credits[attached.channel] ?? 0 }) < 13, Date() < deadline { usleep(10_000) }
        XCTAssertEqual(core.lock.withLock { server.credits[attached.channel] }, 13, "Handed-over bytes are credited")
        server.send(Data(" new".utf8), on: attached.channel)
        wait(for: [more], timeout: 5)
        XCTAssertEqual(String(decoding: received, as: UTF8.self), "replay screen new")
        XCTAssertEqual(connection.presentationBytesReceived, received.count)

        let early = try connection.call("terminal.attach", ["terminal": "t1", "cols": 80, "rows": 24],
                                        as: CoreAttachResult.self)
        server.send(Data("x".utf8), on: early.channel)
        server.closeChannel(early.channel)
        // Frames arrive in order: once "y" is in, the early channel's frames were read.
        let after = expectation(description: "a frame after the close")
        connection.route(channel: attached.channel, onData: { if $0 == Data("y".utf8) { after.fulfill() } }, onClose: {})
        server.send(Data("y".utf8), on: attached.channel)
        wait(for: [after], timeout: 5)
        var earlyBytes = Data()
        var closed = false
        connection.route(channel: early.channel, onData: { earlyBytes.append($0) }, onClose: { closed = true })
        XCTAssertEqual(String(decoding: earlyBytes, as: UTF8.self), "x")
        XCTAssertTrue(closed, "A stream that ended before its route reports the end")
    }

    /// An attach that timed out may still open a stream once Core answers: nothing would read
    /// it, so it is closed, and what it sends is not kept.
    func testAStreamFromATimedOutAttachIsClosed() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        core.heldReplies = ["terminal.attach"]
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        XCTAssertThrowsError(try connection.call("terminal.attach", ["terminal": "t1", "cols": 80, "rows": 24],
                                                 as: CoreAttachResult.self, timeout: 0.1)) {
            XCTAssertEqual($0 as? CoreProtocolError, .timedOut("terminal.attach"))
        }
        let channel = try XCTUnwrap(server.attachChannels.first)
        server.releaseReplies()
        server.send(Data("late".utf8), on: channel)
        let deadline = Date().addingTimeInterval(5)
        while !server.recordedFrames().contains(where: { $0.channel == channel && $0.kind == .close }), Date() < deadline {
            usleep(10_000)
        }
        XCTAssertTrue(server.recordedFrames().contains { $0.channel == channel && $0.kind == .close })
        // Frames arrive in order: once a later call is answered, "late" was read and dropped.
        core.update { $0.heldReplies = [] }
        _ = try connection.call("terminal.list", as: CoreListResult.self)
        var received = Data()
        connection.route(channel: channel, onData: { received.append($0) }, onClose: {})
        XCTAssertTrue(received.isEmpty, "A closed stream's bytes are not kept for a route")
    }

    func testCallsThatWereBegunAreAnsweredInAnyOrder() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1"), CoreTerminal(address: "t2")]
        core.heldReplies = ["terminal.attach"]
        let server = core.connect(), connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        let told = ["t1", "t2", "t3"].map { XCTestExpectation(description: $0) }
        let calls = try zip(["t1", "t2", "t1"], told).map { terminal, told in
            try connection.begin("terminal.attach", ["terminal": terminal, "cols": 80, "rows": 24]) { told.fulfill() }
        }
        XCTAssertNil(try connection.take(calls[0], as: CoreAttachResult.self), "Not answered yet")
        server.releaseReply(1)
        wait(for: [told[1]], timeout: 5)
        XCTAssertNil(try connection.take(calls[0], as: CoreAttachResult.self))
        let (second, generation) = try XCTUnwrap(try connection.take(calls[1], as: CoreAttachResult.self))
        XCTAssertEqual(second.terminal.address, "t2")
        XCTAssertEqual(connection.channelGeneration(second.channel), generation)
        server.releaseReply(0)
        wait(for: [told[0]], timeout: 5)
        XCTAssertEqual(try connection.take(calls[0], as: CoreAttachResult.self)?.result.terminal.address, "t1")
        // The connection ends under the last one.
        server.close()
        wait(for: [told[2]], timeout: 5)
        XCTAssertThrowsError(try connection.take(calls[2], as: CoreAttachResult.self)) { XCTAssertEqual($0 as? CoreProtocolError, .closed) }
    }

    /// As `open`, a call that was begun is given up after its time, and the stream that a late answer opens is closed.
    func testACallThatWasBegunTimesOut() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        core.heldReplies = ["terminal.attach"]
        let server = core.connect(), connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        let call = try connection.begin("terminal.attach", ["terminal": "t1", "cols": 80, "rows": 24], timeout: 0.05, onReply: {})
        usleep(60_000)
        XCTAssertThrowsError(try connection.take(call, as: CoreAttachResult.self)) {
            XCTAssertEqual($0 as? CoreProtocolError, .timedOut("terminal.attach"))
        }
        let channel = try XCTUnwrap(server.attachChannels.first)
        server.releaseReplies()
        let deadline = Date().addingTimeInterval(5)
        while !server.recordedFrames().contains(where: { $0.channel == channel && $0.kind == .close }), Date() < deadline { usleep(10_000) }
        XCTAssertTrue(server.recordedFrames().contains { $0.channel == channel && $0.kind == .close })
    }

    /// A call that is not to be cancelled times out as it always did: nothing else is sent, and the
    /// answer that comes late is dropped, not taken for a later call's.
    func testACallWithoutCancellingTimesOutAsBefore() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        core.holdsSends = true
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        let started = Date()
        XCTAssertThrowsError(try connection.callRaw("terminal.send", ["terminal": "t1", "text": "x"], timeout: 0.5)) {
            XCTAssertEqual($0 as? CoreProtocolError, .timedOut("terminal.send"))
        }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.5)
        XCTAssertTrue(core.callsTo("$/cancelRequest").isEmpty)
        // Later calls are answered by their own ids.
        XCTAssertEqual(try connection.call("terminal.list", as: CoreListResult.self).terminals.map(\.address), ["t1"])
    }

    /// With `cancelling`, a call that outlasts its timeout is cancelled by its id and its answer awaited.
    func testACancelledCallIsAnsweredOnTheSameConnection() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        core.holdsSends = true
        core.cancellation = .cancelsTheSend
        let connection = CoreConnection(transport: core.connect())
        try connection.open()
        defer { connection.close() }
        XCTAssertThrowsError(try connection.callRaw("terminal.send", ["terminal": "t1", "text": "x"], timeout: 0.3, cancelling: 5)
            .decodedResult()) {
            XCTAssertEqual($0 as? CoreProtocolError, .remote(kind: "cancelled", message: "send cancelled before typing"))
        }
        XCTAssertEqual(core.callsTo("$/cancelRequest").count, 1)
        XCTAssertNotNil(core.callsTo("$/cancelRequest").first?.params["id"] as? Int)
        // The id is spent: the next call, on the same connection, gets its own answer.
        XCTAssertEqual(try connection.call("terminal.list", as: CoreListResult.self).terminals.map(\.address), ["t1"])
    }

    /// A call the cancel does not move times out after the grace, and its late answer is dropped.
    func testACancelThatIsNotAnsweredTimesOutAfterTheGrace() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        core.holdsSends = true
        core.cancellation = .ignored
        let connection = CoreConnection(transport: core.connect())
        try connection.open()
        defer { connection.close() }
        let started = Date()
        XCTAssertThrowsError(try connection.callRaw("terminal.send", ["terminal": "t1", "text": "x"], timeout: 0.3, cancelling: 0.5)) {
            XCTAssertEqual($0 as? CoreProtocolError, .timedOut("terminal.send"))
        }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.8)
        XCTAssertEqual(core.callsTo("$/cancelRequest").count, 1)
    }

    /// A reply that opens a stream but does not decode (here, a subscription without its seq
    /// and terminals) closes that stream: nothing would ever read it.
    func testAStreamFromAReplyThatDoesNotDecodeIsClosed() throws {
        let core = FakeCore()
        core.overrides["events.subscribe"] = { _ in ["channel": 7] }
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        XCTAssertThrowsError(try connection.call("events.subscribe", as: CoreSubscribeResult.self))
        XCTAssertTrue(server.recordedFrames().contains { $0.channel == 7 && $0.kind == .close })
    }

    /// Discarding a stream Core already closed sends nothing more.
    func testDiscardingAClosedStreamSendsNoClose() throws {
        let core = FakeCore()
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        server.closeChannel(9)
        // Frames arrive in order: once a later call is answered, the close was read.
        _ = try connection.call("terminal.list", as: CoreListResult.self)
        connection.discard(channel: 9)
        _ = try connection.call("terminal.list", as: CoreListResult.self)
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == 9 && $0.kind == .close })
    }

    func testAnEndedConnectionFailsCalls() throws {
        let core = FakeCore()
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        server.close()
        let deadline = Date().addingTimeInterval(5)
        while !connection.isClosed, Date() < deadline { usleep(10_000) }
        XCTAssertTrue(connection.isClosed)
        XCTAssertThrowsError(try connection.callRaw("terminal.list")) { XCTAssertEqual($0 as? CoreProtocolError, .closed) }
    }

    // MARK: Session backend

    private func backend(_ core: FakeCore, layoutStore: CoreLayoutStore = .wooloo,
                         now: @escaping @Sendable () -> Date = { Date() },
                         folders: CoreFolders = present,
                         crewHubRole: @escaping @Sendable (String, String) -> String? = { _, _ in nil }) -> CoreSessionBackend {
        CoreSessionBackend(target: .local(hc: "/usr/local/bin/hc", session: "wooloo-ui-test"),
                           layoutStore: { layoutStore },
                           makeTransport: { _ in core.connect() }, now: now, folders: folders, crewHubRole: crewHubRole)
    }

    /// This Mac's folders, except that the made-up paths the tests use count as there.
    private static var present: CoreFolders {
        var folders = CoreFolders.local
        folders.exists = { _ in true }
        return folders
    }

    private final class TestClock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }

    /// The folders a test has deleted, read from the backend's threads.
    private final class GoneFolders: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: Set<String> = []
        func set(_ paths: Set<String>) { lock.withLock { self.paths = paths } }
        func contains(_ path: String) -> Bool { lock.withLock { paths.contains(path) } }
    }

    /// A shared layout with `t1`, and loose terminals labelled for the Space `X`.
    private func coreWithTerminalsToAdopt(_ addresses: [String]) -> FakeCore {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a")] + addresses.map {
            CoreTerminal(address: $0, cwd: "/src/x", labels: [HerdrAppStructure.spaceLabel: "X"])
        }
        core.documents[HerdrAppStructure.documentName] =
            (sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"]]]), 1)
        return core
    }

    private func structure(_ core: FakeCore) -> CoreStructure? {
        core.lock.withLock { CoreStructure.decode(core.documents[CoreStructure.documentName]?.value ?? nil) }
    }

    func testLooseTerminalsShowInUnfiledWithTheirAgents() throws {
        let core = FakeCore()
        core.terminals = [
            CoreTerminal(address: "t1", argv: ["/bin/zsh"], cols: 120, rows: 40, cwd: "/src/app"),
            CoreTerminal(address: "t2", argv: ["claude"], cwd: "/src/app", labels: ["wooloo.name": "review"],
                         status: CoreStatus(state: "blocked", app: "claude", msg: "Allow edit?", title: nil), turn: 3),
            CoreTerminal(address: "t3", argv: ["make"], state: "finished"),
            CoreTerminal(address: "vps/t1", argv: ["sh"]),
        ]
        let snapshot = try backend(core).snapshot()
        XCTAssertEqual(snapshot.workspaces.map(\.workspaceID), [CoreStructure.unfiledID])
        XCTAssertEqual(snapshot.tabs.map(\.tabID), ["tab-t1", "tab-t2"])
        XCTAssertEqual(snapshot.tabs.map(\.label), ["zsh", "review"])
        XCTAssertEqual(snapshot.layouts.first?.area, HerdrRect(x: 0, y: 0, width: 120, height: 40))
        let agent = try XCTUnwrap(snapshot.agents.first)
        XCTAssertEqual(agent.paneID, "t2")
        XCTAssertEqual(agent.agentStatus, "blocked")
        XCTAssertEqual(agent.stateChangeSeq, 3)
        XCTAssertNil(core.documents[CoreStructure.documentName], "Reading never writes the document")
    }

    func testSpacesTabsAndSplitsAreWrittenToTheDocument() throws {
        let core = FakeCore()
        let backend = backend(core)
        let space = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/api", label: nil))
        XCTAssertEqual(core.callsTo("terminal.run").first?.params["labels"] as? [String: String],
                       [CoreStructure.spaceLabel: space, "herdr.seen": "0"])
        var arranged = try XCTUnwrap(structure(core))
        XCTAssertEqual(arranged.spaces.map(\.name), ["api"])
        XCTAssertEqual(arranged.spaces.first?.folder, "/src/api")
        let tab = try backend.create(.tab(spaceID: space, cwd: nil))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/src/api", "New tabs start in the Space's folder")
        try backend.perform(.splitPane(spaceID: space, paneID: "t2", direction: "down"))
        arranged = try XCTUnwrap(structure(core))
        XCTAssertEqual(arranged.spaces.first?.tabs.map(\.id).last, tab)
        XCTAssertEqual(arranged.spaces.first?.tabs.last?.root,
                       .split(.down, ratio: 0.5, first: .terminal("t2"), second: .terminal("t3")))
        XCTAssertTrue(core.callsTo("terminal.run").allSatisfy { $0.params["keep"] as? Bool == true },
                      "A Space, tab or split created by wooloo can recover its shell after a core stop")
        let afterSplit = try backend.snapshot()
        XCTAssertEqual(afterSplit.focusedPaneID, "t3", "The window follows the new pane")
        XCTAssertNil(try backend.snapshot().focusedPaneID, "only once")
        try backend.perform(.renameTab(tabID: tab, label: "logs"))
        try backend.perform(.renameSpace(spaceID: space, label: "API"))
        try backend.setSplitRatio(tabID: tab, path: [], ratio: 0.25)
        arranged = try XCTUnwrap(structure(core))
        XCTAssertEqual(arranged.spaces.first?.name, "API")
        XCTAssertEqual(arranged.spaces.first?.tabs.last?.name, "logs")
        XCTAssertEqual(arranged.spaces.first?.tabs.last?.root,
                       .split(.down, ratio: 0.25, first: .terminal("t2"), second: .terminal("t3")))
        try backend.perform(.closeTab(tabID: tab))
        XCTAssertEqual(Set(core.callsTo("terminal.kill").compactMap { $0.params["terminal"] as? String }), ["t2", "t3"])
        XCTAssertEqual(try XCTUnwrap(structure(core)).spaces.first?.tabs.count, 1)
    }

    /// #355: a Space opened from one whose folder was deleted starts elsewhere, not where no
    /// shell can start.
    func testNewSpaceSkipsASourceFolderThatIsGone() throws {
        let core = FakeCore()
        let gone = CoreFolders(home: { "/Users/me" }, top: { _ in nil }, exists: { $0 != "/src/gone" })
        let backend = backend(core, folders: gone)
        let source = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/gone", label: nil))
        _ = try backend.create(.space(sourceSpaceID: source, cwd: nil, label: nil))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/Users/me",
                       "With the Space's folder and its shell's both gone, the home folder")
        core.update { $0.terminals[0].foreground = .init(cwd: "/src/other") }
        _ = try backend.create(.space(sourceSpaceID: source, cwd: nil, label: nil))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/src/other",
                       "The shell's folder, when only the Space's is gone")
        let unknown = CoreFolders(home: { "/Users/me" }, top: { _ in nil })
        let remote = self.backend(core, folders: unknown)
        _ = try remote.create(.space(sourceSpaceID: source, cwd: nil, label: nil))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/src/gone",
                       "A folder not known to be gone is still used")
    }

    /// #382: a new tab in a Space whose folder was deleted starts elsewhere too, and both new
    /// Spaces and new tabs report the folder they skipped.
    func testNewTabSkipsDefaultFoldersThatAreGoneAndReportsIt() throws {
        let core = FakeCore()
        let gone = GoneFolders()
        let folders = CoreFolders(home: { "/Users/me" }, top: { _ in nil }, exists: { !gone.contains($0) })
        let backend = backend(core, folders: folders)
        let space = try backend.open(.space(sourceSpaceID: nil, cwd: "/src/app", label: nil))
        XCTAssertNil(space.fallback, "A chosen folder is used as given")

        var tab = try backend.open(.tab(spaceID: space.id, cwd: nil))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/src/app")
        XCTAssertNil(tab.fallback, "No notice while the first default folder is there")

        gone.set(["/src/app"])
        tab = try backend.open(.tab(spaceID: space.id, cwd: nil))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/Users/me",
                       "With the Space's folder and its shell's gone, the home folder")
        XCTAssertEqual(tab.fallback, FolderFallback(missing: "/src/app", used: "/Users/me"))

        core.update { $0.terminals[0].foreground = .init(cwd: "/src/app/sub") }
        gone.set(["/src/app/sub"])
        tab = try backend.open(.tab(spaceID: space.id, cwd: nil))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/src/app",
                       "The Space's folder, when only the shell's is gone")
        XCTAssertEqual(tab.fallback, FolderFallback(missing: "/src/app/sub", used: "/src/app"))

        tab = try backend.open(.tab(spaceID: space.id, cwd: "/src/app/sub"))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/src/app/sub",
                       "A folder chosen for the tab is not second-guessed")
        XCTAssertNil(tab.fallback)

        gone.set(["/src/app", "/src/app/sub"])
        let opened = try backend.open(.space(sourceSpaceID: space.id, cwd: nil, label: nil))
        XCTAssertEqual(opened.fallback, FolderFallback(missing: "/src/app", used: "/Users/me"),
                       "A new Space beside it reports the skipped folder as well")
    }

    func testNewTabFollowsRootTerminalAfterChangingDirectory() throws {
        let core = FakeCore()
        let backend = backend(core)
        let space = try backend.create(.space(sourceSpaceID: nil, cwd: "/home/user", label: nil))
        _ = try backend.create(.tab(spaceID: space, cwd: "/other"))
        core.update { $0.terminals[0].foreground = .init(cwd: "/home/user/project") }
        _ = try backend.create(.tab(spaceID: space, cwd: nil))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/home/user/project")
    }

    func testNewWorktreeTabsUseCheckoutUnlessDirectoryIsExplicit() throws {
        let core = FakeCore()
        let backend = backend(core)
        let space = try backend.create(.worktreeSpace(checkout: "/src/feature", repository: "/src/main"))
        core.update { $0.terminals[0].foreground = .init(cwd: "/src/feature/subdir") }
        _ = try backend.create(.tab(spaceID: space, cwd: nil))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/src/feature")
        _ = try backend.create(.tab(spaceID: space, cwd: "/other"))
        XCTAssertEqual(core.callsTo("terminal.run").last?.params["cwd"] as? String, "/other")
    }

    func testNewTabInClosedSpaceDoesNotStartAShell() throws {
        let core = FakeCore()
        let backend = backend(core)
        XCTAssertThrowsError(try backend.create(.tab(spaceID: "gone", cwd: "/tmp")))
        XCTAssertTrue(core.callsTo("terminal.run").isEmpty)
    }

    func testClosingUnfiledWhileANewTabStartsCleansUpItsShell() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        let backend = backend(core)
        core.overrides["terminal.run"] = { [unowned core] _ in
            core.terminals = [CoreTerminal(address: "t2")]
            return ["address": "t2", "state": "live"]
        }
        XCTAssertThrowsError(try backend.create(.tab(spaceID: CoreStructure.unfiledID, cwd: nil)))
        XCTAssertEqual(core.callsTo("terminal.kill").map { $0.params["terminal"] as? String }, ["t2"])
        XCTAssertTrue(try backend.snapshot().panes.isEmpty)
    }

    func testConcurrentNewTabsCannotKeepClosedUnfiledAlive() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        core.heldReplies = ["terminal.run"]
        var servers: [FakeCoreServer] = []
        var finished: [XCTestExpectation] = []
        for count in 1...2 {
            let window = backend(core)
            let done = expectation(description: "Window \(count) detects the closed Space")
            finished.append(done)
            Thread {
                defer { done.fulfill() }
                do {
                    _ = try window.create(.tab(spaceID: CoreStructure.unfiledID, cwd: nil))
                    XCTFail("A pending tab kept Unfiled alive")
                } catch {
                    XCTAssertEqual(error as? WorkspaceFileError,
                                   .message("The Space was closed before the tab could be opened."))
                }
            }.start()
            let deadline = Date().addingTimeInterval(3)
            while core.callsTo("terminal.run").count < count, Date() < deadline { usleep(1_000) }
            XCTAssertEqual(core.callsTo("terminal.run").count, count)
            servers.append(try XCTUnwrap(core.lock.withLock { core.connections.last }))
        }

        // The second window saw the first shell before starting its own. Let it attempt
        // placement first, while the first window's shell still appears in Unfiled.
        try backend(core).perform(.closePane(paneID: "t1"))
        for index in [1, 0] {
            servers[index].releaseReplies()
            wait(for: [finished[index]], timeout: 3)
        }
        XCTAssertEqual(core.callsTo("terminal.kill").compactMap { $0.params["terminal"] as? String },
                       ["t1", "t3", "t2"])
        XCTAssertTrue(try backend(core).snapshot().panes.isEmpty)
    }

    func testAWorktreeCheckoutHasOneSpace() throws {
        let core = FakeCore()
        let backend = backend(core)
        let space = try backend.create(.worktreeSpace(checkout: "/src/app-feature", repository: "/src/app"))
        XCTAssertEqual(structure(core)?.worktrees, [space: "/src/app-feature"])
        XCTAssertEqual(try backend.snapshot().workspaces.first { $0.workspaceID == space }?.worktree?.checkoutPath,
                       "/src/app-feature")
        // Another window opening the same checkout, before its own snapshot shows the Space.
        XCTAssertEqual(try backend.create(.worktreeSpace(checkout: "/src/app-feature", repository: "/src/app")), space)
        XCTAssertEqual(core.callsTo("terminal.run").count, 1, "The checkout's Space is reused")
        let plain = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/app-feature", label: nil))
        XCTAssertNotEqual(plain, space)
        XCTAssertNil(try backend.snapshot().workspaces.first { $0.workspaceID == plain }?.worktree,
                     "A plain Space in the same folder is not a worktree Space")
        // Its shell ends; the next write leaves the Space and its checkout out of the document.
        core.update { $0.terminals[0] = CoreTerminal(address: "t1", argv: ["/bin/zsh"], state: "finished") }
        _ = try backend.create(.tab(spaceID: plain, cwd: nil))
        XCTAssertEqual(structure(core)?.worktrees, [:], "A closed worktree Space leaves the document")
    }

    func testAWorktreeAdoptsASpaceAlreadyOpenOnItsFolder() throws {
        let core = FakeCore()
        let backend = backend(core)
        let plain = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/app-feature", label: nil))
        XCTAssertEqual(try backend.create(.worktreeSpace(checkout: "/src/app-feature", repository: "/src/app")), plain)
        XCTAssertEqual(core.callsTo("terminal.run").count, 1, "No second shell on the checkout")
        XCTAssertEqual(structure(core)?.worktrees, [plain: "/src/app-feature"])
    }

    func testTwoWindowsOpeningOneWorktreeAtOnceShareOneSpace() throws {
        let core = FakeCore()
        let backend = backend(core)
        let checkout = "/src/app-feature"
        let other = CoreStructure(spaces: [.init(id: "w", name: "app-feature", folder: checkout,
                                                 tabs: [.init(id: "x", name: nil, root: .terminal("t1"))])],
                                  worktrees: ["w": checkout])
        // Another window records its Space while this window's shell starts.
        core.update { core in
            core.overrides["terminal.run"] = { [unowned core] params in
                let started = CoreTerminal(address: "t2", cwd: checkout, labels: params["labels"] as? [String: String] ?? [:])
                core.terminals = [CoreTerminal(address: "t1", cwd: checkout), started]
                core.documents[CoreStructure.documentName] = (value: other.encoded(over: nil) as Any?, version: 1)
                return ["address": "t2", "cwd": checkout, "state": "live"]
            }
        }
        XCTAssertEqual(try backend.create(.worktreeSpace(checkout: checkout, repository: "/src/app")), "w")
        XCTAssertEqual(structure(core)?.spaces.map(\.id), ["w"])
        XCTAssertEqual(structure(core)?.worktrees, ["w": checkout])
        XCTAssertEqual(core.callsTo("terminal.kill").first?.params["terminal"] as? String, "t2",
                       "The shell this window started is closed")
        XCTAssertEqual(core.lock.withLock { core.documents[CoreStructure.documentName]?.version }, 1,
                       "The other window's document already says it all, so nothing is written")
    }

    func testWorktreeAdoptsAPlainSpaceThatAppearsWhileStartingItsShell() throws {
        let core = FakeCore()
        let backend = backend(core)
        let checkout = "/src/feature"
        let other = CoreStructure(spaces: [.init(id: "existing", name: "Feature", folder: checkout,
                                                 tabs: [.init(id: "tab", name: nil, root: .terminal("t1"))])])
        core.update { core in
            core.overrides["terminal.run"] = { [unowned core] _ in
                core.terminals = [CoreTerminal(address: "t1", cwd: checkout), CoreTerminal(address: "t2", cwd: checkout)]
                core.documents[CoreStructure.documentName] = (other.encoded(over: nil), 1)
                return ["address": "t2", "cwd": checkout, "state": "live"]
            }
        }
        XCTAssertEqual(try backend.create(.worktreeSpace(checkout: checkout, repository: "/src/main")), "existing")
        XCTAssertEqual(structure(core)?.spaces, other.spaces)
        XCTAssertEqual(structure(core)?.worktrees, ["existing": checkout])
        XCTAssertEqual(core.callsTo("terminal.kill").first?.params["terminal"] as? String, "t2")
    }

    func testAWorktreeSpacesOnlyTabTakesTheCheckoutToANewSpace() throws {
        let core = FakeCore()
        let backend = backend(core)
        let space = try backend.create(.worktreeSpace(checkout: "/src/app-feature", repository: "/src/app"))
        let tab = try XCTUnwrap(structure(core)?.spaces.first { $0.id == space }?.tabs.first?.id)
        let pane = try backend.moveTab(tab, toSpace: nil, lastTabWasChecked: true, checkpoint: {})
        XCTAssertNotEqual(pane.spaceID, space)
        XCTAssertEqual(structure(core)?.worktrees, [pane.spaceID: "/src/app-feature"])
    }

    func testMovesRearrangeTheDocument() throws {
        let core = FakeCore()
        let backend = backend(core)
        let first = try backend.create(.space(sourceSpaceID: nil, cwd: "/a", label: "a"))
        let second = try backend.create(.space(sourceSpaceID: nil, cwd: "/b", label: "b"))
        try backend.moveSpace(second, beside: first, after: false, checkpoint: {})
        XCTAssertEqual(try XCTUnwrap(structure(core)).spaces.map(\.name), ["b", "a"])
        let extra = try backend.create(.tab(spaceID: first, cwd: nil))
        let moved = try backend.moveTab(extra, toSpace: second, lastTabWasChecked: false, checkpoint: {})
        XCTAssertEqual(moved.spaceID, second)
        XCTAssertEqual(moved.id, "t3")
        let only = try XCTUnwrap(structure(core).flatMap { arranged in arranged.tab(of: "t1").map { arranged.spaces[$0.space].tabs[$0.tab].id } })
        XCTAssertThrowsError(try backend.moveTab(only, toSpace: second, lastTabWasChecked: false, checkpoint: {}),
                             "Taking a Space's last tab without the documents check is refused")
        try backend.movePane("t3", to: .beside(targetPaneID: "t2", tabID: "", split: "right", swapAfter: true,
                                               detachFirst: true), checkpoint: {})
        let arranged = try XCTUnwrap(structure(core))
        XCTAssertEqual(arranged.spaces.map(\.name), ["b", "a"])
        XCTAssertEqual(arranged.spaces.first?.tabs.count, 1, "The tab the pane left was empty and is gone")
        XCTAssertEqual(arranged.spaces.first?.tabs.first?.root,
                       .split(.right, ratio: 0.5, first: .terminal("t3"), second: .terminal("t2")))
        try backend.movePane("t3", to: .newTab, checkpoint: {})
        XCTAssertEqual(try XCTUnwrap(structure(core)).spaces.first?.tabs.map(\.root), [.terminal("t2"), .terminal("t3")])
    }

    func testAConflictingWriteIsRetriedOnTheNewerDocument() throws {
        let core = FakeCore()
        let backend = backend(core)
        let space = try backend.create(.space(sourceSpaceID: nil, cwd: "/a", label: "a"))
        var raced = false
        core.overrides["doc.get"] = { [unowned core] params in
            // Another client renames the Space between this read and the write that follows.
            let document = core.documents[CoreStructure.documentName]!
            if !raced, var value = CoreStructure.decode(document.value) {
                raced = true
                value.spaces[0].name = "renamed elsewhere"
                core.documents[CoreStructure.documentName] = (value.encoded(over: document.value), document.version + 1)
                return ["value": document.value ?? NSNull(), "version": document.version]
            }
            return ["value": core.documents[CoreStructure.documentName]?.value ?? NSNull(),
                    "version": core.documents[CoreStructure.documentName]?.version ?? 0]
        }
        _ = try backend.create(.tab(spaceID: space, cwd: nil))
        let arranged = try XCTUnwrap(structure(core))
        XCTAssertEqual(arranged.spaces.first?.name, "renamed elsewhere", "The other client's change is kept")
        XCTAssertEqual(arranged.spaces.first?.tabs.count, 2, "and this one is applied on top")
    }

    func testTheAppsSpacesAreShownAndOnlyAdoptedWhenChanged() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/web"), CoreTerminal(address: "t2", cwd: "/src/api")]
        let app: [String: Any] = ["spaces": [
            ["id": "s1", "name": "web", "tabs": [["id": "a", "root": ["type": "block", "content": ["terminal": "t1"]]]]],
            ["id": "s2", "name": "api", "tabs": [["id": "b", "root": ["type": "block", "content": ["terminal": "t2"]]]]],
        ]]
        core.documents[HerdrAppStructure.documentName] = (app, 4)
        let backend = backend(core)
        XCTAssertEqual(try backend.snapshot().workspaces.map(\.label), ["web", "api"])
        let mine = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/docs", label: "docs"))
        XCTAssertEqual(try XCTUnwrap(structure(core)).spaces.map(\.id), [mine], "Untouched app Spaces are not copied")
        try backend.perform(.renameSpace(spaceID: "app:s2", label: "API"))
        XCTAssertEqual(try XCTUnwrap(structure(core)).spaces.map(\.name), ["docs", "API"], "A changed one is wooloo's from then on")
        XCTAssertEqual(try backend.snapshot().workspaces.map(\.label), ["docs", "API", "web"])
        _ = try backend.create(.tab(spaceID: mine, cwd: nil))
        XCTAssertEqual(try XCTUnwrap(structure(core)).spaces.map(\.name), ["docs", "API"],
                       "A later write elsewhere keeps the adopted Space")
        XCTAssertTrue(core.callsTo("doc.set").allSatisfy { $0.params["name"] as? String == CoreStructure.documentName },
                      "The app's document is never written")
        XCTAssertEqual(core.documents[HerdrAppStructure.documentName]?.version, 4)
    }

    func testATerminalTheAppHasNotPlacedYetIsNotSavedInUnfiled() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/web", labels: [HerdrAppStructure.spaceLabel: "s5"])]
        let backend = backend(core)
        XCTAssertEqual(try backend.snapshot().workspaces.map(\.workspaceID), [CoreStructure.unfiledID])
        let mine = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/docs", label: "docs"))
        XCTAssertEqual(try XCTUnwrap(structure(core)).spaces.map(\.id), [mine], "Unfiled is not written")
        let app: [String: Any] = ["spaces": [
            ["id": "s5", "name": "web", "tabs": [["id": "a", "root": ["type": "block", "content": ["terminal": "t1"]]]]],
        ]]
        core.documents[HerdrAppStructure.documentName] = (app, 1)
        XCTAssertEqual(try backend.snapshot().workspaces.map(\.workspaceID), [mine, "app:s5"],
                       "Once the app places it, it shows in the app's Space")
    }

    func testRepeatedConflictsSayAnotherClientKeptChangingTheLayout() throws {
        let core = FakeCore()
        let newer: [String: Any] = ["schema": 1, "spaces": [Any]()]
        core.documents[CoreStructure.documentName] = (newer, 3)
        // Every read is stale, as when another client writes between each read and write.
        let stale: [String: Any] = ["value": NSNull(), "version": 0]
        core.overrides["doc.get"] = { _ in stale }
        XCTAssertThrowsError(try backend(core).create(.space(sourceSpaceID: nil, cwd: "/src/docs", label: nil))) {
            XCTAssertEqual($0 as? CoreProtocolError,
                           .remote(kind: "conflict", message: "Another client kept changing the layout. Try again."))
        }
        XCTAssertEqual(core.callsTo("doc.set").count, 3)
    }

    func testSeenTurnsAreOnlyRaised() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", labels: ["herdr.seen": "5"], turn: 4),
                          CoreTerminal(address: "t2", turn: 7)]
        let backend = backend(core)
        try backend.markSeen("t1")
        try backend.markSeen("t2")
        XCTAssertEqual(core.callsTo("terminal.label").count, 1)
        XCTAssertEqual(core.callsTo("terminal.label").first?.params["labels"] as? [String: String], ["herdr.seen": "7"])
    }

    func testPinsAndUnreadMarksAreSharedLabels() throws {
        let core = FakeCore()
        let status = CoreStatus(state: "idle", app: "claude", msg: nil, title: nil)
        core.terminals = [CoreTerminal(address: "t1", labels: ["herdr.seen": "4"], status: status, turn: 4),
                          CoreTerminal(address: "t2", labels: ["wooloo.name": "reviewer"], status: status, turn: 0)]
        let backend = backend(core)
        try backend.setPinned("t1", true)
        try backend.markUnread("t1")
        try backend.markUnread("t2")
        XCTAssertEqual(core.callsTo("terminal.label").compactMap { $0.params["labels"] as? [String: String] },
                       [["herdr.pinned": "1"], ["herdr.seen": "3"]], "Turn 0 has nothing to mark unread")
        let agents = try backend.snapshot().agents
        XCTAssertEqual(agents.first { $0.paneID == "t1" }?.pinned, true)
        XCTAssertEqual(agents.first { $0.paneID == "t1" }?.agentStatus, "done", "Unread again")
        XCTAssertEqual(agents.first { $0.paneID == "t2" }?.displayName, "reviewer", "A renamed agent shows its name")
        try backend.setPinned("t1", false)
        XCTAssertEqual(try backend.snapshot().agents.first { $0.paneID == "t1" }?.pinned, false)
    }

    func testSharedAgentNamesAreTheAppsPaneTitles() throws {
        let core = FakeCore()
        let status = CoreStatus(state: "idle", app: "claude", msg: nil, title: nil)
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a", status: status, turn: 0),
                          CoreTerminal(address: "t2", cwd: "/src/a", labels: ["wooloo.name": "old"], status: status, turn: 0),
                          CoreTerminal(address: "t3", cwd: "/src/a", status: status, turn: 0)]
        core.documents[HerdrAppStructure.documentName] = (sharedLayout([
            ["id": "p1", "type": "block", "title": "from the app", "content": ["terminal": "t1"]],
            ["id": "p2", "type": "block", "content": ["terminal": "t2"]],
        ]), 1)
        let backend = backend(core, layoutStore: .shared)
        func names() throws -> [String] {
            try backend.snapshot().agents.sorted { $0.paneID < $1.paneID }.map(\.displayName)
        }
        XCTAssertEqual(try names(), ["from the app", "old", "claude"], "An earlier wooloo name still shows")

        try backend.perform(.renameAgent(paneID: "t2", name: " review "))
        XCTAssertEqual(HerdrAppStructure.paneTitles(in: writtenApp(core)), ["t1": "from the app", "t2": "review"])
        XCTAssertNil(labels(core, "t2")["wooloo.name"])
        try backend.perform(.renameAgent(paneID: "t1", name: nil))
        XCTAssertEqual(HerdrAppStructure.paneTitles(in: writtenApp(core)), ["t2": "review"])

        // Unfiled is not in the app's document, so its panes have no title to write.
        try backend.perform(.renameAgent(paneID: "t3", name: "scratch"))
        XCTAssertEqual(HerdrAppStructure.paneTitles(in: writtenApp(core)), ["t2": "review"])
        XCTAssertEqual(labels(core, "t3")["wooloo.name"], "scratch")
        XCTAssertEqual(try names(), ["claude", "review", "scratch"])
    }

    func testAFloatingPaneIsNamedInWoolooOnly() throws {
        let core = FakeCore()
        let status = CoreStatus(state: "idle", app: "claude", msg: nil, title: nil)
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a"),
                          CoreTerminal(address: "t2", cwd: "/src/a", status: status, turn: 0)]
        let float: [String: Any] = ["id": "f1", "title": "not a pane's", "content": ["terminal": "t2"]]
        let app = sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"]]], ["floating": [float]])
        core.documents[HerdrAppStructure.documentName] = (app, 1)
        let backend = backend(core, layoutStore: .shared)
        XCTAssertEqual(try backend.snapshot().agents.map(\.displayName), ["claude"])

        try backend.perform(.renameAgent(paneID: "t2", name: "aside"))
        XCTAssertEqual(try backend.snapshot().agents.map(\.displayName), ["aside"])
        XCTAssertEqual(labels(core, "t2")["wooloo.name"], "aside")
        XCTAssertEqual(writtenApp(core) as? NSDictionary, app as NSDictionary)
    }

    func testAnUnreadableSharedLayoutStillLetsAnAgentBeRenamed() throws {
        let core = FakeCore()
        let status = CoreStatus(state: "idle", app: "claude", msg: nil, title: nil)
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a", status: status, turn: 0)]
        core.documents[HerdrAppStructure.documentName] = (["spaces": "no"], 3)
        let backend = backend(core, layoutStore: .shared)
        try backend.perform(.renameAgent(paneID: "t1", name: "build"))
        XCTAssertEqual(try backend.snapshot().agents.map(\.displayName), ["build"])
        XCTAssertTrue(core.callsTo("doc.set").isEmpty)
    }

    func testTerminalLabelOperationsReportCoreRejections() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", turn: 2)]
        core.overrides["terminal.label"] = { _ in nil }
        let backend = backend(core)
        let actions: [() throws -> Void] = [
            { try backend.markSeen("t1") }, { try backend.markUnread("t1") },
            { try backend.setPinned("t1", true) },
            { try backend.perform(.renameAgent(paneID: "t1", name: "build")) },
        ]
        for action in actions {
            XCTAssertThrowsError(try action()) {
                XCTAssertEqual($0 as? CoreProtocolError, .remote(kind: "refused", message: "refused terminal.label"))
            }
        }
    }

    func testCloseAcceptsMissingTerminalsAndReportsOtherRejections() throws {
        let core = FakeCore()
        let backend = backend(core)
        try backend.perform(.closePane(paneID: "missing"))
        let space = try backend.create(.space(sourceSpaceID: nil, cwd: "/tmp", label: nil))
        _ = try backend.create(.tab(spaceID: space, cwd: nil))
        core.overrides["terminal.kill"] = { _ in nil }
        XCTAssertThrowsError(try backend.perform(.closeSpace(spaceID: space))) {
            XCTAssertEqual($0 as? CoreProtocolError, .remote(kind: "refused", message: "refused terminal.kill"))
        }
        XCTAssertEqual(core.callsTo("terminal.kill").compactMap { $0.params["terminal"] as? String },
                       ["missing", "t1", "t2"])
    }

    func testCommandsAndCreationUseTerminalCalls() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cols: 100, rows: 30)]
        core.screens["t1"] = "$ ls\nREADME.md\n"
        let backend = backend(core)
        XCTAssertEqual(try backend.paneText("t1"), "$ ls\nREADME.md\n")
        try backend.perform(.renameAgent(paneID: "t1", name: "build"))
        XCTAssertEqual(core.callsTo("terminal.label").first?.params["labels"] as? [String: String], ["wooloo.name": "build"])
        try backend.perform(.closePane(paneID: "t1"))
        XCTAssertEqual(core.callsTo("terminal.kill").first?.params["terminal"] as? String, "t1")
        XCTAssertThrowsError(try backend.perform(.reloadConfig)) {
            XCTAssertEqual($0 as? CoreProtocolError, .unsupported("reload the configuration"))
        }
    }

    // MARK: Closing the hub of roles on machines (#440)

    private func hubCore(_ terminals: [CoreTerminal]) -> FakeCore {
        let core = FakeCore()
        core.keepsFinished = true
        core.terminals = terminals
        return core
    }

    func testClosingAMarkedHubRemovesItsRecordAndTheFinishedRecordsOfTheHub() throws {
        let marked = ["crew.project": "c1", "crew.tab": "lead", "crew.remote": "1"]
        let core = hubCore([
            CoreTerminal(address: "t1", labels: marked),
            CoreTerminal(address: "t2", labels: marked, state: "finished"),
            CoreTerminal(address: "t3", labels: ["crew.project": "c2", "crew.tab": "lead", "crew.remote": "1"], state: "finished"),
            CoreTerminal(address: "t4", labels: ["crew.project": "c1", "crew.tab": "dev"], state: "finished")])
        try backend(core).perform(.closePane(paneID: "t1"))
        XCTAssertEqual(core.callsTo("terminal.rm").compactMap { $0.params["terminal"] as? String }.sorted(), ["t1", "t2"])
        XCTAssertEqual(core.terminals.map(\.address).sorted(), ["t3", "t4"], "another crew's record and a role's own are not the hub's")
        XCTAssertEqual(core.callsTo("terminal.list").count, 1, "one list, of every record, for the sweep; none to find out it was a hub")
    }

    func testClosingAHubMadeBeforeTheMarkIsFoundByTheMachineTerminalsThatNameIt() throws {
        let core = hubCore([
            CoreTerminal(address: "t1", labels: ["crew.project": "c1", "crew.tab": "lead", "crew.core": "n1"]),
            CoreTerminal(address: "box/t5", labels: ["crew.project": "c1", "crew.hub": "t1", "crew.hub.core": "n1"])])
        try backend(core).perform(.closePane(paneID: "t1"))
        XCTAssertEqual(core.callsTo("terminal.rm").compactMap { $0.params["terminal"] as? String }, ["t1"])
    }

    func testAKillAnswerWithoutLabelsStillFindsAMarkedHubFromTheLastSnapshot() throws {
        let marked = ["crew.project": "c1", "crew.tab": "lead", "crew.remote": "1"]
        let core = hubCore([CoreTerminal(address: "t1", labels: marked), CoreTerminal(address: "t2", labels: marked, state: "finished")])
        let backend = backend(core)
        _ = try backend.snapshot()
        // Core ends the terminal but answers with no record: the labels are the ones the backend read. (An override that did not end it
        // would leave a live terminal that `terminal.rm` refuses.)
        core.killAnswersWithoutTheRecord = true
        try backend.perform(.closePane(paneID: "t1"))
        XCTAssertTrue(core.callsTo("terminal.rm").compactMap { $0.params["terminal"] as? String }.contains("t2"), "the sweep ran")
        XCTAssertTrue(core.callsTo("terminal.rm").compactMap { $0.params["terminal"] as? String }.contains("t1"))
        XCTAssertTrue(core.terminals.isEmpty, "both records are gone")
    }

    func testClosingAMarkedHubThatHadAlreadyFinishedRemovesItsRecordToo() throws {
        let marked = ["crew.project": "c1", "crew.tab": "lead", "crew.remote": "1"]
        let core = hubCore([CoreTerminal(address: "t1", labels: marked, state: "finished")])
        try backend(core).perform(.closePane(paneID: "t1"))
        XCTAssertEqual(core.callsTo("terminal.rm").compactMap { $0.params["terminal"] as? String }, ["t1"])
        XCTAssertTrue(core.terminals.isEmpty)
    }

    func testAnyOtherTerminalIsClosedWithNothingMoreThanItsKill() throws {
        // A crew's own role that no machine names, and a terminal of no crew whose label looks like a mark of someone else's.
        let core = hubCore([
            CoreTerminal(address: "t1", labels: ["crew.project": "c1", "crew.tab": "dev", "crew.core": "n1"]),
            CoreTerminal(address: "box/t5", labels: ["crew.project": "c2", "crew.hub": "t1", "crew.hub.core": "n1"]),
            CoreTerminal(address: "t2", labels: [:])])
        try backend(core).perform(.closePane(paneID: "t2"))
        XCTAssertEqual(core.callsTo("terminal.list").count, 0, "a terminal of no crew costs nothing")
        try backend(core).perform(.closePane(paneID: "t1"))
        XCTAssertEqual(core.callsTo("terminal.rm").count, 0, "a crafted label of another crew does not make it a hub")
    }

    /// The mark can be taken off by typing in the hub, and the machine can be away or say that its hub is another: then the hosts file tells.
    func testClosingAHubWithoutTheMarkIsFoundByTheHostsFile() throws {
        let away: [CoreTerminal] = []
        let lying = [CoreTerminal(address: "box/t5", labels: ["crew.project": "c1", "crew.hub": "t9", "crew.hub.core": "n1"])]
        for (what, machines) in [("not connected", away), ("naming another hub", lying)] {
            let core = hubCore([
                CoreTerminal(address: "t1", cwd: "/p", labels: ["crew.project": "c1", "crew.tab": "lead", "crew.core": "n1"]),
                CoreTerminal(address: "t2", cwd: "/p", labels: ["crew.project": "c1", "crew.tab": "dev", "crew.core": "n1"]),
                CoreTerminal(address: "t3", cwd: "/q", labels: ["crew.project": "c2", "crew.tab": "lead", "crew.core": "n1"])] + machines)
            let backend = backend(core, crewHubRole: { crew, directory in crew == "c1" && directory == "/p" ? "lead" : nil })
            func removed() -> [String] { core.callsTo("terminal.rm").compactMap { $0.params["terminal"] as? String } }
            try backend.perform(.closePane(paneID: "t2"))
            try backend.perform(.closePane(paneID: "t3"))
            XCTAssertEqual(removed(), [], "\(what): another role, and another project")
            try backend.perform(.closePane(paneID: "t1"))
            XCTAssertEqual(removed(), ["t1"], what)
        }
    }

    /// The same with the project's own files. A tab closes without starting a process, which could wait long on a disk that does not answer.
    func testClosingATabOfACrewLooksForTheHostsFileAndRunsNoProcess() throws {
        let made = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-close-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: made.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: made) }
        let root = try XCTUnwrap(realpath(made.path, nil).map { String(cString: $0) }), crew = CrewRoot.crewID(root: root)
        for placed in [false, true] {
            if placed {
                try CrewHosts(hub: "lead").placing(role: "dev", on: "box", root: "/srv/p").encode()
                    .write(toFile: root + "/.git/" + CrewHosts.file, atomically: true, encoding: .utf8)
            }
            let core = hubCore([CoreTerminal(address: "t1", cwd: root, labels: ["crew.project": crew, "crew.tab": "lead", "crew.core": "n1"]),
                                CoreTerminal(address: "t2", cwd: root, labels: ["crew.project": crew, "crew.tab": "dev2", "crew.core": "n1"])])
            let backend = CoreSessionBackend(target: .local(hc: "/usr/local/bin/hc", session: "wooloo-ui-test"), layoutStore: { .wooloo },
                                             makeTransport: { _ in core.connect() })
            let (_, processes) = try WorkspaceProcessLog.collect {
                try backend.perform(.closePane(paneID: "t2"))
                try backend.perform(.closePane(paneID: "t1"))
            }
            XCTAssertEqual(processes.map(\.label), [])
            XCTAssertEqual(core.callsTo("terminal.rm").compactMap { $0.params["terminal"] as? String }, placed ? ["t1"] : [])
        }
    }

    func testAHubRecordThatCannotBeRemovedIsSaidAfterTheCloseAndDoesNotUndoIt() throws {
        let core = hubCore([CoreTerminal(address: "t1", labels: ["crew.project": "c1", "crew.tab": "lead", "crew.remote": "1"])])
        core.overrides["terminal.rm"] = { _ in nil }
        XCTAssertThrowsError(try backend(core).perform(.closePane(paneID: "t1"))) {
            XCTAssertTrue($0.localizedDescription.contains("may still read"), $0.localizedDescription)
        }
        XCTAssertEqual(core.terminals.first?.state, "finished", "the close was done")
    }

    func testTypingAttachesAtTheTerminalsOwnSizeAndKeysUseTerminalKeys() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cols: 100, rows: 30)]
        let backend = backend(core)
        try backend.sendInput(to: "t1", text: nil, keys: ["ctrl+c"])
        XCTAssertEqual(core.callsTo("terminal.keys").first?.params["keys"] as? [String], ["ctrl+c"])
        try backend.sendInput(to: "t1", text: "ls\r", keys: [])
        let attach = try XCTUnwrap(core.callsTo("terminal.attach").first)
        XCTAssertEqual(attach.params["cols"] as? Int, 100)
        XCTAssertEqual(attach.params["rows"] as? Int, 30)
        let deadline = Date().addingTimeInterval(5)
        var frames: [CoreFrame] = []
        while Date() < deadline {
            frames = core.connections.flatMap { $0.recordedFrames() }
            if frames.count >= 2 { break }
            usleep(10_000)
        }
        XCTAssertEqual(frames.first.map { String(decoding: $0.payload, as: UTF8.self) }, "ls\r")
        XCTAssertEqual(frames.last?.kind, .close)
    }

    func testTheWatcherReportsTheListThenEachChange() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        let watcher = backend(core).makeWatcher()
        let first = expectation(description: "first")
        let second = expectation(description: "second")
        let stopped = expectation(description: "watcher stopped")
        let seen = SnapshotRecorder()
        let thread = Thread {
            defer { stopped.fulfill() }
            try? watcher.run { snapshot, _ in
                let count = seen.append(snapshot)
                if count == 1 { first.fulfill() }
                if count == 2 { second.fulfill() }
            }
        }
        thread.start()
        wait(for: [first], timeout: 5)
        core.update { $0.terminals.append(CoreTerminal(address: "t2")) }
        let watching = try XCTUnwrap(core.connections.first { $0.eventsChannel != nil })
        watching.emit(type: nil)
        watching.emit(type: "created", terminal: "t2")
        wait(for: [second], timeout: 10)
        watcher.cancel()
        wait(for: [stopped], timeout: 5)
        XCTAssertEqual(seen.snapshots.map { $0.tabs.map(\.tabID) }, [["tab-t1"], ["tab-t1", "tab-t2"]])
    }

    /// The thread that reads a transport may learn of its end long after `close()`. Nobody may take the connection for an
    /// open one in between, and what waits on it still ends once.
    func testAConnectionIsClosedAsSoonAsCloseReturns() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        core.heldReplies = ["terminal.list"]
        let transport = LateEndTransport(core.connect())
        let connection = CoreConnection(transport: transport)
        try connection.open()
        defer { transport.letItEnd() }
        let attached = try connection.call("terminal.attach", ["terminal": "t1"], as: CoreAttachResult.self)
        let streamEnded = expectation(description: "the stream ended")
        streamEnded.assertForOverFulfill = true
        connection.route(channel: attached.channel, onData: { _ in }, onClose: {
            connection.close() // from a callback, too
            streamEnded.fulfill()
        })
        let callEnded = expectation(description: "the waiting call ended")
        Thread {
            do {
                _ = try connection.callRaw("terminal.list", timeout: 30)
                XCTFail("Nothing answered it")
            } catch CoreProtocolError.closed {} catch { XCTFail("\(error)") }
            callEnded.fulfill()
        }.start()
        let deadline = Date().addingTimeInterval(5)
        while !core.lock.withLock({ core.calls.contains { $0.method == "terminal.list" } }), Date() < deadline { usleep(1_000) }

        connection.close()
        XCTAssertTrue(connection.isClosed)
        connection.close()
        XCTAssertThrowsError(try connection.callRaw("terminal.get", timeout: 30)) { error in
            guard case CoreProtocolError.closed = error else { return XCTFail("\(error)") }
        }
        var lateRoute = 0
        connection.route(channel: 99, onData: { _ in }, onClose: { lateRoute += 1 })
        XCTAssertEqual(lateRoute, 1, "A stream routed on a closed connection ends at once")

        transport.letItEnd()
        wait(for: [streamEnded, callEnded], timeout: 5)
        XCTAssertEqual(lateRoute, 1)
    }

    func testClosingTheEventSubscriptionDisconnectsTheWatcher() throws {
        let core = FakeCore()
        let session = backend(core)
        let watcher = session.makeWatcher()
        defer { watcher.cancel() }
        let connected = expectation(description: "snapshot received")
        let ended = expectation(description: "watcher reported disconnection")
        Thread {
            do { try watcher.run { _, _ in connected.fulfill() } }
            catch CoreProtocolError.closed { ended.fulfill() }
            catch { XCTFail("Unexpected watcher error: \(error)") }
        }.start()
        wait(for: [connected], timeout: 5)
        XCTAssertNoThrow(try session.connectedCrewSession())
        XCTAssertEqual(core.connections.count, 1)
        let server = try XCTUnwrap(core.connections.first { $0.eventsChannel != nil })
        server.closeChannel(try XCTUnwrap(server.eventsChannel))
        wait(for: [ended], timeout: 2)
        XCTAssertThrowsError(try session.connectedCrewSession())
        XCTAssertEqual(core.connections.count, 1)

        let nextWatcher = session.makeWatcher()
        let reconnected = expectation(description: "replacement watcher delivered its initial snapshot")
        let stopped = expectation(description: "replacement watcher cancelled")
        Thread {
            defer { stopped.fulfill() }
            try? nextWatcher.run { _, _ in reconnected.fulfill() }
        }.start()
        wait(for: [reconnected], timeout: 5)
        XCTAssertNoThrow(try session.connectedCrewSession())
        XCTAssertEqual(core.connections.count, 2)
        nextWatcher.cancel()
        wait(for: [stopped], timeout: 5)
    }

    // MARK: Shared herdr-app layout store

    func testSharedModeDefaultsToHerdrAppDocumentAndIgnoresWoolooSpaces() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/app"), CoreTerminal(address: "t2", cwd: "/src/legacy")]
        let app: [String: Any] = ["spaces": [
            ["id": "sp-app", "name": "app-space", "folder": "/src/app",
             "tabs": [["id": "tb-1", "root": ["type": "row", "children": [["type": "block", "content": ["terminal": "t1"]]]]]]],
        ]]
        let legacy = CoreStructure(spaces: [
            .init(id: "legacy-space", name: "legacy", folder: "/src/legacy",
                  tabs: [.init(id: "legacy-tab", name: nil, root: .terminal("t2"))]),
        ])
        core.documents[HerdrAppStructure.documentName] = (app, 1)
        core.documents[CoreStructure.documentName] = (legacy.encoded(over: nil), 1)

        let sharedBackend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "shared-test"),
                                               makeTransport: { _ in core.connect() })
        XCTAssertEqual(sharedBackend.currentLayoutStore, .shared)
        let snapshot = try sharedBackend.snapshot()
        XCTAssertEqual(snapshot.workspaces.map(\.workspaceID), ["sp-app", CoreStructure.unfiledID])
        XCTAssertEqual(snapshot.workspaces.map(\.label), ["app-space", "Unfiled"])
        XCTAssertEqual(snapshot.tabs.map(\.tabID), ["tb-1", "tab-t2"])
        XCTAssertNil(core.callsTo("doc.set").first, "Snapshot does not write")
    }

    func testSharedModeCreatesSplitsRenamesMovesAndClosesInHerdrAppDocument() throws {
        let core = FakeCore()
        let sharedBackend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "shared-test"),
                                               makeTransport: { _ in core.connect() })
        let space = try sharedBackend.create(.space(sourceSpaceID: nil, cwd: "/src/api", label: nil))
        XCTAssertTrue(space.hasPrefix("sp"))
        let firstRun = try XCTUnwrap(core.callsTo("terminal.run").first)
        let firstLabels = try XCTUnwrap(firstRun.params["labels"] as? [String: String])
        XCTAssertEqual(firstLabels[HerdrAppStructure.spaceLabel], space)
        XCTAssertNotNil(firstLabels[HerdrAppStructure.tabLabel])
        XCTAssertNil(firstLabels[CoreStructure.spaceLabel])
        XCTAssertEqual(firstLabels["herdr.seen"], "0", "A terminal a client starts has not been seen")

        let tab = try sharedBackend.create(.tab(spaceID: space, cwd: nil))
        XCTAssertTrue(tab.hasPrefix("tb"))
        let secondLabels = try XCTUnwrap(core.callsTo("terminal.run").last?.params["labels"] as? [String: String])
        XCTAssertEqual(secondLabels[HerdrAppStructure.spaceLabel], space)
        XCTAssertEqual(secondLabels[HerdrAppStructure.tabLabel], tab)

        try sharedBackend.perform(.splitPane(spaceID: space, paneID: "t2", direction: "down"))
        let thirdLabels = try XCTUnwrap(core.callsTo("terminal.run").last?.params["labels"] as? [String: String])
        XCTAssertEqual(thirdLabels[HerdrAppStructure.tabLabel], tab)

        try sharedBackend.perform(.renameTab(tabID: tab, label: "logs"))
        try sharedBackend.perform(.renameSpace(spaceID: space, label: "API"))
        try sharedBackend.setSplitRatio(tabID: tab, path: [], ratio: 0.3)

        let secondSpace = try sharedBackend.create(.space(sourceSpaceID: nil, cwd: "/src/web", label: "web"))
        try sharedBackend.moveSpace(secondSpace, beside: space, after: false, checkpoint: {})
        _ = try sharedBackend.moveTab(tab, toSpace: secondSpace, lastTabWasChecked: true, checkpoint: {})

        let appDoc = try XCTUnwrap(core.documents[HerdrAppStructure.documentName]?.value)
        let spaces = HerdrAppStructure.spaces(in: appDoc, live: ["t1", "t2", "t3", "t4"], idPrefix: "")
        XCTAssertEqual(spaces.map(\.id), [secondSpace, space])
        XCTAssertEqual(spaces[0].tabs.map(\.id).last, tab)
        XCTAssertEqual(spaces[0].tabs.last?.name, "logs")
        XCTAssertEqual(spaces[0].tabs.last?.root, .split(.down, ratio: 0.3, first: .terminal("t2"), second: .terminal("t3")))
        XCTAssertEqual(spaces[1].name, "API")
        XCTAssertNil(core.documents[CoreStructure.documentName], "Shared mode never writes the legacy wooloo document")

        try sharedBackend.perform(.closeTab(tabID: tab))
        XCTAssertEqual(Set(core.callsTo("terminal.kill").compactMap { $0.params["terminal"] as? String }), ["t2", "t3"])
    }

    func testSharedModePreservesForeignSpacesNonTerminalTabsAndUntouchedUnfiled() throws {
        let core = FakeCore()
        core.terminals = [
            CoreTerminal(address: "t1", cwd: "/src/web"),
            CoreTerminal(address: "t2", cwd: "/src/loose", labels: [CoreStructure.spaceLabel: "other"]),
            CoreTerminal(address: "t3", cwd: "/src/free"),
        ]
        let app: [String: Any] = ["version": 7, "spaces": [
            [
                "id": "s1",
                "name": "web",
                "tabs": [
                    ["id": "tb1", "root": ["id": "tb1", "type": "row", "children": [["id": "p1", "type": "block", "content": ["terminal": "t1"]]]]],
                    ["id": "mod1", "name": "clock", "root": ["type": "webview", "content": ["url": "https://example.com"]]],
                ],
            ],
            [
                "id": "remote",
                "name": "vps",
                "tabs": [["id": "r1", "root": ["type": "block", "content": ["terminal": "vps/t1"]]]],
            ],
        ]]
        core.documents[HerdrAppStructure.documentName] = (app, 2)

        let sharedBackend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "shared-test"),
                                               makeTransport: { _ in core.connect() })
        XCTAssertEqual(try sharedBackend.snapshot().workspaces.map(\.workspaceID), ["s1", CoreStructure.unfiledID])
        try sharedBackend.perform(.renameSpace(spaceID: "s1", label: "Web"))

        let updated = try XCTUnwrap(core.documents[HerdrAppStructure.documentName]?.value as? [String: Any])
        XCTAssertEqual(updated["version"] as? Int, 7)
        let spaces = try XCTUnwrap(updated["spaces"] as? [[String: Any]])
        XCTAssertEqual(spaces.map { $0["id"] as? String }, ["s1", "remote"], "Untouched Unfiled is omitted and remote stays")
        let s1Tabs = try XCTUnwrap(spaces[0]["tabs"] as? [[String: Any]])
        XCTAssertEqual(s1Tabs.map { $0["id"] as? String }, ["tb1", "mod1"], "Non-terminal tab is preserved")
    }

    func testSharedModeWorktreesAndCrewClaimsUseSharedMetadataWithoutPollutingHerdrApp() throws {
        let core = FakeCore()
        let sharedBackend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "shared-test"),
                                               makeTransport: { _ in core.connect() })
        let space = try sharedBackend.create(.worktreeSpace(checkout: "/src/app-feature", repository: "/src/app"))
        try sharedBackend.mutate { structure, terminals in
            try structure.claimCrew("crew-app", in: space, terminals: terminals)
        }
        let appDoc = try XCTUnwrap(core.documents[HerdrAppStructure.documentName]?.value as? [String: Any])
        XCTAssertNil(appDoc["worktrees"])
        XCTAssertNil(appDoc["crewSpaces"])
        let metaDoc = try XCTUnwrap(core.documents[CoreStructure.sharedMetadataDocumentName]?.value)
        let decodedMeta = CoreStructure.decodeSharedMetadata(metaDoc, validSpaceIDs: [space])
        XCTAssertEqual(decodedMeta.worktrees, [space: "/src/app-feature"])
        XCTAssertEqual(decodedMeta.crewSpaces, ["crew-app": space])
        XCTAssertEqual(try sharedBackend.create(.worktreeSpace(checkout: "/src/app-feature", repository: "/src/app")), space)
    }

    func testSharedModeRetriesHerdrAppConflictsPreservingConcurrentEdits() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a")]
        let initialApp: [String: Any] = ["spaces": [
            ["id": "s1", "name": "a", "folder": "/src/a",
             "tabs": [["id": "tb1", "root": ["id": "tb1", "type": "row", "children": [["id": "p1", "type": "block", "content": ["terminal": "t1"]]]]]]],
        ]]
        core.documents[HerdrAppStructure.documentName] = (initialApp, 1)
        let sharedBackend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "shared-test"),
                                               makeTransport: { _ in core.connect() })
        var raced = false
        core.overrides["doc.get"] = { [unowned core] params in
            let name = (params["name"] as? String) ?? ""
            let document = core.documents[name]
            if name == HerdrAppStructure.documentName, !raced, let doc = document {
                raced = true
                let concurrent: [String: Any] = ["spaces": [
                    ["id": "s1", "name": "renamed elsewhere", "folder": "/src/a",
                     "tabs": [["id": "tb1", "root": ["id": "tb1", "type": "row", "children": [["id": "p1", "type": "block", "content": ["terminal": "t1"]]]]]]],
                ]]
                core.documents[HerdrAppStructure.documentName] = (concurrent, doc.version + 1)
                return ["value": doc.value ?? NSNull(), "version": doc.version]
            }
            return ["value": document?.value ?? NSNull(), "version": document?.version ?? 0]
        }
        let added = try sharedBackend.create(.tab(spaceID: "s1", cwd: nil))
        let appDoc = try XCTUnwrap(core.documents[HerdrAppStructure.documentName]?.value)
        let spaces = HerdrAppStructure.spaces(in: appDoc, live: ["t1", "t2"], idPrefix: "")
        XCTAssertEqual(spaces.first?.name, "renamed elsewhere")
        XCTAssertEqual(spaces.first?.tabs.map(\.id), ["tb1", added])
    }

    private func sharedLayout(_ children: [[String: Any]], _ more: [String: Any] = [:]) -> [String: Any] {
        let root = more.merging(["id": "tb1", "type": "row", "children": children]) { $1 }
        return ["spaces": [["id": "s1", "name": "a", "folder": "/src/a", "tabs": [["id": "tb1", "root": root]]]]]
    }

    func testUndecodableHerdrAppIsNeverOverwritten() throws {
        for document in ["no", ["spaces": "no"], ["spaces": NSNull()]] as [Any] {
            let core = FakeCore()
            core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a")]
            core.documents[HerdrAppStructure.documentName] = (document, 3)
            let backend = backend(core, layoutStore: .shared)
            XCTAssertEqual(try backend.snapshot().tabs.map(\.tabID), ["tab-t1"], "Terminals are still shown")
            XCTAssertTrue(try backend.snapshot().layoutUnreadable)
            XCTAssertFalse(try self.backend(core).snapshot().layoutUnreadable, "wooloo's own layout is not affected")

            let changes: [() throws -> Void] = [
                { _ = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/a", label: nil)) },
                { _ = try backend.create(.tab(spaceID: CoreStructure.unfiledID, cwd: nil)) },
                { try backend.perform(.splitPane(spaceID: CoreStructure.unfiledID, paneID: "t1", direction: "right")) },
                { try backend.perform(.renameTab(tabID: "tab-t1", label: "x")) },
                { try backend.perform(.closeTab(tabID: "tab-t1")) },
                { _ = try backend.moveTab("tab-t1", toSpace: nil, lastTabWasChecked: true, checkpoint: {}) },
            ]
            for change in changes {
                XCTAssertThrowsError(try change()) { XCTAssertEqual($0 as? CoreLayoutRefusal, .unreadable) }
            }
            XCTAssertTrue(core.callsTo("doc.set").isEmpty)
            XCTAssertTrue(core.callsTo("terminal.run").isEmpty, "No shell starts that no layout could hold")
            XCTAssertTrue(core.callsTo("terminal.kill").isEmpty)
        }
    }

    func testSharedModeSplitsAndResizesBesideAModPane() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a")]
        let mod: [String: Any] = ["id": "p9", "type": "block", "content": ["mod": "markdown", "props": ["path": "/n.md"]]]
        core.documents[HerdrAppStructure.documentName] =
            (sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"]], mod]), 1)
        let backend = backend(core, layoutStore: .shared)
        try backend.perform(.splitPane(spaceID: "s1", paneID: "t1", direction: "right"))
        try backend.setSplitRatio(tabID: "tb1", path: [], ratio: 0.3)
        XCTAssertFalse(try backend.snapshot().layoutUnreadable)

        let written = try XCTUnwrap(core.documents[HerdrAppStructure.documentName]?.value as? [String: Any])
        let tab = try XCTUnwrap(((written["spaces"] as? [[String: Any]])?.first?["tabs"] as? [[String: Any]])?.first)
        let children = try XCTUnwrap((tab["root"] as? [String: Any])?["children"] as? [[String: Any]])
        XCTAssertEqual(children.last.map { $0 as NSDictionary }, mod as NSDictionary)
        XCTAssertEqual(HerdrAppStructure.spaces(in: written, live: ["t1", "t2"], idPrefix: "").first?.tabs.first?.root,
                       .split(.right, ratio: 0.3, first: .terminal("t1"), second: .terminal("t2")))
    }

    func testADividerTheAppKeepsFixedIsNotResized() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a"), CoreTerminal(address: "t2", cwd: "/src/a")]
        core.documents[HerdrAppStructure.documentName] =
            (sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"], "size": ["weight": 1]],
                           ["id": "p2", "type": "block", "content": ["terminal": "t2"], "size": ["weight": 1]]],
                          ["resizable": false]), 1)
        let backend = backend(core, layoutStore: .shared)
        XCTAssertThrowsError(try backend.setSplitRatio(tabID: "tb1", path: [], ratio: 0.3)) {
            XCTAssertEqual($0 as? CoreLayoutRefusal, .keptSizes)
        }
        XCTAssertTrue(core.callsTo("doc.set").isEmpty)
    }

    func testASplitThatLosesTheWriteKeepsWhatTheOtherClientAdded() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a")]
        let pane: [String: Any] = ["id": "p1", "type": "block", "content": ["terminal": "t1"]]
        let mod: [String: Any] = ["id": "p9", "type": "block", "content": ["mod": "markdown"]]
        let name = HerdrAppStructure.documentName
        core.documents[name] = (sharedLayout([pane]), 1)
        let theirs = sharedLayout([pane, mod])
        var raced = false
        // Another client adds a mod pane between the split's read for its write and the write.
        core.overrides["doc.get"] = { [unowned core] params in
            let asked = params["name"] as? String ?? ""
            let document = core.documents[asked]
            let reply: [String: Any] = ["value": document?.value ?? NSNull(), "version": document?.version ?? 0]
            if asked == name, !raced, core.calls.contains(where: { $0.method == "terminal.run" }) {
                raced = true
                core.documents[name] = (theirs, 2)
            }
            return reply
        }
        let backend = backend(core, layoutStore: .shared)
        try backend.perform(.splitPane(spaceID: "s1", paneID: "t1", direction: "right"))

        let writes = core.callsTo("doc.set").filter { $0.params["name"] as? String == name }
        XCTAssertEqual(writes.map { $0.params["version"] as? Int }, [1, 2])
        XCTAssertEqual(core.callsTo("terminal.run").count, 1)
        let written = try XCTUnwrap(core.documents[name]?.value as? [String: Any])
        let tab = try XCTUnwrap(((written["spaces"] as? [[String: Any]])?.first?["tabs"] as? [[String: Any]])?.first)
        let children = try XCTUnwrap((tab["root"] as? [String: Any])?["children"] as? [[String: Any]])
        XCTAssertEqual(children.last.map { $0 as NSDictionary }, mod as NSDictionary)
        XCTAssertEqual(HerdrAppStructure.spaces(in: written, live: ["t1", "t2"], idPrefix: "").first?.tabs.first?.root,
                       .split(.right, ratio: 0.5, first: .terminal("t1"), second: .terminal("t2")))
    }

    func testARefusedSplitClosesTheShellItStarted() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a"), CoreTerminal(address: "t2", cwd: "/src/a")]
        core.documents[HerdrAppStructure.documentName] =
            (sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"]]],
                          ["floating": [["id": "p2", "content": ["terminal": "t2"]]]]), 1)
        let backend = backend(core, layoutStore: .shared)
        XCTAssertThrowsError(try backend.perform(.splitPane(spaceID: "s1", paneID: "t2", direction: "right"))) {
            XCTAssertEqual($0 as? CoreLayoutRefusal, .floating)
        }
        XCTAssertEqual(core.callsTo("terminal.kill").compactMap { $0.params["terminal"] as? String }, ["t3"])
        XCTAssertTrue(core.callsTo("doc.set").isEmpty)
    }

    @MainActor
    func testARefusedDividerDragSaysWhyAndShowsTheStoredRatioAgain() async throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a"), CoreTerminal(address: "t2", cwd: "/src/a")]
        core.documents[HerdrAppStructure.documentName] =
            (sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"]],
                           ["id": "p2", "type": "block", "content": ["terminal": "t2"], "size": ["px": 320]]]), 1)
        let presentation = CoreTerminalPresentation(backend: backend(core, layoutStore: .shared))
        let positions = OSAllocatedUnfairLock(initialState: [Int]())
        let errors = OSAllocatedUnfairLock(initialState: [String]())
        presentation.onLayoutError = { message in errors.withLock { $0.append(message) } }
        presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        presentation.focus(tabID: "tb1")
        let worker = Task.detached {
            try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16, onReady: {}, onSurface: { surface in
                if let split = surface.splits.first { positions.withLock { $0.append(split.pos) } }
            }, onAgents: nil, onClipboard: nil)
        }
        defer { presentation.cancel() }
        await waitUntil("the first surface") { !positions.withLock({ $0.isEmpty }) }
        let stored = try XCTUnwrap(positions.withLock { $0.last })

        XCTAssertTrue(presentation.setSplitRatio(tabID: "tb1", path: [], ratio: 0.2))
        await waitUntil("the refusal and the stored split") {
            !errors.withLock({ $0.isEmpty }) && positions.withLock({ $0.last == stored })
        }
        XCTAssertEqual(errors.withLock { $0 }, [CoreLayoutRefusal.fixedSize.localizedDescription])
        XCTAssertTrue(positions.withLock { $0.contains { $0 != stored } }, "The drag was shown")
        XCTAssertEqual(positions.withLock { $0.last }, stored)
        XCTAssertTrue(core.callsTo("doc.set").isEmpty)
        presentation.cancel()
        try await worker.value
    }

    func testHerdrCoreLayoutStoreSettingDefaultsToSharedAndPersistsChoice() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: HerdrCoreSupport.layoutStoreKey)
        defer {
            if let saved { defaults.set(saved, forKey: HerdrCoreSupport.layoutStoreKey) }
            else { defaults.removeObject(forKey: HerdrCoreSupport.layoutStoreKey) }
        }
        defaults.removeObject(forKey: HerdrCoreSupport.layoutStoreKey)
        XCTAssertEqual(HerdrCoreSupport.layoutStore, .shared)

        HerdrCoreSupport.layoutStore = .wooloo
        XCTAssertEqual(HerdrCoreSupport.layoutStore, .wooloo)

        defaults.set("unexpected-value", forKey: HerdrCoreSupport.layoutStoreKey)
        XCTAssertEqual(HerdrCoreSupport.layoutStore, .shared)
    }

    func testSharedModePropagatesSharedMetadataReadErrors() throws {
        let core = FakeCore()
        core.overrides["doc.get"] = { params in
            if params["name"] as? String == CoreStructure.sharedMetadataDocumentName { return nil }
            return ["value": NSNull(), "version": 0]
        }
        let sharedBackend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "shared-test"),
                                               makeTransport: { _ in core.connect() })
        XCTAssertThrowsError(try sharedBackend.snapshot()) { error in
            XCTAssertEqual(error as? CoreProtocolError, .remote(kind: "refused", message: "refused doc.get"))
        }
    }

    func testSharedModeDoesNotCommitInFlightLooseTabsWhenEditingAnotherSpace() throws {
        let core = FakeCore()
        let inFlight = CoreTerminal(address: "t3", labels: [CoreStructure.spaceLabel: "s1"], state: "live")
        let claimedCrew = CoreTerminal(address: "t4", labels: ["crew.core": "lead", HerdrAppStructure.spaceLabel: "crew-s1"], state: "live")
        core.terminals = [
            CoreTerminal(address: "t1", cwd: "/src/a"),
            CoreTerminal(address: "t2", cwd: "/src/b"),
            inFlight,
            claimedCrew,
        ]
        core.documents[HerdrAppStructure.documentName] = ([
            "spaces": [
                ["id": "s1", "name": "a", "folder": "/src/a",
                 "tabs": [["id": "tb1", "root": ["id": "tb1", "type": "row", "children": [["id": "p1", "type": "block", "content": ["terminal": "t1"]]]]]]],
                ["id": "s2", "name": "b", "folder": "/src/b",
                 "tabs": [["id": "tb2", "root": ["id": "tb2", "type": "row", "children": [["id": "p2", "type": "block", "content": ["terminal": "t2"]]]]]]],
            ],
        ], 1)
        core.documents[CoreStructure.sharedMetadataDocumentName] = (["schema": 1, "crewSpaces": ["crew-s1": "s1"]], 1)

        let sharedBackend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "shared-test"),
                                               makeTransport: { _ in core.connect() })
        try sharedBackend.perform(.renameSpace(spaceID: "s2", label: "B2"))

        let updatedDoc = try XCTUnwrap(core.documents[HerdrAppStructure.documentName]?.value)
        let spaces = HerdrAppStructure.spaces(in: updatedDoc, live: ["t1", "t2", "t3", "t4"], idPrefix: "")
        XCTAssertEqual(spaces[0].tabs.map(\.root), [.terminal("t1"), .terminal("t4")],
                       "In-flight loose tab t3 must not be written into s1, while claimed crew tab t4 is kept")
        XCTAssertEqual(spaces[0].tabs.last?.id.hasPrefix("tb"), true, "A written tab has an id like the app's")
        XCTAssertEqual(spaces[1].name, "B2")
    }

    // MARK: Adopting, moving and closing in the shared layout

    private func writtenApp(_ core: FakeCore) -> Any? {
        core.lock.withLock { core.documents[HerdrAppStructure.documentName]?.value ?? nil }
    }

    private func writtenSpace(_ core: FakeCore, _ id: String) -> [String: Any]? {
        let spaces = (writtenApp(core) as? [String: Any])?["spaces"] as? [[String: Any]]
        return spaces?.first { $0["id"] as? String == id }
    }

    private func appTab(_ id: String, _ terminal: String) -> [String: Any] {
        let block: [String: Any] = ["id": "p-" + terminal, "type": "block", "content": ["terminal": terminal]]
        return ["id": id, "root": ["id": id, "type": "row", "children": [block]]]
    }

    func testRenameToEmptyRestoresAutomaticName() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", argv: ["/bin/zsh"], cwd: "/src/web")]
        let app: [String: Any] = ["spaces": [["id": "s1", "name": "a", "folder": "/src/a", "tabs": [appTab("tb1", "t1")]]]]
        core.documents[HerdrAppStructure.documentName] = (app, 1)
        let backend = backend(core, layoutStore: .shared)
        try backend.perform(.renameSpace(spaceID: "s1", label: ""))
        try backend.perform(.renameTab(tabID: "tb1", label: "server"))
        try backend.perform(.renameTab(tabID: "tb1", label: ""))
        let snapshot = try backend.snapshot()
        XCTAssertEqual(snapshot.workspaces.map(\.label), ["web"])
        XCTAssertEqual(snapshot.workspaces.map(\.automaticName), [true])
        XCTAssertEqual(snapshot.tabs.map(\.label), ["zsh"])
        XCTAssertEqual(snapshot.tabs.map(\.automaticName), [true])
        XCTAssertEqual(writtenSpace(core, "s1")?["name"] as? String, "")
        let tabs = writtenSpace(core, "s1")?["tabs"] as? [[String: Any]]
        XCTAssertEqual(tabs?.first?["name"] as? String, "")

        let writes = core.callsTo("doc.set").count
        try backend.perform(.renameSpace(spaceID: "s1", label: ""))
        try backend.perform(.renameTab(tabID: "tb1", label: ""))
        XCTAssertEqual(core.callsTo("doc.set").count, writes, "Nothing changed, nothing written")
    }

    func testWorktreeSpaceIsCreatedWithAnAutomaticName() throws {
        let core = FakeCore()
        let backend = backend(core, layoutStore: .shared)
        let space = try backend.create(.worktreeSpace(checkout: "/src/feature", repository: "/src/app"))
        XCTAssertEqual(writtenSpace(core, space)?["name"] as? String, "")
        XCTAssertEqual(try backend.snapshot().workspaces.first { $0.workspaceID == space }?.label, "feature")
    }

    func testTabDraggedToNewSpaceGetsAnAutomaticName() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a"), CoreTerminal(address: "t2", cwd: "/src/web")]
        let tabs = [appTab("tb1", "t1"), appTab("tb2", "t2")]
        let app: [String: Any] = ["spaces": [["id": "s1", "name": "a", "folder": "/src/a", "tabs": tabs]]]
        core.documents[HerdrAppStructure.documentName] = (app, 1)
        let backend = backend(core, layoutStore: .shared)
        let moved = try backend.moveTab("tb2", toSpace: nil, lastTabWasChecked: false, checkpoint: {})
        XCTAssertEqual(writtenSpace(core, moved.spaceID)?["name"] as? String, "")
        XCTAssertEqual(try backend.snapshot().workspaces.map(\.label), ["a", "web"])
    }

    private func labels(_ core: FakeCore, _ address: String) -> [String: String] {
        core.lock.withLock { core.terminals.first { $0.address == address }?.labels ?? [:] }
    }

    func testAdoptedTerminalsAreKeptWhenWritten() throws {
        let core = FakeCore()
        let placement = [HerdrAppStructure.spaceLabel: "X", HerdrAppStructure.tabLabel: "Y"]
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/x", labels: placement),
                          CoreTerminal(address: "t2", cwd: "/src/x", labels: placement)]
        let backend = backend(core, layoutStore: .shared)
        XCTAssertEqual(try backend.snapshot().workspaces.map(\.workspaceID), ["X"])
        XCTAssertTrue(core.callsTo("doc.set").isEmpty, "Reading never writes the document")

        try backend.perform(.renameTab(tabID: "Y", label: "logs"))
        XCTAssertEqual(HerdrAppStructure.addresses(ofTab: "Y", in: writtenApp(core)), ["t1", "t2"])
        XCTAssertEqual(core.callsTo("terminal.keep").compactMap { $0.params["terminal"] as? String }, ["t1", "t2"])
        XCTAssertTrue(core.callsTo("terminal.label").isEmpty, "They are where their labels say")
    }

    func testMovingATabRelabelsItsTerminals() throws {
        let core = FakeCore()
        let backend = backend(core, layoutStore: .shared)
        let first = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/a", label: nil))
        let second = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/b", label: nil))
        core.update { $0.terminals.append(CoreTerminal(address: "t3", cwd: "/src/c")) }
        let tab = try XCTUnwrap(try backend.snapshot().tabs.first { $0.workspaceID == first }?.tabID)

        _ = try backend.moveTab(tab, toSpace: second, lastTabWasChecked: true, checkpoint: {})
        XCTAssertEqual(labels(core, "t1")[HerdrAppStructure.spaceLabel], second)
        XCTAssertEqual(labels(core, "t1")[HerdrAppStructure.tabLabel], tab)

        // Out of the app's layout the labels go, or the app would adopt the terminal back.
        let unfiled = try backend.moveTab(tab, toSpace: CoreStructure.unfiledID, lastTabWasChecked: true,
                                          checkpoint: {})
        XCTAssertNil(labels(core, "t1")[HerdrAppStructure.spaceLabel])
        XCTAssertNil(labels(core, "t1")[HerdrAppStructure.tabLabel])
        XCTAssertFalse(HerdrAppStructure.addresses(in: writtenApp(core)).contains("t1"))
        let snapshot = try backend.snapshot()
        XCTAssertEqual(snapshot.panes.first { $0.paneID == "t1" }?.workspaceID, CoreStructure.unfiledID)

        let back = try backend.moveTab(unfiled.tabID, toSpace: second, lastTabWasChecked: true, checkpoint: {})
        XCTAssertEqual(back.tabID, unfiled.tabID)
        XCTAssertEqual(labels(core, "t1")[HerdrAppStructure.spaceLabel], second)
        let loose = try backend.moveTab("tab-t3", toSpace: second, lastTabWasChecked: true, checkpoint: {})
        XCTAssertTrue(loose.tabID.hasPrefix("tb"), "A tab from Unfiled takes an id like the app's")
        XCTAssertEqual(labels(core, "t3")[HerdrAppStructure.tabLabel], loose.tabID)
    }

    func testMovingACrewRoleRelabelsOnlyItsSpace() throws {
        func role(_ address: String, _ crew: String, _ more: [String: String]) -> CoreTerminal {
            let labels = ["crew.core": address, "herdr.space": "s1", "herdr.tab": "crew-tab"]
            return CoreTerminal(address: address, cwd: "/src/a",
                                labels: labels.merging(more) { $1 }.merging(["crew.tab": crew]) { $1 })
        }
        let core = FakeCore()
        core.terminals = [role("t1", "lead", ["crew.project": "crew-a", "crew.kind": "claude"]),
                          role("t2", "codex", ["crew.project": "crew-a", "crew.kind": "codex"]),
                          // From before `crew.project`, so its whole crew is left alone.
                          role("t3", "older", ["herdr.space": "crew-b"]),
                          role("t4", "newer", ["crew.project": "crew-b"]),
                          CoreTerminal(address: "t5", cwd: "/src/b"),
                          // No tab holds it, so there is an Unfiled Space to move into.
                          CoreTerminal(address: "t6", cwd: "/src/b")]
        let app: [String: Any] = ["spaces": [
            ["id": "s1", "name": "a", "tabs": [appTab("tb1", "t1"), appTab("tb2", "t2"), appTab("tb3", "t3"),
                                              appTab("tb4", "t4")]],
            ["id": "s2", "name": "b", "tabs": [appTab("tb5", "t5")]],
        ]]
        core.documents[HerdrAppStructure.documentName] = (app, 1)
        let backend = backend(core, layoutStore: .shared)
        for tab in ["tb1", "tb2", "tb3", "tb4"] {
            _ = try backend.moveTab(tab, toSpace: "s2", lastTabWasChecked: true, checkpoint: {})
        }
        XCTAssertEqual(core.callsTo("terminal.label").map { $0.params["terminal"] as? String }, ["t1"])
        XCTAssertEqual(core.callsTo("terminal.label").first?.params["labels"] as? [String: String],
                       [HerdrAppStructure.spaceLabel: "s2"])

        // Those left alone would be taken back from Unfiled by the app, so they stay out of it.
        let writes = core.callsTo("doc.set").count
        for tab in ["tb2", "tb3", "tb4"] {
            XCTAssertThrowsError(try backend.moveTab(tab, toSpace: CoreStructure.unfiledID, lastTabWasChecked: true,
                                                     checkpoint: {}), tab) {
                XCTAssertEqual($0 as? CoreLayoutRefusal, .crewRole)
            }
        }
        XCTAssertEqual(core.callsTo("doc.set").count, writes)
        XCTAssertEqual(core.callsTo("terminal.label").count, 1)

        _ = try backend.moveTab("tb1", toSpace: CoreStructure.unfiledID, lastTabWasChecked: true, checkpoint: {})
        XCTAssertNil(labels(core, "t1")[HerdrAppStructure.spaceLabel])
        XCTAssertEqual(labels(core, "t1")[HerdrAppStructure.tabLabel], "crew-tab")
        XCTAssertEqual(labels(core, "t1")["crew.project"], "crew-a")
    }

    func testAFailedClearStopsAMoveIntoUnfiled() throws {
        let core = FakeCore()
        let backend = backend(core, layoutStore: .shared)
        let space = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/a", label: nil))
        let tab = try XCTUnwrap(try backend.snapshot().tabs.first?.tabID)
        // A loose terminal, so there is an Unfiled to move into.
        core.update { $0.terminals.append(CoreTerminal(address: "t2", cwd: "/src/b")) }
        let document = try XCTUnwrap(writtenApp(core) as? NSDictionary)
        let writes = core.callsTo("doc.set").count
        core.update { $0.overrides["terminal.label"] = { _ in nil } }
        XCTAssertThrowsError(try backend.moveTab(tab, toSpace: CoreStructure.unfiledID, lastTabWasChecked: true,
                                                 checkpoint: {})) {
            XCTAssertEqual($0 as? CoreProtocolError, .remote(kind: "refused", message: "refused terminal.label"))
        }
        XCTAssertEqual(core.callsTo("doc.set").count, writes, "Nothing is written")
        XCTAssertEqual(writtenApp(core) as? NSDictionary, document)
        XCTAssertEqual(try backend.snapshot().panes.first { $0.paneID == "t1" }?.workspaceID, space)
    }

    func testAFailedLabelAfterAMoveIsReported() throws {
        let core = FakeCore()
        let backend = backend(core, layoutStore: .shared)
        let first = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/a", label: nil))
        let second = try backend.create(.space(sourceSpaceID: nil, cwd: "/src/b", label: nil))
        let tab = try XCTUnwrap(try backend.snapshot().tabs.first { $0.workspaceID == first }?.tabID)
        core.update { $0.overrides["terminal.label"] = { _ in nil } }
        XCTAssertThrowsError(try backend.moveTab(tab, toSpace: second, lastTabWasChecked: true, checkpoint: {})) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("The layout was saved"), $0.localizedDescription)
        }
        XCTAssertEqual(try backend.snapshot().panes.map(\.workspaceID), [second, second], "The move is saved")
    }

    func testAFailedKeepLeavesThatTerminalUnadopted() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a"),
                          CoreTerminal(address: "t2", cwd: "/src/x", labels: [HerdrAppStructure.spaceLabel: "X"])]
        core.documents[HerdrAppStructure.documentName] =
            (sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"]]]), 1)
        core.overrides["terminal.keep"] = { _ in nil }
        let backend = backend(core, layoutStore: .shared)
        XCTAssertNil(try backend.snapshot().layoutNotice)

        try backend.perform(.renameSpace(spaceID: "s1", label: "Mine"))
        XCTAssertEqual(HerdrAppStructure.addresses(in: writtenApp(core)), ["t1"])
        let snapshot = try backend.snapshot()
        XCTAssertEqual(snapshot.workspaces.map(\.label), ["Mine", "Unfiled"])
        XCTAssertEqual(snapshot.panes.first { $0.paneID == "t2" }?.workspaceID, CoreStructure.unfiledID)
        XCTAssertEqual(snapshot.layoutNotice?.contains("refused terminal.keep"), true)
        XCTAssertEqual(labels(core, "t2")[HerdrAppStructure.spaceLabel], "X", "Its labels stay")

        try backend.perform(.renameSpace(spaceID: "s1", label: "Again"))
        XCTAssertEqual(core.callsTo("terminal.keep").count, 1, "Not asked again")
        core.update { $0.terminals.removeAll { $0.address == "t2" } }
        XCTAssertNil(try backend.snapshot().layoutNotice, "Forgotten once the terminal ends")
    }

    func testARefusedKeepIsAskedAgainLater() throws {
        let core = coreWithTerminalsToAdopt(["t2"])
        core.overrides["terminal.keep"] = { _ in nil }
        let clock = TestClock()
        let backend = backend(core, layoutStore: .shared, now: { clock.now })
        try backend.perform(.renameSpace(spaceID: "s1", label: "One"))
        clock.now += CoreSessionBackend.keepRetryDelay - 1
        try backend.perform(.renameSpace(spaceID: "s1", label: "Two"))
        XCTAssertEqual(core.callsTo("terminal.keep").count, 1)

        clock.now += CoreSessionBackend.keepRetryDelay
        let waiting = try backend.snapshot()
        XCTAssertEqual(waiting.panes.first { $0.paneID == "t2" }?.workspaceID, CoreStructure.unfiledID,
                       "Only a change asks again")
        XCTAssertNotNil(waiting.layoutNotice)
        XCTAssertEqual(core.callsTo("terminal.keep").count, 1)
        try backend.perform(.renameSpace(spaceID: "s1", label: "Three"))
        XCTAssertEqual(core.callsTo("terminal.keep").count, 2)
        XCTAssertEqual(HerdrAppStructure.addresses(in: writtenApp(core)), ["t1"], "Still refused")

        core.update { $0.overrides["terminal.keep"] = { _ in [String: Any]() } }
        clock.now += CoreSessionBackend.keepRetryDelay
        try backend.perform(.renameSpace(spaceID: "s1", label: "Four"))
        XCTAssertEqual(HerdrAppStructure.addresses(in: writtenApp(core)), ["t1", "t2"])
        XCTAssertNil(try backend.snapshot().layoutNotice)
    }

    func testARefusedTerminalAnotherClientPlacesIsForgotten() throws {
        let core = coreWithTerminalsToAdopt(["t2"])
        core.overrides["terminal.keep"] = { _ in nil }
        let backend = backend(core, layoutStore: .shared)
        try backend.perform(.renameSpace(spaceID: "s1", label: "Mine"))
        XCTAssertNotNil(try backend.snapshot().layoutNotice)

        let block: (String) -> [String: Any] = { ["id": "p\($0)", "type": "block", "content": ["terminal": $0]] }
        core.update {
            $0.documents[HerdrAppStructure.documentName] = (self.sharedLayout([block("t1"), block("t2")]), 5)
        }
        let snapshot = try backend.snapshot()
        XCTAssertNil(snapshot.layoutNotice)
        XCTAssertEqual(snapshot.panes.first { $0.paneID == "t2" }?.workspaceID, "s1")
    }

    func testOneRefusedKeepDoesNotStopTheOtherAdoptions() throws {
        let core = coreWithTerminalsToAdopt(["t2", "t3"])
        core.overrides["terminal.keep"] = { params -> Any? in
            if params["terminal"] as? String == "t3" { return nil }
            return [String: Any]()
        }
        let backend = backend(core, layoutStore: .shared)
        try backend.perform(.renameSpace(spaceID: "s1", label: "Mine"))
        XCTAssertEqual(HerdrAppStructure.addresses(in: writtenApp(core)), ["t1", "t2"])
        let snapshot = try backend.snapshot()
        XCTAssertEqual(snapshot.panes.first { $0.paneID == "t3" }?.workspaceID, CoreStructure.unfiledID)
        XCTAssertEqual(snapshot.layoutNotice?.contains("A terminal"), true)
    }

    func testASnapshotDuringASplitDoesNotAdoptTheNewTerminal() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a")]
        let name = HerdrAppStructure.documentName
        core.documents[name] = (sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"]]]), 1)
        var held = false
        // Holds the split's read for its write: the new terminal is labelled but not placed.
        core.holdReplyIf = { [unowned core] call in
            guard !held, call.method == "doc.get", call.params["name"] as? String == name,
                  core.calls.contains(where: { $0.method == "terminal.run" }) else { return false }
            held = true
            return true
        }
        let backend = backend(core, layoutStore: .shared)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do { try backend.perform(.splitPane(spaceID: "s1", paneID: "t1", direction: "right")) }
            catch { XCTFail(error.localizedDescription) }
            finished.signal()
        }
        waitUntilBlocking("the split is held") { core.lock.withLock({ held }) }
        XCTAssertTrue(core.lock.withLock { held })
        XCTAssertEqual(try backend.snapshot().panes.map(\.paneID), ["t1"])
        for server in core.lock.withLock({ core.connections }) { server.releaseReplies() }
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)

        let written = try XCTUnwrap(writtenApp(core))
        let json = String(decoding: try JSONSerialization.data(withJSONObject: written), as: UTF8.self)
        XCTAssertEqual(json.components(separatedBy: "\"terminal\":\"t2\"").count, 2, "Placed exactly once")
        XCTAssertEqual(HerdrAppStructure.spaces(in: written, live: ["t1", "t2"], idPrefix: "").first?.tabs.map(\.root),
                       [.split(.right, ratio: 0.5, first: .terminal("t1"), second: .terminal("t2"))])
    }

    func testSplittingInUnfiledStaysOutOfHerdrApp() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a")]
        let backend = backend(core, layoutStore: .shared)
        try backend.perform(.splitPane(spaceID: CoreStructure.unfiledID, paneID: "t1", direction: "right"))
        XCTAssertNil(labels(core, "t2")[HerdrAppStructure.spaceLabel])
        XCTAssertFalse(HerdrAppStructure.hasSpace(CoreStructure.unfiledID, in: writtenApp(core)))
        XCTAssertTrue(HerdrAppStructure.addresses(in: writtenApp(core)).isEmpty)
        let snapshot = try backend.snapshot()
        XCTAssertEqual(snapshot.tabs.map(\.tabID), ["tab-t1"])
        XCTAssertEqual(snapshot.panes.map(\.paneID), ["t1", "t2"])
    }

    func testOnlyPanesOfEndedTerminalsArePruned() throws {
        let core = FakeCore()
        var lost = CoreTerminal(address: "t2", state: "finished")
        lost.reason = "holder_lost"
        var exited = CoreTerminal(address: "t3", state: "finished")
        exited.reason = "exited"
        core.terminals = [CoreTerminal(address: "t1", cwd: "/src/a"), lost, exited]
        core.documents[HerdrAppStructure.documentName] =
            (sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"]],
                           ["id": "p2", "type": "block", "content": ["terminal": "t2"]],
                           ["id": "p3", "type": "block", "content": ["terminal": "t3"]]]), 1)
        try backend(core, layoutStore: .shared).perform(.splitPane(spaceID: "s1", paneID: "t1", direction: "down"))
        XCTAssertEqual(HerdrAppStructure.addresses(in: writtenApp(core)), ["t1", "t2", "t4"])
    }

    func testAPaneTheAppKeepsOpenIsNotClosed() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1"), CoreTerminal(address: "t2")]
        core.documents[HerdrAppStructure.documentName] =
            (sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"], "closable": false],
                           ["id": "p2", "type": "block", "content": ["terminal": "t2"]]]), 1)
        let backend = backend(core, layoutStore: .shared)
        XCTAssertThrowsError(try backend.perform(.closePane(paneID: "t1"))) {
            XCTAssertEqual($0 as? CoreLayoutRefusal, .notClosable)
        }
        XCTAssertTrue(core.callsTo("terminal.kill").isEmpty)
        try backend.perform(.closePane(paneID: "t2"))
        XCTAssertEqual(core.callsTo("terminal.kill").compactMap { $0.params["terminal"] as? String }, ["t2"])
    }

    func testClosingATabEndsItsHiddenTerminals() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1"), CoreTerminal(address: "t2")]
        core.documents[HerdrAppStructure.documentName] =
            (sharedLayout([["id": "p1", "type": "block", "content": ["terminal": "t1"]],
                           ["id": "p2", "type": "block", "content": ["terminal": "t2"], "hidden": true]]), 1)
        let backend = backend(core, layoutStore: .shared)
        XCTAssertEqual(try backend.snapshot().panes.map(\.paneID), ["t1"])
        try backend.perform(.closeTab(tabID: "tb1"))
        XCTAssertEqual(core.callsTo("terminal.kill").compactMap { $0.params["terminal"] as? String }, ["t1", "t2"])
    }

    // MARK: Live

    func testDockerCodexUpdatesSpaceAndExplorer() throws {
        let fixture = try DockerCoreFixture()
        defer { fixture.restoreSSH() }
        let session = fixture.machine.session
        let backend = try fixture.backend()
        defer { backend.disconnect() }
        let space = try backend.create(.space(sourceSpaceID: nil, cwd: "/tmp", label: nil))
        defer { try? backend.perform(.closeSpace(spaceID: space)) }
        let initial = try backend.snapshot()
        let pane = try XCTUnwrap(initial.panes.first { $0.workspaceID == space }?.paneID)
        let project = "/tmp/wooloo-codex-project"
        XCTAssertEqual(initial.workspaces.first { $0.workspaceID == space }?.label, "tmp")
        XCTAssertEqual(WorkspaceFiles.location(snapshot: initial, workspaceID: space,
                                              session: session, machine: fixture.machine)?.root, "/tmp")

        let watching = expectation(description: "Received initial Space")
        let updated = expectation(description: "Directory change reached Space and Explorer")
        watching.assertForOverFulfill = false
        updated.assertForOverFulfill = false
        let watcher = CoreSessionWatcher(backend: backend)
        let stopped = DispatchGroup()
        stopped.enter()
        Thread {
            defer { stopped.leave() }
            do {
                try watcher.run { snapshot, _ in
                    watching.fulfill()
                    let location = WorkspaceFiles.location(snapshot: snapshot, workspaceID: space,
                                                           session: session, machine: fixture.machine)
                    if location?.root == project, location?.workspaceLabel == "wooloo-codex-project" {
                        updated.fulfill()
                    }
                }
            } catch { XCTFail("Core event stream failed: \(error)") }
        }.start()
        defer {
            watcher.cancel()
            XCTAssertEqual(stopped.wait(timeout: .now() + 8), .success)
        }
        wait(for: [watching], timeout: 10)
        try backend.sendInput(to: pane, text: "cd /tmp/wooloo-codex-project && codex\r", keys: [])
        wait(for: [updated], timeout: 20)
        struct Terminals: Decodable {
            struct Terminal: Decodable {
                struct Foreground: Decodable { let name: String; let cwd: String }
                let address: String
                let foreground: Foreground?
            }
            let terminals: [Terminal]
        }
        let deadline = Date().addingTimeInterval(15)
        var screen = ""
        while Date() < deadline {
            let list = try backend.connection().call("terminal.list", [:], as: Terminals.self)
            let process = list.terminals.first { $0.address == pane }?.foreground
            screen = try backend.paneText(pane)
            if process?.name == "codex", process?.cwd == project, !screen.isEmpty { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTFail("Codex did not remain in the foreground in the project. Screen: \(screen)")
    }

    @MainActor
    func testDockerMoveTabAndOpenRemotePreview() async throws {
        let fixture = try DockerCoreFixture()
        defer { fixture.restoreSSH() }
        let backend = try fixture.backend()
        defer { backend.disconnect() }
        let source = try backend.create(.space(sourceSpaceID: nil, cwd: "/tmp", label: "Source"))
        defer { try? backend.perform(.closeSpace(spaceID: source)) }
        let destination = try backend.create(.space(sourceSpaceID: nil, cwd: "/tmp/wooloo-codex-project", label: "Project"))
        defer { try? backend.perform(.closeSpace(spaceID: destination)) }
        let tab = try backend.create(.tab(spaceID: source, cwd: "/tmp"))
        let before = try backend.snapshot()
        let pane = try XCTUnwrap(before.panes.first { $0.tabID == tab && $0.workspaceID == source })
        try backend.perform(.renameTab(tabID: tab, label: "Moved shell"))
        try backend.sendInput(to: pane.paneID, text: "export WOOLOO_MOVED_TAB=retained\r", keys: [])
        _ = try backend.moveTab(tab, toSpace: destination, lastTabWasChecked: false) {}
        backend.disconnect()
        let after = try backend.snapshot()
        XCTAssertEqual(after.tabs.filter { $0.workspaceID == source }.count, 1)
        XCTAssertEqual(after.tabs.filter { $0.workspaceID == destination }.count, 2)
        XCTAssertEqual(after.tabs.first { $0.tabID == tab }?.label, "Moved shell")
        XCTAssertEqual(after.panes.first { $0.paneID == pane.paneID }?.workspaceID, destination)
        try backend.sendInput(to: pane.paneID, text: "echo moved-$WOOLOO_MOVED_TAB-shell\r", keys: [])
        let marker = "moved-retained-shell"
        let promptDeadline = Date().addingTimeInterval(10)
        while try !backend.paneText(pane.paneID).contains(marker), Date() < promptDeadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(try backend.paneText(pane.paneID).contains(marker))
        let location = try XCTUnwrap(WorkspaceFiles.location(snapshot: after, workspaceID: destination,
                                                             session: fixture.machine.session, machine: fixture.machine))
        XCTAssertEqual(location.root, "/tmp/wooloo-codex-project")
        let store = WorkspaceDocumentStore(persistence: nil)
        store.showSpace(destination)
        store.open(.file, path: "preview.md", at: location, preview: true)
        let deadline = Date().addingTimeInterval(15)
        while store.visibleDocuments.contains(where: { $0.isLoading }), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let document = try XCTUnwrap(store.visibleDocuments.first)
        XCTAssertEqual(document.text, "Remote Wooloo Preview\n")
        XCTAssertTrue(document.isPreview)
        XCTAssertTrue(document.supportsPreview)
        XCTAssertEqual(document.markdownMode, .preview)
        XCTAssertEqual(store.activeID, document.id)
        store.showSpace(source)
        XCTAssertTrue(store.visibleDocuments.isEmpty)
        store.showSpace(destination)
        XCTAssertEqual(store.activeID, document.id)
    }

    func testDockerReopeningGitWorktreeKeepsItsSpaceAndTerminal() throws {
        let fixture = try DockerCoreFixture()
        defer { fixture.restoreSSH() }
        let checkout = "/tmp/wooloo-checkout"
        let item = SessionCreation.worktreeSpace(checkout: checkout, repository: "/tmp/wooloo-repository")
        let backend = try fixture.backend()
        defer { backend.disconnect() }
        let space = try backend.create(item)
        let pane = try XCTUnwrap(backend.snapshot().panes.first { $0.workspaceID == space }?.paneID)
        backend.disconnect()
        let reopened = try fixture.backend()
        defer { reopened.disconnect() }
        defer { try? reopened.perform(.closeSpace(spaceID: space)) }
        XCTAssertEqual(try reopened.create(item), space)
        let snapshot = try reopened.snapshot()
        XCTAssertEqual(snapshot.workspaces.filter { $0.worktree?.checkoutPath == checkout }.map(\.workspaceID), [space])
        XCTAssertEqual(snapshot.panes.filter { $0.workspaceID == space }.map(\.paneID), [pane])
        let location = try XCTUnwrap(WorkspaceFiles.location(snapshot: snapshot, workspaceID: space,
                                                             session: fixture.machine.session, machine: fixture.machine))
        XCTAssertEqual(location.root, checkout)
    }

    private struct DockerCoreFixture {
        let machine = HerdrMachineProfile(id: "docker", label: "Docker", target: "wooloo-docker",
                                          session: "wooloo-ui-test", enabled: true)
        let originalSSH = WorkspaceFiles.sshExecutable

        init() throws {
            guard let ssh = ProcessInfo.processInfo.environment["WOOLOO_DOCKER_SSH"] else {
                throw XCTSkip("Run scripts/core-docker-codex.sh")
            }
            WorkspaceFiles.sshExecutable = ssh
        }

        func restoreSSH() { WorkspaceFiles.sshExecutable = originalSSH }

        func backend() throws -> CoreSessionBackend {
            CoreSessionBackend(target: try HerdrCoreSupport.target(session: machine.session, machine: machine))
        }
    }

    private func localLiveBackend() throws -> CoreSessionBackend {
        guard let hc = ProcessInfo.processInfo.environment["WOOLOO_CORE_LIVE_HC"] else {
            throw XCTSkip("Set WOOLOO_CORE_LIVE_HC to an hc executable to run against a real core")
        }
        let session = ProcessInfo.processInfo.environment["HC_SESSION"] ?? "wooloo-ui-test"
        guard session != "default" else {
            throw XCTSkip("Live Core tests require an isolated session. Set HC_SESSION to a test session.")
        }
        return CoreSessionBackend(target: .local(hc: hc, session: session))
    }

    func testLocalNewTabStartsInExplorerDirectory() throws {
        try checkNewTabDirectory(on: localLiveBackend(), directory: "/private/tmp")
    }

    func testDockerNewTabStartsInExplorerDirectory() throws {
        let fixture = try DockerCoreFixture()
        defer { fixture.restoreSSH() }
        try checkNewTabDirectory(on: fixture.backend(), directory: "/tmp/wooloo-codex-project")
    }

    private func checkNewTabDirectory(on backend: CoreSessionBackend, directory: String) throws {
        defer { backend.disconnect() }
        let space = try backend.create(.space(sourceSpaceID: nil, cwd: "/", label: nil))
        defer { try? backend.perform(.closeSpace(spaceID: space)) }
        let root = try XCTUnwrap(backend.snapshot().panes.first { $0.workspaceID == space })
        try backend.sendInput(to: root.paneID, text: "cd \(directory)\r", keys: [])
        func explorerRoot() throws -> String? {
            WorkspaceFiles.location(snapshot: try backend.snapshot(), workspaceID: space,
                                    session: "wooloo-ui-test", machine: nil)?.root
        }
        let deadline = Date().addingTimeInterval(10)
        while try explorerRoot() != directory, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertEqual(try explorerRoot(), directory)

        let tab = try backend.create(.tab(spaceID: space, cwd: nil))
        let child = try XCTUnwrap(backend.snapshot().panes.first { $0.tabID == tab })
        try backend.sendInput(to: child.paneID, text: "echo START=$(pwd -P)=END\r", keys: [])
        let expected = "START=\(directory)=END"
        let outputDeadline = Date().addingTimeInterval(10)
        while try !backend.paneText(child.paneID).contains(expected), Date() < outputDeadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(try backend.paneText(child.paneID).contains(expected), expected)
    }

    func testLiveCore() throws {
        let backend = try localLiveBackend()
        defer { backend.disconnect() }
        let space = try backend.create(.space(sourceSpaceID: nil, cwd: NSTemporaryDirectory(), label: "wooloo live check"))
        defer { try? backend.perform(.closeSpace(spaceID: space)) }
        let snapshot = try backend.snapshot()
        let id = try XCTUnwrap(snapshot.panes.first { $0.workspaceID == space }?.paneID)
        XCTAssertEqual(snapshot.workspaces.first { $0.workspaceID == space }?.label, "wooloo live check")
        try backend.sendInput(to: id, text: "echo wooloo-live-check\r", keys: [])
        let deadline = Date().addingTimeInterval(10)
        var text = ""
        while Date() < deadline {
            text = try backend.paneText(id)
            if text.contains("wooloo-live-check\n") || text.components(separatedBy: "wooloo-live-check").count > 2 { break }
            usleep(200_000)
        }
        XCTAssertTrue(text.components(separatedBy: "wooloo-live-check").count > 2, text)
        // An empty value removes a label on a real core too.
        try backend.setPinned(id, true)
        XCTAssertEqual(try backend.snapshot().agents.first { $0.paneID == id }.map(\.pinned) ?? true, true)
        let pinned = try backend.connect().call("terminal.list", [:], as: CoreListResult.self).terminals.first { $0.address == id }
        XCTAssertEqual(pinned?.labels["herdr.pinned"], "1")
        try backend.setPinned(id, false)
        let unpinned = try backend.connect().call("terminal.list", [:], as: CoreListResult.self).terminals.first { $0.address == id }
        XCTAssertNil(unpinned?.labels["herdr.pinned"])
        XCTAssertNotNil(backend.core?.id)
    }
}

private final class SnapshotRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [HerdrSnapshot] = []
    var snapshots: [HerdrSnapshot] { lock.withLock { values } }

    func append(_ snapshot: HerdrSnapshot) -> Int {
        lock.withLock {
            values.append(snapshot)
            return values.count
        }
    }
}

private extension Data {
    func decodedResult() throws {
        struct Empty: Decodable {}
        _ = try CoreConnection.result(Empty.self, from: self)
    }
}

extension CoreConnectionTests {
    func testClosedGenerationCannotWriteInputCreditOrAutomaticReplies() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        let attached = try connection.call("terminal.attach", ["terminal": "t1"], as: CoreAttachResult.self)
        let generation = try XCTUnwrap(connection.channelGeneration(attached.channel))
        connection.discard(channel: attached.channel)
        for kind: CoreFrameKind in [.data, .credit, .automaticInput] {
            XCTAssertThrowsError(try connection.send(CoreFrame(channel: attached.channel, kind: kind, payload: Data([1])), ifActiveGeneration: generation))
        }
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == attached.channel && $0.kind != .close })
    }

    func testAuxiliaryEventSubscriptionClosePreservesMainNotifications() throws {
        let core = FakeCore()
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        let main = try connection.call("events.subscribe", as: CoreSubscribeResult.self)
        let channel = try XCTUnwrap(main.channel)
        let received = expectation(description: "main receives restart after auxiliary close")
        connection.route(channel: channel, onData: { data in
            var lines = CoreEventLines()
            if lines.append(data).contains(where: { $0.type == "restarted" }) { received.fulfill() }
        }, onClose: {})
        let auxiliary = try connection.call("events.subscribe", as: CoreSubscribeResult.self)
        connection.discard(channel: try XCTUnwrap(auxiliary.channel))
        server.emit(type: "restarted", terminal: "t1")
        wait(for: [received], timeout: 2)
        XCTAssertFalse(server.recordedFrames().contains { $0.channel == channel && $0.kind == .close })
    }

    func testEarlyRemoteClosePreservesPresentationGenerationAndUnroutedData() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }
        let attached = try connection.call("terminal.attach", ["terminal": "t1"], as: CoreAttachResult.self, presentation: true)
        server.send(Data("hello".utf8), on: attached.channel)
        server.closeChannel(attached.channel)
        let deadline = Date().addingTimeInterval(2)
        while connection.channelGeneration(attached.channel) != nil && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        let generation = try XCTUnwrap(connection.presentationGeneration(channel: attached.channel))
        let dropped = connection.discard(channel: attached.channel)
        XCTAssertEqual(dropped, Data("hello".utf8))
        connection.recordPresentationDrain(dropped.count, channel: attached.channel, generation: generation)
        XCTAssertEqual(connection.presentationBytesReceived, 5)
        XCTAssertEqual(connection.presentationBytesDrained, 5)
    }

    func testRetireInputIsPrunedOnDiscardAndRemoteClose() throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        let server = core.connect()
        let connection = CoreConnection(transport: server)
        try connection.open()
        defer { connection.close() }

        let first = try connection.call("terminal.attach", ["terminal": "t1"], as: CoreAttachResult.self)
        let firstGeneration = try XCTUnwrap(connection.channelGeneration(first.channel))
        connection.retireInput(generation: firstGeneration)
        XCTAssertEqual(connection.retiredInputGenerationCount, 1)
        XCTAssertThrowsError(try connection.send(CoreFrame(channel: first.channel, kind: .data, payload: Data([1])), ifActiveGeneration: firstGeneration))
        connection.discard(channel: first.channel, ifActiveGeneration: firstGeneration)
        XCTAssertEqual(connection.retiredInputGenerationCount, 0)

        let second = try connection.call("terminal.attach", ["terminal": "t1"], as: CoreAttachResult.self)
        let secondGeneration = try XCTUnwrap(connection.channelGeneration(second.channel))
        connection.retireInput(generation: secondGeneration)
        XCTAssertEqual(connection.retiredInputGenerationCount, 1)
        server.closeChannel(second.channel)
        let deadline = Date().addingTimeInterval(2)
        while connection.channelGeneration(second.channel) != nil && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertEqual(connection.retiredInputGenerationCount, 0)

        connection.retireInput(generation: secondGeneration)
        XCTAssertEqual(connection.retiredInputGenerationCount, 0)
    }
}

/// When and how a stream's bytes are credited back (#471). The fake core returns about one frame per read, as a real
/// one's output comes, and answers `hasInput` from its queue, so nothing here depends on how fast the machine is.
extension CoreConnectionTests {
    private static let frame = 4096

    /// A connection with `count` streams attached. Route them before sending.
    private func streams(_ count: Int, window: Bool = false, transport: (FakeCoreServer) -> CoreTransport = { $0 }) throws
        -> (core: FakeCore, server: FakeCoreServer, connection: CoreConnection, channels: [UInt32]) {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        let server = core.connect()
        server.readLimit = CoreFrame.headerLength + Self.frame
        server.enforcesWindow = window
        let connection = CoreConnection(transport: transport(server))
        try connection.open()
        addTeardownBlock { connection.close() }
        let channels = try (0..<count).map { _ in try attach(connection) }
        return (core, server, connection, channels)
    }

    private func attach(_ connection: CoreConnection) throws -> UInt32 {
        try connection.call("terminal.attach", ["terminal": "t1"], as: CoreAttachResult.self).channel
    }

    private func credited(_ core: FakeCore, _ server: FakeCoreServer, _ channel: UInt32) -> Int {
        core.lock.withLock { server.credits[channel] ?? 0 }
    }

    /// Waits until `channel` was credited `bytes`, then checks with one more call that no more follows.
    private func assertCredited(_ bytes: Int, _ core: FakeCore, _ server: FakeCoreServer, _ connection: CoreConnection, _ channel: UInt32,
                                _ message: String = "", line: UInt = #line) throws {
        let deadline = Date().addingTimeInterval(20)
        while credited(core, server, channel) < bytes, Date() < deadline { usleep(2_000) }
        _ = try attach(connection)
        XCTAssertEqual(credited(core, server, channel), bytes, message, line: line)
    }

    func testABurstIsCreditedInFewFramesAndExactly() throws {
        let (core, server, connection, channels) = try streams(1)
        connection.route(channel: channels[0], onData: { _ in }, onClose: {})
        // Ends below the threshold: the rest is owed once the stream goes quiet.
        let burst = Array(repeating: Data(count: Self.frame), count: 1000) + [Data(count: 5)]
        server.send(burst.map { (channels[0], $0) })
        try assertCredited(1000 * Self.frame + 5, core, server, connection, channels[0])
        let frames = core.lock.withLock { server.creditFrames }.map(\.bytes)
        XCTAssertEqual(frames, Array(repeating: CoreConnection.creditThreshold, count: 125) + [5], "1001 DATA frames")
    }

    func testStreamsLongerThanTheWindowNeverStall() throws {
        let window = CoreConnection.streamWindow
        for (name, size, total) in [("small frames", 16, window + window / 4), ("large frames", 100_000, window * 6)] {
            let (core, server, connection, channels) = try streams(1, window: true)
            let taken = Counter()
            connection.route(channel: channels[0], onData: { taken.add($0.count) }, onClose: {})
            let count = total / size
            server.send(Array(repeating: (channels[0], Data(count: size)), count: count))
            try assertCredited(count * size, core, server, connection, channels[0], name)
            XCTAssertEqual(taken.value, count * size, name)
        }
        let (core, server, connection, channels) = try streams(2, window: true)
        for channel in channels { connection.route(channel: channel, onData: { _ in }, onClose: {}) }
        server.send((0..<600).flatMap { index in channels.map { ($0, Data(count: index % 2 == 0 ? 100 : Self.frame)) } })
        for channel in channels {
            try assertCredited(300 * (100 + Self.frame), core, server, connection, channel, "two at once")
        }
    }

    /// The quiet wait never comes while another stream goes on, so a small debt stays. The window is what lets its stream go on.
    func testADebtHeldWhileAnotherStreamGoesOnDoesNotStallItsStream() throws {
        let (core, server, connection, channels) = try streams(2, window: true)
        let (quiet, busy) = (channels[0], channels[1])
        let window = CoreConnection.streamWindow
        let atTheEnd = Locked<Int?>(nil), taken = Counter()
        connection.route(channel: quiet, onData: { _ in }, onClose: {})
        connection.route(channel: busy, onData: { [weak self] data in
            taken.add(data.count)
            if taken.value == 3 * window, let self { atTheEnd.value = credited(core, server, quiet) }
        }, onClose: {})
        // What the quiet stream sends after the busy one's end is more than a whole window.
        server.send([(quiet, Data(count: 1000))] + Array(repeating: (busy, Data(count: Self.frame)), count: 3 * window / Self.frame))
        try assertCredited(3 * window, core, server, connection, busy)
        XCTAssertEqual(atTheEnd.value, 0, "Held while the other stream went on")
        server.send(Array(repeating: (quiet, Data(count: Self.frame)), count: window / Self.frame + 10))
        try assertCredited(1000 + window + 10 * Self.frame, core, server, connection, quiet)
    }

    /// The same, with both sending at once: the debt is still there when its stream sends more than a window.
    func testAStreamThatOwesALittleSendsMoreThanAWindowBesideABusyOne() throws {
        let (core, server, connection, channels) = try streams(2, window: true)
        for channel in channels { connection.route(channel: channel, onData: { _ in }, onClose: {}) }
        let window = CoreConnection.streamWindow, frames = 2 * window / Self.frame
        server.send([(channels[0], Data(count: 1000))]
            + Array(repeating: (channels[1], Data(count: Self.frame)), count: frames)
            + Array(repeating: (channels[0], Data(count: Self.frame)), count: frames))
        try assertCredited(1000 + 2 * window, core, server, connection, channels[0])
        try assertCredited(2 * window, core, server, connection, channels[1])
        let first = core.lock.withLock { server.creditFrames }.first { $0.channel == channels[0] }
        XCTAssertGreaterThanOrEqual(first?.bytes ?? 0, CoreConnection.creditThreshold, "Its first credit is not the small debt alone")
    }

    /// #561: a second stream that nobody sees leaves the line to the one shown. After the window that Core sends without credit,
    /// it never has more than `streamWindow - heldBack` on the way, and nothing stalls or is lost.
    func testAStreamHeldBackNeverHasMoreThanASmallPartOnTheWay() throws {
        let (core, server, connection, channels) = try streams(2, window: true)
        let (shown, second) = (channels[0], channels[1])
        let window = CoreConnection.streamWindow, small = window - CoreConnection.heldBack, total = 6 * window
        XCTAssertEqual(small, 64 * 1024)
        connection.holdBack(channel: second, generation: connection.channelGeneration(second))
        let taken = Counter(), mostAhead = Locked(0)
        connection.route(channel: shown, onData: { _ in }, onClose: {})
        connection.route(channel: second, onData: { [weak self] data in
            taken.add(data.count)
            guard let self else { return }
            // What Core may still send past what came: its window, and all it was credited.
            let ahead = window + credited(core, server, second) - taken.value
            if taken.value > window { mostAhead.value = max(mostAhead.value, ahead) }
        }, onClose: {})
        server.send(Array(repeating: (second, Data(count: Self.frame)), count: total / Self.frame))
        try assertCredited(total - CoreConnection.heldBack, core, server, connection, second, "All but what is held back")
        XCTAssertEqual(taken.value, total, "Nothing stalls")
        XCTAssertLessThanOrEqual(mostAhead.value, small)
        XCTAssertGreaterThan(mostAhead.value, 0)

        // Shown now: it is an ordinary stream, and the credit in the end is what it brought.
        connection.payHeldBack(channel: second, generation: connection.channelGeneration(second))
        try assertCredited(total, core, server, connection, second)
        server.send(Array(repeating: (second, Data(count: Self.frame)), count: 2 * window / Self.frame))
        try assertCredited(total + 2 * window, core, server, connection, second, "Nothing is held back after that")
        connection.payHeldBack(channel: second, generation: connection.channelGeneration(second))
        try assertCredited(total + 2 * window, core, server, connection, second, "Nor paid twice")
    }

    /// The history may be shorter than what is held back, and come before the stream is routed.
    func testAShortStreamHeldBackIsPaidWhatItBrought() throws {
        let (core, server, connection, channels) = try streams(1, window: true)
        let generation = connection.channelGeneration(channels[0])
        server.send(Data(count: 50_000), on: channels[0])
        _ = try attach(connection)
        connection.holdBack(channel: channels[0], generation: generation)
        connection.route(channel: channels[0], onData: { _ in }, onClose: {})
        try assertCredited(0, core, server, connection, channels[0])
        connection.payHeldBack(channel: channels[0], generation: generation)
        XCTAssertEqual(credited(core, server, channels[0]), 50_000, "Paid at once")
        server.send(Data(count: 7), on: channels[0])
        try assertCredited(50_007, core, server, connection, channels[0])
    }

    /// The stream is dropped before it is shown, and Core gives its number to another.
    func testWhatWasHeldBackIsNotPaidToAnotherStream() throws {
        let (core, server, connection, channels) = try streams(1)
        let old = connection.channelGeneration(channels[0])
        connection.holdBack(channel: channels[0], generation: old)
        connection.route(channel: channels[0], onData: { _ in }, onClose: {})
        server.send(Data(count: 1000), on: channels[0])
        _ = try attach(connection)
        connection.discard(channel: channels[0], ifActiveGeneration: old)
        core.lock.withLock { server.recycledChannel = channels[0] }
        XCTAssertEqual(try attach(connection), channels[0])
        connection.route(channel: channels[0], onData: { _ in }, onClose: {})
        connection.payHeldBack(channel: channels[0], generation: old)
        server.send(Data(count: 5), on: channels[0])
        try assertCredited(5, core, server, connection, channels[0])
        // Nor is the new one held back for the old one.
        connection.holdBack(channel: channels[0], generation: old)
        server.send(Data(count: 6), on: channels[0])
        try assertCredited(11, core, server, connection, channels[0])
    }

    /// Runs `body` while the reader is inside a handler that took `held` bytes of `channels[1]`, with 1000 bytes of
    /// `channels[0]` handed over and not credited yet.
    private func whileOwed(_ streams: (core: FakeCore, server: FakeCoreServer, connection: CoreConnection, channels: [UInt32]),
                           held: Int = 1, _ body: (_ leave: DispatchSemaphore) throws -> Void) throws {
        let (core, server, connection, channels) = streams
        let entered = DispatchSemaphore(value: 0), leave = DispatchSemaphore(value: 0)
        connection.route(channel: channels[0], onData: { _ in }, onClose: {})
        connection.route(channel: channels[1], onData: { _ in entered.signal(); leave.wait() }, onClose: {})
        defer { leave.signal() }
        server.send([(channels[0], Data(count: 1000)), (channels[1], Data(count: held))])
        XCTAssertEqual(entered.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(credited(core, server, channels[0]), 0, "Owed, not credited yet")
        try body(leave)
    }

    func testCreditOwedToAClosedStreamIsDropped() throws {
        let closings: [(String, (CoreConnection, UInt32) throws -> Void)] = [
            ("discard", { $0.discard(channel: $1) }),
            ("close", { try $0.send(CoreFrame(channel: $1, kind: .close, payload: Data())) }),
            ("close of a generation", {
                try $0.send(CoreFrame(channel: $1, kind: .close, payload: Data()), ifActiveGeneration: XCTUnwrap($0.channelGeneration($1)))
            }),
        ]
        for (name, close) in closings {
            let streams = try streams(2)
            try whileOwed(streams) { _ in try close(streams.connection, streams.channels[0]) }
            try assertCredited(1, streams.core, streams.server, streams.connection, streams.channels[1], name)
            XCTAssertEqual(credited(streams.core, streams.server, streams.channels[0]), 0, name)
        }
        // From the core's side, with its CLOSE right behind the bytes.
        let streams = try streams(2)
        let closed = expectation(description: "closed")
        streams.connection.route(channel: streams.channels[0], onData: { [server = streams.server, channel = streams.channels[0]] _ in
            server.closeChannel(channel)
        }, onClose: { closed.fulfill() })
        streams.server.send(Data(count: 1000), on: streams.channels[0])
        wait(for: [closed], timeout: 10)
        _ = try attach(streams.connection)
        XCTAssertEqual(credited(streams.core, streams.server, streams.channels[0]), 0, "closed by the core")
    }

    func testARecycledChannelIsNotCreditedForItsPredecessor() throws {
        let streams = try streams(2)
        let (core, server, connection, channels) = streams
        let attached = expectation(description: "attached again")
        try whileOwed(streams) { leave in
            connection.discard(channel: channels[0])
            core.lock.withLock { server.recycledChannel = channels[0] }
            Thread.detachNewThread { [self] in
                guard (try? attach(connection)) == channels[0] else { return }
                connection.route(channel: channels[0], onData: { _ in }, onClose: {})
                server.send(Data(count: 5), on: channels[0])
                attached.fulfill()
                leave.signal()
            }
            let deadline = Date().addingTimeInterval(10)
            while core.lock.withLock({ server.recycledChannel != nil }), Date() < deadline { usleep(2_000) }
            // Holds the reader once more, behind the attach's answer: the connection is never quiet, so the old
            // debt is still there when the new stream's bytes are taken.
            server.send(Data(count: 1), on: channels[1])
        }
        wait(for: [attached], timeout: 10)
        try assertCredited(5, core, server, connection, channels[0])
    }

    /// #561: whoever opened a stream learns late that it ended, when its number may be another stream's.
    func testAStreamIsKnownByTheGenerationItsReplyBrought() throws {
        let (core, server, connection, channels) = try streams(1)
        func open() throws -> (channel: UInt32, generation: UUID?) {
            let opened = try connection.open("terminal.attach", ["terminal": "t1", "cols": 80, "rows": 24], as: CoreAttachResult.self)
            return (opened.result.channel, opened.generation)
        }
        let first = try open()
        XCTAssertNotEqual(first.channel, channels[0])
        server.send(Data("old".utf8), on: first.channel)
        server.closeChannel(first.channel)
        core.lock.withLock { server.recycledChannel = first.channel }
        let second = try open()
        XCTAssertEqual(second.channel, first.channel)
        XCTAssertNotEqual(second.generation, first.generation)
        server.send(Data("new".utf8), on: second.channel)
        _ = try attach(connection)
        // The first one's owner gets nothing that is not its own, and closes nothing.
        var ended = false
        connection.route(channel: first.channel, ifActiveGeneration: first.generation, onData: { XCTFail("\($0)") }, onClose: { ended = true })
        XCTAssertTrue(ended)
        ended = false
        connection.discard(channel: first.channel, ifActiveGeneration: first.generation)
        var received = Data()
        connection.route(channel: second.channel, ifActiveGeneration: second.generation, onData: { received += $0 }, onClose: { ended = true })
        XCTAssertEqual(String(decoding: received, as: UTF8.self), "new")
        XCTAssertFalse(ended)
        XCTAssertFalse(server.recordedFrames().contains { $0.kind == .close && $0.channel == second.channel })
    }

    /// `route` hands these over on its caller's thread, while the reader already waits for more.
    func testBytesBeforeTheRouteAreCreditedExactlyOnceTaken() throws {
        let (core, server, connection, channels) = try streams(1)
        let size = CoreConnection.creditThreshold + 7000
        server.send(Data(count: size), on: channels[0])
        server.sendResize(cols: 90, rows: 20, on: channels[0])
        server.send(Data(count: 300), on: channels[0])
        _ = try attach(connection)
        XCTAssertEqual(credited(core, server, channels[0]), 0, "Nobody took them yet")
        var creditedBefore: [Int] = []
        connection.route(channel: channels[0], onData: { [weak self] _ in
            if let self { creditedBefore.append(credited(core, server, channels[0])) }
        }, onClose: {})
        XCTAssertEqual(creditedBefore, [0, size], "Each only after it was taken")
        XCTAssertEqual(credited(core, server, channels[0]), size + 300, "Credited by the time route returns")
        try assertCredited(size + 300, core, server, connection, channels[0])
    }

    /// One reader serves every stream: while a handler holds it, what the others are owed waits, and nothing is lost.
    func testASlowHandlerDoesNotLoseOrStallAnotherStreamsCredit() throws {
        let streams = try streams(2, window: true)
        let (core, server, connection, channels) = streams
        let held = CoreConnection.creditThreshold + 1
        try whileOwed(streams, held: held) { _ in
            server.send(Array(repeating: (channels[0], Data(count: Self.frame)), count: 100))
            XCTAssertEqual(credited(core, server, channels[1]), 0, "Its bytes are not taken until the handler returns")
        }
        try assertCredited(1000 + 100 * Self.frame, core, server, connection, channels[0])
        try assertCredited(held, core, server, connection, channels[1])
    }

    /// A transport that cannot tell whether more is coming gets its credit before every read.
    func testATransportThatCannotTellIsCreditedBeforeEveryRead() throws {
        let (core, server, connection, channels) = try streams(1, transport: { PlainTransport($0) })
        connection.route(channel: channels[0], onData: { _ in }, onClose: {})
        server.send(Array(repeating: (channels[0], Data(count: Self.frame)), count: 20))
        try assertCredited(20 * Self.frame, core, server, connection, channels[0])
        XCTAssertEqual(core.lock.withLock { server.creditFrames }.map(\.bytes), Array(repeating: Self.frame, count: 20))
    }

    func testAProcessTransportTellsWhetherThereIsInput() throws {
        let transport = try ProcessCoreTransport(executable: "/bin/cat", arguments: [])
        let start = Date()
        XCTAssertFalse(transport.hasInput(within: 0.05), "Nothing was written")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.045, "It waits for as long as it may")
        try transport.write(Data("x".utf8))
        XCTAssertTrue(transport.hasInput(within: 20))
        XCTAssertTrue(transport.hasInput(within: 0), "Still there: it reads nothing itself")
        XCTAssertEqual(try transport.read(), Data("x".utf8))
        XCTAssertFalse(transport.hasInput(within: 0))
        // Closed from another thread during the wait: the end is input too, and `read` is what reports it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { transport.close() }
        XCTAssertTrue(transport.hasInput(within: 20))
        XCTAssertEqual(try transport.read(), Data())
        XCTAssertTrue(transport.hasInput(within: 20), "And stays so")
    }
}

/// A transport with only what the protocol asks for.
private final class PlainTransport: CoreTransport, @unchecked Sendable {
    private let server: FakeCoreServer
    init(_ server: FakeCoreServer) { self.server = server }
    func read() throws -> Data { try server.read() }
    func write(_ data: Data) throws { try server.write(data) }
    func close() { server.close() }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    var value: Int { lock.withLock { total } }
    func add(_ count: Int) { lock.withLock { total += count } }
}

/// A transport whose end reaches the thread that reads it only when the test says so.
private final class LateEndTransport: CoreTransport, @unchecked Sendable {
    private let server: FakeCoreServer
    private let end = DispatchSemaphore(value: 0)

    init(_ server: FakeCoreServer) { self.server = server }

    func letItEnd() { end.signal() }

    func read() throws -> Data {
        let data = try server.read()
        if data.isEmpty { end.wait() }
        return data
    }

    func write(_ data: Data) throws { try server.write(data) }
    func close() { server.close() }
}
