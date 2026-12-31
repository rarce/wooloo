import AppKit
import WoolooTerminalEngine
import XCTest
@testable import wooloo

/// #483: a new find in a pane tries a deeper attach beside the displayed one, and switches only when it holds more.
@MainActor
final class CoreFindHistoryTests: XCTestCase {
    /// The last `count` of the lines that the terminal printed: `line 0` to `line 2999`.
    private nonisolated static func paint(lines count: Int, finished: Bool = true, alternate: String? = nil) -> Data {
        FakeCore.paint(lines: (3000 - count..<3000).map { "line \($0)" }, history: count, alternate: alternate, finished: finished)
    }

    /// The screen alone.
    private nonisolated static let screen = FakeCore.paint(lines: (0..<3000).map { "line \($0)" }, history: 0)

    /// A presentation of a core with `t1` (and `t2`), whose paints depend on the history asked for.
    private final class Harness {
        let core = FakeCore()
        let presentation: CoreTerminalPresentation
        let backend: CoreSessionBackend
        let worker: Task<Void, Error>
        let held = Locked(false)
        let surfaces = Locked([HerdrSurface]())
        let clipboard = Locked([String]())
        /// The parts of the deep paint after the first, for a test that sends them later.
        let deepRest: [Data]

        init(shallow: Int = 100, deep: Int = 3000, deepFinished: Bool = true, terminals: Int = 1, parts: Int = 1, alternate: String? = nil,
             remote: Bool = false, split: Bool = false, focused: Bool = true, holding: Bool = false, panesWait: TimeInterval = 0.025,
             attachTimeout: TimeInterval = 10,
             prepare: (FakeCore) -> Void = { _ in }) {
            let all = CoreFindHistoryTests.paint(lines: deep, finished: deepFinished, alternate: alternate)
            let size = (all.count + parts - 1) / parts
            let pieces = stride(from: 0, to: all.count, by: size).map { Data(all[$0..<min($0 + size, all.count)]) }
            let first = pieces[0]
            deepRest = Array(pieces.dropFirst())
            core.terminals = (1...terminals).map { CoreTerminal(address: "t\($0)", cols: 80, rows: 24) }
            core.initialPaintForAttach = { params in
                let history = params["history"] as? Int ?? 0
                if history >= CoreFindWidening.history { return first }
                return remote ? FakeCore.paint(lines: (3000 - deep..<3000).map { "line \($0)" }, history: history, alternate: alternate)
                    : CoreFindHistoryTests.paint(lines: shallow, alternate: alternate)
            }
            if split {
                let structure = CoreStructure(spaces: [.init(id: "s", name: "Split", tabs: [
                    .init(id: "split", name: nil, root: .split(.right, ratio: 0.5, first: .terminal("t1"), second: .terminal("t2")))])])
                core.documents[CoreStructure.documentName] = (structure.encoded(over: nil), 1)
            }
            if remote { core.greeting = [CoreTarget.banner] }
            let core = core, local = CoreTarget.local(hc: "/fake/hc", session: "find-history")
            let target = remote ? CoreTarget(executable: "/fake/ssh", arguments: ["dev-host"], banner: CoreTarget.banner) : local
            backend = split ? CoreSessionBackend(target: target, layoutStore: { .wooloo }, makeTransport: { _ in core.connect() })
                : CoreSessionBackend(target: target, makeTransport: { _ in core.connect() })
            presentation = CoreTerminalPresentation(backend: backend)
            let held = held
            presentation.drainHeld = { held.value }
            presentation.panesWait = panesWait
            presentation.attachTimeout = attachTimeout
            if holding { core.holdReplyIf = { $0.method == "terminal.attach" } }
            prepare(core)
            presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: focused)
            presentation.focus(tabID: split ? "split" : "tab-t1")
            let presentation = presentation
            let clipboard = clipboard, surfaces = surfaces
            worker = Task.detached {
                try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                     onReady: {}, onSurface: { surface in surfaces.value.append(surface) }, onAgents: nil,
                                     onClipboard: { text in clipboard.value.append(text) })
            }
        }

        func attaches(history: Int? = nil) -> [[String: Any]] {
            core.callsTo("terminal.attach").map(\.params).filter { history == nil || $0["history"] as? Int == history }
        }
        /// The histories that were asked for on a second stream, by pane.
        var histories: [String] {
            attaches().filter { $0["resumed"] as? Bool == true }.map { "\($0["terminal"]!):\($0["history"]!)" }
        }
        /// The screen came, and nothing else yet. On the main thread, so that the last key is typed after any wait for it.
        @MainActor func hasScreen(_ pane: String = "t1") async throws {
            try await eventually("the screen of \(pane)") { (self.presentation.searchedLines(in: pane) ?? 0) >= 24 }
            if let typist { typist.cancel(); type("a"); self.typist = nil }
        }
        var isLoading: Bool? { surfaces.value.last?.paneScrollback["t1"]?.isLoadingHistory }
        private var typist: Task<Void, Never>?
        /// Someone types until the screen is there, which puts the history off for half a second from then on.
        func typing() -> Self {
            type("a")
            // Not on the main thread, which may stall while the test process starts.
            typist = Task.detached { [presentation] in
                while !Task.isCancelled {
                    _ = presentation.sendInput(.text("a"), to: "t1")
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            return self
        }
        func stopTyping() { typist?.cancel(); typist = nil }
        func type(_ text: String, in pane: String = "t1") { _ = presentation.sendInput(.text(text), to: pane) }
        /// From now on, answers no history.
        func holdHistories() { core.update { $0.holdReplyIf = { $0.method == "terminal.attach" && $0.params["resumed"] as? Bool == true } } }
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

        var server: FakeCoreServer { core.lock.withLock { core.connections.first! } }
        var channels: [UInt32] { let server = server; return core.lock.withLock { server.attachChannels } }
        /// The program prints `text`: Core sends it on every stream of the terminal.
        func prints(_ text: String, to only: [UInt32]? = nil) {
            server.send((only ?? channels).map { ($0, Data(text.utf8)) })
        }
        func isClosed(_ channel: UInt32) -> Bool { server.recordedFrames().contains { $0.kind == .close && $0.channel == channel } }
        /// The text of the rows in view.
        var view: [String] {
            presentation.withEmulator("t1") { emulator in
                let state = emulator.scrollbackState
                return (state.topRow..<state.topRow + state.viewportRows).map { row in
                    (emulator.text(fromRow: row, column: 0, toRow: row, column: state.cols, generation: state.generation) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } ?? []
        }
        func scrollUp(_ lines: Int) {
            for _ in 0..<lines / 10 {
                _ = presentation.sendInput(.mouse(.init(kind: .scrollUp, column: 0, row: 0, modifiers: 0, lines: 10)), to: "t1")
            }
        }
        var scrollback: HerdrPaneScrollback? { surfaces.value.last?.paneScrollback["t1"] }
        /// The window has text selected in these rows of its last surface.
        func select(_ rows: ClosedRange<Int>?) {
            presentation.setSelection(rows.map { TerminalSelectedRows(paneID: "t1", generation: scrollback!.generation, rows: $0) })
        }
        /// The row that holds `text` now.
        func row(_ text: String) throws -> ClosedRange<Int> {
            let row = presentation.withEmulator("t1") { emulator -> Int? in
                let state = emulator.scrollbackState
                return emulator.rowTexts(state.minRow..<state.minRow + state.totalRows).firstIndex { $0.hasPrefix(text) }.map { $0 + state.minRow }
            }
            let found = try XCTUnwrap(row ?? nil)
            return found...found
        }
        /// What Copy reads in `rows` of the surface `scrollback`.
        func copy(_ rows: ClosedRange<Int>, of scrollback: HerdrPaneScrollback) -> String? {
            presentation.selectedText(in: "t1", generation: scrollback.generation, fromRow: rows.lowerBound, column: 0,
                                      toRow: rows.upperBound, column: scrollback.cols)
        }
        @discardableResult
        func find(_ query: String, times: Int = 1, request: UInt64 = 1) async throws -> TerminalFindResult? {
            var result: TerminalFindResult?
            for time in 0..<times {
                result = try await BlockingWork.run(priority: .userInitiated) { [presentation] in
                    presentation.find(query, in: "t1", older: true, request: request + UInt64(time))
                }
            }
            return result
        }
        /// The answers to cursor queries that reached Core.
        var answers: Int {
            server.recordedFrames().filter { ($0.kind == .data || $0.kind == .automaticInput) && $0.payload.last == 0x52 }.count
        }

        /// Keeps Core's answer to the second attach back.
        func hold() {
            core.update { $0.holdReplyIf = { $0.method == "terminal.attach" && ($0.params["history"] as? Int ?? 0) >= CoreFindWidening.history } }
        }
        func isAsked() async throws { try await eventually("the candidate was asked for") { self.deepAttaches == 1 } }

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

    /// #561, pacing: while nobody sees the second stream, most of what it brings is not credited, so that Core never has much of
    /// it to send. Once it is the pane's it is owed nothing.
    func testTheSecondStreamIsCreditedWhenItIsShown() async throws {
        let h = Harness(deepFinished: false)
        try await h.ready()
        let server = h.server, total = 300 * 1024
        func credited(_ channel: UInt32) -> Int { h.core.lock.withLock { server.credits[channel] ?? 0 } }
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("it is there") { h.presentation.wideningPanes == ["t1"] }
        let second = h.channels[1], painted = Self.paint(lines: 3000, finished: false).count
        h.prints(String(repeating: "\u{1b}[0m", count: (total - painted) / 4), to: [second])
        let sent = painted + (total - painted) / 4 * 4
        try await h.eventually("all but what is held back") { credited(second) == sent - CoreConnection.heldBack }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(credited(second), sent - CoreConnection.heldBack)
        h.prints("\u{1b}[?9001l", to: [second])
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        try await h.eventually("the rest") { credited(second) == sent + 8 }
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

    // MARK: A switch that nobody sees (#561)

    func testTheShownPaneGoesOnWhileCoreAnswersTheSecondAttach() async throws {
        let h = Harness()
        try await h.ready()
        h.hold()
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        let shown = h.channels[0]
        h.prints("while it waits\r\n", to: [shown])
        try await h.eventually("the output is drawn", timeout: 1) { h.view.contains("while it waits") }
        for key in ["a", "b", "c"] { XCTAssertTrue(h.presentation.sendInput(.text(key), to: "t1")) }
        let typed = { h.server.recordedFrames().filter { $0.kind == .data && $0.channel == shown }.map { String(decoding: $0.payload, as: UTF8.self) } }
        try await h.eventually("the keys go out at once and in order", timeout: 1) { typed() == ["a", "b", "c"] }
        await h.stop()
    }

    /// Keys typed before the answer, before the switch and after it reach the program once and in order.
    func testKeysTypedAroundASwitchArriveOnceAndInOrder() async throws {
        let h = Harness()
        try await h.ready()
        h.hold()
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        for key in 0..<20 { XCTAssertTrue(h.presentation.sendInput(.text("\(key),"), to: "t1")) }
        h.server.releaseReplies()
        for key in 20..<400 {
            XCTAssertTrue(h.presentation.sendInput(.text("\(key),"), to: "t1"))
            if key % 20 == 0 { try await Task.sleep(for: .milliseconds(2)) }
        }
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        for key in 400..<420 { XCTAssertTrue(h.presentation.sendInput(.text("\(key),"), to: "t1")) }
        let channels = h.channels
        let typed = { h.server.recordedFrames().filter { $0.kind == .data && channels.contains($0.channel) } }
        let text = { typed().map { String(decoding: $0.payload, as: UTF8.self) }.joined() }
        try await h.eventually("all of them") { text().hasSuffix("419,") }
        XCTAssertEqual(text(), (0..<420).map { "\($0)," }.joined())
        XCTAssertEqual(typed().last?.channel, channels[1])
        await h.stop()
    }

    /// Core gives up a history whose viewer is too far behind and paints the screen alone: rows would be missing in between.
    func testAHistoryCutByARepaintIsNeverShown() async throws {
        let h = Harness(deepFinished: false)
        try await h.ready()
        let before = try XCTUnwrap(h.lines)
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the candidate has the first part") { h.presentation.wideningPanes == ["t1"] }
        let candidate = h.channels[1]
        h.server.send(Self.paint(lines: 23), on: candidate)
        try await h.eventually("it is dropped") { h.presentation.wideningPanes.isEmpty && h.isClosed(candidate) }
        XCTAssertEqual(h.lines, before)
        XCTAssertFalse(h.isClosed(h.channels[0]))
        await h.stop()
    }

    /// The view is across the seam between the history and the screen of the first attachment, which the new one has elsewhere.
    func testAScrolledViewStaysOnItsText() async throws {
        let h = Harness()
        try await h.ready()
        h.prints((0..<30).map { "new \($0)\r\n" }.joined())
        try await h.eventually("the output") { h.view.contains("new 29") }
        h.scrollUp(40)
        h.core.update { core in
            let lines = (0..<3000).map { "line \($0)" } + (0..<30).map { "new \($0)" }
            core.initialPaintForAttach = { _ in FakeCore.paint(lines: lines, history: 3030) }
        }
        let text = h.view
        XCTAssertFalse(text.contains(""), "No row that nobody printed: \(text)")
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.view, text)
        await h.stop()
    }

    /// The window asks with the rows of the surface it has, before it has one of the new attachment.
    func testASelectionCopiesTheSameTextAcrossASwitch() async throws {
        let h = Harness()
        try await h.ready()
        try await h.eventually("a surface") { h.surfaces.value.last?.paneScrollback["t1"] != nil }
        let old = try XCTUnwrap(h.surfaces.value.last?.paneScrollback["t1"])
        // From the history into the screen, across the seam of each attachment; and on one side of it.
        let ranges = [(10, 5, 90, 3), (3, 0, 20, 6), (85, 2, 95, 0), (12, 1, 12, 7)]
        let copy = { (range: (Int, Int, Int, Int)) in
            h.presentation.selectedText(in: "t1", generation: old.generation, fromRow: range.0, column: range.1, toRow: range.2, column: range.3)
        }
        let before = ranges.map(copy)
        XCTAssertTrue(before.allSatisfy { $0?.isEmpty == false }, "\(before)")
        XCTAssertFalse(before[0]?.contains("\n\n") == true, "No row that nobody printed")
        h.select(3...95)
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(ranges.map(copy), before)
        await h.stop()
    }

    func testTheSelectedMatchAndTheViewStayAcrossASwitch() async throws {
        let h = Harness()
        try await h.ready()
        let find = { (older: Bool, request: UInt64) in
            try await BlockingWork.run(priority: .userInitiated) { [presentation = h.presentation] in
                presentation.find("line 29", in: "t1", older: older, request: request)
            }
        }
        for request in 1...60 { _ = try await find(true, UInt64(request)) }
        let selected = try XCTUnwrap(h.presentation.findStatus(in: "t1"))
        XCTAssertEqual(selected.index, 60)
        let view = h.view
        let color = FindColors(WoolooTheme.named(WoolooTheme.fallbackID)).selectedBackground
        let marked = { (surface: HerdrSurface) in
            surface.cells.rows.map { $0.filter { $0.background == color }.map(\.symbol).joined() }.filter { !$0.isEmpty }
        }
        try await h.eventually("the match is drawn") { h.surfaces.value.last.map(marked) == ["line 29"] }
        let drawn = h.surfaces.value.count
        let restarted = Locked(false)
        h.presentation.onFindRestart = { _, _ in restarted.value = true }
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        try await h.eventually("everything is searched") {
            h.presentation.findStatus(in: "t1") == TerminalFindStatus(total: 111, index: 60, complete: true)
        }
        XCTAssertEqual(h.view.first, view.first)
        XCTAssertFalse(restarted.value, "The search did not stop, so nothing starts it again")
        try await h.eventually("a surface of the new attachment") { h.surfaces.value.last?.paneScrollback["t1"]?.totalRows ?? 0 > 2000 }
        for surface in h.surfaces.value.dropFirst(drawn) { XCTAssertEqual(marked(surface), ["line 29"], "It is on every surface") }
        // And the next one goes on from there.
        _ = try await find(true, 61)
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 61)
        await h.stop()
    }

    /// There is no place to keep: the search is started again, and selects the newest match of the older lines.
    func testASearchWithoutAResultSelectsOneInTheOlderLines() async throws {
        let h = Harness()
        try await h.ready()
        let restarted = Locked([String]())
        h.presentation.onFindRestart = { pane, query in restarted.value.append(pane + query) }
        let found = try await BlockingWork.run(priority: .userInitiated) { [presentation = h.presentation] in
            presentation.find("line 1234", in: "t1", older: true, request: 1)
        }
        XCTAssertNil(found)
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the search is started again") { restarted.value == ["t1line 1234"] }
        XCTAssertGreaterThan(h.lines ?? 0, 2000)
        await h.stop()
    }

    /// Another viewer, such as a phone, may have the terminal at its size.
    func testTheSecondAttachLeavesAnotherViewersSizeAndIsNotShown() async throws {
        let h = Harness()
        try await h.ready()
        let before = try XCTUnwrap(h.lines)
        h.core.update { $0.sizeByAnotherViewer["t1"] = (60, 20) }
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        try await h.eventually("its stream is closed") { h.channels.count == 2 && h.isClosed(h.channels[1]) }
        XCTAssertEqual(h.attaches(history: CoreFindWidening.history).first?["resumed"] as? Bool, true)
        XCTAssertNotNil(h.core.lock.withLock { h.core.sizeByAnotherViewer["t1"] })
        XCTAssertEqual(h.lines, before)
        XCTAssertEqual(h.presentation.wideningPanes, [])
        await h.stop()
    }

    /// While one stream is ahead, a scrolled view has no exact place in the other.
    func testAScrolledViewWaitsUntilBothStreamsHaveTheSameOutput() async throws {
        let h = Harness()
        try await h.ready()
        h.scrollUp(40)
        h.hold()
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        h.prints("ahead 1\r\nahead 2\r\n", to: [h.channels[0]])
        h.server.releaseReplies()
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertLessThan(h.lines ?? 0, 2000, "The old attachment is still shown")
        let text = h.view
        h.prints("ahead 1\r\nahead 2\r\n", to: [h.channels[1]])
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.view.first, text.first)
        await h.stop()
    }

    /// As above, with text selected in a pane at its end.
    func testASelectionWaitsUntilBothStreamsHaveTheSameOutput() async throws {
        let h = Harness()
        try await h.ready()
        try await h.eventually("a surface") { h.scrollback != nil }
        h.select(try h.row("line 2990"))
        h.hold()
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        h.prints("ahead\r\n", to: [h.channels[0]])
        h.server.releaseReplies()
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertLessThan(h.lines ?? 0, 2000, "The old attachment is still shown")
        h.prints("ahead\r\n", to: [h.channels[1]])
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        await h.stop()
    }

    /// With nothing to lose, the wait ends: the pane shows the end of its output either way.
    func testAPaneAtItsEndWaitsOnlyAMomentForTheSameOutput() async throws {
        let h = Harness()
        try await h.ready()
        h.hold()
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        h.prints("ahead\r\n", to: [h.channels[0]])
        h.server.releaseReplies()
        try await h.eventually("the candidate") { h.presentation.wideningPanes == ["t1"] }
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThan(h.lines ?? 0, 2000, "Not yet")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        await h.stop()
    }

    /// Neither screen shows its history there, so it is judged when the program leaves.
    func testAFullScreenProgramIsNotNoMoreHistory() async throws {
        let h = Harness(alternate: "full screen")
        try await h.eventually("the program is shown") { h.view.contains("full screen") }
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the candidate") { h.presentation.wideningPanes == ["t1"] }
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertEqual(h.presentation.wideningPanes, ["t1"], "It waits")
        h.prints("\u{1b}[?1049l")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        await h.stop()
    }

    // Everything that ends a candidate also ends one whose attach Core has not answered: its stream is closed when it is.

    private func unanswered(_ h: Harness) async throws {
        try await h.ready()
        h.hold()
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
    }

    private func assertClosedWhenAnswered(_ h: Harness, _ event: String) async throws {
        let candidate = h.channels[1]
        h.server.releaseReplies()
        try await h.eventually("\(event): the stream is closed") { h.isClosed(candidate) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(h.presentation.wideningPanes, [], event)
        XCTAssertLessThan(h.lines ?? 0, 2000, event)
        await h.stop()
    }

    func testAResizeBeforeTheAnswerClosesIt() async throws {
        let h = Harness()
        try await unanswered(h)
        h.presentation.resize(cols: 100, rows: 30, cellWidth: 8, cellHeight: 16)
        try await h.eventually("the pane has its new size") { h.server.recordedFrames().contains { $0.kind == .resize } }
        try await assertClosedWhenAnswered(h, "resize")
    }

    func testAnotherTabBeforeTheAnswerClosesIt() async throws {
        let h = Harness(terminals: 2)
        try await unanswered(h)
        h.presentation.focus(tabID: "tab-t2")
        try await assertClosedWhenAnswered(h, "tab switch")
    }

    func testHidingThePanelBeforeTheAnswerClosesIt() async throws {
        let h = Harness()
        try await unanswered(h)
        h.presentation.setTerminalPanelVisible(false)
        try await assertClosedWhenAnswered(h, "hidden panel")
    }

    func testClosingTheBarBeforeTheAnswerClosesIt() async throws {
        let h = Harness()
        try await unanswered(h)
        h.presentation.cancelWidening()
        try await assertClosedWhenAnswered(h, "the bar closed")
    }

    func testAStreamThatEndsWithItsAnswerIsNotShown() async throws {
        let h = Harness(deepFinished: false)
        try await unanswered(h)
        h.server.releaseReplies()
        h.server.closeChannel(h.channels[1])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(h.presentation.wideningPanes, [])
        XCTAssertLessThan(h.lines ?? 0, 2000)
        // The pane goes on.
        h.prints("still here\r\n", to: [h.channels[0]])
        try await h.eventually("output") { h.view.contains("still here") }
        await h.stop()
    }

    func testAConnectionThatEndsBeforeTheAnswerLeavesNothing() async throws {
        let h = Harness()
        try await unanswered(h)
        h.presentation.cancel()
        _ = try? await h.worker.value
        XCTAssertEqual(h.presentation.wideningPanes, [])
    }

    // MARK: Which text is where (#561)

    private static let more = (0..<3000).map { "line \($0)" }

    /// A pane with `extra` after its lines, and the second attach asked for and not answered. `before` runs just before that.
    private func asked(_ extra: [String], before: (Harness) async throws -> Void) async throws -> Harness {
        let h = Harness()
        try await h.ready()
        h.prints(extra.map { $0 + "\r\n" }.joined())
        let last = try XCTUnwrap(extra.last)
        try await h.eventually("the output") { h.view.contains(last) }
        h.core.update { core in core.initialPaintForAttach = { _ in FakeCore.paint(lines: Self.more + extra, history: 3200) } }
        try await Task.sleep(for: .milliseconds(50))
        try await before(h)
        h.hold()
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        return h
    }

    private static let repeated = (0..<40).map { "mark \($0)" } + Array(repeating: "y", count: 60)
    private static let ahead = String(repeating: "y\r\n", count: 10)

    /// Output that repeats looks the same ten lines further on: the text that is selected above says that it is not.
    func testASelectionAboveOutputThatRepeatsKeepsItsText() async throws {
        var rows = 0...0, before: HerdrPaneScrollback?
        let h = try await asked(Self.repeated) { h in
            rows = try h.row("mark 20")
            before = h.scrollback
            h.select(rows)
        }
        let old = try XCTUnwrap(before)
        h.prints(Self.ahead, to: [h.channels[0]])
        try await h.eventually("the shown stream is ahead") { (h.lines ?? 0) >= old.totalRows + 10 }
        h.server.releaseReplies()
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThan(h.lines ?? 0, 2000, "Not while the text is elsewhere")
        XCTAssertEqual(h.copy(rows, of: old)?.trimmingCharacters(in: .whitespacesAndNewlines), "mark 20")
        h.prints(Self.ahead, to: [h.channels[1]])
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.copy(rows, of: old)?.trimmingCharacters(in: .whitespacesAndNewlines), "mark 20")
        await h.stop()
    }

    func testAMatchAboveOutputThatRepeatsStaysSelected() async throws {
        let h = try await asked(Self.repeated) { h in
            try await h.find("mark", times: 20)
            XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 20)
            for _ in 0..<20 { _ = h.presentation.sendInput(.mouse(.init(kind: .scrollDown, column: 0, row: 0, modifiers: 0, lines: 10)), to: "t1") }
            try await h.eventually("the end is in view") { !h.view.contains { $0.hasPrefix("mark") } }
        }
        h.prints(Self.ahead, to: [h.channels[0]])
        h.server.releaseReplies()
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThan(h.lines ?? 0, 2000, "Not while the match is elsewhere")
        h.prints(Self.ahead, to: [h.channels[1]])
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        try await h.eventually("everything is searched") { h.presentation.findStatus(in: "t1")?.complete == true }
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 20)
        await h.stop()
    }

    /// Core gave up the backlog of the shown stream once and painted its screen again: the rows above are further up in the other.
    private func repainted(_ choose: (Harness) throws -> Void) async throws -> Harness {
        let h = Harness()
        try await h.ready()
        let lines = (0..<9000).map { "line \($0)" }
        h.server.send(FakeCore.paint(lines: lines, history: 0), on: h.channels[0])
        try await h.eventually("the new picture") { h.view.contains("line 8999") }
        h.core.update { core in core.initialPaintForAttach = { _ in FakeCore.paint(lines: lines, history: 9000) } }
        try await Task.sleep(for: .milliseconds(50))
        try choose(h)
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the candidate") { h.presentation.wideningPanes == ["t1"] }
        return h
    }

    func testASelectionAboveAHoleKeepsItsText() async throws {
        var rows = 0...0, before: HerdrPaneScrollback?
        let h = try await repainted { h in
            rows = try h.row("line 2950")
            before = h.scrollback
            h.select(rows)
        }
        let old = try XCTUnwrap(before)
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertLessThan(h.lines ?? 0, 2000)
        XCTAssertEqual(h.copy(rows, of: old)?.trimmingCharacters(in: .whitespacesAndNewlines), "line 2950")
        // With nothing selected any more, the older lines come. Rows of before the switch say nothing then.
        h.select(nil)
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        XCTAssertNil(h.copy(rows, of: old), "Not the text that is there now")
        await h.stop()
    }

    /// The view stays where it is for as long as the history is waited for, and then the history goes: a new find asks again.
    func testAViewAboveAHoleKeepsItsTextAndTheHistoryIsGivenUp() async throws {
        let h = try await repainted { $0.scrollUp(60) }
        let view = h.view
        XCTAssertFalse(view.contains { $0.hasPrefix("line 8") }, "\(view)")
        try await h.eventually("the history is given up", timeout: 15) { h.presentation.wideningPanes.isEmpty }
        XCTAssertEqual(h.view, view)
        XCTAssertLessThan(h.lines ?? 0, 2000)
        try await h.eventually("its stream is closed") { h.isClosed(h.channels[1]) }
        for _ in 0..<20 { _ = h.presentation.sendInput(.mouse(.init(kind: .scrollDown, column: 0, row: 0, modifiers: 0, lines: 10)), to: "t1") }
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        await h.stop()
    }

    /// The second stream can wait long after its picture, and Core can give its backlog up then as well.
    func testAHistoryRepaintedWhileItWaitsIsNeverShown() async throws {
        let h = Harness()
        try await h.ready()
        h.scrollUp(40)
        h.hold()
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        h.prints("ahead\r\n", to: [h.channels[0]])
        h.server.releaseReplies()
        try await h.eventually("the candidate") { h.presentation.wideningPanes == ["t1"] }
        try await Task.sleep(for: .milliseconds(200))
        let later = (0..<500).map { "later \($0)" }
        h.prints(later.map { $0 + "\r\n" }.joined(), to: [h.channels[0]])
        h.server.send(FakeCore.paint(lines: Self.more + ["ahead"] + later, history: 0), on: h.channels[1])
        try await h.eventually("it is dropped") { h.presentation.wideningPanes.isEmpty && h.isClosed(h.channels[1]) }
        XCTAssertLessThan(h.lines ?? 0, 2000)
        await h.stop()
    }

    /// The same text with the cursor elsewhere is not the same output.
    func testACursorThatMovedInOneStreamIsWaitedFor() async throws {
        let h = Harness()
        try await h.ready()
        h.scrollUp(40)
        h.hold()
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        h.prints("\u{1b}[5A", to: [h.channels[0]])
        h.server.releaseReplies()
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertLessThan(h.lines ?? 0, 2000)
        h.prints("\u{1b}[5A", to: [h.channels[1]])
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        await h.stop()
    }

    // A query changes nothing on screen. A second answer would reach the program as typed text.

    func testAQueryThatReachesTheShownStreamFirstIsAnsweredOnce() async throws {
        let h = try await asked(["end"]) { _ in }
        h.prints("\u{1b}[6n", to: [h.channels[0]])
        try await h.eventually("the answer") { h.answers == 1 }
        h.server.releaseReplies()
        try await Task.sleep(for: .milliseconds(600))
        h.prints("\u{1b}[6n", to: [h.channels[1]])
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(h.answers, 1)
        // And the next one by the stream that is shown now.
        h.prints("\u{1b}[6n", to: [h.channels[1]])
        try await h.eventually("its answer") { h.answers == 2 }
        await h.stop()
    }

    func testAQueryThatReachesTheSecondStreamFirstIsAnswered() async throws {
        let h = try await asked(["end"]) { _ in }
        h.server.releaseReplies()
        h.prints("\u{1b}[6n", to: [h.channels[1]])
        try await Task.sleep(for: .milliseconds(600))
        h.prints("\u{1b}[6n", to: [h.channels[0]])
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(h.answers, 1)
        await h.stop()
    }

    /// With output all the time the streams are never quiet: their bytes say when they are at the same place.
    func testTheSwitchIsMadeWhileOutputGoesOn() async throws {
        let h = Harness()
        try await h.ready()
        h.scrollUp(40)
        let first = h.view.first
        h.hold()
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        h.server.releaseReplies()
        let end = Date().addingTimeInterval(1.5)
        var count = 0
        while (h.lines ?? 0) < 2000, Date() < end {
            // The second stream is one step behind, except for a moment.
            h.prints("status line number \(count) of many\r\n", to: [h.channels[0]])
            try await Task.sleep(for: .milliseconds(20))
            h.prints("status line number \(count) of many\r\n", to: [h.channels[1]])
            try await Task.sleep(for: .milliseconds(20))
            count += 1
        }
        XCTAssertGreaterThan(h.lines ?? 0, 2000)
        XCTAssertEqual(h.view.first, first)
        await h.stop()
    }

    /// Where the rows went is said only for the rows as they were at the switch.
    func testAClearAfterTheSwitchEndsWhatItSaysAboutTheOldRows() async throws {
        let h = Harness()
        try await h.ready()
        try await h.eventually("a surface") { h.scrollback != nil }
        let old = try XCTUnwrap(h.scrollback), rows = try h.row("line 2999")
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the switch") { h.scrollback?.move != nil }
        XCTAssertEqual(h.scrollback?.move?.from, old.generation)
        XCTAssertEqual(h.copy(rows, of: old)?.trimmingCharacters(in: .whitespacesAndNewlines), "line 2999")
        h.prints("\u{1b}[3J\u{1b}[H\u{1b}[2Jcleared\r\n", to: [h.channels[1]])
        try await h.eventually("the surface after the clear") { h.view.contains("cleared") && (h.scrollback?.totalRows ?? 9999) < 2000 }
        XCTAssertNil(h.scrollback?.move)
        XCTAssertNil(h.copy(rows, of: old))
        await h.stop()
    }

    // MARK: After a resize, with streams captured from herdr-core 0.1.23 (#561)

    /// A first attach at 80×24, the resizes with what the program printed, and a second attach at the last size.
    private struct Capture {
        let first: [Any], second: Data

        init(_ name: String) throws {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/CoreHistory/\(name).json.xz")
            let json = try (Data(contentsOf: file) as NSData).decompressed(using: .lzma) as Data
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
            first = try XCTUnwrap(object["first"] as? [Any])
            second = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(object["second"] as? String)))
        }
    }

    private func resized(_ name: String, then choose: (Harness) async throws -> Void) async throws -> Harness {
        let capture = try Capture(name), events = try XCTUnwrap(capture.first as? [[Any]])
        func bytes(_ event: [Any]) -> Data { Data(base64Encoded: event[1] as! String)! }
        let h = Harness()
        let picture = bytes(events[0]), second = capture.second
        h.core.update { $0.initialPaintForAttach = { ($0["history"] as? Int ?? 0) >= CoreFindWidening.history ? second : picture } }
        try await h.ready()
        for event in events.dropFirst() {
            if event[0] as? String == "r" {
                let (cols, rows) = (event[1] as! Int, event[2] as! Int)
                h.presentation.resize(cols: cols, rows: rows, cellWidth: 8, cellHeight: 16)
                try await h.eventually("resized") { h.scrollback?.cols == cols && h.scrollback?.viewportRows == rows }
            } else if !bytes(event).isEmpty {
                h.server.send(bytes(event), on: h.channels[0])
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await choose(h)
        h.presentation.widenHistory(in: "t1")
        try await h.isAsked()
        return h
    }

    /// The rows that came back into view go across the seam of the history and the screen, which the other attachment has elsewhere.
    func testAFindInATallerPaneBringsTheOlderLinesAndKeepsItsMatch() async throws {
        let h = try await resized("short-taller") { h in
            try await h.find("line", times: 40)
            XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 40)
        }
        let view = h.view
        try await h.eventually("the older lines", timeout: 1.5) { (h.lines ?? 0) > 2500 }
        XCTAssertEqual(h.view.first, view.first)
        try await h.eventually("everything is searched") { h.presentation.findStatus(in: "t1")?.complete == true }
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 40)
        XCTAssertEqual(h.presentation.wideningPanes, [])
        await h.stop()
    }

    /// Core's rows of a wrapped line wrap anew here: most rows are not where they should be, so the search starts again.
    func testAFindInANarrowerPaneBringsTheOlderLines() async throws {
        for (name, query) in [("wide-narrow-more", "more"), ("status-narrow", "text")] {
            let h = try await resized(name) { try await $0.find(query) }
            let before = h.lines ?? 0
            try await h.eventually("\(name): the older lines") { (h.lines ?? 0) > before && h.presentation.wideningPanes.isEmpty }
            XCTAssertGreaterThan(h.lines ?? 0, before + 100, name)
            await h.stop()
        }
    }

    func testASelectionInANarrowerPaneNeverBecomesOtherText() async throws {
        var rows = 0...0, before: HerdrPaneScrollback?, text: String?
        let h = try await resized("wide-narrow-more") { h in
            let old = try XCTUnwrap(h.scrollback)
            rows = old.minRow + old.totalRows - 900...old.minRow + old.totalRows - 895
            (before, text) = (old, h.copy(rows, of: old))
            h.select(rows)
        }
        let old = try XCTUnwrap(before)
        XCTAssertNotNil(text)
        try await Task.sleep(for: .seconds(2.5))
        XCTAssertEqual(h.copy(rows, of: old), text)
        h.select(nil)
        try await h.eventually("the older lines") { h.scrollback?.generation != old.generation && h.presentation.wideningPanes.isEmpty }
        XCTAssertNil(h.copy(rows, of: old))
        await h.stop()
    }

    // MARK: The screen first, and its history beside it (#561)

    func testOverSSHTheScreenComesFirstAndTheHistoryByItself() async throws {
        let h = Harness(remote: true).typing()
        try await h.hasScreen()
        // It has its rows a few milliseconds before their text.
        try await h.eventually("the screen's text") { h.view.contains { !$0.isEmpty } }
        let view = h.view
        XCTAssertLessThan(h.lines ?? 0, 100, "The screen alone")
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.attaches().map { $0["history"] as? Int }, [0, 2000])
        XCTAssertEqual(h.histories, ["t1:2000"], "It does not take the size from another viewer")
        XCTAssertEqual(h.view, view)
        try await h.eventually("the first stream is closed") { h.isClosed(h.channels[0]) }
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(h.attaches().count, 2, "Once")
        // A new find reaches further, as on a local core.
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("all that core keeps") { (h.lines ?? 0) > 2990 }
        XCTAssertEqual(h.histories, ["t1:2000", "t1:50000"])
        await h.stop()
    }

    func testALocalCoreBringsBothAtOnce() async throws {
        let h = Harness()
        try await h.ready()
        try await Task.sleep(for: .milliseconds(900))
        h.presentation.loadHistory(in: "t1")
        h.scrollUp(500)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(h.attaches().map { $0["history"] as? Int }, [2000])
        await h.stop()
    }

    /// The first attach was too late, so its history was left out: the pane is owed it, on any core.
    func testALocalPaneThatLostItsHistoryIsGivenIt() async throws {
        let h = Harness()
        let first = Locked(true)
        h.core.update {
            let paint = $0.initialPaintForAttach!
            $0.initialPaintForAttach = { params in
                if first.value { first.value = false; return nil }
                return params["history"] as? Int == 0 ? CoreFindHistoryTests.screen : paint(params)
            }
        }
        try await h.eventually("the history") { (h.lines ?? 0) > 100 }
        XCTAssertEqual(h.attaches().map { $0["history"] as? Int }, [2000, 0, 2000])
        await h.stop()
    }

    func testAKeyPutsOffTheHistory() async throws {
        let h = Harness(remote: true).typing()
        try await h.hasScreen()
        var last = Date()
        for _ in 0..<8 {
            h.type("a")
            last = Date()
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(h.histories, [], "Nobody asks for it while someone types")
        try await h.eventually("it is asked for") { !h.histories.isEmpty }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(last), CoreHistoryTurn.quiet - 0.02)
        await h.stop()
    }

    func testOutputPutsOffTheHistory() async throws {
        let h = Harness(remote: true).typing()
        try await h.hasScreen()
        for index in 0..<8 {
            h.prints(String(repeating: "\u{1b}[0m", count: 5000) + "\(index)\r\n")
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(h.histories, [])
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        await h.stop()
    }

    func testEveryPaneOfTheTabHasItsPictureBeforeAnyHistoryAndTheFocusedOneGoesFirst() async throws {
        let h = Harness(terminals: 2, remote: true, split: true)
        h.presentation.focus(paneID: "t2")
        let late = Locked(true)
        h.core.update {
            let paint = $0.initialPaintForAttach!
            $0.initialPaintForAttach = { $0["terminal"] as? String == "t1" && late.value ? nil : paint($0) }
        }
        try await h.hasScreen("t2")
        try await h.eventually("both are attached") { h.attaches().count == 2 }
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(h.histories, [])
        late.value = false
        let first = try XCTUnwrap(h.attaches().firstIndex { $0["terminal"] as? String == "t1" })
        h.server.send(Self.screen, on: h.channels[first])
        h.holdHistories()
        try await h.eventually("one is asked for") { !h.histories.isEmpty }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(h.histories, ["t2:2000"], "One at a time")
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("then the other") { h.histories == ["t2:2000", "t1:2000"] }
        try await h.eventually("both have it") { ["t1", "t2"].allSatisfy { (h.presentation.searchedLines(in: $0) ?? 0) > 2000 } }
        await h.stop()
    }

    /// Scrolling past the top asks at once, and the pane says that the older lines are coming, until they are there.
    func testScrollingPastTheTopBringsTheHistoryAtOnce() async throws {
        let h = Harness(remote: true).typing()
        h.holdHistories()
        try await h.hasScreen()
        h.type("a")
        XCTAssertNotEqual(h.isLoading, true)
        h.scrollUp(10)
        try await h.eventually("it is asked for", timeout: 0.4) { h.histories == ["t1:2000"] }
        try await h.eventually("the pane says so") { h.isLoading == true }
        h.scrollUp(50)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(h.histories.count, 1)
        let view = h.view
        h.server.releaseReplies()
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.view, view, "The view stays")
        try await h.eventually("and no longer") { h.isLoading == false }
        await h.stop()
    }

    func testSelectAllBringsTheHistory() async throws {
        let h = Harness(remote: true).typing()
        try await h.hasScreen()
        h.type("a")
        h.presentation.loadHistory(in: "t1")
        try await h.eventually("it is asked for", timeout: 0.4) { h.histories == ["t1:2000"] }
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        await h.stop()
    }

    /// The bar searches what is there, and says that it is not all until the history is in.
    func testANewFindOverSSHBringsAllThatCoreKeepsAndSearchesUntilThen() async throws {
        let h = Harness(remote: true).typing()
        h.presentation.onFindRestart = { [presentation = h.presentation] pane, query in
            _ = presentation.restartFind(query, in: pane, request: 9)
        }
        h.holdHistories()
        try await h.hasScreen()
        h.type("a")
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("it is asked for", timeout: 0.4) { h.histories == ["t1:50000"] }
        try await h.find("line 299")
        XCTAssertEqual(h.presentation.findStatus(in: "t1").map(\.complete), false)
        h.server.releaseReplies()
        try await h.eventually("the history") { (h.lines ?? 0) > 2990 }
        try await h.eventually("it is all of it") { h.presentation.findStatus(in: "t1") == TerminalFindStatus(total: 11, index: 1, complete: true) }
        XCTAssertEqual(h.histories, ["t1:50000"])
        await h.stop()
    }

    /// A find that comes while the usual history does goes on from there.
    func testAFindDuringTheUsualHistoryIsNotLost() async throws {
        let h = Harness(remote: true)
        h.holdHistories()
        try await h.hasScreen()
        h.scrollUp(10)
        try await h.eventually("the usual one") { h.histories == ["t1:2000"] }
        h.presentation.widenHistory(in: "t1")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(h.histories, ["t1:2000"])
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("all of it") { (h.lines ?? 0) > 2990 }
        XCTAssertEqual(h.histories, ["t1:2000", "t1:50000"])
        await h.stop()
    }

    /// What the pane printed since it was attached is not the history it is owed: that is what came before.
    func testAPaneThatPrintedMoreThanTheUsualHistoryGetsWhatCameBeforeIt() async throws {
        let h = Harness(remote: true).typing()
        try await h.hasScreen()
        let printed = (0..<2500).map { "printed \($0)" }
        h.core.update { $0.initialPaintForAttach = {
            FakeCore.paint(lines: (0..<3000).map { "line \($0)" } + printed, history: $0["history"] as? Int ?? 0)
        } }
        h.prints(printed.map { $0 + "\r\n" }.joined())
        try await h.eventually("the history") { (h.lines ?? 0) > 4400 }
        XCTAssertEqual(h.histories, ["t1:4500"], "2,000 lines above the 2,500 that it had")
        for _ in 0..<60 { h.scrollUp(100) }
        XCTAssertTrue(h.view.first?.hasPrefix("line ") == true, h.view.first ?? "")
        // A new find reaches further, as in any pane.
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("all that core keeps") { (h.lines ?? 0) > 5490 }
        XCTAssertEqual(h.histories, ["t1:4500", "t1:50000"])
        await h.stop()
    }

    /// The notice goes when the answer is in, though the terminal prints nothing after it.
    func testTheNoticeGoesWhenThereIsNothingAbove() async throws {
        let h = Harness(remote: true).typing()
        h.core.update { $0.initialPaintForAttach = { FakeCore.paint(lines: (0..<10).map { "line \($0)" }, history: $0["history"] as? Int ?? 0) } }
        h.holdHistories()
        try await h.hasScreen()
        h.scrollUp(10)
        try await h.eventually("the notice") { h.isLoading == true }
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the notice goes", timeout: 2) { h.isLoading == false }
        XCTAssertEqual(h.histories.count, 1)
        await h.stop()
    }

    func testTheNoticeGoesWithTheLastTry() async throws {
        let h = Harness(remote: true).typing()
        // Core starts every history again, as it does for a viewer that is too far behind.
        let cut = FakeCore.paint(lines: (0..<3000).map { "line \($0)" }, history: 2000, finished: false) + Self.screen
        h.core.update { $0.initialPaintForAttach = { $0["history"] as? Int == 0 ? Self.screen : cut } }
        try await h.hasScreen()
        h.scrollUp(10)
        try await h.eventually("the notice") { h.isLoading == true }
        try await h.eventually("three tries") { h.histories.count == 3 }
        try await h.eventually("the notice goes", timeout: 2) { h.isLoading == false }
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(h.histories.count, 3)
        XCTAssertLessThan(h.lines ?? 0, 100)
        await h.stop()
    }

    /// Long lines that wrapped before the pane was made narrower are elsewhere in the picture of the second stream.
    private func narrower(ending: String = "") async throws -> Harness {
        let h = Harness(remote: true).typing()
        let lines = (0..<3000).map { "line \($0) " + String(repeating: "abcdefghij", count: 9) + ending }
        h.core.update { $0.initialPaintForAttach = { params in
            let cols = params["cols"] as? Int ?? 80
            let rows = lines.flatMap { line in stride(from: 0, to: line.count, by: cols).map { String(line.dropFirst($0).prefix(cols)) } }
            return FakeCore.paint(lines: rows, history: params["history"] as? Int ?? 0)
        } }
        h.holdHistories()
        try await h.hasScreen()
        h.presentation.resize(cols: 60, rows: 24, cellWidth: 8, cellHeight: 16)
        try await h.eventually("resized") { h.scrollback?.cols == 60 }
        return h
    }

    /// Who scrolled to the top to get the history gets it, at the same distance from the end.
    func testAScrollInANarrowerPaneBringsTheHistory() async throws {
        let h = try await narrower()
        h.scrollUp(50)
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        try await h.eventually("the view is above the end") { h.scrollback.map { $0.topRow + $0.viewportRows < $0.minRow + $0.totalRows } == true }
        func above() -> Int? { h.scrollback.map { $0.minRow + $0.totalRows - $0.topRow } }
        let distance = above()
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        try await h.eventually("it is drawn") { (h.scrollback?.totalRows ?? 0) > 2000 }
        XCTAssertEqual(above(), distance)
        XCTAssertEqual(h.histories.count, 1, "At the first try")
        await h.stop()
    }

    /// The number of the line that the selected match is in, and how far below the view's top it starts.
    private func selectedLine(_ h: Harness) -> (line: Int, below: Int)? {
        h.presentation.withEmulator("t1") { emulator -> (line: Int, below: Int)? in
            let state = emulator.scrollbackState
            guard let row = emulator.selectedMatchRow else { return nil }
            for start in stride(from: row, to: max(state.minRow - 1, row - 5), by: -1) {
                let words = emulator.rowTexts(start..<start + 1)[0].split(separator: " ")
                if words.first == "line", words.count > 1, let number = Int(words[1]) { return (number, row - state.topRow) }
            }
            return nil
        } ?? nil
    }

    /// The match is on the last screen, so nothing is scrolled: it is what the person looks at all the same.
    func testAnOlderMatchOnTheLastScreenStaysSelectedWhenTheHistoryWrapsElsewhere() async throws {
        let h = try await narrower(ending: " needle")
        let restarts = Locked(0)
        h.presentation.onFindRestart = { _, _ in restarts.value += 1 }
        h.scrollUp(50)
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        try await h.find("needle", times: 5)
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 5)
        XCTAssertEqual(h.presentation.withEmulator("t1") { $0.isAtBottom }, true)
        let line = selectedLine(h)?.line
        XCTAssertNotNil(line)
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 5)
        XCTAssertEqual(selectedLine(h)?.line, line)
        try await h.eventually("all of it is searched") { h.presentation.findStatus(in: "t1").map { $0.complete && $0.total > 900 } == true }
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 5)
        XCTAssertEqual(selectedLine(h)?.line, line)
        h.prints("more\r\n")
        try await h.eventually("new output is still followed") { h.view.contains("more") }
        XCTAssertEqual(h.presentation.withEmulator("t1") { $0.isAtBottom }, true)
        XCTAssertEqual(restarts.value, 0)
        let next = try await h.find("needle", request: 20)
        XCTAssertEqual(next?.index, 6)
        await h.stop()
    }

    /// The text from the match on takes one row more there: 60 + 20 + 50 columns here are 60 + 60 + 10, and the match is in the
    /// second row of both.
    func testAPaneAtTheEndStaysThereWhereTheTextAfterTheMatchTakesMoreRows() async throws {
        let h = try await narrower(ending: "needle" + String(repeating: "z", count: 24))
        h.scrollUp(50)
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        try await h.find("needle", times: 3)
        XCTAssertEqual(h.presentation.withEmulator("t1") { $0.isAtBottom }, true)
        let line = selectedLine(h)?.line
        XCTAssertNotNil(line)
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.presentation.withEmulator("t1") { $0.isAtBottom }, true)
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 3)
        XCTAssertEqual(selectedLine(h)?.line, line)
        h.prints("more\r\n")
        try await h.eventually("new output is in view") { h.view.contains("more") }
        await h.stop()
    }

    func testAMatchThatStartsWithASpaceStaysSelectedWhenTheHistoryWrapsElsewhere() async throws {
        let h = try await narrower(ending: "  needle")
        h.scrollUp(50)
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        try await h.find("  needle", times: 5)
        let line = selectedLine(h)?.line
        XCTAssertNotNil(line)
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 5)
        XCTAssertEqual(selectedLine(h)?.line, line)
        await h.stop()
    }

    /// Someone who went on to an older match looks at that, whatever they scrolled for before.
    func testAnOlderMatchInAScrolledViewStaysAtItsPlaceWhenTheHistoryWrapsElsewhere() async throws {
        // Lines of three rows each in both, which end at other columns: the eleventh match is above the last screen.
        let h = try await narrower(ending: String(repeating: "z", count: 30))
        let restarts = Locked(0)
        h.presentation.onFindRestart = { _, _ in restarts.value += 1 }
        h.scrollUp(50)
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        try await h.find("line", times: 11)
        h.scrollUp(10)
        XCTAssertEqual(h.presentation.withEmulator("t1") { $0.isAtBottom }, false)
        let selected = selectedLine(h)
        XCTAssertGreaterThan(selected?.below ?? 0, 0)
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 11)
        XCTAssertEqual(selectedLine(h)?.line, selected?.line)
        XCTAssertEqual(selectedLine(h)?.below, selected?.below)
        XCTAssertEqual(h.presentation.withEmulator("t1") { $0.isAtBottom }, false)
        XCTAssertEqual(restarts.value, 0)
        await h.stop()
    }

    func testTheTextOfAMatchIsFoundInRowsThatEndElsewhere() throws {
        /// `lines` as core paints them, a row each, and then at `cols`.
        func terminal(_ lines: [String], at painted: Int, cols: Int) throws -> VTTerminal {
            let terminal = try VTTerminal(cols: painted, rows: 6)
            let rows = lines.flatMap { line in stride(from: 0, to: max(line.count, 1), by: painted).map { String(line.dropFirst($0).prefix(painted)) } }
            terminal.write(Data(rows.joined(separator: "\r\n").utf8))
            try terminal.resize(cols: cols, rows: 6, cellWidth: 8, cellHeight: 16)
            return terminal
        }
        let lines = (0..<40).map { "\($0) é \(String(repeating: "x", count: 25)) needle end" }
        let shown = try terminal(Array(lines.suffix(20)), at: 30, cols: 20)
        for cols in [20, 22] {
            shown.endSearch()
            let other = try terminal(lines, at: cols, cols: cols)
            for _ in 0..<7 { _ = shown.find("needle") }
            let (row, match) = try XCTUnwrap(other.placeOfSelectedMatch(in: shown))
            XCTAssertEqual(row, match.row)
            other.continueSearch(of: shown, at: match)
            while !other.continueFind() {}
            XCTAssertEqual(other.searchStatus()?.selected, 7)
            XCTAssertEqual(other.searchStatus()?.total, 40)
            let top = shown.scrollbackState.minRow
            let place = try XCTUnwrap(other.place(ofRow: top, in: shown))
            XCTAssertTrue(other.rowTexts(place.row..<place.row + 1)[0].hasPrefix("20 é"))
        }
        // "needle" goes over the end of a row in every line: another match is selected there.
        let split = try terminal(["needle 0"] + lines + ["needle 1", "last"], at: 16, cols: 16)
        let whole = try terminal(lines + ["needle 1", "last"], at: 60, cols: 60)
        for _ in 0..<3 { _ = whole.find("needle") }
        let found = try XCTUnwrap(split.placeOfSelectedMatch(in: whole))
        XCTAssertLessThan(found.row, found.match.row)
        XCTAssertEqual(split.rowTexts(found.match.row..<found.match.row + 1), ["needle 1"], "The next newer one that is there")
        // Other text after it, or more than there is here.
        whole.write(Data("\r\nmore".utf8))
        XCTAssertNil(split.placeOfSelectedMatch(in: whole))
        XCTAssertNil(try terminal(["needle 1", "last", "more"], at: 16, cols: 16).placeOfSelectedMatch(in: whole))
        // Too long to compare.
        let long = try VTTerminal(cols: 20, rows: 6)
        long.write(Data(("needle\r\n" + (0..<4100).map { "\($0)\r\n" }.joined()).utf8))
        XCTAssertNotNil(long.find("needle"))
        XCTAssertNil(long.placeOfSelectedMatch(in: long))
    }

    /// Scrolled on from the match, the text in view stays in view.
    func testAViewScrolledAwayFromAnOlderMatchKeepsItsText() async throws {
        let h = try await narrower(ending: String(repeating: "z", count: 30))
        func firstLine() -> String? { h.view.first { $0.hasPrefix("line ") } }
        try await h.find("line", times: 2)
        h.scrollUp(50)
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        try await h.eventually("at the top") { h.scrollback.map { $0.topRow == $0.minRow } == true }
        let first = firstLine()
        XCTAssertNotNil(first)
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(firstLine(), first)
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 2)
        await h.stop()
    }

    /// Where the text after the match is not the same, nothing says which one it is.
    func testAnOlderMatchIsNotGivenUpForAHistoryWithOtherText() async throws {
        let h = try await narrower()
        let restarts = Locked(0)
        h.presentation.onFindRestart = { _, _ in restarts.value += 1 }
        h.scrollUp(50)
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        h.prints("only here\r\n", to: [h.channels[0]])
        try await h.eventually("printed") {
            h.presentation.withEmulator("t1") { emulator in
                let state = emulator.scrollbackState
                return emulator.rowTexts(state.minRow..<state.minRow + state.totalRows).contains("only here")
            } == true
        }
        try await h.find("line", times: 4)
        let view = h.view
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await Task.sleep(for: .seconds(3.5))
        XCTAssertLessThan(h.lines ?? 0, 100)
        XCTAssertEqual(h.presentation.findStatus(in: "t1")?.index, 4)
        XCTAssertEqual(h.view, view)
        XCTAssertEqual(restarts.value, 0)
        await h.stop()
    }

    func testSelectedTextInANarrowerPaneIsNotGivenUpForTheHistory() async throws {
        let h = try await narrower()
        h.scrollUp(50)
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        try await h.eventually("a surface at the top") { h.scrollback.map { $0.topRow == $0.minRow } == true }
        let first = h.scrollback!, rows = first.minRow...first.minRow + 3, text = h.copy(rows, of: first)
        h.select(rows)
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await Task.sleep(for: .seconds(3))
        XCTAssertLessThan(h.lines ?? 0, 100)
        // Nor for the place of an older match.
        try await h.find("line", times: 3)
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThan(h.lines ?? 0, 100)
        XCTAssertEqual(h.copy(rows, of: first), text)
        h.presentation.endFind()
        // Everything is selected instead: that takes in the older lines, and no text is lost by them.
        h.presentation.setSelection(TerminalSelectedRows(paneID: "t1", generation: first.generation,
                                                         rows: first.minRow...first.minRow + first.totalRows - 1, isAll: true))
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        try await h.eventually("the window is told where it came from") { h.scrollback?.move?.from == first.generation }
        // Copied before the window has a surface with them, the rows are still those of the first stream.
        let all = first.minRow...first.minRow + first.totalRows - 1
        XCTAssertGreaterThan(h.copy(all, of: first)?.components(separatedBy: "line ").count ?? 0, 900)
        await h.stop()
    }

    /// Two streams that are never at the same output: the history is shown after 2 s, and what Select All selected goes along.
    func testEverythingStaysSelectedWhereNoRowWasCompared() async throws {
        let h = Harness(remote: true).typing()
        h.holdHistories()
        try await h.hasScreen()
        h.presentation.loadHistory(in: "t1")
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        h.prints("only here\r\n", to: [h.channels[0]])
        try await h.eventually("it is drawn") { h.view.contains("only here") }
        let first = h.scrollback!, all = first.minRow...first.minRow + first.totalRows - 1
        h.presentation.setSelection(TerminalSelectedRows(paneID: "t1", generation: first.generation, rows: all, isAll: true))
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        try await h.eventually("the window is told where it came from") { h.scrollback?.move?.from == first.generation }
        XCTAssertGreaterThan(h.copy(all, of: first)?.components(separatedBy: "line ").count ?? 0, 2000)
        await h.stop()
    }

    /// A history that is in, and waits for a full-screen program to end, does not hold up the other panes.
    func testAFullScreenProgramDoesNotHoldUpTheOtherPanesHistory() async throws {
        let h = Harness(terminals: 2, remote: true, split: true)
        h.presentation.focus(paneID: "t1")
        h.holdHistories()
        try await h.eventually("one is asked for") { h.histories == ["t1:2000"] }
        h.prints("\u{1b}[?1049h\u{1b}[Heditor", to: [h.channels[0]])
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the other") { h.histories == ["t1:2000", "t2:2000"] }
        try await h.eventually("the other has it") { (h.presentation.searchedLines(in: "t2") ?? 0) > 2000 }
        XCTAssertEqual(h.presentation.wideningPanes, ["t1"])
        h.prints("\u{1b}[?1049l", to: [h.channels[0]])
        try await h.eventually("the first, when the program ends") { (h.lines ?? 0) > 2000 }
        await h.stop()
    }

    /// A selection being dragged past the top asks for the history, and stays on its text when it comes.
    func testASelectionDraggedPastTheTopStaysOnItsText() async throws {
        let h = Harness(remote: true).typing()
        try await h.hasScreen()
        try await h.eventually("a surface") { h.scrollback != nil }
        let old = h.scrollback!, rows = try h.row("line 2980"), text = h.copy(rows, of: old)
        h.select(rows)
        h.presentation.loadHistory(in: "t1")
        try await h.eventually("the history") { (h.scrollback?.totalRows ?? 0) > 2000 }
        let new = h.scrollback!, move = try XCTUnwrap(new.move)
        XCTAssertTrue(move.covers(rows))
        XCTAssertEqual(h.copy(move.row(rows.lowerBound)...move.row(rows.upperBound), of: new), text)
        await h.stop()
    }

    /// The bar's own replay ends with it. The history that the pane is owed does not.
    func testClosingTheBarLeavesTheHistoryOnItsWay() async throws {
        let h = Harness(remote: true)
        h.holdHistories()
        try await h.hasScreen()
        try await h.eventually("the usual one") { h.histories == ["t1:2000"] }
        h.presentation.widenHistory(in: "t1")
        h.presentation.cancelWidening()
        h.server.releaseReplies()
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        XCTAssertFalse(h.isClosed(h.channels[1]))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(h.histories, ["t1:2000"])
        await h.stop()
    }

    func testAfterClosingTheBarThePaneIsStillOwedItsHistory() async throws {
        let h = Harness(remote: true).typing()
        h.holdHistories()
        try await h.hasScreen()
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the find's") { h.histories == ["t1:50000"] }
        h.presentation.cancelWidening()
        h.core.update { $0.holdReplyIf = nil }
        try await h.eventually("the usual one") { h.histories == ["t1:50000", "t1:2000"] }
        try await h.eventually("it is shown") { (h.lines ?? 0) > 2000 }
        h.server.releaseReplies()
        try await h.eventually("the find's is closed") { h.isClosed(h.channels[1]) }
        XCTAssertFalse(h.isClosed(h.channels[2]))
        await h.stop()
    }

    /// The user's decision: once a history showed that the line is slow, the others wait until someone asks.
    func testOnASlowLineTheNextHistoryWaitsUntilSomeoneAsks() async throws {
        let h = Harness(terminals: 2, remote: true)
        let history = FakeCore.paint(lines: (0..<3000).map { "line \($0) " + String(repeating: "x", count: 30) }, history: 2000)
        h.core.update {
            let paint = $0.initialPaintForAttach!
            // The first one comes in pieces, at about 40 KB/s.
            $0.initialPaintForAttach = { $0["history"] as? Int == 2000 && $0["terminal"] as? String == "t1" ? Data(history.prefix(100)) : paint($0) }
        }
        try await h.hasScreen()
        try await h.eventually("the first one comes by itself") { h.presentation.wideningPanes == ["t1"] }
        for start in stride(from: 100, to: history.count, by: 4000) {
            try await Task.sleep(for: .milliseconds(65))
            h.server.send(Data(history.dropFirst(start).prefix(4000)), on: h.channels[1])
        }
        XCTAssertGreaterThan(Double(history.count / 4000) * 0.065, CoreLineSpeed.slow)
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        h.presentation.focus(tabID: "tab-t2")
        try await h.hasScreen("t2")
        try await Task.sleep(for: .milliseconds(1000))
        XCTAssertEqual(h.histories, ["t1:2000"], "Not by itself")
        _ = h.presentation.sendInput(.mouse(.init(kind: .scrollUp, column: 0, row: 0, modifiers: 0, lines: 1)), to: "t2")
        try await h.eventually("the history of the second") { (h.presentation.searchedLines(in: "t2") ?? 0) > 2000 }
        XCTAssertEqual(h.histories, ["t1:2000", "t2:2000"])
        await h.stop()
    }

    /// Someone who goes from tab to tab on a slow line sees no history whole, and each one dropped still held the line.
    func testHistoriesDroppedHalfwayTellASlowLine() async throws {
        let h = Harness(terminals: 3, remote: true)
        h.core.update {
            let paint = $0.initialPaintForAttach!
            $0.initialPaintForAttach = { $0["history"] as? Int == 0 ? paint($0) : paint($0).map { Data($0.prefix(2000)) } }
        }
        try await h.hasScreen()
        for pane in ["t1", "t2"] {
            try await h.eventually("the history of \(pane) begins") { h.presentation.wideningPanes == [pane] }
            try await Task.sleep(for: .milliseconds(700))
            h.presentation.focus(tabID: pane == "t1" ? "tab-t2" : "tab-t3")
        }
        try await h.hasScreen("t3")
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(h.histories, ["t1:2000", "t2:2000"], "The third does not come by itself")
        await h.stop()
    }

    /// Reading a little further up is no wish for the older lines; the top is.
    func testScrollingAsksOnlyAtTheTop() async throws {
        let h = Harness(remote: true).typing()
        h.holdHistories()
        try await h.hasScreen()
        h.prints((0..<200).map { "printed \($0)\r\n" }.joined())
        try await h.eventually("printed") { (h.lines ?? 0) > 200 }
        h.scrollUp(20)
        try await h.eventually("scrolled") { h.scrollback.map { $0.topRow > $0.minRow && $0.topRow + $0.viewportRows < $0.minRow + $0.totalRows } == true }
        XCTAssertEqual(h.isLoading, false)
        XCTAssertEqual(h.histories, [])
        h.scrollUp(300)
        try await h.eventually("the notice") { h.isLoading == true }
        await h.stop()
    }

    func testAPastePutsOffTheHistory() async throws {
        let h = Harness(remote: true).typing()
        try await h.hasScreen()
        // The screen shows a moment before the pane takes text, while core's events are caught up with.
        try await h.eventually("the pane takes text") { h.presentation.pasteNow("a note", to: "t1", bracketedOnly: false) == .sent }
        var last = Date()
        for _ in 0..<8 {
            XCTAssertEqual(h.presentation.pasteNow("a note", to: "t1", bracketedOnly: false), .sent)
            last = Date()
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(h.histories, [])
        try await h.eventually("it is asked for") { !h.histories.isEmpty }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(last), CoreHistoryTurn.quiet - 0.02)
        await h.stop()
    }

    /// What was typed before the screen came goes out when it does, and its echo must not wait behind a history.
    func testHeldKeysPutOffTheHistoryWhenTheyAreSent() async throws {
        let h = Harness(remote: true)
        h.core.update { $0.holdReplyIf = { $0.method == "terminal.attach" } }
        try await h.eventually("the screen is asked for") { h.core.callsTo("terminal.attach").count == 1 }
        h.type("held")
        try await Task.sleep(for: .milliseconds(700))
        h.core.update { $0.holdReplyIf = nil }
        let released = Date()
        h.server.releaseReplies()
        try await h.eventually("it is asked for") { !h.histories.isEmpty }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(released), CoreHistoryTurn.quiet)
        await h.stop()
    }

    /// After the picture they still wait for core to say which events came before the stream: a round trip, in which the history
    /// must not go ahead of them, however long ago they were typed.
    func testTheHistoryWaitsWhileHeldKeysWaitForCoresAnswer() async throws {
        let h = Harness(remote: true, holding: true)
        try await h.eventually("the screen is asked for") { h.core.callsTo("terminal.attach").count == 1 }
        h.type("held")
        h.core.update { $0.holdReplyIf = { $0.method == "events.subscribe" } }
        let before = h.core.callsTo("events.subscribe").count
        h.server.releaseReplies()
        try await h.hasScreen()
        try await h.eventually("core is asked for its events") { h.core.callsTo("events.subscribe").count == before + 1 }
        // Longer than the quiet time and the loop's longest wait together.
        try await Task.sleep(for: .milliseconds(1000))
        XCTAssertEqual(h.histories, [], "Not before the keys")
        func keysWent() -> Bool { h.server.recordedFrames().contains { $0.kind == .data && $0.payload == Data("held".utf8) } }
        XCTAssertFalse(keysWent())
        h.core.update { $0.holdReplyIf = nil }
        let released = Date()
        h.server.releaseReplies()
        try await h.eventually("it is asked for") { !h.histories.isEmpty }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(released), CoreHistoryTurn.quiet)
        XCTAssertTrue(keysWent())
        await h.stop()
    }

    /// A line can stop for a while: what came was paid for, and is not asked for again.
    func testAHistoryThatStopsForAWhileIsNotGivenUp() async throws {
        let h = Harness(remote: true)
        let history = FakeCore.paint(lines: (0..<3000).map { "line \($0)" }, history: 2000)
        h.core.update { $0.initialPaintForAttach = { $0["history"] as? Int == 0 ? Self.screen : Data(history.prefix(1000)) } }
        try await h.hasScreen()
        try await h.eventually("it begins") { h.presentation.wideningPanes == ["t1"] }
        try await Task.sleep(for: .milliseconds(2500))
        h.server.send(Data(history.dropFirst(1000)), on: h.channels[1])
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.histories.count, 1)
        await h.stop()
    }

    /// The first round trips of a history bring little each: that is the distance to the machine, not a slow line.
    func testOnALineToADistantMachineTheNextHistoryComesByItself() async throws {
        let h = Harness(terminals: 2, remote: true)
        let history = FakeCore.paint(lines: (0..<3000).map { "line \($0) " + String(repeating: "x", count: 30) }, history: 2000)
        h.core.update {
            let paint = $0.initialPaintForAttach!
            $0.initialPaintForAttach = { $0["history"] as? Int == 2000 && $0["terminal"] as? String == "t1" ? Data(history.prefix(100)) : paint($0) }
        }
        h.holdHistories()
        try await h.hasScreen()
        try await h.eventually("the first one is asked for") { h.histories.count == 1 }
        try await Task.sleep(for: .milliseconds(250))
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the first one begins") { h.presentation.wideningPanes == ["t1"] }
        // As recorded at 5 MB/s and 300 ms: a round trip for each of the first reads, and then two reads together.
        XCTAssertGreaterThan(history.count, 100 + 16_384 + 2 * CoreLineSpeed.read)
        var sent = 100
        for (wait, size) in [(300, 16_384), (300, CoreLineSpeed.read), (4, CoreLineSpeed.read), (300, history.count)] {
            try await Task.sleep(for: .milliseconds(wait))
            h.server.send(Data(history.dropFirst(sent).prefix(size)), on: h.channels[1])
            sent += size
        }
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        h.presentation.focus(tabID: "tab-t2")
        try await h.eventually("the second by itself") { h.histories == ["t1:2000", "t2:2000"] }
        await h.stop()
    }

    /// The pane stays as it is, and core is not asked again at once, however often someone scrolls.
    func testAHistoryThatFailsLeavesThePaneAndIsNotRepeatedAtOnce() async throws {
        for refused in [true, false] {
            let h = Harness(remote: true)
            if refused { h.core.update { $0.refusesHistoryAbove = 0 } } else { h.holdHistories() }
            try await h.hasScreen()
            try await h.eventually("it is asked for") { h.histories.count == 1 }
            if !refused {
                h.server.releaseReplies()
                h.server.closeChannel(h.channels[1])
            }
            try await Task.sleep(for: .milliseconds(200))
            for _ in 0..<10 {
                h.scrollUp(10)
                try await Task.sleep(for: .milliseconds(80))
            }
            if refused { XCTAssertEqual(h.histories.count, 1); XCTAssertEqual(h.isLoading, true, "It will be tried again") }
            h.prints("still here\r\n", to: [h.channels[0]])
            try await h.eventually("the pane goes on") { h.view.contains("still here") }
            XCTAssertEqual(h.core.callsTo("terminal.attach").filter { $0.params["history"] as? Int == 0 }.count, 1)
            await h.stop()
        }
    }

    /// Core ends the second stream halfway: the next try waits, whoever asks.
    func testAHistoryWhoseStreamEndsIsNotAskedForAgainAtOnce() async throws {
        let h = Harness(remote: true)
        let begun = Data(FakeCore.paint(lines: (0..<3000).map { "line \($0)" }, history: 2000).prefix(1000))
        h.core.update { $0.initialPaintForAttach = { $0["history"] as? Int == 0 ? Self.screen : begun } }
        try await h.hasScreen()
        try await h.eventually("it begins") { h.presentation.wideningPanes == ["t1"] }
        h.server.closeChannel(h.channels[1])
        try await h.eventually("it ends") { h.presentation.wideningPanes.isEmpty }
        for _ in 0..<10 {
            h.scrollUp(10)
            try await Task.sleep(for: .milliseconds(80))
        }
        XCTAssertEqual(h.histories.count, 1)
        XCTAssertEqual(h.isLoading, true, "It will be tried again")
        await h.stop()
    }

    func testAHistoryWaitsUntilThePanesSizeIsStillAndAResizeEndsOneOnItsWay() async throws {
        let h = Harness(remote: true).typing()
        try await h.hasScreen()
        for rows in 25...34 {
            h.presentation.resize(cols: 80, rows: rows, cellWidth: 8, cellHeight: 16)
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(h.histories, [], "Not while the size changes")
        h.holdHistories()
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        h.core.update { $0.holdReplyIf = nil }
        h.presentation.resize(cols: 80, rows: 36, cellWidth: 8, cellHeight: 16)
        try await h.eventually("the pane has its new size") {
            h.server.recordedFrames().contains { $0.kind == .resize && $0.payload == CoreFrame.resize(cols: 80, rows: 36, channel: 1).payload }
        }
        h.server.releaseReplies()
        try await h.eventually("the first is closed") { h.isClosed(h.channels[1]) }
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.attaches().last?["rows"] as? Int, 36)
        XCTAssertEqual(h.histories.count, 2)
        await h.stop()
    }

    func testAFullScreenProgramsPaneGetsItsHistoryWhenItLeaves() async throws {
        let h = Harness(alternate: "full screen", remote: true)
        try await h.eventually("the program is shown") { h.view.contains("full screen") }
        h.presentation.widenHistory(in: "t1")
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(h.histories, [])
        XCTAssertNotEqual(h.isLoading, true, "Nothing is on its way")
        h.presentation.cancelWidening()
        h.core.update { $0.initialPaintForAttach = { FakeCore.paint(lines: (0..<3000).map { "line \($0)" }, history: $0["history"] as? Int ?? 0) } }
        h.prints("\u{1b}[?1049l")
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        await h.stop()
    }

    /// A phone holds the size: the answer's rows are not the ones shown. The size stays, and core is not asked over and over.
    func testAnotherViewersSizeStaysWhileThePaneIsOwedItsHistory() async throws {
        let h = Harness(remote: true).typing()
        try await h.hasScreen()
        h.core.update { $0.sizeByAnotherViewer["t1"] = (40, 20) }
        try await h.eventually("it is asked for") { h.histories.count == 1 }
        try await h.eventually("it is closed") { h.isClosed(h.channels[1]) }
        h.scrollUp(10)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(h.histories.count, 1)
        XCTAssertEqual(h.core.lock.withLock { h.core.sizeByAnotherViewer["t1"]?.cols }, 40)
        XCTAssertLessThan(h.lines ?? 0, 100)
        await h.stop()
    }

    /// A window in the background only watches, with one attach, for the screen alone. In front, its panes attach again and get
    /// their histories.
    func testABackgroundWindowKeepsItsSingleAttach() async throws {
        let h = Harness(remote: true, focused: false)
        try await h.eventually("it watches") { (h.lines ?? 0) >= 24 }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(h.attaches().map { $0["history"] as? Int }, [0])
        XCTAssertEqual(h.attaches().first?["observe"] as? Bool, true)
        h.presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        try await h.eventually("the screen, then the history") { h.attaches().map { $0["history"] as? Int } == [0, 0, 2000] }
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        // It leaves the front with a history on its way.
        h.holdHistories()
        h.presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        h.presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        try await h.eventually("one more on its way") { h.histories.count == 2 }
        h.presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        let last = h.channels.last!
        h.server.releaseReplies()
        try await h.eventually("it is closed") { h.isClosed(last) }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(h.histories.count, 2, "Nothing is asked for in the background")
        await h.stop()
    }

    /// A terminal that has printed little has little history, or none, and that is no failure.
    func testAShortHistoryIsBroughtAndNoneIsNotAskedForTwice() async throws {
        for (printed, rows) in [(26, 27), (10, 24)] {
            let h = Harness(remote: true)
            let lines = (0..<printed).map { "line \($0)" }
            h.core.update { $0.initialPaintForAttach = { FakeCore.paint(lines: lines, history: $0["history"] as? Int ?? 0) } }
            try await h.hasScreen()
            try await h.eventually("it is asked for") { h.histories.count == 1 }
            try await Task.sleep(for: .milliseconds(1200))
            XCTAssertGreaterThanOrEqual(h.lines ?? 0, rows, "\(printed) lines")
            h.scrollUp(10)
            h.presentation.loadHistory(in: "t1")
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(h.histories.count, 1, "\(printed) lines")
            XCTAssertEqual(h.isLoading, false)
            await h.stop()
        }
    }

    /// The line feed that is left out was received too: it counts as drained, or the count never comes out even.
    func testEveryByteOfAPictureIsCountedAsDrained() async throws {
        let h = Harness()
        try await h.ready()
        try await h.eventually("all of it") { let counts = h.presentation.ptyByteCounts; return counts.drained == counts.received }
        XCTAssertEqual(h.presentation.ptyByteCounts.received, Self.paint(lines: 100).count)
        await h.stop()
    }

    // MARK: Panes that don't wait for each other (#561)

    /// The panes that a surface was drawn with.
    private func drawn(_ h: Harness) -> [Set<String>] { h.surfaces.value.map { Set($0.paneScrollback.keys) } }
    private func pane(_ call: [String: Any]) -> String? { call["terminal"] as? String }

    /// Every pane of a tab is asked for at once, and each is drawn and typed into as soon as its own answer is there.
    func testAPaneDoesNotWaitForTheAnswerToAnother() async throws {
        for remote in [false, true] {
            let h = Harness(terminals: 2, remote: remote, split: true, holding: true)
            try await h.eventually("both are asked for") { h.attaches().compactMap(self.pane) == ["t1", "t2"] }
            h.server.releaseReply(1)
            try await h.eventually("the second is drawn") { self.drawn(h).last == ["t2"] }
            h.type("abc", in: "t2")
            try await h.eventually("and typed into") {
                h.server.recordedFrames().contains { $0.kind == .data && $0.channel == h.channels[1] && $0.payload == Data("abc".utf8) }
            }
            let count = h.surfaces.value.count
            h.prints("more", to: [h.channels[1]])
            try await h.eventually("and goes on") { h.surfaces.value.count > count }
            XCTAssertTrue(drawn(h).allSatisfy { $0 == ["t2"] })
            XCTAssertEqual(h.histories, [], "No history before every pane has its picture")
            h.core.update { $0.holdReplyIf = nil }
            h.server.releaseReplies()
            try await h.eventually("then the first") { self.drawn(h).last == ["t1", "t2"] }
            await h.stop()
        }
    }

    /// Panes that come together show together, however long their answers took.
    func testATabWhosePanesComeTogetherIsDrawnOnce() async throws {
        let h = Harness(terminals: 2, split: true, holding: true, panesWait: 3)
        try await h.eventually("both are asked for") { h.attaches().count == 2 }
        try await Task.sleep(for: .milliseconds(3100))
        h.server.releaseReply(0)
        try await h.eventually("the first is in") { h.presentation.searchedLines(in: "t1") != nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(drawn(h), [])
        h.server.releaseReply(0)
        try await h.eventually("the tab") { !h.surfaces.value.isEmpty }
        XCTAssertEqual(drawn(h).first, ["t1", "t2"])
        await h.stop()
    }

    func testARefusedPaneLeavesTheOtherAloneAndIsNotAskedForWithoutAPause() async throws {
        let start = Date()
        let h = Harness(terminals: 2, split: true) { $0.refusedAttaches = ["t1"] }
        try await h.eventually("the other is drawn") { self.drawn(h).last == ["t2"] }
        try await h.eventually("it is asked for again") { h.attaches().filter { self.pane($0) == "t1" }.count > 1 }
        try await Task.sleep(for: .milliseconds(600))
        let asked = h.attaches().filter { pane($0) == "t1" }.count
        XCTAssertLessThanOrEqual(Double(asked), Date().timeIntervalSince(start) / 0.25 + 1)
        h.core.update { $0.refusedAttaches = [] }
        try await h.eventually("until Core opens it") { self.drawn(h).last == ["t1", "t2"] }
        await h.stop()
    }

    /// The answer is for a size the pane no longer has.
    func testAnAnswerForAnotherSizeIsClosedAndThePaneIsAskedForAgain() async throws {
        let h = Harness(terminals: 2, split: true, holding: true)
        try await h.eventually("both are asked for") { h.attaches().count == 2 }
        h.presentation.resize(cols: 100, rows: 30, cellWidth: 8, cellHeight: 16)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(h.attaches().count, 2, "One at a time for each pane")
        let stale = h.channels
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the tab at its new size") { h.surfaces.value.last?.width == 100 && self.drawn(h).last == ["t1", "t2"] }
        XCTAssertTrue(stale.allSatisfy(h.isClosed))
        XCTAssertEqual(h.attaches().dropFirst(2).map { $0["rows"] as? Int }, [30, 30])
        await h.stop()
    }

    /// Another window may have sized the terminal after this one asked for it: the pane sends its size again, once.
    func testAPaneBeingAttachedWhenTheWindowComesBackSendsItsSizeAgain() async throws {
        let h = Harness(holding: true), theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        try await h.eventually("it is asked for") { h.attaches().count == 1 }
        h.presentation.updateHost(theme: theme, focused: false)
        h.presentation.updateHost(theme: theme, focused: true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(h.attaches().count, 1)
        h.server.releaseReplies()
        func sizes() -> [UInt32] { h.server.recordedFrames().filter { $0.kind == .resize }.map(\.channel) }
        try await h.eventually("its size") { sizes() == [h.channels[0]] }
        try await h.ready()
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(sizes().count, 1)
        XCTAssertEqual(h.attaches().count, 1)
        await h.stop()
    }

    /// A first picture that is only late comes while the pane is asked for again without its history.
    func testALatePictureThatComesAfterAllIsKept() async throws {
        let late = Locked(true)
        let h = Harness { core in
            let paint = core.initialPaintForAttach!
            core.initialPaintForAttach = { late.value ? nil : paint($0) }
            core.holdReplyIf = { $0.method == "terminal.attach" && $0.params["history"] as? Int == 0 }
        }
        try await h.eventually("it is asked for again") { h.attaches(history: 0).count == 1 }
        late.value = false
        h.server.send(Self.paint(lines: 100), on: h.channels[0])
        try await h.ready()
        h.type("abc")
        h.server.releaseReplies()
        try await h.eventually("the other stream is closed") { h.isClosed(h.channels[1]) }
        XCTAssertFalse(h.isClosed(h.channels[0]))
        XCTAssertGreaterThan(h.lines ?? 0, 100)
        XCTAssertEqual(h.server.recordedFrames().filter { $0.kind == .data && $0.payload == Data("abc".utf8) }.map(\.channel), [h.channels[0]])
        await h.stop()
    }

    /// Text that waits for a pane asks Core how far its events are. The other panes don't wait for that answer.
    func testTextThatWaitsInOnePaneDoesNotHoldUpAnother() async throws {
        let h = Harness(terminals: 2, split: true, holding: true)
        try await h.eventually("both are asked for") { h.attaches().count == 2 }
        h.type("abc", in: "t1")
        h.core.update { $0.holdReplyIf = { $0.method == "events.subscribe" } }
        let before = h.core.callsTo("events.subscribe").count
        h.server.releaseReply(0)
        try await h.eventually("Core is asked") { h.core.callsTo("events.subscribe").count == before + 1 }
        h.server.releaseReply(0)
        try await h.eventually("both are drawn") { self.drawn(h).last == ["t1", "t2"] }
        func typed() -> [UInt32] { h.server.recordedFrames().filter { $0.kind == .data && $0.payload == Data("abc".utf8) }.map(\.channel) }
        XCTAssertEqual(typed(), [])
        h.server.releaseReplies()
        try await h.eventually("the text goes") { typed() == [h.channels[0]] }
        await h.stop()
    }

    /// ⌘F right after the window came back, while the pane's new stream is on its way: the older lines come on that one.
    func testAFindWhileThePaneIsAttachedAgainBringsTheOlderLinesAfterwards() async throws {
        for remote in [false, true] {
            let h = Harness(remote: remote), theme = WoolooTheme.named(WoolooTheme.fallbackID)!
            try await h.ready()
            let before = h.attaches().count
            h.core.update { $0.holdReplyIf = { $0.method == "terminal.attach" } }
            h.presentation.updateHost(theme: theme, focused: false)
            h.presentation.updateHost(theme: theme, focused: true)
            try await h.eventually("it is attached again") { h.attaches().count == before + 1 }
            h.presentation.widenHistory(in: "t1")
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(h.attaches().count, before + 1, "Not on the stream that goes")
            h.core.update { $0.holdReplyIf = nil }
            h.server.releaseReplies()
            try await h.eventually("all of it") { (h.lines ?? 0) >= 3000 }
            XCTAssertEqual(h.deepAttaches, 1)
            await h.stop()
        }
    }

    /// The history comes while Core has not said how far its events are: the text goes on the stream that is shown then.
    func testTextThatWaitsGoesOnTheStreamThatTookThePanesPlace() async throws {
        let h = Harness(remote: true, holding: true)
        try await h.eventually("it is asked for") { h.attaches().count == 1 }
        h.type("abc")
        h.core.update { $0.holdReplyIf = { $0.method == "events.subscribe" } }
        h.server.releaseReply(0)
        try await h.eventually("the screen") { (h.lines ?? 0) >= 24 }
        h.presentation.loadHistory(in: "t1")
        try await h.eventually("the history") { (h.lines ?? 0) > 2000 }
        func typed() -> [UInt32] { h.server.recordedFrames().filter { $0.kind == .data && $0.payload == Data("abc".utf8) }.map(\.channel) }
        XCTAssertEqual(typed(), [])
        h.server.releaseReplies()
        try await h.eventually("the text goes") { typed() == [h.channels[1]] }
        await h.stop()
    }

    /// A window that only watches over SSH asks for the screens alone, or its panes would hold the line up together. The history is
    /// owed once the window is active.
    func testAWatchingWindowOverSSHGetsItsHistoryOnceItIsActive() async throws {
        let h = Harness(terminals: 2, remote: true, split: true, focused: false)
        try await h.eventually("both are drawn") { self.drawn(h).last == ["t1", "t2"] }
        XCTAssertEqual(h.attaches().map { $0["observe"] as? Bool }, [true, true])
        XCTAssertEqual(h.attaches().map { $0["history"] as? Int }, [0, 0])
        h.presentation.loadHistory(in: "t1")
        h.scrollUp(10)
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(h.attaches().count, 2)
        XCTAssertNotEqual(h.isLoading, true, "Nothing is on its way")
        h.presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        try await h.eventually("both have it") { ["t1", "t2"].allSatisfy { (h.presentation.searchedLines(in: $0) ?? 0) > 2000 } }
        XCTAssertEqual(h.attaches().dropFirst(2).map { $0["history"] as? Int }, [0, 0, 2000, 2000])
        await h.stop()
        // A core on this Mac has no line to hold up.
        let local = Harness(focused: false)
        try await local.eventually("drawn") { !local.surfaces.value.isEmpty }
        XCTAssertEqual(local.attaches().map { $0["history"] as? Int }, [CoreHistoryTurn.lines])
        await local.stop()
    }

    /// The window comes back, and its size changes before Core has answered: nothing was refused, so nothing waits.
    func testAPaneThatChangedItsSizeOnTheWayIsAttachedWithoutAPause() async throws {
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        var pauses: [TimeInterval] = []
        // The pause after a refusal is 2 s each time; a machine that is busy is not slow every time.
        for _ in 0..<5 where (pauses.min() ?? 2) >= 1.5 {
            let h = Harness(focused: false)
            try await h.eventually("it is watched") { !h.surfaces.value.isEmpty }
            h.core.update { $0.holdReplyIf = { $0.method == "terminal.attach" } }
            h.presentation.updateHost(theme: theme, focused: true)
            try await h.eventually("it is asked for") { h.attaches().count == 2 }
            h.presentation.resize(cols: 100, rows: 30, cellWidth: 8, cellHeight: 16)
            h.server.releaseReplies()
            let answered = ProcessInfo.processInfo.systemUptime
            try await h.eventually("it is asked for at the new size") { h.attaches().count == 3 }
            pauses.append(ProcessInfo.processInfo.systemUptime - answered)
            XCTAssertTrue(h.isClosed(h.channels[1]))
            XCTAssertEqual(h.attaches().last?["cols"] as? Int, 100)
            await h.stop()
        }
        XCTAssertLessThan(try XCTUnwrap(pauses.min()), 1.5)
    }

    /// One answer that never comes is that pane's trouble alone.
    func testAPaneWhoseAnswerNeverComesLeavesTheConnectionAlone() async throws {
        let h = Harness(terminals: 2, split: true, attachTimeout: 1) {
            $0.holdReplyIf = { $0.method == "terminal.attach" && $0.params["terminal"] as? String == "t1" }
        }
        try await h.eventually("it is asked for again") { h.attaches().filter { self.pane($0) == "t1" }.count > 1 }
        try await h.eventually("the other is drawn") { self.drawn(h).last?.contains("t2") == true }
        h.type("abc", in: "t2")
        try await h.eventually("and typed into") { h.server.recordedFrames().contains { $0.kind == .data && $0.payload == Data("abc".utf8) } }
        let first = try XCTUnwrap(h.attaches().firstIndex { pane($0) == "t1" })
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("the late answer's stream is closed") { h.isClosed(h.channels[first]) }
        try await h.eventually("and the pane is drawn") { self.drawn(h).last == ["t1", "t2"] }
        XCTAssertEqual(h.core.lock.withLock { h.core.connections.count }, 1)
        await h.stop()
    }

    /// A stream that takes the terminal's size, on its way when the window left the front: another window may have it by now.
    func testAnActiveStreamThatComesToAWindowInTheBackgroundIsClosed() async throws {
        let h = Harness(holding: true), theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        try await h.eventually("it is asked for") { h.attaches().count == 1 }
        h.presentation.updateHost(theme: theme, focused: false)
        h.server.releaseReplies()
        try await h.eventually("it is closed") { h.isClosed(h.channels[0]) }
        try await h.eventually("and only watched") { h.attaches().count == 2 }
        XCTAssertEqual(h.attaches().map { $0["observe"] as? Bool }, [false, true])
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("drawn") { !h.surfaces.value.isEmpty }
        XCTAssertEqual(h.server.recordedFrames().filter { [.resize, .focus, .data].contains($0.kind) }.count, 0)
        await h.stop()
    }

    /// The stream that a history would join is about to go.
    func testNoHistoryStartsBesideAPaneThatIsBeingAttachedAgain() async throws {
        let h = Harness(remote: true).typing(), theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        try await h.eventually("the screen") { (h.lines ?? 0) >= 24 }
        h.core.update { $0.holdReplyIf = { $0.method == "terminal.attach" } }
        h.presentation.updateHost(theme: theme, focused: false)
        h.presentation.updateHost(theme: theme, focused: true)
        // Typing goes on until then, so no history was due before.
        try await h.eventually("it is attached again") { h.attaches().count == 2 }
        h.stopTyping()
        try await Task.sleep(for: .milliseconds(1300))
        XCTAssertEqual(h.histories, [])
        h.core.update { $0.holdReplyIf = nil }
        h.server.releaseReplies()
        try await h.eventually("then it comes") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.histories, ["t1:2000"])
        await h.stop()
    }

    /// A late stream that was replaced gets nothing that is typed after that, and none of it twice.
    func testAReplacedLateStreamTakesNoMoreInput() async throws {
        let h = Harness { core in
            let paint = core.initialPaintForAttach!
            core.initialPaintForAttach = { ($0["history"] as? Int ?? 0) > 0 ? nil : paint($0) }
        }
        h.type("a")
        try await h.eventually("the second stream") { h.attaches(history: 0).count == 1 && h.isClosed(h.channels[0]) }
        h.type("b")
        func typed() -> [CoreFrame] { h.server.recordedFrames().filter { $0.kind == .data } }
        try await h.eventually("both keys") { typed().count == 2 }
        XCTAssertEqual(typed().map(\.channel), [h.channels[1], h.channels[1]])
        XCTAssertEqual(typed().map(\.payload), [Data("a".utf8), Data("b".utf8)])
        await h.stop()
    }
}
