import AppKit
import os
import WoolooTerminalEngine
import Carbon.HIToolbox
import XCTest
@testable import wooloo

/// Mouse and wheel input in herdr-core panes, emulated in wooloo with libghostty-vt: reports
/// for programs that ask for the mouse, client scrollback for those that do not.
final class CoreTerminalInputTests: XCTestCase {
    @MainActor
    func testPresentationCountsEarlyRoutedAndResizeDrainsExcludingConcurrentSendInput() async throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cols: 80, rows: 24)]
        core.attachOutput = Data("early".utf8)
        let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "wooloo-unit"),
                                         makeTransport: { _ in core.connect() })
        let presentation = CoreTerminalPresentation(backend: backend)
        presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        presentation.focus(tabID: "tab-t1")
        let worker = Task.detached(priority: .userInitiated) {
            try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                 onReady: {}, onSurface: { _ in }, onAgents: nil, onClipboard: nil)
        }
        defer { presentation.cancel() }
        await waitUntil("the replay is drained") { presentation.ptyByteCounts.drained >= 5 }
        let server = try XCTUnwrap(core.lock.withLock { core.connections.first })
        let channel = try XCTUnwrap(core.lock.withLock { server.attachChannels.first })
        let input = Task.detached(priority: .userInitiated) { try backend.sendInput(to: "t1", text: "input", keys: []) }
        server.send(Data("before resize".utf8), on: channel)
        server.sendResize(cols: 100, rows: 30, on: channel)
        server.send(Data("after resize".utf8), on: channel)
        try await input.value
        let expected = 5 + "before resize".utf8.count + "after resize".utf8.count
        await waitUntil("all the output is drained") { presentation.ptyByteCounts.drained >= expected }
        XCTAssertEqual(presentation.ptyByteCounts.received, expected)
        XCTAssertEqual(presentation.ptyByteCounts.drained, expected)
        XCTAssertEqual(try backend.connection().presentationBytesReceived, 0,
                       "The short input attach and events.subscribe have no VT consumer")
        presentation.cancel()
        try await worker.value
    }

    @MainActor
    func testStructureCacheResolvesOtherKnownTabsWithoutRPCs() async throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1"), CoreTerminal(address: "t2")]
        let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "cache"),
                                         makeTransport: { _ in core.connect() })
        let presentation = CoreTerminalPresentation(backend: backend)
        presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        presentation.focus(tabID: "tab-t1")
        let worker = Task.detached {
            try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                 onReady: {}, onSurface: { _ in }, onAgents: nil, onClipboard: nil)
        }
        defer { presentation.cancel() }
        await waitUntil("the first attach") { !core.callsTo("terminal.attach").isEmpty }
        let reads = core.callsTo("doc.get").count
        let lists = core.callsTo("terminal.list").count
        presentation.focus(tabID: "tab-t2")
        await waitUntil("t2 is attached") { core.callsTo("terminal.attach").contains(where: { $0.params["terminal"] as? String == "t2" }) }
        XCTAssertTrue(core.callsTo("terminal.attach").contains { $0.params["terminal"] as? String == "t2" })
        XCTAssertEqual(core.callsTo("doc.get").count, reads)
        XCTAssertEqual(core.callsTo("terminal.list").count, lists)
        presentation.cancel()
        try await worker.value
    }

    @MainActor
    func testTreeReadInvalidatedByEventCannotAttachItsStaleTerminal() async throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        core.heldReplies = ["terminal.list"]
        let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "cache-race"),
                                         makeTransport: { _ in core.connect() })
        let presentation = CoreTerminalPresentation(backend: backend)
        presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        presentation.focus(tabID: "tab-t1")
        let worker = Task.detached {
            try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                 onReady: {}, onSurface: { _ in }, onAgents: nil, onClipboard: nil)
        }
        defer { presentation.cancel() }
        await waitUntil("the terminals are listed") { !core.callsTo("terminal.list").isEmpty }
        let server = try XCTUnwrap(core.lock.withLock { core.connections.first })
        core.update { $0.terminals = []; $0.heldReplies = [] }
        server.emit(type: "missed", terminal: nil)
        try await Task.sleep(for: .milliseconds(50))
        server.releaseReplies()
        await waitUntil("the terminals are listed again") { core.callsTo("terminal.list").count >= 2 }
        XCTAssertGreaterThanOrEqual(core.callsTo("terminal.list").count, 2)
        XCTAssertTrue(core.callsTo("terminal.attach").isEmpty)
        presentation.cancel()
        try await worker.value
    }

    @MainActor
    func testTreeReadFromPreviousLayoutStoreIsDiscardedBeforeAttach() async throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        core.heldReplies = ["terminal.list"]
        let mode = OSAllocatedUnfairLock(initialState: CoreLayoutStore.shared)
        let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "cache-layout"),
                                         layoutStore: { mode.withLock { $0 } },
                                         makeTransport: { _ in core.connect() })
        let presentation = CoreTerminalPresentation(backend: backend)
        presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        presentation.focus(tabID: "tab-t1")
        let worker = Task.detached {
            try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                 onReady: {}, onSurface: { _ in }, onAgents: nil, onClipboard: nil)
        }
        defer { presentation.cancel() }
        await waitUntil("the terminals are listed") { !core.callsTo("terminal.list").isEmpty }
        let server = try XCTUnwrap(core.lock.withLock { core.connections.first })
        mode.withLock { $0 = .wooloo }
        core.update { $0.heldReplies = [] }
        server.releaseReplies()
        await waitUntil("the attach") { !core.callsTo("terminal.attach").isEmpty }
        let calls = core.lock.withLock { core.calls }
        let currentRead = try XCTUnwrap(calls.firstIndex { $0.method == "doc.get" && $0.params["name"] as? String == CoreStructure.documentName })
        let attach = try XCTUnwrap(calls.firstIndex { $0.method == "terminal.attach" })
        XCTAssertLessThan(currentRead, attach, "The old layout must never reach arrange")
        XCTAssertGreaterThanOrEqual(core.callsTo("terminal.list").count, 2)
        presentation.cancel()
        try await worker.value
    }

    /// Real presentation thread and fake wire; no scheduler or VT work is mocked.
    @MainActor
    func testInitialReplayCoalescesWithoutPublishingAnEmptySurface() async throws {
        try await checkPresentationPacing(initialOutput: Data("first".utf8))
    }

    @MainActor
    func testEmptyShellPaintsAfterTheInitialDeadline() async throws {
        try await checkPresentationPacing(initialOutput: Data())
    }

    @MainActor
    private func checkPresentationPacing(initialOutput: Data) async throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1")]
        core.attachOutput = initialOutput
        let replayTail = initialOutput.isEmpty ? "" : "12345678"
        core.attachOutputChunks = replayTail.utf8.map { Data([$0]) }
        let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "pacing"),
                                         makeTransport: { _ in core.connect() })
        let presentation = CoreTerminalPresentation(backend: backend)
        presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        presentation.focus(tabID: "tab-t1")
        let surfaces = OSAllocatedUnfairLock(initialState: [(TimeInterval, String)]())
        let start = ProcessInfo.processInfo.systemUptime
        let worker = Task.detached {
            try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                 onReady: {}, onSurface: { surface in
                surfaces.withLock { $0.append((ProcessInfo.processInfo.systemUptime,
                                               surface.cells.map(\.symbol).joined())) }
            }, onAgents: nil, onClipboard: nil)
        }
        defer { presentation.cancel() }
        await waitUntil("the first surface", seconds: 1, every: 0.001) { !surfaces.withLock({ $0.isEmpty }) }
        let first = try XCTUnwrap(surfaces.withLock { $0.first })
        XCTAssertLessThan(first.0 - start, 0.2, "Empty shells must not wait for the 250 ms idle wake")
        if initialOutput.isEmpty {
            XCTAssertGreaterThanOrEqual(first.0 - start, 0.024)
        } else {
            XCTAssertTrue(first.1.contains("first" + replayTail), "Attach dirtiness cannot publish a blank first frame")
        }
        let server = try XCTUnwrap(core.lock.withLock { core.connections.first })
        let channel = try XCTUnwrap(core.lock.withLock { server.attachChannels.first })
        let sent = ProcessInfo.processInfo.systemUptime
        server.send(Data("LAST".utf8), on: channel)
        await waitUntil("LAST is on screen", seconds: 0.15, every: 0.001) { surfaces.withLock({ $0.last?.1.contains("LAST") == true }) }
        let last = try XCTUnwrap(surfaces.withLock { $0.last })
        XCTAssertTrue(last.1.contains("LAST"))
        XCTAssertLessThan(last.0 - sent, 0.1, "The last chunk needs its own compose deadline")
        XCTAssertEqual(presentation.ptyByteCounts.received, initialOutput.count + replayTail.utf8.count + 4)
        XCTAssertEqual(presentation.ptyByteCounts.drained, presentation.ptyByteCounts.received)
        presentation.cancel()
        try await worker.value
    }

    /// Codex's Copy on select writes OSC 52; the window that types into the terminal copies it,
    /// a window that only observes it does not.
    @MainActor
    func testActiveViewerCopiesWhatTheProgramWritesToTheClipboard() async throws {
        for focused in [false, true] {
            let core = FakeCore()
            core.terminals = [CoreTerminal(address: "t1")]
            let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "clipboard"),
                                             makeTransport: { _ in core.connect() })
            let presentation = CoreTerminalPresentation(backend: backend)
            presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: focused)
            presentation.focus(tabID: "tab-t1")
            let copied = OSAllocatedUnfairLock(initialState: [String]())
            let worker = Task.detached {
                try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                     onReady: {}, onSurface: { _ in }, onAgents: nil,
                                     onClipboard: { text in copied.withLock { $0.append(text) } })
            }
            defer { presentation.cancel() }
            var channel: UInt32?
            await waitUntil("the attach") {
                channel = core.lock.withLock { core.connections.first?.attachChannels.first }
                return channel != nil
            }
            let server = try XCTUnwrap(core.lock.withLock { core.connections.first })
            let payload = "\u{1b}]52;c;\(Data("selected".utf8).base64EncodedString())\u{07}DONE"
            server.send(Data(payload.utf8), on: try XCTUnwrap(channel))
            await waitUntil("the output is drained") { presentation.ptyByteCounts.drained >= payload.utf8.count }
            XCTAssertEqual(presentation.ptyByteCounts.drained, payload.utf8.count)
            XCTAssertEqual(copied.withLock { $0 }, focused ? ["selected"] : [], focused ? "Active viewer" : "Observer")
            presentation.cancel()
            try await worker.value
        }
    }

    @MainActor
    func testSplitSiblingCannotSpendInputPriorityAndVTRepliesAreNotPaced() async throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1"), CoreTerminal(address: "t2")]
        core.initialPaint = Data("\u{1b}[!p\u{1b}[?9001l".utf8)
        let structure = CoreStructure(spaces: [.init(id: "s", name: "Split", tabs: [
            .init(id: "split", name: nil, root: .split(.right, ratio: 0.5,
                                                       first: .terminal("t1"), second: .terminal("t2")))])])
        core.documents[CoreStructure.documentName] = (structure.encoded(over: nil), 1)
        let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "split-pacing"),
                                         layoutStore: { .wooloo }, makeTransport: { _ in core.connect() })
        let presentation = CoreTerminalPresentation(backend: backend)
        presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        presentation.focus(tabID: "split")
        let surfaces = OSAllocatedUnfairLock(initialState: [(TimeInterval, String)]())
        let worker = Task.detached {
            try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                 onReady: {}, onSurface: { surface in
                surfaces.withLock { $0.append((ProcessInfo.processInfo.systemUptime, surface.cells.map(\.symbol).joined())) }
            }, onAgents: nil, onClipboard: nil)
        }
        defer { presentation.cancel() }
        await waitUntil("the first surface", seconds: 1, every: 0.001) { !surfaces.withLock({ $0.isEmpty }) }
        let server = try XCTUnwrap(core.lock.withLock { core.connections.first })
        let channels = core.lock.withLock { server.attachChannels }
        XCTAssertEqual(channels.count, 2)
        guard channels.count == 2 else { return }
        let calls = core.callsTo("terminal.attach")
        let targetIndex = try XCTUnwrap(calls.firstIndex { $0.params["terminal"] as? String == "t1" })
        let target = channels[targetIndex], sibling = channels[1 - targetIndex]
        XCTAssertTrue(presentation.sendInput(.text("x"), to: "t1"))
        // The sibling gets there first, including a query requiring an immediate VT reply.
        let before = surfaces.withLock { $0.count }
        let queryAt = ProcessInfo.processInfo.systemUptime
        server.send(Data("S\u{1b}[6n".utf8), on: sibling)
        await waitUntil("the reply to the query", seconds: 0.1, every: 0.001) {
            server.recordedFrames().contains(where: { $0.channel == sibling && $0.kind == .automaticInput })
        }
        XCTAssertTrue(server.recordedFrames().contains { $0.channel == sibling && $0.kind == .automaticInput })
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - queryAt, 0.012,
                          "VT replies must drain before the visual pacing deadline")
        let beforeTarget = surfaces.withLock { $0 }
        for index in before..<beforeTarget.count {
            XCTAssertGreaterThanOrEqual(beforeTarget[index].0 - beforeTarget[index - 1].0, 0.014,
                                        "Sibling output cannot use the target pane's priority")
        }
        let responseAt = ProcessInfo.processInfo.systemUptime
        server.send(Data("TARGET".utf8), on: target)
        await waitUntil("TARGET is on screen", seconds: 0.1, every: 0.001) {
            surfaces.withLock({ $0.last?.1.contains("TARGET") == true })
        }
        let response = try XCTUnwrap(surfaces.withLock { $0.last })
        XCTAssertTrue(response.1.contains("TARGET"))
        XCTAssertLessThan(response.0 - responseAt, 0.012, "The target response must bypass the 16 ms visual deadline")
        // Sustained sibling output must return to pacing after the single target response.
        for _ in 0..<30 {
            // Several signals can outlive their shared inbox drain; these must not reset pacing.
            for _ in 0..<3 { server.send(Data("s".utf8), on: sibling) }
            try await Task.sleep(for: .milliseconds(1))
        }
        try await Task.sleep(for: .milliseconds(25))
        let frames = surfaces.withLock { Array($0.dropFirst(before)) }
        XCTAssertLessThan(frames.count, 12, "A pending key cannot uncap split composition for 50 ms")
        // Counted after the frames: a machine that pauses may deliver the last bytes later than that.
        let sent = 2 * core.initialPaint!.count + 5 + 6 + 90
        await waitUntil("every byte is drained") { presentation.ptyByteCounts.drained >= sent }
        XCTAssertEqual(presentation.ptyByteCounts.received, sent)
        XCTAssertEqual(presentation.ptyByteCounts.drained, sent)
        presentation.cancel()
        try await worker.value
    }

    private func terminal(_ output: String = "") throws -> VTTerminal {
        let terminal = try VTTerminal(cols: 80, rows: 24)
        try terminal.resize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
        terminal.write(Data(output.utf8))
        return terminal
    }

    private func mouse(_ kind: HerdrMouseEvent.Kind, column: UInt16 = 4, row: UInt16 = 2,
                       modifiers: UInt8 = 0, lines: UInt16 = 1) -> HerdrMouseEvent {
        HerdrMouseEvent(kind: kind, column: column, row: row, modifiers: modifiers, lines: lines)
    }

    private func text(_ data: Data?) -> String? { data.map { String(decoding: $0, as: UTF8.self) } }

    func testControlCUsesTheProgramsKeyboardProtocol() throws {
        let emulator = try terminal()
        XCTAssertEqual(emulator.encodeKey("ctrl+c"), Data([3]))
        emulator.write(Data("\u{1b}[>1u".utf8))
        XCTAssertEqual(text(emulator.encodeKey("ctrl+c")), "\u{1b}[99;5u")
    }

    func testFunctionKeysEncodeAsXtermSequences() throws {
        let emulator = try terminal()
        let keys = [("f1", "OP"), ("f2", "OQ"), ("f3", "OR"), ("f4", "OS"), ("f5", "[15~"), ("f10", "[21~"),
                    ("f12", "[24~"), ("f13", "[25~"), ("f24", "[45~"), ("shift+f1", "[1;2P"),
                    ("shift+f5", "[15;2~"), ("alt+f5", "[15;3~"), ("ctrl+f5", "[15;5~"),
                    ("ctrl+shift+f5", "[15;6~"), ("shift+f24", "[45;2~")]
        for (key, sequence) in keys {
            XCTAssertEqual(text(emulator.encodeKey(key)), "\u{1b}" + sequence, key)
        }
    }

    /// #574: Ghostty reports ⌃- and ⌃[ as `CSI u` to a program that asked for no keyboard protocol, so undo in a shell
    /// and ESC never arrived. The names come from key events, where `-` may be on any key (Latin American: key code 44).
    /// #574: what AppKit puts in an event of the Latin American layout for ⌃-: no `characters` at all.
    func testAControlChordTheLayoutGivesNoCharacterToStillHasAName() throws {
        func name(_ characters: String, _ ignoring: String, keyCode: UInt16, _ flags: NSEvent.ModifierFlags) throws -> String? {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: keyCode))
            return TerminalKeyInput.name(for: event, layout: { try? self.keyboardLayout("LatinAmerican") })
        }
        XCTAssertEqual(try name("", "-", keyCode: 44, .control), "ctrl+-")
        XCTAssertEqual(try name("", "-", keyCode: 44, [.control, .option]), "ctrl+alt+-")
        XCTAssertEqual(try name("\u{1f}", "_", keyCode: 44, [.control, .shift]), "ctrl+shift+_")
        XCTAssertEqual(try name("\u{1f}", "'", keyCode: 27, .control), "ctrl+'")
        XCTAssertEqual(try name("", "1", keyCode: 18, .control), "ctrl+1")
        XCTAssertNil(try name("", "-", keyCode: 44, .option), "without Control the layout types it")
        XCTAssertNil(try name("", "", keyCode: 44, .control))
    }

    /// Czech has dead keys that come with no `characters` under Control, as Estonian and Canadian French do: those stay
    /// AppKit's, so that nothing stray is typed.
    func testControlOnADeadKeyWithoutACharacterSendsNothing() throws {
        let layout = try keyboardLayout("Czech")
        XCTAssertTrue(TerminalKeyboardLayout.translate(42, modifiers: 0, in: layout).isDead)
        XCTAssertEqual(TerminalKeyboardLayout.translate(42, modifiers: controlKey, in: layout).text, "")
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "¨", isARepeat: false, keyCode: 42))
        XCTAssertNil(TerminalKeyInput.name(for: event, layout: { layout }))
    }

    /// Every ⌃ chord of a printable key has a name in these layouts. The events carry what the layout itself translates,
    /// which is what AppKit puts in them; the layout in use is not touched.
    func testNoControlChordIsLostInCommonLayouts() throws {
        var lost: [String] = []
        for id in ["US", "LatinAmerican", "Spanish-ISO", "German", "French", "Russian", "Greek"] {
            let layout = try keyboardLayout(id)
            for keyCode in (UInt16(0)...50) where ![36, 48, 49].contains(keyCode) {
                for flags in [.control, [.control, .shift], [.control, .option]] as [NSEvent.ModifierFlags] {
                    let event = try event(keyCode, flags, in: layout), ignoring = event.charactersIgnoringModifiers ?? ""
                    guard let scalar = ignoring.unicodeScalars.first, ignoring.unicodeScalars.count == 1,
                          !CharacterSet.controlCharacters.contains(scalar) else { continue }
                    if TerminalKeyInput.name(for: event, layout: { layout }) == nil {
                        lost.append("\(id) \(keyCode) \(ignoring)")
                    }
                }
            }
        }
        XCTAssertEqual(lost, [])
    }

    private func keyboardLayout(_ id: String) throws -> Data {
        let filter = [kTISPropertyInputSourceID: "com.apple.keylayout." + id] as CFDictionary
        let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
        return try XCTUnwrap(TerminalKeyboardLayout.data(of: sources?.first), id)
    }

    func testControlMinusAndControlBracketSendTheControlByteUntilTheProgramAsksForAProtocol() throws {
        func name(_ characters: String, keyCode: UInt16, _ flags: NSEvent.ModifierFlags = .control) throws -> String {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                                       context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                                       isARepeat: false, keyCode: keyCode))
            return try XCTUnwrap(TerminalKeyInput.name(for: event))
        }
        let minus = try name("-", keyCode: 27), latin = try name("-", keyCode: 44), bracket = try name("[", keyCode: 33)
        let optionMinus = try name("-", keyCode: 27, [.control, .option]), optionBracket = try name("[", keyCode: 33, [.control, .option])

        let legacy = try terminal()
        XCTAssertEqual(legacy.encodeKey(minus), Data([0x1f]))
        XCTAssertEqual(legacy.encodeKey(latin), Data([0x1f]))
        XCTAssertEqual(legacy.encodeKey(bracket), Data([0x1b]))
        XCTAssertEqual(legacy.encodeKey(optionMinus), Data([0x1b, 0x1f]))
        XCTAssertEqual(legacy.encodeKey(optionBracket), Data([0x1b, 0x1b]))

        for flags in [1, 31] {
            let kitty = try terminal("\u{1b}[>\(flags)u")
            XCTAssertEqual(text(kitty.encodeKey(minus)), "\u{1b}[45;5u", "flags \(flags)")
            XCTAssertEqual(text(kitty.encodeKey(bracket)), "\u{1b}[91;5u", "flags \(flags)")
            kitty.write(Data("\u{1b}[<u".utf8))
            XCTAssertEqual(kitty.encodeKey(minus), Data([0x1f]), "the protocol is off again")
        }

        // Esc is its own key, and ⌥[ is the layout's text, not a named key.
        XCTAssertEqual(legacy.encodeKey("esc"), Data([0x1b]))
        XCTAssertEqual(text(try terminal("\u{1b}[>1u").encodeKey("esc")), "\u{1b}[27u")
        let option = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .option, timestamp: 0, windowNumber: 0,
                                                    context: nil, characters: "“", charactersIgnoringModifiers: "[",
                                                    isARepeat: false, keyCode: 33))
        XCTAssertNil(TerminalKeyInput.name(for: option))

        let modifyOtherKeys = try terminal("\u{1b}[>4;2m")
        XCTAssertEqual(text(modifyOtherKeys.encodeKey(minus)), "\u{1b}[27;5;45~")
        XCTAssertEqual(text(modifyOtherKeys.encodeKey(bracket)), "\u{1b}[27;5;91~")
    }

    /// #581: the keys Ghostty has no control byte for, to a program that asked for no keyboard protocol. From `@` on, as in
    /// xterm; the others type themselves, as in xterm and Terminal. None of them may be an escape sequence.
    func testControlWithASymbolSendsNoSequenceUntilTheProgramAsksForAProtocol() throws {
        let legacy = try terminal(), kitty = try terminal("\u{1b}[>1u"), modifyOtherKeys = try terminal("\u{1b}[>4;2m")
        let bytes: [(String, [UInt8])] = [
            ("ctrl+shift+@", [0]), ("ctrl+@", [0]), ("ctrl+shift+-", [0x1f]), ("ctrl+shift+_", [0x1f]),
            ("ctrl+shift+{", [0x1b]), ("ctrl+shift+[", [0x1b]), ("ctrl+shift+|", [0x1c]), ("ctrl+shift+}", [0x1d]),
            ("ctrl+shift+~", [0x1e]), ("ctrl+i", [9]), ("ctrl+m", [13]),
            ("ctrl+.", Array(".".utf8)), ("ctrl+,", Array(",".utf8)), ("ctrl+;", Array(";".utf8)), ("ctrl+=", Array("=".utf8)),
            ("ctrl++", Array("+".utf8)), ("ctrl+'", Array("'".utf8)), ("ctrl+`", Array("`".utf8)),
            ("ctrl+shift+>", Array(">".utf8)), ("ctrl+shift+\"", Array("\"".utf8)), ("ctrl+shift+!", Array("!".utf8)),
            ("ctrl+ñ", Array("ñ".utf8)), ("ctrl+¿", Array("¿".utf8)),
        ]
        for (name, expected) in bytes {
            XCTAssertEqual(legacy.encodeKey(name), Data(expected), name)
            let option = "ctrl+alt+" + name.dropFirst("ctrl+".count)
            XCTAssertEqual(legacy.encodeKey(option), Data([0x1b] + expected), option)
            for name in [name, option] {
                let report = text(kitty.encodeKey(name)) ?? ""
                XCTAssertTrue(report.hasPrefix("\u{1b}[") && report.hasSuffix("u"), "\(name) under the kitty protocol: \(report.debugDescription)")
            }
            XCTAssertTrue(text(modifyOtherKeys.encodeKey(name))?.hasPrefix("\u{1b}[27;") == true, "\(name) with modifyOtherKeys")
        }
        XCTAssertEqual(text(kitty.encodeKey("ctrl+.")), "\u{1b}[46;5u")
        XCTAssertEqual(text(legacy.encodeKey("ctrl+shift+c")), "\u{1b}[99;6u", "not ⌃C: Ghostty and kitty tell them apart")
        XCTAssertEqual(text(legacy.encodeKey(".")), ".")
        XCTAssertEqual(legacy.encodeKey("ctrl+c"), Data([3]))
        XCTAssertEqual(legacy.encodeKey("ctrl+2"), Data([0]))
    }

    /// #581: a chord on an accent is what the layout makes of it, as in Terminal: ⌃´ is ESC on Latin American, where a US
    /// keyboard has `[`. An accent without a control character, or one that is ASCII, keeps its name.
    func testControlOnADeadKeyIsTheLayoutsControlCharacter() throws {
        func name(_ id: String, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = .control) throws -> String? {
            let layout = try keyboardLayout(id)
            return TerminalKeyInput.name(for: try event(keyCode, flags, in: layout), layout: { layout })
        }
        XCTAssertEqual(try name("LatinAmerican", 33), "ctrl+[")
        XCTAssertEqual(try name("LatinAmerican", 33, [.control, .shift]), "ctrl+[")
        XCTAssertEqual(try name("LatinAmerican", 33, [.control, .option]), "ctrl+alt+[")
        XCTAssertEqual(try name("Portuguese", 30), "ctrl+]")
        XCTAssertEqual(try name("German", 24), "ctrl+´", "the layout gives it no control character")
        XCTAssertEqual(try name("Spanish-ISO", 33), "ctrl+`")
        XCTAssertEqual(try name("German", 10), "ctrl+^")
        XCTAssertEqual(try name("LatinAmerican", 41), "ctrl+ñ", "not dead")
    }

    /// #581: these keys are dead only with ⌃ or ⌃⌥ held, so nothing is sent for them, as for any dead key.
    func testAKeyThatIsDeadOnlyUnderControlSendsNothing() throws {
        let layout = try keyboardLayout("Canadian-CSA")
        let keys: [(UInt16, NSEvent.ModifierFlags)] = [(39, .control), (50, .control), (24, [.control, .option]),
                                                       (39, [.control, .option, .shift])]
        for (keyCode, flags) in keys {
            let shift = flags.contains(.shift) ? shiftKey : 0
            XCTAssertFalse(TerminalKeyboardLayout.translate(keyCode, modifiers: shift, in: layout).isDead)
            XCTAssertNil(TerminalKeyInput.name(for: try event(keyCode, flags, in: layout), layout: { layout }), "\(keyCode)")
        }
        XCTAssertEqual(TerminalKeyInput.name(for: try event(24, .control, in: layout), layout: { layout }), "ctrl+=")
    }

    /// #581: a layout without Latin letters gives a ⌃ chord the control code of the letter a US keyboard has there. The
    /// chord is that letter's, as in Terminal, also where the key types a symbol (⌃Q on Greek) or two characters (⌃B on
    /// Arabic PC).
    func testControlOnALayoutWithoutLatinLettersIsTheLetterItsControlCodeNames() throws {
        let control: NSEvent.ModifierFlags = .control
        let chords: [(String, UInt16, String, NSEvent.ModifierFlags, String)] = [
            ("Russian", 8, "с", control, "ctrl+c"), ("Russian", 2, "в", control, "ctrl+d"), ("Russian", 6, "я", control, "ctrl+z"),
            ("Russian", 34, "ш", control, "ctrl+i"), ("Russian", 33, "х", control, "ctrl+["),
            ("Russian", 8, "С", [.control, .shift], "ctrl+shift+c"), ("Russian", 8, "с", [.control, .option], "ctrl+alt+c"),
            ("Greek", 8, "ψ", control, "ctrl+c"), ("Greek", 2, "δ", control, "ctrl+d"), ("Greek", 6, "ζ", control, "ctrl+z"),
            ("Greek", 12, ";", control, "ctrl+q"), ("Ukrainian", 8, "с", control, "ctrl+c"), ("Bulgarian", 8, "ъ", control, "ctrl+c"),
            ("Hebrew", 8, "ב", control, "ctrl+c"), ("Hebrew", 12, "/", control, "ctrl+q"), ("Arabic", 8, "ذ", control, "ctrl+c"),
            ("ArabicPC", 11, "لا", control, "ctrl+b"),
        ]
        let legacy = try terminal(), kitty = try terminal("\u{1b}[>1u"), modifyOtherKeys = try terminal("\u{1b}[>4;2m")
        for (id, keyCode, typed, flags, expected) in chords {
            let layout = try keyboardLayout(id)
            let event = try event(keyCode, flags, in: layout)
            XCTAssertEqual(event.charactersIgnoringModifiers, typed, "\(id) \(keyCode)")
            XCTAssertEqual(TerminalKeyInput.name(for: event, layout: { layout }), expected, "\(id) \(keyCode)")
        }
        // herdr-core: the bytes of the letter in each mode.
        for (id, letter, code) in [("Russian", "c", 8), ("Russian", "d", 2), ("Russian", "z", 6),
                                   ("Greek", "c", 8), ("Greek", "d", 2), ("Greek", "z", 6)] as [(String, Character, UInt16)] {
            let layout = try keyboardLayout(id), scalar = letter.unicodeScalars.first!.value
            let name = try XCTUnwrap(TerminalKeyInput.name(for: try event(code, .control, in: layout), layout: { layout }))
            XCTAssertEqual(legacy.encodeKey(name), Data([UInt8(scalar & 0x1f)]), "\(id) \(letter)")
            XCTAssertEqual(text(kitty.encodeKey(name)), "\u{1b}[\(scalar);5u", "\(id) \(letter)")
            XCTAssertEqual(text(modifyOtherKeys.encodeKey(name)), "\u{1b}[27;5;\(scalar)~", "\(id) \(letter)")
            // Herdr: the same input as from a US keyboard, which its server encodes for the program's mode.
            XCTAssertEqual(SurfaceWriter.paneInput(paneID: "w1:p1", event: .key(name)),
                           SurfaceWriter.paneInput(paneID: "w1:p1", event: .key("ctrl+\(letter)")))
        }
    }

    /// #581: accented letters of a Latin layout have control codes that are no name for them: ⌃Ö on German has the one of
    /// ⌃\, which would send SIGQUIT, and ⌃Ò on Italian Pro the one of Return.
    func testControlOnALetterOfALatinLayoutKeepsItsName() throws {
        for (id, keyCode, expected) in [("German", 41, "ctrl+ö"), ("Italian-Pro", 41, "ctrl+ò"), ("Turkish-Standard", 11, "ctrl+ç"),
                                        ("DVORAK-QWERTYCMD", 13, "ctrl+,")] as [(String, UInt16, String)] {
            let layout = try keyboardLayout(id)
            let event = try event(keyCode, .control, in: layout)
            XCTAssertEqual(event.characters?.unicodeScalars.first.map { $0.value < 0x20 }, true, id)
            XCTAssertEqual(TerminalKeyInput.name(for: event, layout: { layout }), expected, id)
        }
        // Its vowels are dead keys, so no key types a plain "a".
        XCTAssertTrue(TerminalKeyboardLayout.typesLatin(try keyboardLayout("Vietnamese")))
        XCTAssertFalse(TerminalKeyboardLayout.typesLatin(try keyboardLayout("Greek")))
    }

    /// With Shift, a key of those layouts that types an ASCII symbol is the symbol: ⌃] is ^], and nothing sends `CSI u` to
    /// a shell.
    func testControlShiftOnAnASCIISymbolOfALayoutWithoutLatinLettersIsTheSymbol() throws {
        let vt = try terminal()
        for (id, keyCode, name, bytes) in [("Arabic", 31, "ctrl+shift+]", [0x1d]), ("Arabic", 35, "ctrl+shift+[", [0x1b]),
                                           ("Persian", 31, "ctrl+shift+]", [0x1d]), ("ArabicPC", 9, "ctrl+shift+{", [0x1b]),
                                           ("ArabicPC", 6, "ctrl+shift+~", [0x1e]), ("ArabicPC", 37, "ctrl+shift+/", [0x1f]),
                                           ("Lao", 15, "ctrl+shift+_", [0x1f]), ("Lao", 37, "ctrl+shift+?", nil),
                                           ("Thai", 46, "ctrl+shift+?", nil)] as [(String, UInt16, String, [UInt8]?)] {
            let layout = try keyboardLayout(id)
            let named = TerminalKeyInput.name(for: try event(keyCode, [.control, .shift], in: layout), layout: { layout })
            XCTAssertEqual(named, name, id)
            // The same as the symbol has always sent from a US keyboard.
            XCTAssertEqual(vt.encodeKey(try XCTUnwrap(named)), bytes.map { Data($0) } ?? vt.encodeKey("ctrl+shift+?"), "\(id) \(name)")
            XCTAssertNotEqual(vt.encodeKey(name)?.last, UInt8(ascii: "u"), "\(id) \(name)")
        }
    }

    /// Ukrainian gives ⌃⌥ and a key its Latin letter, not a control code.
    func testControlOptionOnUkrainianIsTheLatinLetter() throws {
        let legacy = try terminal()
        for id in ["Ukrainian", "Ukrainian-PC"] {
            let layout = try keyboardLayout(id)
            for (keyCode, letter) in [(8, "c"), (2, "d"), (6, "z")] as [(UInt16, String)] {
                let event = try event(keyCode, [.control, .option], in: layout)
                XCTAssertEqual(event.characters, letter)
                let name = TerminalKeyInput.name(for: event, layout: { layout })
                XCTAssertEqual(name, "ctrl+alt+" + letter, id)
                XCTAssertEqual(legacy.encodeKey(try XCTUnwrap(name)), Data([0x1b, letter.utf8.first! & 0x1f]), id)
                XCTAssertEqual(TerminalKeyInput.name(for: try self.event(keyCode, [.control, .option, .shift], in: layout), layout: { layout }),
                               "ctrl+alt+shift+" + letter, id)
            }
        }
    }

    /// `ctrl+shift+comma` is the key that types a comma without Shift in the layout in use, whatever text macOS gives the
    /// press (#581), and comes before a `ctrl+comma` recorded the old way.
    func testABindingWithShiftNamesTheKeyOfTheLayout() throws {
        func action(_ match: HerdrShortcutMap.Match) -> String? { if case .action(let name) = match { name } else { nil } }
        func map(_ keys: String) -> HerdrShortcutMap { HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\n" + keys)) }
        for id in ["US", "Spanish-ISO", "LatinAmerican", "German", "Italian-Pro"] {
            let layout = try keyboardLayout(id)
            func press(_ symbol: String, _ keys: String) throws -> String? {
                let code = try XCTUnwrap((UInt16(0)...50).first { TerminalKeyboardLayout.translate($0, modifiers: 0, in: layout).text == symbol }, id)
                return action(map(keys).match(try event(code, [.control, .shift], in: layout), prefixPending: false, layout: { layout }))
            }
            let names = [",": "comma", ".": "period", "-": "minus"]
            for (symbol, name) in names {
                XCTAssertEqual(try press(symbol, "zoom = \"ctrl+shift+\(name)\"\nhelp = \"ctrl+\(name)\"\n"), "zoom", "\(id) \(symbol)")
                // No other key of the layout runs it.
                for (other, _) in names where other != symbol {
                    XCTAssertNil(try press(other, "zoom = \"ctrl+shift+\(name)\"\n"), "\(id) \(other) for \(symbol)")
                }
                XCTAssertNil(try press(symbol, "zoom = \"ctrl+shift+slash\"\n"), "\(id) \(symbol) for /")
            }
        }
        let us = try keyboardLayout("US"), tabs = map("switch_tab = \"ctrl+shift+1..9\"\n")
        for (number, code) in zip(1...9, [18, 19, 20, 21, 23, 22, 26, 28, 25] as [UInt16]) {
            XCTAssertEqual(action(tabs.match(try event(code, [.control, .shift], in: us), prefixPending: false, layout: { us })), "switch_tab_\(number)")
        }
    }

    /// wooloo's shortcuts take the same key as the programs: ⌃И on Russian and ⌃Β on Greek are the ⌃B prefix, and the key
    /// after it is the Latin letter too.
    func testShortcutsAreTheirLatinLettersOnALayoutWithoutThem() throws {
        func action(_ match: HerdrShortcutMap.Match) -> String? { if case .action(let name) = match { name } else { nil } }
        func isPrefix(_ match: HerdrShortcutMap.Match) -> Bool { if case .prefix = match { true } else { false } }
        func map(_ keys: String) -> HerdrShortcutMap { HerdrShortcutMap(document: HerdrConfigDocument(text: "[keys]\n" + keys)) }
        let bindings = map("prefix = \"ctrl+b\"\nzoom = \"ctrl+g\"\nsettings = \"prefix+shift+v\"\n")
        for id in ["Russian", "Greek", "Ukrainian", "Hebrew", "Arabic", "ArabicPC", "Arabic-AZERTY", "US"] {
            let layout = try keyboardLayout(id)
            func match(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, in map: HerdrShortcutMap, pending: Bool = false) throws -> HerdrShortcutMap.Match {
                map.match(try event(keyCode, flags, in: layout), prefixPending: pending, layout: { layout })
            }
            XCTAssertTrue(isPrefix(try match(11, .control, in: bindings)), id)
            XCTAssertTrue(isPrefix(try match(11, [.control, .command], in: map(""))), "\(id): wooloo's own ⌃⌘B")
            XCTAssertEqual(action(try match(5, .control, in: bindings)), "zoom", id)
            XCTAssertEqual(action(try match(11, [], in: map("zoom = \"prefix+b\"\n"), pending: true)), "zoom", id)
            XCTAssertEqual(action(try match(9, [], in: bindings, pending: true)), "split_vertical", "\(id): prefix+v, a default")
            if id == "Russian" || id == "Greek" {
                XCTAssertEqual(action(try match(9, .shift, in: bindings, pending: true)), "settings", id)
            }
            guard case .pass = try match(9, [], in: bindings) else { return XCTFail("\(id): V on its own is typed") }
            guard case .pass = try match(8, .control, in: bindings) else { return XCTFail("\(id): ⌃C is not bound") }
        }
        // What was recorded as the letter typed still answers, and comes first after the prefix.
        let russian = try keyboardLayout("Russian")
        let old = map("prefix = \"ctrl+и\"\nzoom = \"ctrl+п\"\nhelp = \"prefix+м\"\n")
        XCTAssertTrue(isPrefix(old.match(try event(11, .control, in: russian), prefixPending: false, layout: { russian })))
        XCTAssertEqual(action(old.match(try event(5, .control, in: russian), prefixPending: false, layout: { russian })), "zoom")
        XCTAssertEqual(action(old.match(try event(9, [], in: russian), prefixPending: true, layout: { russian })), "help")
        var recording = HerdrShortcutRecording(action: "zoom", prefix: "ctrl+b")
        XCTAssertEqual(recording.take(try event(5, .control, in: russian)), .recorded("ctrl+g"))
        XCTAssertEqual(recording.take(try event(11, .control, in: russian)), .prefixed)
    }

    /// An input method can type another script over a Latin layout: the letter decides.
    func testControlOnALetterOfAnotherScriptDoesNotNeedItsLayout() throws {
        let russian = try event(8, .control, in: try keyboardLayout("Russian")), us = try keyboardLayout("US")
        XCTAssertEqual(TerminalKeyInput.name(for: russian, layout: { us }), "ctrl+c")
        XCTAssertEqual(TerminalKeyInput.name(for: russian, layout: { nil }), "ctrl+c")
    }

    /// The known limit of #581: libghostty keeps no modifyOtherKeys 1, where xterm sends `CSI 27;5;46~`.
    func testControlWithASymbolAtModifyOtherKeysOneIsTheSymbol() throws {
        XCTAssertEqual(try terminal("\u{1b}[>4;1m").encodeKey("ctrl+."), Data(".".utf8))
        XCTAssertEqual(text(try terminal("\u{1b}[>4;2m").encodeKey("ctrl+.")), "\u{1b}[27;5;46~")
    }

    /// The event AppKit makes of a key: its texts are what `layout` translates, but for ⌃@ and ⌃^, which AppKit makes the
    /// control characters they are where the layout only has the digit (measured with ABC, macOS 26).
    private func event(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, in layout: Data) throws -> NSEvent {
        let shift = flags.contains(.shift) ? shiftKey : 0
        let held = shift | (flags.contains(.control) ? controlKey : 0) | (flags.contains(.option) ? optionKey : 0)
            | (flags.contains(.command) ? cmdKey : 0)
        let ignoring = TerminalKeyboardLayout.translate(keyCode, modifiers: shift, in: layout, deadKeys: false).text
        var characters = TerminalKeyboardLayout.translate(keyCode, modifiers: held, in: layout).text
        if flags.contains([.control, .shift]), let control = ["@": "\0", "^": "\u{1e}"][ignoring] { characters = control }
        return try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: keyCode))
    }

    /// AppKit's own event of each ⌃ chord of the layout in use has the texts `event(_:_:in:)` gives it. Nothing is posted.
    func testTheEventsOfTheseTestsAreAppKits() throws {
        let layout = try XCTUnwrap(TerminalKeyboardLayout.current())
        let measured = [try keyboardLayout("US"), try keyboardLayout("ABC")]
        try XCTSkipUnless(measured.contains(layout), "measured with US and ABC")
        for keyCode in (UInt16(0)...50) where ![36, 48, 49].contains(keyCode) {
            for (flags, cgFlags) in [(.control, .maskControl), ([.control, .shift], [.maskControl, .maskShift])]
                as [(NSEvent.ModifierFlags, CGEventFlags)] {
                let raw = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true))
                raw.flags = cgFlags
                let real = try XCTUnwrap(NSEvent(cgEvent: raw)), ours = try event(keyCode, flags, in: layout)
                XCTAssertEqual(real.characters, ours.characters, "\(keyCode)")
                XCTAssertEqual(real.charactersIgnoringModifiers, ours.charactersIgnoringModifiers, "\(keyCode)")
            }
        }
    }

    /// #581: ⌃⇧2 is ⌃@, whose text AppKit makes NUL.
    func testControlShiftTwoIsNUL() throws {
        let layout = try keyboardLayout("US"), event = try event(19, [.control, .shift], in: layout)
        XCTAssertEqual(event.characters, "\0")
        let name = try XCTUnwrap(TerminalKeyInput.name(for: event, layout: { layout }))
        XCTAssertEqual(name, "ctrl+shift+@")
        XCTAssertEqual(try terminal().encodeKey(name), Data([0]))
    }

    /// `pane.send_input` carries no text, so ⌃- goes as the chord it stands for (#581).
    func testTheJSONFallbackNamesTheChordsHerdrHasNoControlByteFor() {
        XCTAssertEqual(["ctrl+-", "ctrl+shift+-", "ctrl+alt+-", "ctrl+alt+shift+-"].map(HerdrSocket.jsonKey),
                       ["ctrl+_", "ctrl+_", "ctrl+alt+_", "ctrl+alt+_"])
        XCTAssertEqual(["ctrl+shift+@", "ctrl+alt+shift+@"].map(HerdrSocket.jsonKey), ["ctrl+@", "ctrl+alt+@"])
        XCTAssertEqual(["ctrl+c", "-", "alt+-", "up", "ctrl+["].map(HerdrSocket.jsonKey), ["ctrl+c", "-", "alt+-", "up", "ctrl+["])
    }

    /// #574 on a Herdr connection, where the server encodes the key: ⌃- and ⌃⌥- carry "_" as their generated text, which
    /// has its encoder send ^_ to a program with no keyboard protocol. Everything else carries none. Herdr 0.9.5, given
    /// these, wrote 1f, 1b 1f and (for ⌃@) 00 to a raw-mode program, and `CSI u` to one that asked for the kitty protocol.
    func testHerdrIsGivenTheTextOfControlMinus() {
        func wire(_ key: UInt8, modifiers: UInt8, text: [UInt8]) -> Data {
            // ClientShellPaneInput of one key: pane, count, Key, Char, the character, modifiers, Press, repeat,
            // no shifted codepoint, the generated text, tracks release, no physical key, no Windows record.
            Data([13, 5] + Array("w1:p1".utf8) + [1, 0, 15, key, modifiers, 0, 1, 0] + text + [1, 0, 0])
        }
        func sent(_ name: String) -> Data? { SurfaceWriter.paneInput(paneID: "w1:p1", event: .key(name)) }
        let underscore: [UInt8] = [1, 1, UInt8(ascii: "_")], none: [UInt8] = [0]
        XCTAssertEqual(sent("ctrl+-"), wire(UInt8(ascii: "-"), modifiers: 2, text: underscore))
        XCTAssertEqual(sent("ctrl+alt+-"), wire(UInt8(ascii: "-"), modifiers: 6, text: underscore))
        XCTAssertEqual(sent("ctrl+shift+-"), wire(UInt8(ascii: "-"), modifiers: 3, text: underscore), "Shift leaves -")
        XCTAssertEqual(sent("ctrl+shift+@"), wire(UInt8(ascii: "@"), modifiers: 2, text: none), "⌃@ without its Shift")
        XCTAssertEqual(sent("ctrl+alt+shift+@"), wire(UInt8(ascii: "@"), modifiers: 6, text: none))
        XCTAssertEqual(sent("shift+@"), wire(UInt8(ascii: "@"), modifiers: 1, text: none))
        XCTAssertEqual(sent("ctrl+."), wire(UInt8(ascii: "."), modifiers: 2, text: none))
        XCTAssertEqual(sent("alt+-"), wire(UInt8(ascii: "-"), modifiers: 4, text: none))
        XCTAssertEqual(sent("ctrl+_"), wire(UInt8(ascii: "_"), modifiers: 2, text: none))
        XCTAssertEqual(sent("ctrl+["), wire(UInt8(ascii: "["), modifiers: 2, text: none))
        XCTAssertEqual(sent("ctrl+/"), wire(UInt8(ascii: "/"), modifiers: 2, text: none))
    }

    /// As in Ghostty: ⌘C reaches a program only under the kitty keyboard protocol.
    func testCommandCEncodesOnlyUnderTheKittyKeyboardProtocol() throws {
        let emulator = try terminal()
        XCTAssertEqual(emulator.encodeKey("cmd+c"), Data())
        emulator.write(Data("\u{1b}[>1u".utf8))
        XCTAssertEqual(text(emulator.encodeKey("cmd+c")), "\u{1b}[99;9u")
    }

    func testProgramsCopyToTheStandardClipboard() throws {
        let emulator = try terminal()
        var copied: [String] = []
        let osc52 = { (target: String, text: String) in
            "\u{1b}]52;\(target);\(Data(text.utf8).base64EncodedString())\u{07}"
        }
        emulator.write(Data(osc52("c", "no handler").utf8))
        emulator.onClipboard = { copied.append($0) }
        emulator.write(Data(osc52("c", "señal ✓").utf8))
        emulator.write(Data(osc52("p", "primary").utf8))
        emulator.write(Data("\u{1b}]52;c;?\u{07}".utf8))
        emulator.write(Data(osc52("c", "").utf8))
        XCTAssertEqual(copied, ["señal ✓"], "Only text for the standard clipboard; reads, clears and empty writes are not copies")
    }

    func testClipboardWritesPreferUTF8Text() {
        let latin1 = "café".data(using: .isoLatin1)
        let utf8 = Data("café".utf8)
        XCTAssertEqual(VTTerminal.plainText(in: [("text/plain;charset=iso-8859-1", latin1),
                                                 ("text/plain; charset=UTF-8", utf8)]), "café",
                       "UTF-8 wins over an encoding listed first")
        XCTAssertEqual(VTTerminal.plainText(in: [("text/html", Data("<b>x</b>".utf8)), ("text/plain", utf8)]), "café")
        XCTAssertEqual(VTTerminal.plainText(in: [("text/plain;charset=us-ascii", Data("ok".utf8))]), "ok",
                       "Another charset still counts when it decodes as UTF-8")
        XCTAssertNil(VTTerminal.plainText(in: [("text/plain;charset=iso-8859-1", latin1)]))
        XCTAssertNil(VTTerminal.plainText(in: [("text/plain", Data())]), "An empty write leaves the clipboard alone")
        XCTAssertNil(VTTerminal.plainText(in: [("text/plain", nil)]), "Over the limit")
        XCTAssertNil(VTTerminal.plainText(in: [("image/png", Data([1, 2]))]))
    }

    func testReportsFollowTheProgramsMouseMode() throws {
        let plain = try terminal()
        XCTAssertFalse(plain.reportsMouse)
        XCTAssertNil(CoreTerminalPresentation.mouseInput(mouse(.down(0)), to: plain).bytes,
                     "Without mouse reports a click stays in the window, for selecting text")

        let x10 = try terminal("\u{1b}[?1000h")
        XCTAssertTrue(x10.reportsMouse)
        XCTAssertEqual(CoreTerminalPresentation.mouseInput(mouse(.down(0), column: 2, row: 1), to: x10).bytes,
                       Data([0x1b, 0x5b, 0x4d, 32, 32 + 3, 32 + 2]), "Normal tracking, X10 format, 1-based cells")

        let sgr = try terminal("\u{1b}[?1002h\u{1b}[?1006h")
        XCTAssertEqual(text(CoreTerminalPresentation.mouseInput(mouse(.down(0)), to: sgr).bytes), "\u{1b}[<0;5;3M")
        XCTAssertEqual(text(CoreTerminalPresentation.mouseInput(mouse(.up(0)), to: sgr).bytes), "\u{1b}[<0;5;3m")
        XCTAssertEqual(text(CoreTerminalPresentation.mouseInput(mouse(.down(1)), to: sgr).bytes), "\u{1b}[<2;5;3M",
                       "wooloo's button 1 is the right button")
        XCTAssertEqual(text(CoreTerminalPresentation.mouseInput(mouse(.drag(0), column: 6), to: sgr).bytes),
                       "\u{1b}[<32;7;3M", "A drag is motion with the button held")
        XCTAssertEqual(text(CoreTerminalPresentation.mouseInput(mouse(.down(0), modifiers: 2), to: sgr).bytes),
                       "\u{1b}[<16;5;3M", "Control")
        let wheel = CoreTerminalPresentation.mouseInput(mouse(.scrollUp, lines: 3), to: sgr)
        XCTAssertEqual(text(wheel.bytes), String(repeating: "\u{1b}[<64;5;3M", count: 3))
        XCTAssertFalse(wheel.scrolled, "A program that takes the mouse gets the wheel too")
    }

    /// 2,500 lines of 200 columns of styled text: what the replay of 2,000 lines can carry.
    private func styledLines(_ count: Int, columns: Int = 200) -> Data {
        let lines = (1...count).map { index -> String in
            let label = String(format: "row %05d ", index)
            let body = String(repeating: "x", count: columns - label.count)
            return "\u{1b}[\(31 + index % 6);1m\(label)\u{1b}[0;48;5;\(17 + index % 200)m\(body)\u{1b}[0m"
        }
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    func testAnAttachmentEmulatorKeepsTheReplayedHistory() throws {
        let vt = try VTTerminal(cols: 200, rows: 24)
        vt.write(styledLines(2500))
        // libghostty's own default (10,000 bytes) kept about 250 lines at this width.
        XCTAssertEqual(vt.scrollPosition.total, 2500, "Every line stays: 2,500 × 200 columns is well under 10 MB")
        XCTAssertGreaterThanOrEqual(vt.scrollPosition.total - 24, 2000)
        let state = vt.scrollbackState
        XCTAssertEqual(state.minRow, 0, "Nothing was pruned")
        XCTAssertEqual(vt.text(fromRow: 0, column: 0, toRow: 0, column: 9, generation: state.generation), "row 00001")
    }

    func testTheCapIsTenMegabytesOfHistoryNotMoreRows() throws {
        let vt = try VTTerminal(cols: 200, rows: 24)
        var rest = styledLines(30000)
        while !rest.isEmpty {
            let chunk = rest.prefix(16 * 1024)
            rest = rest.dropFirst(chunk.count)
            vt.write(Data(chunk))
        }
        let total = vt.scrollPosition.total
        XCTAssertLessThan(total, 30000, "The cap prunes the oldest lines")
        XCTAssertGreaterThan(total, 5000, "10 MB holds thousands of 200-column lines")
        XCTAssertGreaterThan(vt.scrollbackState.minRow, 0)
    }

    /// #484: a search reads the history in steps of a bounded number of rows, newest first, and each frame of output is
    /// searched at once whatever the history holds: it is never put off, and never searches the history again.
    func testASearchReadsTheHistoryInBoundedStepsAndFollowsEveryFrame() throws {
        let vt = try VTTerminal(cols: 100, rows: 24)
        vt.write(Data((1...1000).map { "needle \($0)" }.joined(separator: "\r\n").utf8))
        vt.searchStepCells = 10_000
        XCTAssertTrue(vt.beginFind("needle"))
        var totals: [Int] = []
        while !vt.continueFind() { totals.append(try XCTUnwrap(vt.searchStatus()?.total)) }
        XCTAssertEqual(totals, (1...9).map { 24 + $0 * 100 }, "The screen, and 100 rows of history a step")
        XCTAssertEqual(vt.searchStatus(), TerminalSearchStatus(total: 1000, selected: nil, complete: true))
        for frame in 1...50 {
            vt.write(Data("\r\nneedle again".utf8))
            _ = vt.followMatch()
            XCTAssertFalse(vt.followPending)
            XCTAssertEqual(vt.searchStatus()?.total, 1000 + frame)
        }
        // A burst of more rows than a step takes several, and the matches on screen are right meanwhile.
        vt.write(Data((1...250).map { "\r\nneedle \($0)" }.joined().utf8))
        _ = vt.followMatch()
        XCTAssertTrue(vt.followPending)
        XCTAssertEqual(vt.viewportMatches().count, 24)
        while vt.followPending { _ = vt.followMatch() }
        XCTAssertEqual(vt.searchStatus()?.total, 1300)
    }

    /// Our search against libghostty's own, over output that wraps, clears and changes screen. It misses a match in the
    /// first cell of the terminal, joins the text on both sides of blank cells in a line that wraps, and adds matches of
    /// spaces alone, so those cases are in the tests below.
    func testTheSearchFindsWhatLibghosttysSearchFinds() throws {
        var random = SplitMix64(seed: 484)
        let pieces = ["e", "E", "ee", "needle", "Needle ", "ne", "edle", "日本", "語", "é", "e\u{301}", "👩‍👩‍👧", "ñ", "a", "-", "\u{1b}[31m", "\r\n"]
        let needles = ["e", "ee", "needle", "日", "本語", "é", "ñ", "zzz", "edlene", "eeee"]
        var compared = 0
        for _ in 0..<150 {
            let vt = try VTTerminal(cols: [2, 5, 10, 40][random.next(4)], rows: [1, 2, 5, 10][random.next(4)],
                                    scrollbackBytes: [0, 20_000, 1 << 20][random.next(3)])
            vt.searchStepCells = [1, 30, 200, 60_000][random.next(4)]
            var needle = needles[random.next(needles.count)]
            XCTAssertTrue(vt.beginFind(needle))
            for _ in 0..<30 {
                switch random.next(12) {
                case 0: vt.write(Data("\u{1b}[3J".utf8))
                case 1: vt.write(Data(["\u{1b}[?1049h", "\u{1b}[?1049l", "\u{1b}[2J\u{1b}[H", "\u{1b}c"][random.next(4)].utf8))
                case 2: vt.scroll(by: random.next(30) - 15)
                case 3:
                    needle = needles[random.next(needles.count)]
                    XCTAssertTrue(vt.beginFind(needle))
                case 4: _ = vt.selectMatch(older: random.next(2) == 0)
                default: vt.write(Data(((0..<random.next(120)).map { _ in pieces[random.next(pieces.count)] }.joined() + "\r\n").utf8))
                }
                guard random.next(3) > 0 else { continue }
                while !vt.continueFind() {}
                let state = vt.scrollbackState
                let offset = state.topRow - state.minRow
                let ours = vt.viewportMatches().map { [$0.start.row, $0.start.column, $0.end.row, $0.end.column] }
                var theirs = vt.libraryMatches(needle)
                if offset == 0, ours.first?.prefix(2) == [0, 0], theirs.first.map({ $0.start != (0, 0) }) ?? true {
                    theirs.insert(((0, 0), (ours[0][3], ours[0][2])), at: 0)
                }
                var shown: [[Int]] = []
                for match in theirs where match.end.row >= offset && match.start.row < offset + state.viewportRows {
                    let start = match.start.row < offset ? [0, 0] : [match.start.row - offset, match.start.column]
                    let end = match.end.row >= offset + state.viewportRows ? [state.viewportRows - 1, state.cols - 1]
                        : [match.end.row - offset, match.end.column]
                    shown.append(start + end)
                }
                XCTAssertEqual(vt.searchStatus()?.total, theirs.count, needle)
                XCTAssertEqual(ours, shown, needle)
                compared += 1
            }
        }
        XCTAssertGreaterThan(compared, 2000)
    }

    /// The same against a plain search of each row's text, with what moves rows (regions, inserted and deleted lines, both
    /// scrolls, `CSI 22 J`, resizes), what inserts, deletes and erases cells, and queries with spaces. Narrow characters only: `text` gives a wide one that did not
    /// fit at the end of its row to both rows.
    func testTheSearchFindsWhatAPlainSearchFinds() throws {
        var random = SplitMix64(seed: 585)
        let pieces = ["e", "E", "ee", "needle", "Needle ", "ne", "edle", "é", "e\u{301}", "ñ", "a", "-", "\u{1b}[31m", "\r\n", " ", "   ", "a b"]
        let needles = ["e", "ee", "needle", "é", "eeee", "e ", " e", "  ", "a b"]
        var compared = 0, moved = 0
        for _ in 0..<120 {
            let vt = try VTTerminal(cols: [2, 5, 10, 40][random.next(4)], rows: [1, 2, 5, 10][random.next(4)],
                                    scrollbackBytes: [0, 1 << 20][random.next(2)])
            vt.searchStepCells = [1, 30, 200, 60_000][random.next(4)]
            var needle = needles[random.next(needles.count)]
            XCTAssertTrue(vt.beginFind(needle))
            for _ in 0..<25 {
                let row = 1 + random.next(vt.rows), count = 1 + random.next(3)
                let moves = ["\u{1b}[\(row);\(min(vt.rows, row + count))r", "\u{1b}[r", "\u{1b}[\(row);1H\u{1b}[\(count)L",
                             "\u{1b}[\(row);1H\u{1b}[\(count)M", "\u{1b}[\(count)S", "\u{1b}[\(count)T", "\u{1b}[H\u{1b}M", "\u{1b}[22J",
                             "\u{1b}[\(row);1H\u{1b}[\(count)@", "\u{1b}[\(row);1H\u{1b}[\(count)P", "\u{1b}[\(row);1H\u{1b}[\(count)X",
                             "\u{1b}[\(row);99H\u{1b}[1K"]
                switch random.next(16) {
                case 0: vt.write(Data(["\u{1b}[?1049h", "\u{1b}[?1049l", "\u{1b}[2J\u{1b}[H", "\u{1b}[3J"][random.next(4)].utf8))
                case 1: vt.scroll(by: random.next(30) - 15)
                case 2:
                    needle = needles[random.next(needles.count)]
                    XCTAssertTrue(vt.beginFind(needle))
                case 3: _ = vt.selectMatch(older: random.next(2) == 0)
                case 4: try vt.resize(cols: [2, 5, 10, 40][random.next(4)], rows: [1, 2, 5, 10][random.next(4)], cellWidth: 8, cellHeight: 16)
                case 5...8:
                    vt.write(Data(moves[random.next(moves.count)].utf8))
                    moved += 1
                default: vt.write(Data(((0..<random.next(80)).map { _ in pieces[random.next(pieces.count)] }.joined() + "\r\n").utf8))
                }
                guard random.next(3) > 0 else { continue }
                while !vt.continueFind() {}
                let state = vt.scrollbackState, last = state.viewportRows - 1
                let plain = plainMatches(of: needle, in: vt)
                XCTAssertEqual(vt.searchStatus()?.total, plain.count, needle)
                XCTAssertEqual(vt.viewportMatches().map { [$0.start.row, $0.end.row] },
                               plain.map { [$0.first - state.topRow, $0.last - state.topRow] }.filter { $0[1] >= 0 && $0[0] <= last }
                                   .map { [max($0[0], 0), min($0[1], last)] }, needle)
                compared += 1
            }
        }
        XCTAssertGreaterThan(compared, 1500)
        XCTAssertGreaterThan(moved, 500)
    }

    /// The first and the last row of each match, from the text of one row at a time.
    private func plainMatches(of needle: String, in vt: VTTerminal) -> [(first: Int, last: Int)] {
        let state = vt.scrollbackState, end = state.minRow + state.totalRows, wanted = Array(needle.lowercased().utf8)
        var found: [(first: Int, last: Int)] = [], line: [UInt8] = [], rows: [Int] = []
        for row in state.minRow..<end {
            let text = vt.text(fromRow: row, column: 0, toRow: row + 1, column: 0, generation: state.generation) ?? ""
            let cells = text.filter { $0 != "\n" }
            let bytes = (cells + String(repeating: " ", count: max(0, vt.cols - cells.count))).utf8.map { $0 &- 0x41 < 26 ? $0 | 0x20 : $0 }
            line += bytes
            rows += repeatElement(row, count: bytes.count)
            guard text.hasSuffix("\n") || row == end - 1 else { continue }
            while line.last == 0x20 { line.removeLast() }
            for start in line.indices.dropLast(wanted.count - 1) where line[start..<start + wanted.count].elementsEqual(wanted) {
                found.append((rows[start], rows[start + wanted.count - 1]))
            }
            line = []
            rows = []
        }
        return found
    }

    /// The rows that leave a full history take their matches with them, both those found when the search began and those
    /// that arrived since. The lines do not start with a match, because of libghostty's first cell.
    func testMatchesLeaveWithTheRowsThatArePruned() throws {
        var random = SplitMix64(seed: 586), pruned = 0
        let vt = try VTTerminal(cols: 80, rows: 10, scrollbackBytes: 20_000)
        func write(_ lines: Int) {
            vt.write(Data((0..<lines).map { _ in "-" + String(repeating: "needle ", count: random.next(6)) + "\r\n" }.joined().utf8))
        }
        write(800)
        XCTAssertEqual(vt.scrollbackState.minRow, 0)
        XCTAssertTrue(vt.beginFind("e"))
        while !vt.continueFind() {}
        for _ in 0..<60 {
            write(60)
            while !vt.continueFind() {}
            XCTAssertEqual(vt.searchStatus()?.total, vt.libraryMatches("e").count)
            if vt.scrollbackState.minRow > 0 { pruned += 1 }
        }
        XCTAssertGreaterThan(pruned, 30)
        XCTAssertGreaterThan(vt.scrollbackState.minRow, 1600, "Rows that arrived with the search open were pruned too")
    }

    /// Spaces at the end of a line are not there, whichever rows a step reads: also when only the rows after them tell.
    func testASearchThatEndsInASpaceDoesNotDependOnItsSteps() throws {
        for (rest, total) in [("", 0), ("x", 1)] {
            for cells in [1, 5, 60_000] {
                let vt = try VTTerminal(cols: 5, rows: 2, scrollbackBytes: 1 << 20)
                vt.write(Data(("first\r\ne" + String(repeating: " ", count: 14) + rest).utf8))
                vt.searchStepCells = cells
                XCTAssertTrue(vt.beginFind("e "))
                while !vt.continueFind() {}
                XCTAssertEqual(vt.searchStatus()?.total, total, "\(cells) cells a step, on screen")
                vt.write(Data(("\r\n" + (1...20).map(String.init).joined(separator: "\r\n")).utf8))
                while !vt.continueFind() {}
                XCTAssertEqual(vt.searchStatus()?.total, total, "\(cells) cells a step, in the history")
                vt.endSearch()
                XCTAssertTrue(vt.beginFind("e "))
                while !vt.continueFind() {}
                XCTAssertEqual(vt.searchStatus()?.total, total, "\(cells) cells a step, from the history")
            }
        }
    }

    /// The match can end in the blanks of the last row before the screen, which are there once text comes after them.
    func testASearchThatEndsInASpaceSeesTheTextThatComesLater() throws {
        for (later, total) in [("zz", 1), ("", 0)] {
            let vt = try VTTerminal(cols: 5, rows: 2, scrollbackBytes: 1 << 20)
            vt.write(Data(("aaaae x" + String(repeating: " ", count: 13)).utf8))
            XCTAssertTrue(vt.beginFind("e x "))
            while !vt.continueFind() {}
            XCTAssertEqual(vt.searchStatus()?.total, 0)
            vt.write(Data((later + "\r\nend").utf8))
            while !vt.continueFind() {}
            XCTAssertEqual(vt.searchStatus()?.total, total, later)
        }
    }

    /// `CSI 1 K` at the end of a row leaves it blank but still wrapped: its cells are spaces before the text of the next.
    func testTheBlankCellsOfAWrappedRowAreSpaces() throws {
        let vt = try VTTerminal(cols: 10, rows: 5)
        vt.write(Data(("-" + String(repeating: "ae", count: 9) + "\u{1b}[1;10H\u{1b}[1K").utf8))
        for (needle, total) in [("e", 5), (" e", 1), (String(repeating: " ", count: 10) + "ea", 1), (String(repeating: " ", count: 11) + "e", 0)] {
            XCTAssertTrue(vt.beginFind(needle))
            while !vt.continueFind() {}
            XCTAssertEqual(vt.searchStatus()?.total, total, needle)
        }
    }

    /// `CSI 22 J` moves the screen's text above it, also on the alternate screen, which has no history: libghostty keeps
    /// the rows out of sight, and neither the search nor a copy may read them.
    func testTextClearedFromTheAlternateScreenIsGone() throws {
        let vt = try terminal("\u{1b}[?1049hneedle one\r\nneedle two\r\nother")
        XCTAssertNotNil(vt.find("needle"))
        XCTAssertEqual(vt.searchStatus()?.total, 2)
        vt.write(Data("\u{1b}[22J\u{1b}[Hplain text".utf8))
        _ = vt.followMatch()
        XCTAssertEqual(vt.searchStatus(), TerminalSearchStatus(total: 0, selected: nil, complete: true))
        XCTAssertTrue(vt.viewportMatches().isEmpty)
        XCTAssertEqual(vt.libraryMatches("needle").count, 0)
        var state = vt.scrollbackState
        XCTAssertEqual(vt.text(fromRow: state.topRow, column: 0, toRow: state.topRow, column: 10, generation: state.generation), "plain text")
        vt.write(Data("\r\nneedle new\r\nneedle last".utf8))
        XCTAssertEqual(vt.find("needle")?.index, 1)
        XCTAssertEqual(vt.selectedMatchInViewport()?.start.row, 2)
        XCTAssertEqual(vt.find("needle")?.index, 2)
        XCTAssertEqual(vt.selectedMatchInViewport()?.start.row, 1)
        state = vt.scrollbackState
        XCTAssertEqual(vt.text(fromRow: state.topRow + 1, column: 0, toRow: state.topRow + 2, column: 11, generation: state.generation),
                       "needle new\nneedle last")
    }

    /// The selection goes up with its text when the alternate screen or a region scrolls. Inserted and deleted lines leave
    /// it on its row, whatever text is there then, as in libghostty.
    func testTheSelectedMatchFollowsTextThatScrollsUp() throws {
        for (bytes, row, index) in [("\u{1b}[5;1H\r\nneedle F", 1, 4), ("\u{1b}[2;4r\u{1b}[4;1H\nneedle X", 1, 4),
                                    ("\u{1b}[H\u{1b}[L", 2, 3), ("\u{1b}[H\u{1b}[M", 2, 2)] {
            let vt = try VTTerminal(cols: 40, rows: 5)
            vt.write(Data(("\u{1b}[?1049h" + ["A", "B", "C", "D", "E"].map { "needle " + $0 }.joined(separator: "\r\n")).utf8))
            for _ in 0..<3 { _ = vt.find("needle") }
            XCTAssertEqual(vt.selectedMatchInViewport()?.start.row, 2, "needle C")
            vt.write(Data(bytes.utf8))
            _ = vt.followMatch()
            XCTAssertEqual(vt.selectedMatchInViewport()?.start.row, row, bytes.debugDescription)
            XCTAssertEqual(vt.searchStatus()?.selected, index, bytes.debugDescription)
        }
    }

    /// The selected match is the same text as output arrives, also behind a full-screen program, and when it leaves the
    /// history the oldest match takes its place.
    func testTheSelectedMatchStaysOnItsText() throws {
        let vt = try VTTerminal(cols: 40, rows: 5, scrollbackBytes: 20_000)
        vt.write(Data((1...50).map { "needle \($0)" }.joined(separator: "\r\n").utf8))
        XCTAssertEqual(vt.find("needle")?.index, 1)
        XCTAssertEqual(vt.find("needle")?.index, 2, "needle 49")
        vt.write(Data("\r\nneedle 51\r\nneedle 52".utf8))
        _ = vt.followMatch()
        XCTAssertEqual(vt.searchStatus(), TerminalSearchStatus(total: 52, selected: 4, complete: true))
        XCTAssertEqual(vt.selectedMatchInViewport()?.start.row, 1)
        vt.write(Data("\u{1b}[?1049h\u{1b}[Hneedle in vim".utf8))
        _ = vt.followMatch()
        XCTAssertEqual(vt.searchStatus(), TerminalSearchStatus(total: 1, selected: nil, complete: true))
        XCTAssertEqual(vt.selectMatch(older: true)?.index, 1, "The program's own match")
        vt.write(Data("\u{1b}[?1049l".utf8))
        while !vt.continueFind() {}
        XCTAssertEqual(vt.searchStatus(), TerminalSearchStatus(total: 52, selected: 4, complete: true))
        // The selected line is written over and leaves the screen in one write: the newest match takes its place.
        vt.write(Data(("\u{1b}[2;1H\u{1b}[Kgone\u{1b}[5;1H" + String(repeating: "\r\nneedle", count: 8)).utf8))
        _ = vt.followMatch()
        XCTAssertEqual(vt.searchStatus(), TerminalSearchStatus(total: 59, selected: 1, complete: true))
        while vt.scrollbackState.minRow <= 60 {
            vt.write(Data("\r\nneedle more".utf8))
            _ = vt.followMatch()
        }
        let status = try XCTUnwrap(vt.searchStatus())
        XCTAssertEqual(status.selected, status.total)
    }

    func testAnEmulatorWithoutHistoryKeepsAlmostNone() throws {
        let vt = try VTTerminal(cols: 200, rows: 24, scrollbackBytes: 0)
        vt.write(styledLines(2500))
        XCTAssertLessThan(vt.scrollPosition.total, 400, "One page of history at most, not 2,500 lines")
    }

    func testTheWheelMovesTheScrollbackAndTypingReturns() throws {
        let terminal = try terminal((1...100).map { "line \($0)" }.joined(separator: "\r\n"))
        XCTAssertTrue(terminal.isAtBottom)
        let bottom = terminal.scrollPosition
        XCTAssertEqual(bottom.total, 100)
        _ = terminal.frame()
        let input = CoreTerminalPresentation.mouseInput(mouse(.scrollUp, lines: 5), to: terminal)
        XCTAssertNil(input.bytes)
        XCTAssertTrue(input.scrolled)
        XCTAssertFalse(terminal.isAtBottom)
        XCTAssertEqual(terminal.scrollPosition.offset, bottom.offset - 5)
        let frame = try XCTUnwrap(terminal.frame())
        XCTAssertEqual(frame.rows[0]?.map(\.text).joined().trimmingCharacters(in: .whitespaces), "line 72",
                       "The viewport shows older lines")
        _ = CoreTerminalPresentation.mouseInput(mouse(.scrollDown, lines: 2), to: terminal)
        XCTAssertEqual(terminal.scrollPosition.offset, bottom.offset - 3)
        terminal.scrollToBottom()
        XCTAssertTrue(terminal.isAtBottom)
        XCTAssertFalse(CoreTerminalPresentation.mouseInput(mouse(.scrollLeft), to: terminal).scrolled)
    }

    /// A program on the main screen that takes the mouse, such as `fzf --height`, while older
    /// lines show: its reports would name the wrong rows, so the wheel moves the scrollback and
    /// a click returns to the live screen first.
    func testTheMouseWhileScrolledBackReturnsToTheLiveScreen() throws {
        let terminal = try terminal((1...100).map { "line \($0)" }.joined(separator: "\r\n") + "\u{1b}[?1000h\u{1b}[?1006h")
        XCTAssertTrue(terminal.reportsMouse)
        terminal.scroll(by: -10)
        XCTAssertFalse(terminal.isAtBottom)
        let wheel = CoreTerminalPresentation.mouseInput(mouse(.scrollDown, lines: 4), to: terminal)
        XCTAssertNil(wheel.bytes)
        XCTAssertTrue(wheel.scrolled, "The wheel moves the scrollback")
        XCTAssertFalse(terminal.isAtBottom)
        let click = CoreTerminalPresentation.mouseInput(mouse(.down(0)), to: terminal)
        XCTAssertNil(click.bytes, "The click that returns is not reported")
        XCTAssertTrue(click.scrolled)
        XCTAssertTrue(terminal.isAtBottom)
        XCTAssertEqual(text(CoreTerminalPresentation.mouseInput(mouse(.down(0)), to: terminal).bytes), "\u{1b}[<0;5;3M")
        XCTAssertNotNil(CoreTerminalPresentation.mouseInput(mouse(.scrollUp), to: terminal).bytes,
                        "On the live screen the program gets the wheel")
    }

    func testTheWheelOnTheAlternateScreenSendsArrowsUnlessTurnedOff() throws {
        // Alternate scroll (1007) is on unless a program turns it off, as in Ghostty and xterm.
        let pager = try terminal("\u{1b}[?1049h\u{1b}[?1007l")
        XCTAssertTrue(pager.isAlternateScreen)
        XCTAssertNil(CoreTerminalPresentation.mouseInput(mouse(.scrollDown), to: pager).bytes,
                     "The alternate screen has no scrollback, and the program turned arrows off")
        pager.write(Data("\u{1b}[?1007h".utf8))
        let input = CoreTerminalPresentation.mouseInput(mouse(.scrollDown, lines: 3), to: pager)
        XCTAssertEqual(text(input.bytes), String(repeating: "\u{1b}[B", count: 3))
        XCTAssertFalse(input.scrolled)
        let capped = CoreTerminalPresentation.mouseInput(mouse(.scrollUp, lines: 50), to: pager)
        XCTAssertEqual(capped.bytes?.count, 3 * CoreTerminalPresentation.maxWheelRepeat)
    }

    // MARK: Kitty images

    func testAKittyImageReachesTheSurfaceAtItsPlace() throws {
        let terminal = try terminal("\r\n")
        _ = terminal.frame()
        XCTAssertEqual(terminal.imagesIfChanged() ?? [], [])
        // Two red RGB pixels, transmitted and shown over two cells at the cursor (column 0, row 1).
        let pixels = Data([255, 0, 0, 255, 0, 0])
        terminal.write(Data("\u{1b}_Ga=T,f=24,s=2,v=1,c=2,r=1,i=7;\(pixels.base64EncodedString())\u{1b}\\".utf8))
        _ = terminal.frame()
        let image = try XCTUnwrap(terminal.imagesIfChanged()?.first)
        XCTAssertEqual(image.width, 2)
        XCTAssertEqual(image.height, 1)
        XCTAssertEqual(image.format, .rgb)
        XCTAssertEqual(image.pixels, pixels)
        XCTAssertEqual([image.column, image.row, image.cols, image.rows], [0, 1, 2, 1])
        _ = terminal.frame()
        XCTAssertNil(terminal.imagesIfChanged(), "Unchanged placements are not read again")

        let graphic = try XCTUnwrap(CoreTerminalPresentation.graphic(image, of: "t1",
                                                                    in: HerdrRect(x: 41, y: 3, width: 40, height: 20)))
        XCTAssertEqual([graphic.x, graphic.y, graphic.cols, graphic.rows], [41, 4, 2, 1], "At the pane's place")
        XCTAssertEqual(graphic.key.format, .rgb)
        XCTAssertEqual(graphic.data, pixels)
        XCTAssertGreaterThanOrEqual(graphic.z, 0, "Above the text by default")
        // A new attachment's emulator numbers its images afresh: its images are not the old ones.
        let again = try XCTUnwrap(CoreTerminalPresentation.graphic(image, of: "t1", stream: 9,
                                                                  in: HerdrRect(x: 41, y: 3, width: 40, height: 20)))
        XCTAssertNotEqual(again.key, graphic.key)
    }

    func testImagesAreCutToTheirPane() throws {
        let image = TerminalImage(identity: "1:1", width: 100, height: 100, format: .rgba,
                                  pixels: Data(count: 40_000), column: 8, row: -5, cols: 10, rows: 10,
                                  offsetY: 3, sourceWidth: 100, sourceHeight: 100, belowText: true, z: 0)
        let graphic = try XCTUnwrap(CoreTerminalPresentation.graphic(image, of: "t1", in: HerdrRect(x: 0, y: 0, width: 12, height: 20)))
        XCTAssertEqual([graphic.x, graphic.y, graphic.cols, graphic.rows], [8, 0, 4, 5])
        XCTAssertEqual([graphic.sourceX, graphic.sourceY, graphic.sourceWidth, graphic.sourceHeight], [0, 50, 40, 50])
        XCTAssertEqual(graphic.yOffset, 0, "The cut edge starts at the cell")
        XCTAssertLessThan(graphic.z, 0, "Below the text when the program asked")
        let gone = TerminalImage(identity: "1:1", width: 1, height: 1, format: .rgb, pixels: Data(count: 3),
                                 column: 0, row: -3, cols: 1, rows: 2, sourceWidth: 1, sourceHeight: 1)
        XCTAssertNil(CoreTerminalPresentation.graphic(gone, of: "t1", in: HerdrRect(x: 0, y: 0, width: 5, height: 5)))
    }

    func testRGBAImagesKeepTheirPixels() throws {
        let terminal = try terminal()
        let rgba = Data([1, 2, 3, 4])
        terminal.write(Data("\u{1b}_Ga=T,f=32,s=1,v=1,c=1,r=1,i=9;\(rgba.base64EncodedString())\u{1b}\\".utf8))
        _ = terminal.frame()
        let image = try XCTUnwrap(terminal.imagesIfChanged()?.first)
        XCTAssertEqual(image.format, .rgba)
        XCTAssertEqual(image.pixels, rgba)
    }

    func testKittyImagesDecodeOnlyPNG() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        for (index, byte) in [255, 0, 0, 255, 0, 0, 128, 128].enumerated() { pixels[index] = UInt8(byte) }
        func shown(_ data: Data?) throws -> TerminalImage? {
            let terminal = try terminal()
            let payload = try XCTUnwrap(data).base64EncodedString()
            terminal.write(Data("\u{1b}_Ga=T,f=100,c=2,r=1,i=5;\(payload)\u{1b}\\".utf8))
            _ = terminal.frame()
            return terminal.imagesIfChanged()?.first
        }
        let png = try XCTUnwrap(try shown(bitmap.representation(using: .png, properties: [:])))
        XCTAssertEqual([png.width, png.height], [2, 1])
        XCTAssertEqual(png.format, .rgba)
        XCTAssertEqual(Array(png.pixels), [255, 0, 0, 255, 0, 0, 255, 128])
        // The same pixels in formats ImageIO also reads are refused: the protocol's f=100 is PNG.
        XCTAssertNil(try shown(bitmap.representation(using: .tiff, properties: [:])), "TIFF")
        XCTAssertNil(try shown(bitmap.representation(using: .gif, properties: [:])), "GIF")
        XCTAssertNil(try shown(bitmap.representation(using: .bmp, properties: [:])), "BMP")
    }

    func testKittyUnicodePlaceholdersShowTheImageWithoutTheirGlyphs() throws {
        // As Claude Code sends an image: a virtual placement (U=1), then placeholder cells whose
        // foreground is the image id and whose diacritics give the image's row and column.
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let terminal = try terminal("hi\r\n")
        terminal.write(Data("\u{1b}_Ga=T,U=1,q=2,f=100,i=42,c=4,r=2;\(png.base64EncodedString())\u{1b}\\".utf8))
        let diacritics = ["\u{0305}", "\u{030D}", "\u{030E}", "\u{0310}"]
        for row in 0..<2 {
            let cells = (0..<4).map { "\u{10EEEE}" + diacritics[row] + diacritics[$0] }.joined()
            terminal.write(Data("\u{1b}[48;5;236;38;5;42m\(cells)\u{1b}[0m\r\n".utf8))
        }
        let frame = try XCTUnwrap(terminal.frame())
        for row in 1...2 {
            let cells = try XCTUnwrap(frame.rows[row]).prefix(4)
            XCTAssertEqual(cells.map(\.text), ["", "", "", ""], "No placeholder glyph on row \(row)")
            XCTAssertEqual(cells.map(\.foreground), [nil, nil, nil, nil], "The image id's colour is not text")
            XCTAssertTrue(cells.allSatisfy { $0.width == .narrow && $0.background != nil }, "Width and background stay")
        }
        let images = try XCTUnwrap(terminal.imagesIfChanged())
        XCTAssertEqual(images.map { [$0.column, $0.row, $0.cols, $0.rows] }, [[0, 1, 4, 1], [0, 2, 4, 1]],
                       "One strip per placeholder row, at its cells")
        XCTAssertEqual(images.map(\.sourceY), [0, 16])
        XCTAssertTrue(images.allSatisfy(\.belowText))
    }

    // MARK: Find

    func testFindWalksMatchesFromTheNewestThroughTheScrollback() throws {
        let terminal = try terminal((1...100).map { "line \($0)" }.joined(separator: "\r\n"))
        let newest = try XCTUnwrap(terminal.find("line 7"))
        XCTAssertEqual(newest.total, 11, "line 7 and line 70 to 79")
        XCTAssertEqual(newest.index, 1)
        // line 79 is row 78 of 100; the viewport shows rows 76 to 99.
        XCTAssertEqual(newest.start?.row, 2)
        XCTAssertEqual(newest.start?.column, 0)
        XCTAssertEqual(newest.end?.column, 5)
        XCTAssertTrue(terminal.isAtBottom, "A match on screen does not scroll")
        var match = newest
        for _ in 0..<10 { match = try XCTUnwrap(terminal.find("line 7")) }
        XCTAssertEqual(match.index, 11, "The oldest: line 7")
        XCTAssertFalse(terminal.isAtBottom, "The viewport scrolled back to it")
        XCTAssertEqual(match.start?.column, 0)
        XCTAssertEqual(try XCTUnwrap(terminal.find("line 7")).index, 1, "Past the oldest it wraps to the newest")
        XCTAssertEqual(try XCTUnwrap(terminal.find("line 7", older: false)).index, 11, "and back")
        XCTAssertNil(terminal.find("not there"))
        XCTAssertNil(terminal.find(""))
        terminal.endSearch()
    }

    /// The status is the search's own: no search, no status; a search that made no step is incomplete
    /// with nothing; once caught up it is complete, and the selection shows after `selectMatch`.
    func testSearchStatusReadsTheSearchWithoutAStep() throws {
        let terminal = try terminal((1...100).map { "line \($0)" }.joined(separator: "\r\n"))
        XCTAssertNil(terminal.searchStatus())
        XCTAssertTrue(terminal.beginFind("line 7"))
        XCTAssertEqual(terminal.searchStatus(), TerminalSearchStatus(total: 0, selected: nil, complete: false))
        let steps = terminal.searchStepCount
        _ = terminal.searchStatus()
        XCTAssertEqual(terminal.searchStepCount, steps, "Reading the status searches nothing")
        while !terminal.continueFind() {}
        XCTAssertEqual(terminal.searchStatus(), TerminalSearchStatus(total: 11, selected: nil, complete: true))
        _ = terminal.selectMatch(older: true)
        XCTAssertEqual(terminal.searchStatus(), TerminalSearchStatus(total: 11, selected: 1, complete: true))
        terminal.endSearch()
        XCTAssertNil(terminal.searchStatus())
        XCTAssertTrue(terminal.beginFind("nothing like this"))
        while !terminal.continueFind() {}
        XCTAssertEqual(terminal.searchStatus(), TerminalSearchStatus(total: 0, selected: nil, complete: true))
    }

    /// The search holds the lock for a step and rests at least three steps: a quarter of the time at most.
    func testASearchHoldsTheLockAQuarterOfTheTimeAtMost() {
        for step: UInt64 in [100_000, 3_000_000, 20_000_000, 200_000_000] {
            let pause = CoreTerminalPresentation.findPause(afterStepNanoseconds: step)
            let held = Double(step) / 1e9
            XCTAssertLessThanOrEqual(held / (held + pause), 0.25 + 1e-9, "step \(step) ns")
        }
        XCTAssertEqual(CoreTerminalPresentation.findPause(afterStepNanoseconds: 0), 0.001, "A floor for a step too fast to time")
    }

    /// While output flows and a small scrollback keeps pruning pages, the matches in view are the ones the text on screen
    /// has, after every frame: none missing, none left from before.
    func testTheViewportMatchesAreTheTextsWhileOutputFlowsAndPagesArePruned() throws {
        let terminal = try VTTerminal(cols: 40, rows: 10, scrollbackBytes: 20_000)
        terminal.searchStepCells = 2_000
        XCTAssertTrue(terminal.beginFind("e"))
        while !terminal.continueFind() {}
        var frames = 0, pruned = 0
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            let burst = frames % 13 == 0 ? 200 : 1
            for line in 0..<burst { terminal.write(Data("every line has several e letters here \(frames) \(line)\r\n".utf8)) }
            if frames % 5 == 0 { _ = terminal.selectMatch(older: frames % 2 == 0) }
            if frames % 7 == 0 { terminal.scroll(by: -3) }
            if frames % 11 == 0 { terminal.scrollToBottom() }
            if frames % 17 == 0 { terminal.write(Data("\u{1b}[2J\u{1b}[H".utf8)) }
            if frames % 201 == 0 { try terminal.resize(cols: 30 + frames % 11, rows: 10, cellWidth: 8, cellHeight: 16) }
            _ = terminal.followMatch()
            let state = terminal.scrollbackState
            if state.minRow > 0 { pruned += 1 }  // a resize counts the rows from zero again
            var expected: [[Int]] = []
            for row in 0..<10 {
                let text = terminal.text(fromRow: state.topRow + row, column: 0, toRow: state.topRow + row, column: state.cols,
                                         generation: state.generation) ?? ""
                for (column, letter) in text.enumerated() where letter == "e" { expected.append([row, column]) }
            }
            XCTAssertEqual(terminal.viewportMatches().map { [$0.start.row, $0.start.column] }, expected, "frame \(frames)")
            frames += 1
        }
        XCTAssertGreaterThan(frames, 500)
        // The cap evicted: a 20 KB scrollback cannot hold what was written.
        XCTAssertGreaterThan(pruned, 0, "Rows were pruned from the scrollback")
        terminal.endSearch()
    }

    /// Query memory is per (connection, pane), forgotten when the pane leaves the connection's tree.
    @MainActor
    func testTheQueryIsRememberedPerConnectionAndPane() {
        let queries = TerminalFindQueries()
        let (a, b) = ("local|one", "ssh|other")
        queries.set("needle", connection: a, pane: "t1")
        queries.set("other", connection: a, pane: "t2")
        queries.set("same pane id", connection: b, pane: "t1")
        XCTAssertEqual(queries.query(connection: a, pane: "t1"), "needle")
        XCTAssertEqual(queries.query(connection: b, pane: "t1"), "same pane id")
        queries.prune(connection: a, keeping: ["t2"])
        XCTAssertNil(queries.query(connection: a, pane: "t1"), "Its pane is gone")
        XCTAssertEqual(queries.query(connection: a, pane: "t2"), "other")
        XCTAssertEqual(queries.query(connection: b, pane: "t1"), "same pane id", "Another connection's panes are not pruned")
        queries.set("", connection: a, pane: "t2")
        XCTAssertNil(queries.query(connection: a, pane: "t2"), "An empty query is forgotten")
        XCTAssertEqual(queries.count, 1)
    }

    /// #485: the key is the connection's id, not its store's address, and a connection the window closes leaves nothing.
    @MainActor
    func testTwoConnectionsWithTheSamePaneIdShareNoQueryAndAClosedOneLeavesNoEntries() {
        let queries = TerminalFindQueries()
        let (local, remote, third) = ("local|wooloo", "ssh|host|wooloo", "ssh|other|wooloo")
        queries.set("on this Mac", connection: local, pane: "t1")
        queries.set("on the host", connection: remote, pane: "t1")
        queries.set("elsewhere", connection: third, pane: "t1")
        XCTAssertEqual(queries.openingQuery(connection: local, pane: "t1"), "on this Mac")
        XCTAssertEqual(queries.openingQuery(connection: remote, pane: "t1"), "on the host")
        XCTAssertNil(queries.openingQuery(connection: "ssh|new|wooloo", pane: "t1"), "a new connection starts with none")
        // The bar moving to t1 on another connection carries its text over without taking the other's.
        let moved = queries.moving(to: "t1", connection: "ssh|new|wooloo", current: "typed")
        XCTAssertEqual(moved.query, "typed")
        XCTAssertFalse(moved.changed)
        XCTAssertEqual(queries.query(connection: remote, pane: "t1"), "on the host")
        // The window closes two connections: only the one it keeps has entries.
        queries.keep(connections: [local])
        XCTAssertEqual(queries.count, 1)
        XCTAssertEqual(queries.query(connection: local, pane: "t1"), "on this Mac")
        XCTAssertNil(queries.query(connection: remote, pane: "t1"))
        queries.keep(connections: [])
        XCTAssertEqual(queries.count, 0)
    }

    /// An input method's marked text is not searched until it is committed.
    @MainActor
    func testNothingIsSearchedWhileTheFieldHasMarkedText() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: .titled,
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        window.contentView?.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertFalse(TerminalFindBar.isComposing(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(TerminalFindBar.isComposing(field))
        editor.unmarkText()
        XCTAssertFalse(TerminalFindBar.isComposing(field))
        XCTAssertFalse(TerminalFindBar.isComposing(nil))
    }

    /// Opening the bar restores a pane's query; moving to another pane uses its own query or carries the text over.
    @MainActor
    func testTheBarRestoresAndCarriesQueries() {
        let queries = TerminalFindQueries()
        let connection = "local|one"
        XCTAssertNil(queries.openingQuery(connection: connection, pane: "t1"), "Nothing remembered: the bar opens empty")
        queries.set("needle", connection: connection, pane: "t1")
        XCTAssertEqual(queries.openingQuery(connection: connection, pane: "t1"), "needle")
        // t2 has no query: the text carries over and becomes t2's.
        var moved = queries.moving(to: "t2", connection: connection, current: "needle")
        XCTAssertEqual(moved.query, "needle")
        XCTAssertFalse(moved.changed)
        XCTAssertEqual(queries.query(connection: connection, pane: "t2"), "needle")
        // t3 has its own query: it replaces the text.
        queries.set("other", connection: connection, pane: "t3")
        moved = queries.moving(to: "t3", connection: connection, current: "needle")
        XCTAssertEqual(moved.query, "other")
        XCTAssertTrue(moved.changed)
        // The same query on both: nothing changes.
        moved = queries.moving(to: "t3", connection: connection, current: "other")
        XCTAssertFalse(moved.changed)
    }

    /// A reconnect that briefly shows no panes forgets no query.
    @MainActor
    func testAnEmptyOrMissingTreeForgetsNoQuery() {
        let queries = TerminalFindQueries()
        let connection = "local|one"
        queries.set("a", connection: connection, pane: "t1")
        queries.set("b", connection: connection, pane: "t2")
        queries.prune(connection: connection, loadedPanes: nil)
        queries.prune(connection: connection, loadedPanes: [])
        XCTAssertEqual(queries.count, 2)
        queries.prune(connection: connection, loadedPanes: ["t2"])
        XCTAssertEqual(queries.count, 1)
        XCTAssertNil(queries.query(connection: connection, pane: "t1"))
    }

    func testAFindPutOffForMarkedTextRunsWhenItIsCommitted() {
        XCTAssertFalse(TerminalFindBar.searchesAfterComposition(waiting: true, composing: true))
        XCTAssertTrue(TerminalFindBar.searchesAfterComposition(waiting: true, composing: false))
        XCTAssertFalse(TerminalFindBar.searchesAfterComposition(waiting: false, composing: false))
    }

    /// A resize wraps the lines again: the matches are read again with it.
    func testAResizeReadsTheMatchesAgain() throws {
        let terminal = try VTTerminal(cols: 40, rows: 10, scrollbackBytes: 20_000)
        for line in 0..<30 { terminal.write(Data("every line has several e letters \(line)\r\n".utf8)) }
        XCTAssertTrue(terminal.beginFind("e"))
        while !terminal.continueFind() {}
        let total = terminal.searchStatus()?.total
        try terminal.resize(cols: 20, rows: 6, cellWidth: 8, cellHeight: 16)
        _ = terminal.followMatch()
        XCTAssertEqual(terminal.searchStatus()?.total, total)
        let state = terminal.scrollbackState
        let matches = terminal.viewportMatches()
        XCTAssertFalse(matches.isEmpty)
        for match in matches {
            XCTAssertTrue((0..<6).contains(match.start.row) && (0..<6).contains(match.end.row), "\(match)")
            XCTAssertTrue((0..<20).contains(match.start.column) && (0..<20).contains(match.end.column), "\(match)")
            if match.start.row == match.end.row {
                let row = state.topRow + match.start.row
                XCTAssertEqual(terminal.text(fromRow: row, column: match.start.column, toRow: row,
                                             column: match.end.column + 1, generation: state.generation)?.lowercased(), "e")
            }
        }
        terminal.endSearch()
    }

    func testTheBarSaysHowFarTheSearchReaches() {
        let done = TerminalFindStatus(total: 3, index: 1, complete: true)
        XCTAssertEqual(TerminalFindBar.reachNote(status: done, lines: 5_400), "Searched the last \(5_400.formatted(.number)) lines")
        XCTAssertTrue(TerminalFindBar.reachNote(status: done, lines: 1_234_567)?.contains(1_234_567.formatted(.number)) ?? false,
                      "A thousands separator, as the locale writes it")
        XCTAssertEqual(TerminalFindBar.reachNote(status: done, lines: 12), "Searched the last 12 lines")
        XCTAssertNil(TerminalFindBar.reachNote(status: TerminalFindStatus(total: 3, index: 1, complete: false), lines: 5_400))
        XCTAssertNil(TerminalFindBar.reachNote(status: nil, lines: 5_400))
        XCTAssertNil(TerminalFindBar.reachNote(status: done, lines: 0))
    }

    /// Output that pushes a match out of the scrollback lowers the total at the next step.
    func testAMatchPrunedFromTheScrollbackLeavesTheCount() throws {
        let terminal = try VTTerminal(cols: 40, rows: 5, scrollbackBytes: 8_000)
        func lines(_ range: ClosedRange<Int>) -> Data {
            Data(range.map { $0 == 1 ? "needle first" : "filler line \($0)" }.joined(separator: "\r\n").utf8)
        }
        terminal.write(lines(1...12))
        XCTAssertTrue(terminal.beginFind("needle"))
        while !terminal.continueFind() {}
        XCTAssertEqual(terminal.searchStatus()?.total, 1)
        // Plenty of output: the cap drops the oldest pages, the match with them.
        terminal.write(Data("\r\n".utf8) + lines(13...3_000))
        _ = terminal.followMatch()
        while !terminal.continueFind() {}
        XCTAssertEqual(terminal.searchStatus()?.total, 0)
        terminal.endSearch()
    }

    func testTheFindLabelFollowsTheSearchStatus() {
        typealias S = TerminalFindStatus
        XCTAssertEqual(S.label(nil, searched: false), "")
        XCTAssertEqual(S.label(S(total: 0, index: nil, complete: false), searched: false), "Searching…")
        XCTAssertEqual(S.label(S(total: 40, index: 3, complete: false), searched: true), "40+")
        XCTAssertEqual(S.label(S(total: 40, index: 3, complete: true), searched: true), "3 of 40")
        XCTAssertEqual(S.label(S(total: 0, index: nil, complete: true), searched: true), "No results")
        XCTAssertEqual(S.label(nil, searched: true), "", "No search left (the pane closed): the bar clears")
        for complete in [false, true] {
            for total in 1...3 {
                XCTAssertNotEqual(S.label(S(total: total, index: nil, complete: complete), searched: true), "No results",
                                  "Never while there are matches, as on the alternate screen")
            }
        }
        XCTAssertEqual(S.label(S(total: 5, index: nil, complete: true), searched: true), "5 results")
    }

    func testTheBarSearchesAgainWhenTheStreamComesBack() {
        XCTAssertTrue(TerminalFindBar.runsAgain(established: false, now: true, presented: true, query: "a"))
        XCTAssertFalse(TerminalFindBar.runsAgain(established: true, now: false, presented: true, query: "a"), "Going down")
        XCTAssertFalse(TerminalFindBar.runsAgain(established: false, now: true, presented: false, query: "a"), "Bar closed")
        XCTAssertFalse(TerminalFindBar.runsAgain(established: false, now: true, presented: true, query: ""), "No query")
        XCTAssertFalse(TerminalFindBar.runsAgain(established: true, now: true, presented: true, query: "a"))
    }

    func testSelectedMatchBelowTheViewportReturnsWhenScrolledBack() throws {
        let terminal = try terminal((1...80).map { "line \($0)" }.joined(separator: "\r\n"))
        XCTAssertEqual(try XCTUnwrap(terminal.find("line 80")).start?.row, 23)
        terminal.scroll(by: -5)
        XCTAssertNil(terminal.followMatch())
        terminal.scrollToBottom()
        XCTAssertEqual(terminal.followMatch()?.start.row, 23)
    }

    func testTheSelectedMatchFollowsNewOutput() throws {
        let terminal = try terminal((1...30).map { "line \($0)" }.joined(separator: "\r\n"))
        XCTAssertTrue(terminal.beginFind("line 29"))
        while !terminal.continueFind() {}
        let match = try XCTUnwrap(terminal.selectMatch(older: true))
        let row = try XCTUnwrap(match.start?.row)
        terminal.write(Data("\r\nnew 1\r\nnew 2\r\nnew 3".utf8))
        XCTAssertEqual(terminal.followMatch()?.start.row, row - 3, "Output scrolled the match up three rows")
        terminal.write(Data(String(repeating: "\r\nmore", count: 30).utf8))
        XCTAssertNil(terminal.followMatch(), "Out of view, nothing is highlighted")
        terminal.endSearch()
        XCTAssertNil(terminal.followMatch())
    }

    func testAMatchIsDrawnInverted() {
        let match = (start: (column: 3, row: 1), end: (column: 2, row: 2))
        XCTAssertFalse(CoreTerminalPresentation.contains(match, column: 2, row: 1))
        XCTAssertTrue(CoreTerminalPresentation.contains(match, column: 3, row: 1))
        XCTAssertTrue(CoreTerminalPresentation.contains(match, column: 70, row: 1), "A match can run onto the next line")
        XCTAssertTrue(CoreTerminalPresentation.contains(match, column: 0, row: 2))
        XCTAssertFalse(CoreTerminalPresentation.contains(match, column: 3, row: 2))
        let cell = HerdrCell(symbol: "a", foreground: 1, background: 2, modifier: 1 | 64 | 2, skip: false)
        let found = CoreTerminalPresentation.found(cell, foreground: 7, background: 9)
        XCTAssertEqual([found.foreground, found.background], [7, 9])
        XCTAssertEqual(found.modifier, 1, "Bold stays; reverse video and faint go, or they would swap the colours")
    }

    /// Every bundled theme: the text of a match and of the selected match reads at 4.5:1, a match stands out
    /// from the plain background, and the selected one from a plain match, besides its bold and underline.
    func testFindColorsReadInEveryTheme() {
        func hex(_ color: UInt32) -> UInt32 { color & 0xff_ffff }
        for theme in WoolooTheme.all {
            let colors = FindColors(theme)
            let name = theme.id
            XCTAssertGreaterThanOrEqual(FindColors.contrast(hex(colors.matchForeground), hex(colors.matchBackground)), 4.5, "match text, \(name)")
            XCTAssertGreaterThanOrEqual(FindColors.contrast(hex(colors.selectedForeground), hex(colors.selectedBackground)), 4.5, "selected text, \(name)")
            XCTAssertGreaterThanOrEqual(FindColors.contrast(hex(colors.matchBackground), theme.background), 1.5, "match against the plain background, \(name)")
            XCTAssertGreaterThanOrEqual(FindColors.contrast(hex(colors.selectedBackground), hex(colors.matchBackground)), 1.5, "selected against a match, \(name)")
            XCTAssertEqual(colors.selectedModifier & (1 | 8), 1 | 8, "a cue besides colour")
        }
    }

    /// Every match in the viewport, in reading order and clipped.
    func testViewportMatchesAreClippedToTheVisibleRows() throws {
        let terminal = try terminal((1...100).map { "line \($0)" }.joined(separator: "\r\n"))
        XCTAssertTrue(terminal.viewportMatches().isEmpty, "No search, no matches")
        XCTAssertTrue(terminal.beginFind("line 9"))
        while !terminal.continueFind() {}
        // line 9 and line 90 to 99 exist; the viewport shows lines 77 to 100.
        let shown = terminal.viewportMatches()
        XCTAssertEqual(shown.count, 10, "line 90 to 99, none of line 9 above the viewport")
        XCTAssertEqual(shown.first?.start.row, 13)
        XCTAssertTrue(shown.allSatisfy { $0.start.row < 24 && $0.end.row < 24 && $0.start.column == 0 && $0.end.column == 5 })
        XCTAssertEqual(shown.map(\.start.row), shown.map(\.start.row).sorted())
        // A scroll without output: the next step reads the new viewport.
        terminal.scroll(by: -80)
        _ = terminal.followMatch()
        let scrolled = terminal.viewportMatches()
        XCTAssertEqual(scrolled.count, 1, "Only line 9 shows now")
        terminal.endSearch()
    }

    func testAMatchThatStartsAboveTheViewportIsClampedToItsFirstCell() throws {
        let terminal = try VTTerminal(cols: 10, rows: 3)
        terminal.write(Data("aaaaaaaaaaxyz\r\nline2\r\nline3\r\nline4".utf8))
        // "aaaaaaaaaaxyz" wraps: "aaaaaaaaaa" / "xyz". Search for a word across the wrap, then scroll the first
        // part out of view.
        XCTAssertTrue(terminal.beginFind("axyz"))
        while !terminal.continueFind() {}
        terminal.scroll(by: -1)
        _ = terminal.followMatch()
        let all = terminal.viewportMatches()
        XCTAssertTrue(all.allSatisfy { $0.start.row >= 0 && $0.end.row < 3 && $0.start.column >= 0 })
        terminal.endSearch()
    }

    // MARK: Scrollback selection

    func testScrollbackStateTracksViewportAndBumpsGeneration() throws {
        let vt = try terminal((1...100).map { "line \($0)" }.joined(separator: "\r\n"))
        let initial = vt.scrollbackState
        XCTAssertEqual(initial.minRow, 0)
        XCTAssertEqual(initial.totalRows, 100)
        XCTAssertEqual(initial.topRow, 76)
        XCTAssertFalse(initial.isAlternateScreen)

        vt.scroll(by: -20)
        let scrolled = vt.scrollbackState
        XCTAssertEqual(scrolled.generation, initial.generation)
        XCTAssertEqual(scrolled.topRow, 56)

        vt.write(Data("\r\nline 101".utf8))
        XCTAssertEqual(vt.scrollbackState.generation, initial.generation,
                       "Appending output while scrolled back keeps the generation")

        // Changing cell pixel size at the same cols/rows must not invalidate a selection.
        try vt.resize(cols: 80, rows: 24, cellWidth: 10, cellHeight: 20)
        XCTAssertEqual(vt.scrollbackState.generation, initial.generation)

        try vt.resize(cols: 70, rows: 24, cellWidth: 10, cellHeight: 20)
        let resized = vt.scrollbackState
        XCTAssertNotEqual(resized.generation, initial.generation)

        vt.write(Data("\u{1b}[?1049h".utf8))
        let alt = vt.scrollbackState
        XCTAssertTrue(alt.isAlternateScreen)
        XCTAssertNotEqual(alt.generation, resized.generation)

        vt.write(Data("\u{1b}[?1049l".utf8))
        let back = vt.scrollbackState
        XCTAssertFalse(back.isAlternateScreen)
        XCTAssertNotEqual(back.generation, alt.generation)

        vt.write(Data("\u{1b}[3J".utf8))
        XCTAssertNotEqual(vt.scrollbackState.generation, back.generation, "CSI 3 J clears scrollback")
    }

    func testTextReadsOffscreenScrollbackAndUnwrapsAndWideChars() throws {
        let vt = try terminal((1...100).map { "line \($0)" }.joined(separator: "\r\n"))
        let state = vt.scrollbackState
        XCTAssertEqual(vt.text(fromRow: 0, column: 2, toRow: 0, column: 6, generation: state.generation), "ne 1")
        XCTAssertEqual(vt.text(fromRow: 1, column: 0, toRow: 3, column: 6, generation: state.generation),
                       "line 2\nline 3\nline 4")
        XCTAssertEqual(vt.text(fromRow: 0, column: 0, toRow: 1, column: 0, generation: state.generation), "line 1\n")
        XCTAssertEqual(vt.text(fromRow: 0, column: 80, toRow: 1, column: 6, generation: state.generation), "\nline 2")
        XCTAssertNil(vt.text(fromRow: 0, column: 0, toRow: 0, column: 4, generation: state.generation + 1))

        // Soft-wrapped long line with wide CJK characters around the 10-column wrap boundary.
        let wrapped = try VTTerminal(cols: 10, rows: 6)
        try wrapped.resize(cols: 10, rows: 6, cellWidth: 8, cellHeight: 16)
        wrapped.write(Data("123456789界ab".utf8))
        let wState = wrapped.scrollbackState
        XCTAssertEqual(wrapped.text(fromRow: 0, column: 0, toRow: 1, column: 4, generation: wState.generation),
                       "123456789界ab")

        // Boundaries at startColumn == cols / endColumn == 0 on soft-wrapped rows do not insert newlines.
        let wrappedNarrow = try VTTerminal(cols: 10, rows: 6)
        try wrappedNarrow.resize(cols: 10, rows: 6, cellWidth: 8, cellHeight: 16)
        wrappedNarrow.write(Data("1234567890ab".utf8))
        let wnState = wrappedNarrow.scrollbackState
        XCTAssertEqual(wrappedNarrow.text(fromRow: 0, column: 0, toRow: 1, column: 0, generation: wnState.generation),
                       "1234567890")
        XCTAssertEqual(wrappedNarrow.text(fromRow: 0, column: 10, toRow: 1, column: 2, generation: wnState.generation),
                       "ab")
    }

    func testScrollbackClearPlusOutputInOneWriteAdvancesMinRowCleanly() throws {
        let vt = try terminal((1...60).map { "old \($0)" }.joined(separator: "\r\n"))
        vt.scroll(by: -15)
        let before = vt.scrollbackState
        XCTAssertEqual(before.minRow, 0)

        // Combined CSI 3 J (erase scrollback) + 30 new lines in one write chunk.
        let fresh = (1...30).map { "new \($0)" }.joined(separator: "\r\n")
        vt.write(Data(("\u{1b}[3J\r\n" + fresh).utf8))
        let after = vt.scrollbackState
        XCTAssertGreaterThan(after.minRow, before.minRow)

        // Rows in the surviving active area keep pointing at their exact text after pruning.
        let survivingRow = after.minRow
        let rowText = vt.text(fromRow: survivingRow, column: 0, toRow: survivingRow, column: 6, generation: after.generation)
        XCTAssertEqual(rowText, "old 37")
        // Erased rows below minRow return nil instead of drifting onto new lines.
        XCTAssertNil(vt.text(fromRow: 0, column: 0, toRow: 0, column: 5, generation: after.generation))
    }
}

