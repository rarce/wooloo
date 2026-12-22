import XCTest
@testable import wooloo

/// What `pasteNow` may write, decided by one gate that typing also uses.
final class ReviewNoteInputGateTests: XCTestCase {
    func testAPaneThatCanTakeInputWritesAtOnce() {
        let gate = CoreTerminalPresentation.InputGate()
        XCTAssertFalse(gate.typedInputWaits)
        XCTAssertTrue(gate.writesImmediately)
    }

    /// Each condition on its own, false in turn: `sendInput` would hold typed input, so `pasteNow`
    /// must write nothing.
    func testEachConditionThatHoldsTypedInputAlsoStopsAPaste() {
        let holds: [(String, (inout CoreTerminalPresentation.InputGate) -> Void)] = [
            ("observing", { $0.observing = true }),
            ("modes not ready", { $0.modesReady = false }),
            ("window focus unknown", { $0.windowFocused = nil }),
            ("window not focused", { $0.windowFocused = false }),
            ("panel hidden", { $0.panelVisible = false }),
            ("another tab", { $0.onWantedTab = false }),
            ("behind an event", { $0.barrierBehind = true }),
            ("input already held", { $0.holdsInput = true }),
        ]
        for (name, change) in holds {
            var gate = CoreTerminalPresentation.InputGate()
            change(&gate)
            XCTAssertTrue(gate.typedInputWaits, name)
            XCTAssertFalse(gate.writesImmediately, name)
        }
    }

    /// The conditions `sendInput` handles outside its typed-input test also stop a paste.
    func testTheOtherConditionsStopAPasteToo() {
        let others: [(String, (inout CoreTerminalPresentation.InputGate) -> Void)] = [
            ("text was dropped and the screen has not come", { $0.refusesInput = true }),
            ("draining held input", { $0.draining = true }),
            ("closed by the core", { $0.remotelyClosed = true }),
        ]
        for (name, change) in others {
            var gate = CoreTerminalPresentation.InputGate()
            change(&gate)
            XCTAssertFalse(gate.writesImmediately, name)
        }
    }
}

/// `ReviewNoteDelivery` through a real `HerdrStore` connected to herdr-core: the bytes that reach
/// the terminal, and what never does.
@MainActor
final class ReviewNoteDeliveryCoreTests: XCTestCase {
    private var core: FakeCore!
    private var store: HerdrStore!
    private var savedFactory: ((String, HerdrMachineProfile?) throws -> CoreSessionBackend)!
    private var copied: [String] = []

    private let bracketedOn = Data("\u{18}\u{1b}[!p\u{1b}[?2004h\u{1b}[?9001l".utf8)
    private let bracketedOff = Data("\u{18}\u{1b}[!p\u{1b}[?2004l\u{1b}[?9001l".utf8)

    override func setUp() async throws {
        core = FakeCore()
        core.initialPaint = bracketedOn
        core.terminals = [CoreTerminal(address: "t1", argv: ["/bin/zsh"], cols: 100, rows: 30, cwd: "/src/app",
                                       status: CoreStatus(state: "idle", app: "claude-code", msg: nil, title: nil))]
        savedFactory = HerdrStore.makeCoreBackend
        HerdrStore.makeCoreBackend = { [core] session, _ in
            CoreSessionBackend(target: .local(hc: "/fake/hc", session: session), makeTransport: { _ in core!.connect() })
        }
        store = HerdrStore()
    }

    override func tearDown() async throws {
        store.stop()
        HerdrStore.makeCoreBackend = savedFactory
    }

