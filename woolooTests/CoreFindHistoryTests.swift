import AppKit
import XCTest
@testable import wooloo

/// #483: a new find in a pane tries a deeper attach beside the displayed one, and switches only when it holds more.
@MainActor
final class CoreFindHistoryTests: XCTestCase {
    /// The last `count` of the lines that the terminal printed: `line 0` to `line 2999`.
    private nonisolated static func paint(lines count: Int, finished: Bool = true, alternate: String? = nil) -> Data {
        FakeCore.paint(lines: (3000 - count..<3000).map { "line \($0)" }, history: count, alternate: alternate, finished: finished)
    }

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

        init(shallow: Int = 100, deep: Int = 3000, deepFinished: Bool = true, terminals: Int = 1, parts: Int = 1, alternate: String? = nil) {
            let all = CoreFindHistoryTests.paint(lines: deep, finished: deepFinished, alternate: alternate)
            let size = (all.count + parts - 1) / parts
            let pieces = stride(from: 0, to: all.count, by: size).map { Data(all[$0..<min($0 + size, all.count)]) }
            let first = pieces[0]
            deepRest = Array(pieces.dropFirst())
            core.terminals = (1...terminals).map { CoreTerminal(address: "t\($0)", cols: 80, rows: 24) }
            core.initialPaintForAttach = { params in
                (params["history"] as? Int ?? 0) >= CoreFindWidening.history ? first
                    : CoreFindHistoryTests.paint(lines: shallow, alternate: alternate)
            }
            let core = core
            backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "find-history"), makeTransport: { _ in core.connect() })
            presentation = CoreTerminalPresentation(backend: backend)
            let held = held
            presentation.drainHeld = { held.value }
            presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
            presentation.focus(tabID: "tab-t1")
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

    /// The view is across the blank row that Core left in the first attachment, which the new one has elsewhere.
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
        XCTAssertEqual(text.filter(\.isEmpty).count, 1, "\(text)")
        h.presentation.widenHistory(in: "t1")
        try await h.eventually("the switch") { (h.lines ?? 0) > 2000 }
        XCTAssertEqual(h.view.first, text.first)
        XCTAssertEqual(h.view.filter { !$0.isEmpty }.prefix(23), text.filter { !$0.isEmpty }.prefix(23))
        await h.stop()
    }

    /// The window asks with the rows of the surface it has, before it has one of the new attachment.
    func testASelectionCopiesTheSameTextAcrossASwitch() async throws {
        let h = Harness()
        try await h.ready()
        try await h.eventually("a surface") { h.surfaces.value.last?.paneScrollback["t1"] != nil }
        let old = try XCTUnwrap(h.surfaces.value.last?.paneScrollback["t1"])
        // From the history into the screen, across the blank row of each attachment; and on one side of it.
        let ranges = [(10, 5, 90, 3), (3, 0, 20, 6), (85, 2, 95, 0), (12, 1, 12, 7)]
        let copy = { (range: (Int, Int, Int, Int)) in
            h.presentation.selectedText(in: "t1", generation: old.generation, fromRow: range.0, column: range.1, toRow: range.2, column: range.3)
        }
        let before = ranges.map(copy)
        XCTAssertTrue(before.allSatisfy { $0?.isEmpty == false }, "\(before)")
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

    /// The rows that came back into view include Core's blank one, which the other attachment has elsewhere.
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
}