/// Opening the terminal find bar takes the keyboard from the terminal at once: SwiftUI focuses
/// the field only after it shows it, and keys typed meanwhile must not reach the shell.
@MainActor
final class TerminalFindBarFocusTests: XCTestCase {
    func testOpeningTheBarTakesTheKeyboardFromTheTerminal() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled,
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let terminal = HerdrTerminalTextView(usingTextLayoutManager: false)
        window.contentView = terminal
        XCTAssertTrue(window.makeFirstResponder(terminal))
        XCTAssertTrue(TerminalFindBar.releaseKeyboard(in: window) === terminal, "Kept to give it back on close")
        XCTAssertFalse(window.firstResponder === terminal)
        terminal.claimKeyboardFocusIfIdle()
        XCTAssertFalse(window.firstResponder === terminal, "Keys typed before the field shows must not reach the shell")
        XCTAssertNil(TerminalFindBar.releaseKeyboard(in: window), "Nothing to take when the terminal lacks it")
        XCTAssertTrue(window.makeFirstResponder(terminal), "The bar gives it back on close")
        window.makeFirstResponder(nil)
        terminal.claimKeyboardFocusIfIdle()
        XCTAssertTrue(window.firstResponder === terminal, "Once given back, it claims the keyboard as before")
        XCTAssertNil(TerminalFindBar.releaseKeyboard(in: nil))
    }
}