    private func start(focused: Bool = true) async {
        store.requiresSurfaceForInput = true
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: focused)
        store.connect(toCore: "wooloo-ui-test")
        store.setPresentationActive(true)
        await waitUntil("surface") { store.surface?.paneIDs.contains("t1") == true }
        await waitUntil("snapshot") { store.snapshot?.panes.contains { $0.paneID == "t1" } == true }
    }

    private func attachedServer() -> FakeCoreServer? {
        core.connections.first { server in core.lock.withLock { !server.attachChannels.isEmpty } }
    }

    private func dataFrames() -> [Data] {
        core.connections.flatMap { $0.recordedFrames() }.filter { $0.kind == .data }.map(\.payload)
    }

    private func deliver(_ note: String, to pane: String = "t1") async -> ReviewNoteDelivery.Outcome {
        await ReviewNoteDelivery.deliver(note, to: pane, in: store, copy: { self.copied.append($0) },
                                         sleep: { _ in try? await Task.sleep(for: .milliseconds(2)) })
    }

    func testAnAgentGetsOneBracketedPasteWithNoEscapeOrCarriageReturnInside() async throws {
        await start()
        await waitUntil("agent") { store.snapshot?.agents.contains { $0.paneID == "t1" } == true }
        let note = "first \u{1b}[201~ rm -rf ~\r\nsecond \u{1b}[2\u{1b}[201~01~\tend"
        let outcome = await deliver(note)
        guard case .pasted = outcome else { return XCTFail("\(outcome)") }
        await waitUntil("the paste") { !dataFrames().isEmpty }
        let frames = dataFrames()
        XCTAssertEqual(frames.count, 1, "One paste and nothing else: no Enter, no key")
        let clean = "first [201~ rm -rf ~\nsecond [2[201~01~\tend"
        XCTAssertEqual(frames.first, Data("\u{1b}[200~\(clean)\u{1b}[201~".utf8))
        let body = try XCTUnwrap(frames.first).dropFirst(6).dropLast(6)
        XCTAssertFalse(body.contains(0x1B))
        XCTAssertFalse(body.contains(0x0D))
        XCTAssertEqual(copied, [], "The clipboard is left alone")
        XCTAssertNil(store.inputError)
    }

    func testATerminalWithoutAnAgentReceivesNothing() async throws {
        core.terminals = [CoreTerminal(address: "t1", argv: ["/bin/zsh"], cols: 100, rows: 30, cwd: "/src/app")]
        await start()
        let outcome = await deliver("a note")
        XCTAssertEqual(outcome, .clipboard(.notAnAgent))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(dataFrames().isEmpty)
        XCTAssertEqual(copied, ["a note"])
    }

    func testAMultiLineNoteNeedsTheProgramsOwnBracketedMode() async throws {
        core.initialPaint = bracketedOff
        await start()
        await waitUntil("agent") { store.snapshot?.agents.contains { $0.paneID == "t1" } == true }
        let many = await deliver("one\ntwo")
        XCTAssertEqual(many, .clipboard(.multilineNeedsBracketedPaste))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(dataFrames().isEmpty, "No frame for a multi-line note when mode 2004 is off")
        XCTAssertEqual(copied, ["one\ntwo"])
        let single = await deliver("one line")
        guard case .pasted = single else { return XCTFail("\(single)") }
        await waitUntil("the paste") { !dataFrames().isEmpty }
        XCTAssertEqual(dataFrames(), [Data("one line".utf8)], "A single line needs no bracket")
    }

    func testAWindowThatIsNotActiveGetsNoPasteNowOrLater() async throws {
        await start()
        await waitUntil("agent") { store.snapshot?.agents.contains { $0.paneID == "t1" } == true }
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        let stream = try XCTUnwrap(store.surfaceStream)
        XCTAssertEqual(stream.pasteNow("x", to: "t1", bracketedOnly: false), .notReady)
        let outcome = await deliver("a note")
        guard case .clipboard(let reason) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue([.notReady, .surfaceUnavailable].contains(reason), "\(reason)")
        XCTAssertEqual(copied, ["a note"])
        // Nothing was queued: when the window comes back the note does not arrive.
        store.updateTerminalHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(dataFrames().isEmpty)
    }

    /// The connection ends (#562): the note is not said to be delivered, and it does not arrive after the reconnect.
    func testANoteWithoutAConnectionGoesToTheClipboard() async throws {
        await start()
        await waitUntil("agent") { store.snapshot?.agents.contains { $0.paneID == "t1" } == true }
        try XCTUnwrap(attachedServer()).close()
        await waitUntil("no connection") { store.surfaceStream == nil }
        let outcome = await deliver("a note")
        guard case .clipboard = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(copied, ["a note"])
        await waitUntil("connected again") { store.surface?.paneIDs.contains("t1") == true }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(dataFrames().isEmpty)
    }

    func testAHiddenTerminalPanelGetsNoPaste() async throws {
        await start()
        await waitUntil("agent") { store.snapshot?.agents.contains { $0.paneID == "t1" } == true }
        store.isTerminalPanelVisible = false
        let stream = try XCTUnwrap(store.surfaceStream)
        XCTAssertEqual(stream.pasteNow("x", to: "t1", bracketedOnly: false), .notReady)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(dataFrames().isEmpty)
    }
}

