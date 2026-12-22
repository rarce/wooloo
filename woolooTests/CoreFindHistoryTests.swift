import AppKit
import XCTest
@testable import wooloo

/// #483: a new find in a pane tries a deeper attach beside the displayed one, and switches only when it holds more.
@MainActor
final class CoreFindHistoryTests: XCTestCase {
    private nonisolated static let prologue = "\u{18}\u{1b}[!p\u{1b}[?2004l"
    private nonisolated static let epilogue = "\u{1b}[?9001l"

    private nonisolated static func paint(lines: Int, finished: Bool = true) -> Data {
        Data((prologue + (0..<lines).map { "line \($0)\r\n" }.joined() + (finished ? epilogue : "")).utf8)
    }

    /// A presentation of a core with `t1` (and `t2`), whose paints depend on the history asked for.
    private final class Harness {
        let core = FakeCore()
        let presentation: CoreTerminalPresentation
        let backend: CoreSessionBackend
        let worker: Task<Void, Error>
        let held = Locked(false)
        let clipboard = Locked([String]())
        /// The parts of the deep paint after the first, for a test that sends them later.
        let deepRest: [Data]

        init(shallow: Int = 100, deep: Int = 3000, deepFinished: Bool = true, terminals: Int = 1, parts: Int = 1) {
            let all = CoreFindHistoryTests.paint(lines: deep, finished: deepFinished)
            let size = (all.count + parts - 1) / parts
            let pieces = stride(from: 0, to: all.count, by: size).map { Data(all[$0..<min($0 + size, all.count)]) }
            let first = pieces[0]
            deepRest = Array(pieces.dropFirst())
            core.terminals = (1...terminals).map { CoreTerminal(address: "t\($0)", cols: 80, rows: 24) }
            core.initialPaintForAttach = { params in
                (params["history"] as? Int ?? 0) >= CoreFindWidening.history ? first : CoreFindHistoryTests.paint(lines: shallow)
            }
            let core = core
            backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "find-history"), makeTransport: { _ in core.connect() })
            presentation = CoreTerminalPresentation(backend: backend)
            let held = held
            presentation.drainHeld = { held.value }
            presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
            presentation.focus(tabID: "tab-t1")
            let presentation = presentation
            let clipboard = clipboard
            worker = Task.detached {
                try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                     onReady: {}, onSurface: { _ in }, onAgents: nil,
                                     onClipboard: { text in clipboard.value.append(text) })
            }
        }

        func attaches(history: Int? = nil) -> [[String: Any]] {
            core.callsTo("terminal.attach").map(\.params).filter { history == nil || $0["history"] as? Int == history }
        }
        var deepAttaches: Int { attaches(history: CoreFindWidening.history).count }
        var lines: Int? { presentation.searchedLines(in: "t1") }

        func eventually(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
            let end = Date().addingTimeInterval(timeout)
            while !condition() {
                if Date() > end { XCTFail("Timed out: \(what)"); return }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        /// The pane is attached and its first paint is in.
        func ready() async throws {
            try await eventually("first paint") { (self.lines ?? 0) > 100 }
        }

        func stop() async {
            presentation.cancel()
            _ = try? await worker.value
        }
    }

    private final class Locked<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    func testANewFindSwitchesToTheDeeperAttachmentOnceAndThenNeverAgain() async throws {
        let h = Harness()
        try await h.ready()
        let before = try XCTUnwrap(h.lines)
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        XCTAssertGreaterThan(try XCTUnwrap(h.lines), before)
        XCTAssertEqual(h.deepAttaches, 1)
        XCTAssertEqual(h.presentation.wideningPanes, [])
        // Closing and opening the bar, a new query: the attachment a switch made is born spent.
        h.presentation.cancelWidening()
        h.presentation.widenHistory(in: "t1")
        h.presentation.widenHistory(in: "t1")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(h.deepAttaches, 1, "no second replay")
        await h.stop()
    }

    func testACandidateWithNoMoreHistoryIsDroppedAndSpendsTheTry() async throws {
        let h = Harness(shallow: 100, deep: 100)
        try await h.ready()
        let before = try XCTUnwrap(h.lines)
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the candidate was asked for") { h.deepAttaches == 1 }
        try await h.eventually("the candidate is gone") { h.presentation.wideningPanes.isEmpty }
        XCTAssertEqual(h.lines, before, "the displayed attachment stays")
        h.presentation.widenHistory(in: "t1")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(h.deepAttaches, 1, "the try is spent")
        XCTAssertEqual(h.attaches().count, 2)
        await h.stop()
    }

    func testCoreRefusingTheDeeperAttachKeepsTheAttachmentAndTheTree() async throws {
        let h = Harness()
        h.core.update { $0.refusesHistoryAbove = CoreTerminalPresentation.attachHistory }
        try await h.ready()
        let before = try XCTUnwrap(h.lines)
        let lists = h.core.callsTo("terminal.list").count
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the refused attach was asked for") { h.deepAttaches == 1 }
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(h.lines, before)
        XCTAssertEqual(h.core.callsTo("terminal.list").count, lists, "the tree is not reloaded")
        XCTAssertEqual(h.presentation.wideningPanes, [])
        h.presentation.widenHistory(in: "t1")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(h.deepAttaches, 1, "not repeated")
        XCTAssertTrue(h.attaches(history: 0).isEmpty, "no recovery attach with no history")
        await h.stop()
    }

    func testAPaintThatNeverEndsIsDroppedWhenItGoesQuietWithoutAHistoryZeroAttach() async throws {
        let h = Harness(deepFinished: false)
        try await h.ready()
        let before = try XCTUnwrap(h.lines)
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the candidate was asked for") { h.deepAttaches == 1 }
        try await h.eventually("it is dropped once quiet") { h.presentation.wideningPanes.isEmpty }
        XCTAssertEqual(h.lines, before)
        XCTAssertTrue(h.attaches(history: 0).isEmpty, "a candidate never re-attaches with history 0")
        XCTAssertEqual(h.attaches().count, 2)
        await h.stop()
    }

    /// With the drain held a candidate stays pending until the event is in; once released it is judged against the world.
    private func pendingCandidate(_ h: Harness) async throws {
        try await h.ready()
        h.held.value = true
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the candidate was asked for") { h.deepAttaches == 1 && h.presentation.wideningPanes == ["t1"] }
    }

    private func assertDropped(_ h: Harness, _ event: String) async throws {
        h.held.value = false
        h.presentation.nudge()
        try await h.eventually("\(event): the candidate is gone") { h.presentation.wideningPanes.isEmpty }
        XCTAssertLessThan(h.lines ?? 0, 2000, "\(event): nothing switched")
        XCTAssertTrue(h.attaches(history: 0).isEmpty, event)
    }

    func testAResizeUnderAPendingCandidateDropsIt() async throws {
        let h = Harness()
        try await pendingCandidate(h)
        h.presentation.resize(cols: 100, rows: 30, cellWidth: 8, cellHeight: 16)
        try await assertDropped(h, "resize")
        await h.stop()
    }

    func testALostFocusUnderAPendingCandidateDropsIt() async throws {
        let h = Harness()
        try await pendingCandidate(h)
        h.presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        try await assertDropped(h, "focus")
        await h.stop()
    }

    func testAnotherTabUnderAPendingCandidateDropsIt() async throws {
        let h = Harness(terminals: 2)
        try await pendingCandidate(h)
        h.presentation.focus(tabID: "tab-t2")
        try await assertDropped(h, "tab switch")
        await h.stop()
    }

    func testClosingTheBarDropsAPendingCandidateAndSpendsTheTry() async throws {
        let h = Harness()
        try await pendingCandidate(h)
        h.presentation.cancelWidening()
        XCTAssertEqual(h.presentation.wideningPanes, [])
        h.held.value = false
        h.presentation.widenHistory(in: "t1")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(h.deepAttaches, 1, "the try is spent")
        XCTAssertLessThan(h.lines ?? 0, 2000)
        await h.stop()
    }

    func testAConnectionThatDropsEndsAPendingCandidate() async throws {
        let h = Harness()
        try await pendingCandidate(h)
        h.presentation.cancel()
        _ = try? await h.worker.value
        XCTAssertEqual(h.presentation.wideningPanes, [])
    }

    func testAnAttachmentAFocusChangeMadeIsTriedAgainByANewFind() async throws {
        let h = Harness()
        try await h.ready()
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        // Focus leaves and returns: the pane attaches again with the usual history, and a new find tries again.
        h.presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        h.presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        try await h.eventually("the usual attach after the focus change") { h.attaches(history: CoreTerminalPresentation.attachHistory).count > 1 }
        try await h.eventually("the new attachment holds the usual history") { (h.lines ?? Int.max) < 2000 }
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("a second deep attach") { h.deepAttaches == 2 }
        await h.stop()
    }

    /// After a switch the new stream is the pane's: a query is answered once, on it, and a copy reaches the window.
    func testAfterASwitchTheQueriesAreAnsweredOnTheNewStreamAndTheClipboardWorks() async throws {
        let h = Harness()
        try await h.ready()
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        let server = try XCTUnwrap(h.core.lock.withLock { h.core.connections.first })
        let channels = h.core.lock.withLock { server.attachChannels }
        XCTAssertEqual(channels.count, 2)
        let replies = { (channel: UInt32) in
            server.recordedFrames().filter { ($0.kind == .data || $0.kind == .automaticInput) && $0.channel == channel }
        }
        let before = replies(channels[1]).count
        // A cursor position request on the new stream: exactly one reply, on that stream.
        server.send(Data("\u{1b}[6n".utf8), on: channels[1])
        try await h.eventually("the reply") { replies(channels[1]).count > before }
        try await Task.sleep(for: .milliseconds(150))
        let answered = Array(replies(channels[1]).dropFirst(before))
        XCTAssertEqual(answered.count, 1)
        XCTAssertTrue(String(decoding: answered.first?.payload ?? Data(), as: UTF8.self).hasSuffix("R"))
        XCTAssertTrue(replies(channels[0]).isEmpty, "nothing is answered on the old stream")
        // OSC 52 on the new stream reaches the window's clipboard handler.
        server.send(Data("\u{1b}]52;c;\(Data("copied".utf8).base64EncodedString())\u{07}".utf8), on: channels[1])
        try await h.eventually("the copy") { h.clipboard.value == ["copied"] }
        await h.stop()
    }

    /// After a switch a key's echo is paced as for any shown stream: it consumes the wait for it.
    func testAfterASwitchAKeysEchoIsPacedAsForAnyShownStream() async throws {
        let h = Harness()
        try await h.ready()
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        let server = try XCTUnwrap(h.core.lock.withLock { h.core.connections.first })
        let channel = try XCTUnwrap(h.core.lock.withLock { server.attachChannels.last })
        XCTAssertTrue(h.presentation.sendInput(.text("b"), to: "t1"))
        XCTAssertEqual(h.presentation.inputEchoPending, "t1")
        server.send(Data("b".utf8), on: channel)
        try await h.eventually("the echo clears the wait for it") { h.presentation.inputEchoPending == nil }
        await h.stop()
    }

    /// A paint that stalls between its parts is still waited for, and still switches: three parts 0.6 s apart take 1.2 s,
    /// longer than the quiet interval, so only a deadline pushed back by each part keeps the candidate alive.
    func testAPaintInThreePartsAMomentApartStillSwitches() async throws {
        let h = Harness(parts: 3)
        try await h.ready()
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the candidate has its first part") { h.deepAttaches == 1 && h.presentation.wideningPanes == ["t1"] }
        let server = try XCTUnwrap(h.core.lock.withLock { h.core.connections.first })
        let channel = try XCTUnwrap(h.core.lock.withLock { server.attachChannels.last })
        for part in h.deepRest {
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(h.presentation.wideningPanes, ["t1"], "still waiting")
            server.send(part, on: channel)
        }
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.presentation.wideningPanes, [])
        await h.stop()
    }
}