extension CoreTerminalInputTests {
    func testInitialPaintScannerAcceptsAllTrailerFrameBoundaries() {
        let paint = Data("\u{18}\u{1b}[!p\u{1b}[?2004l\u{1b}]2;title\u{1b}\\\u{1b}[>1u\u{1b}]8;;https://a\u{1b}\\x\u{1b}]8;;\u{1b}\\\u{1b}[0m\u{1b}[?9001h".utf8)
        for split in 0...paint.count {
            var scanner = CoreInitialPaintScanner()
            scanner.append(paint.prefix(split))
            scanner.append(paint.suffix(paint.count - split))
            XCTAssertTrue(scanner.sawInitialPaintPreamble)
            XCTAssertTrue(scanner.isComplete, "split at \(split)")
        }
    }

    /// A second start before the end: Core gave the first picture up halfway (#561).
    func testInitialPaintScannerReportsAPictureThatStartsAgain() {
        let start = "\u{18}\u{1b}[!p\u{1b}[?2004l", end = "\u{1b}[?9001l"
        let cut = Data((start + "line 1\r\nli" + start + "screen" + end).utf8)
        for split in 0...cut.count {
            var scanner = CoreInitialPaintScanner()
            scanner.append(cut.prefix(split))
            scanner.append(cut.suffix(cut.count - split))
            XCTAssertTrue(scanner.wasCut, "split at \(split)")
        }
        var whole = CoreInitialPaintScanner()
        whole.append(Data((start + "screen" + end).utf8))
        XCTAssertFalse(whole.wasCut)
        // What the program itself sends later is not a picture of Core's.
        whole.append(Data("\u{1b}[!p".utf8))
        XCTAssertFalse(whole.wasCut)
        XCTAssertFalse(whole.isPainting)
        // Core's starts with a CAN, whatever frame it comes in, and its end is where the output goes on.
        whole.append(Data("text\u{18}".utf8))
        whole.append(Data("\u{1b}[!p\u{1b}[?2004lscr".utf8))
        XCTAssertTrue(whole.wasCut)
        XCTAssertTrue(whole.isPainting)
        XCTAssertNil(whole.pictureEnd)
        whole.append(Data("een\u{1b}[?9001lon".utf8))
        XCTAssertFalse(whole.isPainting)
        XCTAssertEqual(whole.pictureEnd, 11)
    }