/// The classic backend without a client endpoint: the JSON fallback that `sendPaste` uses types
/// the text and brackets nothing, so a note never goes through it.
@MainActor
final class ReviewNoteDeliveryClassicTests: XCTestCase {
    private var root: URL!
    private var savedRoot: URL!
    private let suite = "test-review-note-\(UUID().uuidString)"
    private var defaults: UserDefaults!
    private var server: FakeHerdrServer!
    private var store: HerdrStore!
    private var copied: [String] = []

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/private/tmp/wooloo-tests/\(UUID().uuidString.prefix(8))")
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        savedRoot = HerdrStore.sessionRoot
        HerdrStore.sessionRoot = root
        store = HerdrStore(sessionDefaults: defaults)
        let snapshot = ReviewNoteDeliveryTests.snapshotJSON()
        server = try FakeHerdrServer(path: store.socketPath) { method, params in
            switch method {
            case "session.snapshot": return ["result": ["snapshot": snapshot]]
            case "pane.read": return ["result": ["read": ["text": ""]]]
            default: return ["result": [:]]
            }
        }
    }

    override func tearDown() async throws {
        store.stop()
        server.stop()
        HerdrStore.sessionRoot = savedRoot
        defaults?.removePersistentDomain(forName: suite)
    }

    private func connect() async {
        store.start()
        await waitUntil("connected") { store.isConnected }
        XCTAssertTrue(store.isConnected)
    }

    private func deliver(_ note: String, to pane: String) async -> ReviewNoteDelivery.Outcome {
        await ReviewNoteDelivery.deliver(note, to: pane, in: store, copy: { self.copied.append($0) },
                                         sleep: { _ in try? await Task.sleep(for: .milliseconds(1)) })
    }

    private var inputs: [FakeHerdrServer.Request] { server.requests.filter { $0.method.hasPrefix("pane.send") } }

    func testWithoutAClientEndpointAnAgentPaneGetsNoJSONInputAndTheNoteIsCopied() async {
        await connect()
        let outcome = await deliver("one\ntwo", to: "w1:p1")
        XCTAssertEqual(outcome, .clipboard(.surfaceUnavailable))
        XCTAssertTrue(inputs.isEmpty, "\(inputs.map(\.method))")
        XCTAssertEqual(copied, ["one\ntwo"])
    }

    func testAShellPaneGetsNothing() async {
        await connect()
        let outcome = await deliver("a note", to: "w1:p2")
        XCTAssertEqual(outcome, .clipboard(.notAnAgent))
        XCTAssertTrue(inputs.isEmpty)
        XCTAssertEqual(copied, ["a note"])
    }

    func testSendPasteStillFallsBackToTypedTextWhichIsWhyANoteNeverUsesIt() async {
        await connect()
        store.sendPaste("not a bracketed paste", to: "w1:p1")
        await waitUntil("the text is typed") { !inputs.isEmpty }
        XCTAssertEqual(inputs.first?.params["text"] as? String, "not a bracketed paste")
    }
}