    /// The picture of a full-screen program, as core 0.1.23 sends it, resets the terminal once more: that is no second picture.
    func testInitialPaintScannerTakesAFullScreenProgramForOnePicture() {
        var scanner = CoreInitialPaintScanner()
        scanner.append(Data("\u{18}\u{1b}[!p\u{1b}[?1049l\u{1b}[H\u{1b}[2J\u{1b}[3g\u{1b}[Hprompt\u{1b}[?1049h\u{1b}[!p\u{1b}[3g\u{1b}[Hfull".utf8))
        XCTAssertFalse(scanner.wasCut)
        XCTAssertTrue(scanner.isPainting)
        scanner.append(Data(" screen\u{1b}[1;12H\u{1b}[0m\u{1b}[?9001l".utf8))
        XCTAssertTrue(scanner.isComplete)
        XCTAssertFalse(scanner.wasCut)
    }

    /// What `CoreHistorySeam` lets through of `picture`, in pieces cut at `cuts`.
    private func joined(_ picture: Data, rows: Int, cuts: [Int]) -> (bytes: Data, dropped: Int) {
        var seam = CoreHistorySeam(rows: rows), bytes = Data(), dropped = 0, from = 0
        for cut in cuts + [picture.count] {
            // Not from index 0, as a slice is not.
            let result = seam.filter(picture[from..<cut])
            bytes += result.bytes
            dropped += result.dropped
            from = cut
        }
        return (bytes, dropped)
    }

    private func rows(_ bytes: Data, rows: Int, alternate: Bool = false) throws -> [String] {
        let emulator = try VTTerminal(cols: 40, rows: rows)
        emulator.write(bytes)
        if alternate { emulator.write(Data("\u{1b}[?1049l".utf8)) }
        let state = emulator.scrollbackState
        return emulator.rowTexts(state.minRow..<state.minRow + state.totalRows)
    }

    /// Core 0.1.23 sends one line feed too many between the history and the screen, which leaves a blank row that the program
    /// never printed. These bytes are its own, but for the modes that it resets first.
    func testTheHistoryAndTheScreenOfAPictureAreJoinedWithoutABlankRow() throws {
        func picture(_ history: String, feeds: Int, screen: String = "line 49\r\nprompt\u{1b}[2;7H\u{1b}[0m") -> Data {
            Data(("\u{18}\u{1b}[!p\u{1b}[?1049l\u{1b}[?47l\u{1b}[H\u{1b}[2J" + history + "\u{1b}[0m\r" + String(repeating: "\n", count: feeds)
                + "\u{1b}[H\u{1b}[2J\u{1b}[3g\u{1b}[9G\u{1b}H\u{1b}[H" + screen + "\u{1b}[?9001l").utf8)
        }
        let lines = (0..<49).map { "line \($0)" }, screen = ["line 49", "prompt", "", ""]
        for (history, expected) in [(lines, lines), (["line 47", "line 48"], ["line 47", "line 48"])] {
            let sent = picture(history.joined(separator: "\r\n"), feeds: 5), right = picture(history.joined(separator: "\r\n"), feeds: 4)
            for cuts in (0...sent.count).map({ [$0] }) + [Array(0..<sent.count)] {
                let result = joined(sent, rows: 4, cuts: cuts)
                XCTAssertEqual(result.bytes, right, "cut at \(cuts.prefix(2))")
                XCTAssertEqual(result.dropped, 1)
            }
            XCTAssertEqual(try rows(right, rows: 4), expected + screen)
        }
        // A core that sends what it takes, with blank rows of the program's own at the end, or none.
        for blanks in [0, 1, 3] {
            let sent = picture((lines + Array(repeating: "", count: blanks)).joined(separator: "\r\n"), feeds: 4)
            for cut in 0...sent.count { XCTAssertEqual(joined(sent, rows: 4, cuts: [cut]).bytes, sent) }
            XCTAssertEqual(try rows(sent, rows: 4), lines + Array(repeating: "", count: blanks) + screen)
        }
        // With a full-screen program in front.
        let full = picture(lines.joined(separator: "\r\n"), feeds: 5, screen: "line 49\r\nprompt\u{1b}[?1049h\u{1b}[!p\u{1b}[Hfull")
        XCTAssertEqual(try rows(joined(full, rows: 4, cuts: [30]).bytes, rows: 4, alternate: true), lines + screen)
        // Any other number is not Core's.
        for feeds in [3, 6, 10] {
            let other = picture("line", feeds: feeds)
            for cut in 0...other.count { XCTAssertEqual(joined(other, rows: 4, cuts: [cut]).bytes, other) }
        }
    }

    func testOnlyTheSeamOfTheFirstPictureIsTouched() {
        let start = "\u{18}\u{1b}[!p\u{1b}[H\u{1b}[2J", seam = String(repeating: "\n", count: 5) + "\u{1b}[H\u{1b}[2J", end = "\u{1b}[?9001l"
        for (text, dropped) in [
            // The program's own output after the picture, with a history before it or without.
            (start + "screen" + end + "a\r" + seam + "b", 0),
            (start + "history\r" + seam + "screen" + end + "a\r" + seam + "b", 1),
            // Core gave the first picture up in the seam, and painted the screen alone.
            (start + "history\r\n\n\n\n\n" + start + "screen" + end, 0),
            (start + "history\r\n\n\n\n\n\u{1b}[H" + start + "screen" + end, 0),
            // No picture at all: nothing is kept waiting.
            ("a\r\n\n\n\n\n", 0),
        ] {
            let sent = Data(text.utf8)
            for cut in 0...sent.count {
                let result = joined(sent, rows: 4, cuts: [cut])
                XCTAssertEqual(result.dropped, dropped, text.debugDescription)
                XCTAssertEqual(result.bytes.count, sent.count - dropped, text.debugDescription)
                XCTAssertTrue(dropped > 0 || result.bytes == sent)
            }
        }
    }

    func testInitialPaintScannerIgnoresTrailerInsideOSCAndIsolatedLiveMode() {
        var scanner = CoreInitialPaintScanner()
        scanner.append(Data("\u{1b}[?9001h".utf8))
        XCTAssertFalse(scanner.isComplete)
        scanner.append(Data("\u{18}\u{1b}[!p\u{1b}]2;\u{1b}[?9001h\u{7}".utf8))
        XCTAssertFalse(scanner.isComplete)
        scanner.append(Data("\u{1b}[?9001l".utf8))
        XCTAssertTrue(scanner.isComplete)
    }

    func testMailboxRejectsLateCompositionBeforeReplacingPendingSurface() throws {
        let emulator = try VTTerminal(cols: 4, rows: 2)
        let area = HerdrRect(x: 0, y: 0, width: 4, height: 2)
        let a = CoreTerminalPresentation.composeForBenchmark(terminal: "A", emulator: emulator,
                    grid: CoreTerminalPresentation.blankGrid(cols: 4, rows: 2), cursor: nil,
                    area: area, bootID: "A", revision: 1)
        let b = CoreTerminalPresentation.composeForBenchmark(terminal: "B", emulator: emulator,
                    grid: CoreTerminalPresentation.blankGrid(cols: 4, rows: 2), cursor: nil,
                    area: area, bootID: "B", revision: 1)
        let mailbox = HerdrSurfaceMailbox()
        XCTAssertTrue(mailbox.put(b, visualGeneration: 2))
        XCTAssertFalse(mailbox.put(a, visualGeneration: 1))
        XCTAssertEqual(mailbox.take(visualGeneration: 2)?.bootID, "B")
        XCTAssertFalse(mailbox.put(a, visualGeneration: 1))
        XCTAssertNil(mailbox.take(visualGeneration: 3))
    }
}

extension CoreTerminalInputTests {
    /// `cancel()` closes the connection under a request the stream loop is waiting on: that is
    /// the caller's stop, so `run` returns instead of throwing "connection ended".
    @MainActor
    func testCancelDuringARequestEndsRunWithoutAnError() async throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cols: 80, rows: 24)]
        let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "wooloo-unit"), makeTransport: { _ in core.connect() })
        let presentation = CoreTerminalPresentation(backend: backend)
        presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        presentation.focus(tabID: "tab-t1")
        let worker = Task.detached {
            try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                 onReady: {}, onSurface: { _ in }, onAgents: nil, onClipboard: nil)
        }
        defer { presentation.cancel() }
        await waitUntil("the presentation is ready") { presentation.isReady }
        XCTAssertTrue(presentation.isReady)
        let server = try XCTUnwrap(core.lock.withLock { core.connections.first })
        let before = core.callsTo("doc.get").count
        core.update { $0.heldReplies.insert("doc.get") }
        server.emit(type: "doc")
        await waitUntil("the tree is asked for") { core.callsTo("doc.get").count != before }
        XCTAssertGreaterThan(core.callsTo("doc.get").count, before, "The loop never asked for the tree")
        presentation.cancel()
        do { try await worker.value } catch {
            XCTFail("A cancelled run must end quietly, not with: \(error.localizedDescription)")
        }
    }

    @MainActor
    func testRemoteCloseRetainsInboxThroughTreeRemovalWithoutFurtherCredit() async throws {
        let core = FakeCore()
        core.terminals = [CoreTerminal(address: "t1", cols: 80, rows: 24)]
        let backend = CoreSessionBackend(target: .local(hc: "/fake/hc", session: "wooloo-unit"), makeTransport: { _ in core.connect() })
        let presentation = CoreTerminalPresentation(backend: backend)
        presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: false)
        presentation.focus(tabID: "tab-t1")
        let worker = Task.detached {
            try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                 onReady: {}, onSurface: { _ in }, onAgents: nil, onClipboard: nil)
        }
        defer { presentation.cancel() }
        await waitUntil("the presentation is ready") { presentation.isReady }
        let server = try XCTUnwrap(core.lock.withLock { core.connections.first })
        let channel = try XCTUnwrap(core.lock.withLock { server.attachChannels.first })
        core.update { $0.heldReplies.insert("doc.get") }
        server.emit(type: "doc")
        try await Task.sleep(for: .milliseconds(30))
        let bytes = Data("last output before CLOSE".utf8)
        server.send(bytes, on: channel)
        server.closeChannel(channel)
        core.update { $0.terminals = []; $0.heldReplies = [] }
        server.releaseReplies()
        await waitUntil("the last output is drained") { presentation.ptyByteCounts.drained >= bytes.count }
        XCTAssertEqual(presentation.ptyByteCounts.received, bytes.count)
        XCTAssertEqual(presentation.ptyByteCounts.drained, bytes.count)
        let credited = core.lock.withLock { server.credits[channel] ?? 0 }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(core.lock.withLock { server.credits[channel] ?? 0 }, credited)
        presentation.cancel()
        try await worker.value
    }
}
