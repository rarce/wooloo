import os
import WoolooTerminalEngine
import XCTest
@testable import wooloo

/// Kitty images kept across a re-attach (herdr-core backend): the emulator's snapshot and restore,
/// the store that holds them while a terminal is away, and the presentation that restores them
/// where Core's first paint ends.
final class CoreKittyImageTests: XCTestCase {
    // MARK: Helpers

    /// Row and column diacritics of kitty's table, the first ones.
    private static let diacritics = ["\u{0305}", "\u{030D}", "\u{030E}", "\u{0310}", "\u{0312}", "\u{033D}"]
    static let esc = "\u{1b}"

    private func terminal(cols: Int = 40, rows: Int = 10) throws -> VTTerminal {
        let terminal = try VTTerminal(cols: cols, rows: rows)
        try terminal.resize(cols: cols, rows: rows, cellWidth: 8, cellHeight: 16)
        return terminal
    }

    /// An RGB image of `width` x `height` pixels, each one `value`.
    private func pixels(_ width: Int, _ height: Int, value: UInt8 = 200) -> Data {
        Data(repeating: value, count: width * height * 3)
    }

    private func transmit(_ id: UInt32, width: Int = 2, height: Int = 2, value: UInt8 = 200) -> Data {
        let body = pixels(width, height, value: value).base64EncodedString()
        return Data("\(Self.esc)_Ga=t,f=24,s=\(width),v=\(height),i=\(id),q=2;\(body)\(Self.esc)\\".utf8)
    }

    private func place(_ id: UInt32, placement: UInt32 = 0, columns: Int = 4, rows: Int = 2) -> Data {
        let p = placement == 0 ? "" : ",p=\(placement)"
        return Data("\(Self.esc)_Ga=p,U=1,i=\(id)\(p),c=\(columns),r=\(rows),q=2\(Self.esc)\\".utf8)
    }

    /// The placeholder cells of an image: its id in the foreground (the low 24 bits) and, for ids
    /// above 2^24, the high byte as a third diacritic.
    private func placeholders(_ id: UInt32, columns: Int = 4, rows: Int = 2) -> Data {
        var text = "\(Self.esc)[38;2;\((id >> 16) & 255);\((id >> 8) & 255);\(id & 255)m"
        for row in 0..<rows {
            for column in 0..<columns {
                text += "\u{10EEEE}" + Self.diacritics[row] + Self.diacritics[column]
                if id >> 24 != 0 { text += Self.diacritics[Int(id >> 24)] }
            }
            text += "\r\n"
        }
        return Data((text + "\(Self.esc)[39m").utf8)
    }

    /// What an image shows, without the emulator's own generation number.
    private func shown(_ images: [TerminalImage]?) -> [String] {
        (images ?? []).map {
            "\($0.identity.split(separator: ":")[0]) \($0.width)x\($0.height) \($0.format) \($0.pixels.count) @\($0.column),\($0.row) \($0.cols)x\($0.rows) src \($0.sourceX),\($0.sourceY),\($0.sourceWidth),\($0.sourceHeight)"
        }.sorted()
    }

    private func visible(_ terminal: VTTerminal) -> [String] {
        _ = terminal.frame()
        return shown(terminal.imagesIfChanged())
    }

    /// The emulator as a program's output made it: transmissions, placements, placeholder cells.
    private func live(_ ids: [UInt32], scrolledBy lines: Int = 0) throws -> VTTerminal {
        let terminal = try terminal()
        for id in ids {
            terminal.write(transmit(id, value: UInt8(truncatingIfNeeded: id)))
            terminal.write(place(id))
            terminal.write(placeholders(id))
        }
        terminal.write(Data(String(repeating: "x\r\n", count: lines).utf8))
        return terminal
    }

    /// What Core's first paint of the same screen holds: the placeholder cells, no image.
    private func paint(_ ids: [UInt32], scrolledBy lines: Int = 0) throws -> VTTerminal {
        let terminal = try terminal()
        for id in ids { terminal.write(placeholders(id)) }
        terminal.write(Data(String(repeating: "x\r\n", count: lines).utf8))
        return terminal
    }

    // MARK: Snapshot and restore

    func testRestoreIntoAnEmulatorWithOnlyPlaceholdersShowsTheSameImages() throws {
        let old = try live([31, 32])
        let expected = visible(old)
        XCTAssertEqual(expected.count, 4, "Two images of two placeholder rows each")
        let snapshot = old.snapshotImages()
        XCTAssertEqual(snapshot.images.map(\.id), [31, 32])
        XCTAssertEqual(snapshot.images.first?.placements.first?.columns, 4)
        XCTAssertEqual(snapshot.images.first?.placements.first?.rows, 2)

        let fresh = try paint([31, 32])
        XCTAssertEqual(visible(fresh), [], "The paint alone has the placeholder text and no image")
        var replies = 0
        fresh.onReply = { _ in replies += 1 }
        fresh.restoreImages(snapshot)
        XCTAssertEqual(visible(fresh), expected)
        XCTAssertEqual(replies, 0, "Nothing reaches Core")
    }

    func testRestoreShowsImagesThatScrolledIntoTheScrollback() throws {
        let old = try live([31], scrolledBy: 30)
        let snapshot = old.snapshotImages()
        XCTAssertEqual(snapshot.images.map(\.id), [31])
        let fresh = try paint([31], scrolledBy: 30)
        fresh.restoreImages(snapshot)
        old.scroll(by: -1000)
        fresh.scroll(by: -1000)
        let restored = visible(fresh)
        XCTAssertEqual(restored, visible(old))
        XCTAssertFalse(restored.isEmpty, "The scrolled-off placeholders show their image")
    }

    func testRestoreAtTheEndOfThePaintKeepsAChunkedTransmissionInTheRest() throws {
        let snapshot = try live([31]).snapshotImages()
        let fresh = try terminal()
        fresh.write(placeholders(31))
        XCTAssertTrue(fresh.isAtGround)
        fresh.restoreImages(snapshot)
        // The live tail: a new image transmitted in two chunks, placed, and shown.
        let body = pixels(2, 2, value: 90).base64EncodedString()
        let half = body.index(body.startIndex, offsetBy: 8)
        fresh.write(Data("\(Self.esc)_Ga=t,f=24,s=2,v=2,i=40,q=2,m=1;\(body[..<half])\(Self.esc)\\".utf8))
        fresh.write(Data("\(Self.esc)_Gm=0;\(body[half...])\(Self.esc)\\".utf8))
        fresh.write(place(40))
        fresh.write(placeholders(40))
        let images = visible(fresh)
        XCTAssertEqual(images.filter { $0.hasPrefix("31 ") }.count, 2, "The restored image is still there")
        XCTAssertEqual(images.filter { $0.hasPrefix("40 ") }.count, 2, "The chunked image completed")
    }

    func testALiveDirectPlacementInTheRestSurvivesTheRestore() throws {
        let snapshot = try live([31]).snapshotImages()
        let fresh = try terminal()
        fresh.write(placeholders(31))
        fresh.restoreImages(snapshot)
        let pixels = Data([255, 0, 0, 255, 0, 0])
        fresh.write(Data("\(Self.esc)_Ga=T,f=24,s=2,v=1,c=2,r=1,i=70,q=2;\(pixels.base64EncodedString())\(Self.esc)\\".utf8))
        let images = visible(fresh)
        XCTAssertTrue(images.contains { $0.hasPrefix("70 ") }, "The direct placement the program made after the paint")
        XCTAssertTrue(images.contains { $0.hasPrefix("31 ") })
    }

    func testAnImageTheRestRetransmitsWinsOverTheRestoredOne() throws {
        let snapshot = try live([31]).snapshotImages()
        let fresh = try terminal()
        fresh.write(placeholders(31))
        fresh.restoreImages(snapshot)
        // As Claude Code does: the image again, transmitted and placed in one command.
        let body = pixels(3, 3, value: 7).base64EncodedString()
        fresh.write(Data("\(Self.esc)_Ga=T,U=1,f=24,s=3,v=3,i=31,c=4,r=2,q=2;\(body)\(Self.esc)\\".utf8))
        let images = visible(fresh)
        XCTAssertFalse(images.isEmpty)
        XCTAssertTrue(images.allSatisfy { $0.contains("3x3") }, "The program's newer image replaced the restored one")
    }

    func testIdsAboveTwoToTheTwentyFourthRestore() throws {
        let id: UInt32 = 0x0100_0005
        let old = try terminal()
        old.write(transmit(id))
        old.write(place(id))
        old.write(placeholders(id))
        let expected = visible(old)
        XCTAssertEqual(expected.count, 2)
        let snapshot = old.snapshotImages()
        XCTAssertEqual(snapshot.images.map(\.id), [id])
        let fresh = try terminal()
        fresh.write(placeholders(id))
        fresh.restoreImages(snapshot)
        XCTAssertEqual(visible(fresh), expected)
    }

    func testPlacementIDsAndZeroSizesRoundTrip() throws {
        let old = try terminal()
        old.write(transmit(31))
        old.write(Data("\(Self.esc)_Ga=p,U=1,i=31,p=3,q=2\(Self.esc)\\".utf8))
        let record = try XCTUnwrap(old.snapshotImages().images.first)
        XCTAssertEqual(record.placements.map(\.placementID), [3])
        XCTAssertEqual([record.placements[0].columns, record.placements[0].rows], [0, 0])
        let bytes = String(decoding: VTTerminal.restoreSequence(for: TerminalImageSet(images: [record]), alternate: false), as: UTF8.self)
        XCTAssertTrue(bytes.contains("a=p,U=1,i=31,p=3,q=2"), "c and r are left out when zero: \(bytes.suffix(60))")
        XCTAssertFalse(bytes.contains(",c=0"))
        XCTAssertFalse(bytes.contains(",r=0"))
    }

    func testRestoreSequenceChunksAtFourThousandNinetySixAndSilencesReplies() throws {
        let record = TerminalImageRecord(id: 9, width: 100, height: 100, format: .rgb, pixels: pixels(100, 100),
                                         placements: [TerminalImagePlacement(placementID: 1, columns: 4, rows: 2)])
        let bytes = VTTerminal.restoreSequence(for: TerminalImageSet(images: [record]), alternate: false)
        let text = String(decoding: bytes, as: UTF8.self)
        let apcs = text.components(separatedBy: "\(Self.esc)_G").dropFirst().map { $0.components(separatedBy: ";") }
        XCTAssertEqual(apcs.count, 11, "30,000 bytes are 40,000 characters in ten chunks, then the placement")
        for chunk in apcs.dropLast() {
            XCTAssertLessThanOrEqual(chunk[1].replacingOccurrences(of: "\(Self.esc)\\", with: "").count, 4096)
            XCTAssertTrue(chunk[0].contains("q=2"), "Every chunk asks for no reply")
        }
        XCTAssertTrue(text.hasSuffix("a=p,U=1,i=9,p=1,c=4,r=2,q=2\(Self.esc)\\"))
    }

    func testRepliesAreDroppedOnlyInsideWithoutReplies() throws {
        let terminal = try terminal()
        var replies = 0
        terminal.onReply = { _ in replies += 1 }
        let body = pixels(2, 2).base64EncodedString()
        let loud = Data("\(Self.esc)_Ga=t,f=24,s=2,v=2,i=9;\(body)\(Self.esc)\\".utf8)
        terminal.withoutReplies { terminal.write(loud) }
        XCTAssertEqual(replies, 0)
        terminal.write(Data("\(Self.esc)_Ga=t,f=24,s=2,v=2,i=10;\(body)\(Self.esc)\\".utf8))
        XCTAssertGreaterThan(replies, 0, "The terminal still answers the program")
    }

    func testAnImageSetStaysInsideTheSharedStorageLimit() throws {
        XCTAssertEqual(KittyImageBudget.storageLimit, 32 * 1024 * 1024)
        let big = try terminal()
        // 3 MB each: more than libghostty's 10 MB default holds, less than the shared 32 MB.
        for id in UInt32(1)...8 {
            big.write(transmit(id, width: 1000, height: 1000))
            big.write(place(id))
        }
        XCTAssertEqual(big.snapshotImages().images.map(\.id), Array(1...8), "24 MB fit")
        for id in UInt32(9)...14 {
            big.write(transmit(id, width: 1000, height: 1000))
            big.write(place(id))
        }
        let snapshot = big.snapshotImages()
        XCTAssertLessThanOrEqual(snapshot.byteCount, Int(KittyImageBudget.storageLimit), "The oldest images made room")
        XCTAssertTrue(snapshot.images.contains { $0.id == 14 })
        XCTAssertFalse(snapshot.images.contains { $0.id == 1 })
        let trimmed = snapshot.trimmed(toBytes: 7_000_000)
        XCTAssertEqual(trimmed.images.count, 2, "Newest first when a smaller budget applies")
        XCTAssertEqual(trimmed.images.last?.id, 14)
    }

    // MARK: Alternate screen

    func testAlternateScreenImagesAreSnapshottedWithTheirScreenAndRestoredOnIt() throws {
        let old = try terminal()
        old.write(transmit(31)); old.write(place(31)); old.write(placeholders(31))
        old.write(Data("\(Self.esc)[?1049h".utf8))
        old.write(transmit(41)); old.write(place(41)); old.write(placeholders(41))
        XCTAssertTrue(old.isAlternateScreen)
        let snapshot = old.snapshotImages()
        XCTAssertTrue(old.isAlternateScreen, "Reading the primary screen leaves the emulator where it was")
        XCTAssertEqual(snapshot.images.map { [$0.id, $0.alternateScreen ? 1 : 0] }, [[31, 0], [41, 1]])

        // The new emulator is on the alternate screen too, as Core's paint puts it.
        let fresh = try terminal()
        fresh.write(placeholders(31))
        fresh.write(Data("\(Self.esc)[?1049h".utf8))
        fresh.write(placeholders(41))
        fresh.restoreImages(snapshot)
        XCTAssertTrue(fresh.isAlternateScreen)
        XCTAssertEqual(visible(fresh).map { String($0.prefix(2)) }, ["41", "41"], "The alternate screen shows its own image")
        fresh.write(Data("\(Self.esc)[?1049l".utf8))
        XCTAssertEqual(visible(fresh).map { String($0.prefix(2)) }, ["31", "31"], "The primary screen got its image back")
    }

    func testAlternateScreenImagesAreNotRestoredOnceTheProgramLeftIt() throws {
        let old = try terminal()
        old.write(Data("\(Self.esc)[?1049h".utf8))
        old.write(transmit(41)); old.write(place(41)); old.write(placeholders(41))
        let snapshot = old.snapshotImages()
        let fresh = try terminal()
        fresh.write(placeholders(41))
        fresh.restoreImages(snapshot)
        XCTAssertEqual(visible(fresh), [])
        XCTAssertFalse(fresh.isAlternateScreen)
    }

    // MARK: Parser boundary

    func testWriteToGroundStopsAfterTheByteThatEndsASequence() throws {
        let terminal = try terminal()
        XCTAssertTrue(terminal.isAtGround)
        XCTAssertEqual(terminal.writeToGround(Data("abc".utf8)).consumed, 0, "Already between sequences")
        terminal.write(Data("\(Self.esc)[3".utf8))
        XCTAssertFalse(terminal.isAtGround)
        XCTAssertEqual(terminal.writeToGround(Data("5".utf8)).reached, false, "A parameter byte ends nothing")
        let result = terminal.writeToGround(Data("1mXYZ".utf8))
        XCTAssertEqual(result.consumed, 2, "Up to and including the final byte of the CSI")
        XCTAssertTrue(result.reached)
        XCTAssertTrue(terminal.isAtGround)
    }

    func testAnAPCInProgressIsNotAGroundPoint() throws {
        let terminal = try terminal()
        terminal.write(Data("\(Self.esc)_Ga=t,f=24,s=2,v=2,i=5,q=2,m=1;AAAA".utf8))
        XCTAssertFalse(terminal.isAtGround)
        let result = terminal.writeToGround(Data("AAAA\(Self.esc)\\rest".utf8))
        XCTAssertEqual(result.consumed, 6)
        XCTAssertTrue(result.reached)
    }

    // MARK: Store

    func testStoreKeepsImagesThirtyMinutesFromTheDetach() {
        var store = CoreImageStore()
        let set = TerminalImageSet(images: [image(1, bytes: 12)])
        store.put(set, core: "c", terminal: "t1", now: 100)
        XCTAssertEqual(store.take(core: "c", terminal: "t1", now: 100 + 1799), set)
        XCTAssertNil(store.take(core: "c", terminal: "t1", now: 100 + 1799), "Taken once")
        store.put(set, core: "c", terminal: "t1", now: 100)
        XCTAssertNil(store.take(core: "c", terminal: "t1", now: 100 + 1800), "Older than 30 minutes")
        store.put(set, core: "c", terminal: "t2", now: 100)
        store.expire(now: 100 + 1800)
        XCTAssertTrue(store.isEmpty)
    }

    func testStoreDropsByTerminalTreeAndCore() {
        var store = CoreImageStore()
        let set = TerminalImageSet(images: [image(1, bytes: 12)])
        for terminal in ["t1", "t2", "t3"] { store.put(set, core: "c", terminal: terminal, now: 0) }
        store.put(set, core: "other", terminal: "t1", now: 0)
        store.drop(terminal: "t2")
        XCTAssertEqual(store.terminals, ["t1", "t3"])
        store.drop(notIn: ["t1"])
        XCTAssertEqual(store.terminals, ["t1"])
        store.drop(coreOtherThan: "c")
        XCTAssertNil(store.take(core: "other", terminal: "t1", now: 1))
        XCTAssertNotNil(store.take(core: "c", terminal: "t1", now: 1))
        store.put(set, core: "c", terminal: "t1", now: 0)
        store.put(TerminalImageSet(), core: "c", terminal: "t1", now: 0)
        XCTAssertTrue(store.isEmpty, "An empty set keeps nothing")
    }

    func testStoreEvictsTheOldestDetachFirstOverThePresentationBudget() {
        var store = CoreImageStore()
        let size = KittyImageBudget.presentationLimit / 4 + 1
        for (index, terminal) in ["t1", "t2", "t3", "t4", "t5"].enumerated() {
            store.put(TerminalImageSet(images: [image(UInt32(index), bytes: size)]), core: "c", terminal: terminal, now: TimeInterval(index))
        }
        XCTAssertLessThanOrEqual(store.byteCount, KittyImageBudget.presentationLimit)
        XCTAssertEqual(store.terminals, ["t3", "t4", "t5"], "The oldest detaches made room")
        store.evict(otherBytes: KittyImageBudget.presentationLimit - size)
        XCTAssertEqual(store.terminals, ["t5"], "Watchers' bytes count against the same budget")
    }

    private func image(_ id: UInt32, bytes: Int) -> TerminalImageRecord {
        TerminalImageRecord(id: id, width: bytes / 3, height: 1, format: .rgb, pixels: Data(count: bytes / 3 * 3), placements: [])
    }

    // MARK: Presentation (FakeCore)

    /// A presentation on two terminals whose first paint, from the second attach of `t1` on, holds the
    /// placeholder cells of image 31 (what Core's text-only paint of the screen looks like).
    private struct TimedOut: Error {}

    private final class Rig: @unchecked Sendable {
        let core: FakeCore
        let backend: CoreSessionBackend
        let presentation: CoreTerminalPresentation
        let surfaces = OSAllocatedUnfairLock(initialState: [HerdrSurface]())
        let clock = OSAllocatedUnfairLock(initialState: TimeInterval(1000))
        let attaches: OSAllocatedUnfairLock<[String: Int]>
        /// While set, a returning `t1`'s paint has its placeholders but never its `?9001` end.
        let unfinishedPaint: OSAllocatedUnfairLock<Bool>
        /// Images whose placeholders the returning `t1`'s paint holds, besides 31.
        let extraPaintIDs = OSAllocatedUnfairLock(initialState: [UInt32]())
        let drainHeld = OSAllocatedUnfairLock(initialState: false)
        let watchersHeld = OSAllocatedUnfairLock(initialState: false)
        /// Run once on the presentation's thread, where a pass has attached the tab's terminals and is about to start the watchers.
        let beforeWatchers = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
        var worker: Task<Void, Error>?

        /// A new presentation of the same backend and core, as a reconnect makes.
        convenience init(backendOf other: Rig, owner: CoreKittyImageTests) {
            self.init(focused: true, owner: owner, sharing: other)
        }

        init(focused: Bool, owner: CoreKittyImageTests, sharing other: Rig? = nil, watches: Bool = false, terminals: Int = 2, claude: Bool = false) {
            core = other?.core ?? FakeCore()
            attaches = other?.attaches ?? OSAllocatedUnfairLock(initialState: [String: Int]())
            unfinishedPaint = other?.unfinishedPaint ?? OSAllocatedUnfairLock(initialState: false)
            core.terminals = (1...terminals).map {
                CoreTerminal(address: "t\($0)", status: claude ? CoreStatus(state: "idle", app: "claude-code", msg: nil, title: nil) : nil)
            }
            let core = core
            backend = other?.backend ?? CoreSessionBackend(target: .local(hc: "/fake/hc", session: "kitty"),
                                                           makeTransport: { _ in core.connect() })
            presentation = CoreTerminalPresentation(backend: backend)
            let extraPaintIDs = extraPaintIDs
            // Rendered here: the paint closure runs on Core's thread and must not touch the test case.
            let rendered = Dictionary(uniqueKeysWithValues: [31, 51].map { (UInt32($0), owner.placeholders(UInt32($0))) })
            let paintWithImage: @Sendable () -> Data = {
                Data("\(CoreKittyImageTests.esc)[!p".utf8) + rendered[31]!
                    + extraPaintIDs.withLock { $0 }.reduce(Data()) { $0 + rendered[$1]! }
                    + Data("\(CoreKittyImageTests.esc)[?9001l".utf8)
            }
            let unfinished = Data("\(CoreKittyImageTests.esc)[!p".utf8) + owner.placeholders(31)
            let plain = Data("\(CoreKittyImageTests.esc)[!p\(CoreKittyImageTests.esc)[?9001l".utf8)
            core.initialPaintForAttach = { [attaches, unfinishedPaint] params in
                let terminal = params["terminal"] as? String ?? ""
                let count = attaches.withLock { counts -> Int in counts[terminal, default: 0] += 1; return counts[terminal]! }
                guard terminal == "t1", count > 1 else { return plain }
                return unfinishedPaint.withLock { $0 } ? unfinished : paintWithImage()
            }
            presentation.imageClock = { [clock] in clock.withLock { $0 } }
            presentation.watchesImages = watches
            let drainHeld = drainHeld, watchersHeld = watchersHeld, beforeWatchers = beforeWatchers
            presentation.watchersHeld = {
                beforeWatchers.withLock { action in defer { action = nil }; return action }?()
                return watchersHeld.withLock { $0 }
            }
            presentation.drainHeld = { drainHeld.withLock { $0 } }
            presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: focused)
            presentation.focus(tabID: "tab-t1")
        }

        /// The `terminal.attach` calls for `terminal`, in order.
        func attachCalls(_ terminal: String) -> [[String: Any]] {
            core.lock.withLock { core.calls.filter { $0.method == "terminal.attach" && $0.params["terminal"] as? String == terminal }.map(\.params) }
        }

        /// The channels of the watchers' attaches, of `terminal` or of any, in the order they attached.
        func observerChannels(of terminal: String? = nil) -> [UInt32] { channels(watching: true, of: terminal) }

        /// The channels of the window's own attaches of `terminal`, in the order they attached.
        func windowChannels(of terminal: String) -> [UInt32] { channels(watching: false, of: terminal) }

        /// A watcher and the tab the window goes to attach in either order, so a channel is found by its call and not by its place.
        private func channels(watching: Bool, of terminal: String?) -> [UInt32] {
            // Attach order is the channel order of the server.
            let calls = core.lock.withLock { core.calls.filter { $0.method == "terminal.attach" } }
            return zip(calls, channels()).filter { call, _ in
                (call.params["observe"] as? Bool == true && call.params["history"] as? Int == 0) == watching
                    && (terminal == nil || call.params["terminal"] as? String == terminal)
            }.map(\.1)
        }

        func frames(on channel: UInt32, _ kind: CoreFrameKind? = nil) -> [CoreFrame] {
            (server?.recordedFrames() ?? []).filter { $0.channel == channel && (kind == nil || $0.kind == kind) }
        }

        func start() {
            let presentation = presentation, surfaces = surfaces
            worker = Task.detached {
                try presentation.run(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                     onReady: {}, onSurface: { surface in surfaces.withLock { $0.append(surface) } },
                                     onAgents: nil, onClipboard: nil)
            }
        }

        func stop() async {
            presentation.cancel()
            _ = try? await worker?.value
        }

        var server: FakeCoreServer? { core.lock.withLock { core.connections.last } }
        func channels() -> [UInt32] {
            let server = server
            return core.lock.withLock { server?.attachChannels ?? [] }
        }

        func wait(_ what: String, timeout: TimeInterval = 5, until condition: @Sendable () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() {
                guard Date() < deadline else {
                    XCTFail("timed out waiting for \(what)")
                    throw TimedOut()
                }
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        func surfaces(of terminal: String, after mark: Int = 0) -> [HerdrSurface] {
            surfaces.withLock { Array($0.dropFirst(mark)) }.filter { $0.paneIDs == [terminal] }
        }
    }

    /// The program draws image 31 in `t1`, the window goes to `t2` and comes back.
    @MainActor
    private func leaveAndReturn(_ rig: Rig, while away: () async throws -> Void = {}) async throws -> [HerdrSurface] {
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        let live = transmit(31) + place(31) + placeholders(31)
        rig.server?.send(live, on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        rig.presentation.focus(tabID: "tab-t2")
        try await rig.wait("t2") { rig.channels().count == 2 && !rig.surfaces(of: "t2").isEmpty }
        try await away()
        let mark = rig.surfaces.withLock { $0.count }
        rig.presentation.focus(tabID: "tab-t1")
        try await rig.wait("t1 again") { rig.channels().count == 3 && !rig.surfaces(of: "t1", after: mark).isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        return rig.surfaces(of: "t1", after: mark)
    }

    @MainActor
    func testTheImageIsOnTheFirstSurfaceAfterLeavingAndReturning() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        let again = try await leaveAndReturn(rig)
        XCTAssertEqual(again.first?.graphics.count, 2, "Restored before the frame of the same drain pass")
        XCTAssertTrue(again.allSatisfy { $0.graphics.count == 2 }, "Never a surface of placeholders without their image")
        let frames: [CoreFrame] = rig.server?.recordedFrames() ?? []
        let replies = frames.filter { $0.kind == .automaticInput || ($0.kind == .data && $0.channel != 0) }
        XCTAssertTrue(replies.isEmpty, "Restoring answers nothing to Core")
        let counts = rig.presentation.ptyByteCounts
        XCTAssertEqual(counts.drained, counts.received, "Restore bytes are not Core's output")
        await rig.stop()
    }

    /// #483: a deeper attach that takes the pane's place carries the image the displayed attachment shows, and keys typed
    /// before the switch go out on the old stream and those typed after it on the new one, each once and in order.
    @MainActor
    func testADeeperAttachKeepsTheImageAndTheKeysGoToTheStreamThatIsShown() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        let rendered = placeholders(31)
        let (deepPaint, plain) = paintsWithAnImage(rendered)
        rig.core.update {
            $0.initialPaintForAttach = { params in (params["history"] as? Int ?? 0) >= CoreFindWidening.history ? deepPaint : plain }
        }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        rig.drainHeld.withLock { $0 = true }
        rig.presentation.widenHistory(in: "t1")
        try await rig.wait("the candidate") { rig.channels().count == 2 && rig.presentation.wideningPanes == ["t1"] }
        XCTAssertTrue(rig.presentation.sendInput(.text("a"), to: "t1"))
        let mark = rig.surfaces.withLock { $0.count }
        rig.drainHeld.withLock { $0 = false }
        rig.presentation.nudge()
        try await rig.wait("the switch") { (rig.presentation.searchedLines(in: "t1") ?? 0) > 2000 }
        XCTAssertTrue(rig.presentation.sendInput(.text("b"), to: "t1"))
        try await Task.sleep(for: .milliseconds(150))
        let after = rig.surfaces(of: "t1", after: mark)
        XCTAssertFalse(after.isEmpty)
        XCTAssertTrue(after.allSatisfy { $0.graphics.count == 2 }, "The image is on every surface after the switch")
        let channels = rig.channels()
        let typed = (rig.server?.recordedFrames() ?? []).filter { $0.kind == .data && $0.channel != 0 }
            .compactMap { frame -> String? in
                let text = String(decoding: frame.payload, as: UTF8.self)
                return text == "a" || text == "b" ? "\(frame.channel):\(text)" : nil
            }
        XCTAssertEqual(typed, ["\(channels[0]):a", "\(channels[1]):b"])
        await rig.stop()
    }

    /// #536: the surface published in the pass of the switch shows the new attachment, text and image, not an empty pane. The candidate is
    /// released long after the last surface, as by a ⌘F in a quiet terminal, so nothing puts that surface off.
    @MainActor
    func testTheSurfaceOfTheSwitchHasTheTextAndTheImage() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        try await switchWithAnImage(rig)
        await rig.stop()
    }

    /// #536: the image can go in only between sequences, so a candidate whose output stops inside one takes the pane's place when the
    /// rest arrives, and not before.
    @MainActor
    func testASwitchInsideASequenceWaitsForItsRest() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        try await switchWithAnImage(rig, unfinished: "\(Self.esc)[3") {
            // Passes run meanwhile; the wait for the rest is a second long.
            try await Task.sleep(for: .milliseconds(50))
            rig.server?.send(Data("1m".utf8), on: rig.channels()[1])
        }
        await rig.stop()
    }

    /// The pictures of a terminal with 3,000 lines: with all of them and an image's placeholders after the last, and with the
    /// screen alone, before the program drew the image.
    private func paintsWithAnImage(_ image: Data, unfinished: String = "") -> (deep: Data, shallow: Data) {
        let lines = (0..<3000).map { "line \($0)" }, end = Data("\(Self.esc)[?9001l".utf8)
        func paint(history: Int) -> Data {
            FakeCore.paint(history: lines.dropLast(15).suffix(history), screen: lines.suffix(15), finished: false)
        }
        return (paint(history: 3000) + image + end + Data(unfinished.utf8), paint(history: 0) + end)
    }

    /// An image whose place is only in the history shows after the switch: the first attachment has its pixels and nowhere to
    /// put them.
    @MainActor
    func testAnImageOnlyInTheHistoryIsThereAfterASwitch() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        let lines = (0..<3000).map { "line \($0)" }, after = (0..<40).map { "after \($0)" }
        let drawn = String(decoding: placeholders(31), as: UTF8.self).components(separatedBy: "\r\n").dropLast()
        let deep = FakeCore.paint(lines: lines + drawn + after, history: 3100)
        let shallow = FakeCore.paint(lines: after, history: 0)
        rig.core.update {
            $0.initialPaintForAttach = { params in (params["history"] as? Int ?? 0) >= CoreFindWidening.history ? deep : shallow }
        }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31), on: rig.channels()[0])
        try await rig.wait("the image is in the emulator") { rig.presentation.withEmulator("t1") { !$0.snapshotImages().isEmpty } == true }
        rig.presentation.widenHistory(in: "t1")
        try await rig.wait("the switch") { (rig.presentation.searchedLines(in: "t1") ?? 0) > 2000 }
        for _ in 0..<2 {
            XCTAssertTrue(rig.presentation.sendInput(.mouse(.init(kind: .scrollUp, column: 0, row: 0, modifiers: 0, lines: 10)), to: "t1"))
        }
        try await rig.wait("the image in the history") { rig.surfaces(of: "t1").last?.graphics.isEmpty == false }
        await rig.stop()
    }

    /// `t1` shows image 31 and is attached again with 3,000 lines and that image, followed by `unfinished`. Every surface after the
    /// candidate's release must have the image, and those of the new attachment also its text.
    @MainActor
    private func switchWithAnImage(_ rig: Rig, unfinished: String = "", then finish: () async throws -> Void = {}) async throws {
        let (deepPaint, plain) = paintsWithAnImage(placeholders(31), unfinished: unfinished)
        rig.core.update {
            $0.initialPaintForAttach = { params in (params["history"] as? Int ?? 0) >= CoreFindWidening.history ? deepPaint : plain }
        }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        rig.drainHeld.withLock { $0 = true }
        rig.presentation.widenHistory(in: "t1")
        try await rig.wait("the candidate") { rig.presentation.wideningPanes == ["t1"] }
        // Longer than the time between two surfaces.
        try await Task.sleep(for: .milliseconds(50))
        let mark = rig.surfaces.withLock { $0.count }
        rig.drainHeld.withLock { $0 = false }
        rig.presentation.nudge()
        try await finish()
        let deep: @Sendable (HerdrSurface) -> Bool = { ($0.paneScrollback["t1"]?.totalRows ?? 0) > 2000 }
        try await rig.wait("a surface of the new attachment") { rig.surfaces(of: "t1", after: mark).contains(where: deep) }
        try await Task.sleep(for: .milliseconds(50))
        let after = rig.surfaces(of: "t1", after: mark)
        XCTAssertTrue(after.allSatisfy { $0.graphics.count == 2 }, "The image is on every surface")
        XCTAssertTrue(after.filter(deep).allSatisfy { surface in
            surface.cells.rows.contains { $0.map(\.symbol).joined().hasPrefix("line 2999") }
        }, "and the text on every surface of the new attachment")
    }

    @MainActor
    func testTheImageDoesNotComeBackAfterThirtyMinutes() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        let again = try await leaveAndReturn(rig) { rig.clock.withLock { $0 += CoreImageStore.retention + 1 } }
        XCTAssertFalse(again.isEmpty)
        XCTAssertTrue(again.allSatisfy { $0.graphics.isEmpty }, "Older than 30 minutes: the placeholders stay black")
        await rig.stop()
    }

    @MainActor
    func testTheImageComesBackWithinThirtyMinutes() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        let again = try await leaveAndReturn(rig) { rig.clock.withLock { $0 += CoreImageStore.retention - 60 } }
        XCTAssertEqual(again.first?.graphics.count, 2)
        await rig.stop()
    }

    @MainActor
    func testARestartedTerminalDropsItsImages() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        let again = try await leaveAndReturn(rig) {
            rig.server?.emit(type: "restarted", terminal: "t1")
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(again.isEmpty)
        XCTAssertTrue(again.allSatisfy { $0.graphics.isEmpty }, "The program there is not the one that drew them")
        await rig.stop()
    }

    @MainActor
    func testAnInPlaceReattachKeepsTheImages() async throws {
        // An observer (a window behind others) becomes the active viewer: the same terminal attaches
        // again in place, and its images go straight to the new attachment.
        let rig = Rig(focused: false, owner: self)
        defer { Task { await rig.stop() } }
        rig.start()
        try await rig.wait("observer attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        let mark = rig.surfaces.withLock { $0.count }
        rig.presentation.updateHost(theme: WoolooTheme.named(WoolooTheme.fallbackID)!, focused: true)
        try await rig.wait("the active attach") { rig.channels().count == 2 }
        try await Task.sleep(for: .milliseconds(200))
        let after = rig.surfaces(of: "t1", after: mark)
        XCTAssertFalse(after.isEmpty)
        XCTAssertTrue(after.allSatisfy { $0.graphics.count == 2 }, "No surface without the image across the handoff")
        await rig.stop()
    }

    // MARK: Corrections (review of e8e5f50)

    @MainActor
    func testAPaintThatNeverEndsStillGetsItsImagesOnceItsDeadlinePassed() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        rig.unfinishedPaint.withLock { $0 = true }
        _ = try await leaveAndReturn(rig)
        try await rig.wait("the restore after the deadline") { rig.surfaces(of: "t1").last?.graphics.count == 2 }
        let replies = (rig.server?.recordedFrames() ?? []).filter { $0.kind == .automaticInput || ($0.kind == .data && $0.channel != 0) }
        XCTAssertTrue(replies.isEmpty)
        await rig.stop()
    }

    /// The image is on screen, the connection ends, and a new presentation of the same backend
    /// (as the store's reconnect loop makes) connects to a core with `coreID`.
    @MainActor
    private func reconnect(_ rig: Rig, coreID: String, cancelFirst: Bool = false) async throws -> [HerdrSurface] {
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        if cancelFirst { rig.presentation.cancel() } else { rig.server?.close() }
        _ = try? await rig.worker?.value
        rig.core.coreID = coreID
        let next = Rig(backendOf: rig, owner: self)
        defer { Task { await next.stop() } }
        next.start()
        try await next.wait("the attach after reconnecting") { !next.surfaces(of: "t1").isEmpty }
        try await Task.sleep(for: .milliseconds(150))
        return next.surfaces(of: "t1")
    }

    @MainActor
    func testTheImagesSurviveALostConnectionToTheSameCore() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        let again = try await reconnect(rig, coreID: "0123456789abcdef")
        XCTAssertEqual(again.first?.graphics.count, 2)
    }

    @MainActor
    func testTheImagesDoNotGoToAnotherCore() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        let again = try await reconnect(rig, coreID: "fedcba9876543210")
        XCTAssertFalse(again.isEmpty)
        XCTAssertTrue(again.allSatisfy { $0.graphics.isEmpty })
    }

    @MainActor
    func testImagesSurviveACancelBecauseTheWindowOnlySwitchedConnection() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        let again = try await reconnect(rig, coreID: "0123456789abcdef", cancelFirst: true)
        XCTAssertEqual(again.first?.graphics.count, 2, "cancel() is also a window showing another connection")
    }

    @MainActor
    func testReleasingTheBackendFreesTheImages() async throws {
        weak var box: CoreImageStoreBox?
        do {
            let rig = Rig(focused: true, owner: self)
            box = rig.backend.imageBox
            rig.start()
            try await rig.wait("first attach") { rig.channels().count == 1 }
            rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
            try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
            rig.presentation.cancel()
            _ = try? await rig.worker?.value
            XCTAssertFalse(box?.withStore { $0.isEmpty } ?? true, "Kept while the backend lives")
            await rig.stop()
        }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(box, "No explicit discard: the images go with the backend")
    }

    func testPutDropsWhatIsAlreadyTooOld() {
        var store = CoreImageStore()
        store.put(TerminalImageSet(images: [image(1, bytes: 300)]), core: "c", terminal: "old", now: 0)
        store.put(TerminalImageSet(images: [image(2, bytes: 300)]), core: "c", terminal: "new", now: CoreImageStore.retention + 1)
        XCTAssertEqual(store.terminals, ["new"], "A paused presentation's store expires on the next put")
    }

    @MainActor
    func testHidingAndShowingTheTerminalPanelKeepsTheImages() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        rig.presentation.setTerminalPanelVisible(false)
        try await Task.sleep(for: .milliseconds(100))
        let mark = rig.surfaces.withLock { $0.count }
        rig.presentation.setTerminalPanelVisible(true)
        try await rig.wait("the panel back") { !rig.surfaces(of: "t1", after: mark).isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        let after = rig.surfaces(of: "t1", after: mark)
        XCTAssertEqual(after.first?.graphics.count, 2)
        await rig.stop()
    }

    @MainActor
    func testARestartedEventClearsImagesThatWereNotYetRestored() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        rig.unfinishedPaint.withLock { $0 = true }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        rig.presentation.focus(tabID: "tab-t2")
        try await rig.wait("t2") { rig.channels().count == 2 && !rig.surfaces(of: "t2").isEmpty }
        let mark = rig.surfaces.withLock { $0.count }
        rig.presentation.focus(tabID: "tab-t1")
        // The attach's paint has no end: its images wait for the deadline, and the event comes first.
        try await rig.wait("t1 again") { rig.channels().count >= 3 }
        rig.server?.emit(type: "restarted", terminal: "t1")
        try await Task.sleep(for: .milliseconds(800))
        let after = rig.surfaces(of: "t1", after: mark)
        XCTAssertFalse(after.isEmpty)
        XCTAssertTrue(after.allSatisfy { $0.graphics.isEmpty }, "Images of the program that is gone are never restored")
        await rig.stop()
    }

    func testReadingThePrimaryScreenLeavesTheCursorAndPendingWrapAlone() throws {
        func scene() throws -> VTTerminal {
            let emulator = try terminal()
            emulator.write(transmit(31)); emulator.write(place(31)); emulator.write(placeholders(31))
            emulator.write(Data("\(Self.esc)[?1049h".utf8))
            emulator.write(transmit(41)); emulator.write(place(41)); emulator.write(placeholders(41))
            // On the last column with a wrap pending.
            emulator.write(Data("\(Self.esc)[5;1H".utf8 + Array(repeating: UInt8(ascii: "a"), count: 80)))
            return emulator
        }
        let reference = try scene(), snapshotted = try scene()
        XCTAssertEqual(snapshotted.frame()?.cursor, reference.frame()?.cursor)
        _ = snapshotted.snapshotImages()
        XCTAssertEqual(snapshotted.frame()?.cursor, reference.frame()?.cursor)
        // The next character shows whether a wrap was still pending: it lands on the next line.
        reference.write(Data("Z".utf8)); snapshotted.write(Data("Z".utf8))
        XCTAssertEqual(snapshotted.frame()?.cursor, reference.frame()?.cursor)
        XCTAssertTrue(snapshotted.isAlternateScreen)
    }

    // MARK: Watcher (commit 2)

    /// The program draws image 31 in `t1`, and the window goes to `t2`, which starts t1's watcher: its channel. With `watcherFirst` the
    /// window goes there while a pass is under way, so that the watcher attaches before `t2` does. Otherwise either may be first.
    @MainActor
    private func leaveWatched(_ rig: Rig, watcherFirst: Bool = false) async throws -> UInt32 {
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        let presentation = rig.presentation
        if watcherFirst {
            rig.beforeWatchers.withLock { $0 = { presentation.focus(tabID: "tab-t2") } }
        } else {
            presentation.focus(tabID: "tab-t2")
        }
        try await rig.wait("the watcher") { rig.observerChannels(of: "t1").count == 1 && !rig.surfaces(of: "t2").isEmpty }
        let watcher = rig.observerChannels(of: "t1")[0]
        try await rig.wait("the old stream closed") { !rig.frames(on: rig.channels()[0], .close).isEmpty }
        return watcher
    }

    @MainActor
    private func returnToT1(_ rig: Rig, channels count: Int = 4) async throws -> [HerdrSurface] {
        let mark = rig.surfaces.withLock { $0.count }
        rig.presentation.focus(tabID: "tab-t1")
        try await rig.wait("t1 again") { rig.channels().count >= count && !rig.surfaces(of: "t1", after: mark).isEmpty }
        try await Task.sleep(for: .milliseconds(150))
        return rig.surfaces(of: "t1", after: mark)
    }

    @MainActor
    func testTheWatcherObservesWithoutHistoryOrResizesAndSendsNothing() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        let calls = rig.attachCalls("t1")
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[1]["observe"] as? Bool, true)
        XCTAssertEqual(calls[1]["history"] as? Int, 0)
        XCTAssertNil(calls[1]["resize_notifications"])
        XCTAssertNil(calls[1]["display"])
        rig.server?.send(Data("noise".utf8), on: watcher)
        try await Task.sleep(for: .milliseconds(150))
        let kinds = Set(rig.frames(on: watcher).map(\.kind))
        XCTAssertTrue(kinds.isSubset(of: [.credit]), "RESIZE, FOCUS, input and replies never go out: \(kinds)")
        await rig.stop()
    }

    @MainActor
    func testAnImageDrawnWhileAwayComesBack() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        // Core's paint of the screen on return holds the placeholders of both images, and neither image.
        rig.extraPaintIDs.withLock { $0 = [51] }
        rig.server?.send(Data("text".utf8) + transmit(51) + place(51) + Data("more".utf8), on: watcher)
        try await Task.sleep(for: .milliseconds(150))
        let again = try await returnToT1(rig)
        XCTAssertEqual(again.first?.graphics.count, 4, "The image drawn while away is restored with the older one")
        XCTAssertTrue(again.allSatisfy { $0.graphics.count == 4 })
        await rig.stop()
    }

    /// Starting a watcher waits for Core: the tab the window went to comes first (#561).
    @MainActor
    func testTheNextTabIsNotKeptWaitingByAWatcher() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        rig.core.update { $0.holdReplyIf = { $0.method == "terminal.attach" } }
        rig.presentation.focus(tabID: "tab-t2")
        try await rig.wait("t2 is asked for") { rig.attachCalls("t2").count == 1 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(rig.observerChannels(of: "t1"), [])
        rig.server?.releaseReplies()
        try await rig.wait("t2, while the watcher waits") { !rig.surfaces(of: "t2").isEmpty && rig.observerChannels(of: "t1").count == 1 }
        rig.core.update { $0.holdReplyIf = nil }
        rig.server?.releaseReplies()
        try await rig.wait("the old stream closed") { !rig.frames(on: rig.channels()[0], .close).isEmpty }
        await rig.stop()
    }

    /// The window left `t1` while a pass was under way, so its watcher attached before the tab the window went to (#544).
    @MainActor
    func testTheImagesStayWhenTheWatcherAttachesBeforeTheNextTab() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig, watcherFirst: true)
        XCTAssertEqual(rig.channels().count, 3)
        XCTAssertEqual(rig.channels()[1], watcher, "This is the order the test is about")
        XCTAssertEqual(rig.windowChannels(of: "t2"), [rig.channels()[2]])
        rig.extraPaintIDs.withLock { $0 = [51] }
        rig.server?.send(transmit(51) + place(51), on: watcher)
        try await Task.sleep(for: .milliseconds(150))
        let kinds = Set(rig.frames(on: watcher).map(\.kind))
        XCTAssertTrue(kinds.isSubset(of: [.credit]), "Only the window's own stream sends focus: \(kinds)")
        let again = try await returnToT1(rig)
        XCTAssertEqual(again.first?.graphics.count, 4)
        XCTAssertTrue(again.allSatisfy { $0.graphics.count == 4 })
        await rig.stop()
    }

    @MainActor
    func testAnImageDeletedWhileAwayStaysGone() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        rig.server?.send(Data("\(Self.esc)_Ga=d,d=I,i=31,q=2\(Self.esc)\\".utf8), on: watcher)
        try await Task.sleep(for: .milliseconds(150))
        let again = try await returnToT1(rig)
        XCTAssertFalse(again.isEmpty)
        XCTAssertTrue(again.allSatisfy { $0.graphics.isEmpty })
        await rig.stop()
    }

    @MainActor
    func testTheWatcherClosesOnceTheNewPaintIsOver() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        XCTAssertTrue(rig.frames(on: watcher, .close).isEmpty, "Still watching while away")
        let again = try await returnToT1(rig)
        XCTAssertEqual(again.first?.graphics.count, 2)
        try await rig.wait("the watcher closed") { !rig.frames(on: watcher, .close).isEmpty }
        await rig.stop()
    }

    @MainActor
    func testTheWatcherIsAttachedBeforeTheWindowsOwnStreamCloses() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        rig.core.holdReplyIf = { call in
            call.method == "terminal.attach" && call.params["observe"] as? Bool == true && call.params["history"] as? Int == 0
                && call.params["terminal"] as? String == "t1"
        }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        rig.presentation.focus(tabID: "tab-t2")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(rig.frames(on: rig.channels()[0], .close).isEmpty, "The old stream stays while the watcher's attach is pending")
        rig.core.holdReplyIf = nil
        rig.server?.releaseReplies()
        try await rig.wait("the old stream closed") { !rig.frames(on: rig.channels()[0], .close).isEmpty }
        XCTAssertGreaterThanOrEqual(rig.attachCalls("t1").count, 2)
        await rig.stop()
    }

    @MainActor
    func testTheWatcherGivesWayAfterThirtyMinutes() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        rig.clock.withLock { $0 += CoreImageStore.retention + 1 }
        rig.presentation.focus(tabID: "tab-t2")
        rig.presentation.resize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
        try await rig.wait("the watcher closed") { !rig.frames(on: watcher, .close).isEmpty }
        let again = try await returnToT1(rig, channels: 4)
        XCTAssertTrue(again.allSatisfy { $0.graphics.isEmpty })
        await rig.stop()
    }

    @MainActor
    func testARestartedTerminalClosesItsWatcher() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        rig.server?.emit(type: "restarted", terminal: "t1")
        try await rig.wait("the watcher closed") { !rig.frames(on: watcher, .close).isEmpty }
        let again = try await returnToT1(rig)
        XCTAssertTrue(again.allSatisfy { $0.graphics.isEmpty })
        await rig.stop()
    }

    @MainActor
    func testAWatcherCreditsItsBytesBackAndStopsAtTheRateGuard() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        let chunk = Data(repeating: UInt8(ascii: "x"), count: 400_000)
        for _ in 0..<12 {
            rig.clock.withLock { $0 += 0.3 }
            rig.server?.send(chunk, on: watcher)
            try await Task.sleep(for: .milliseconds(30))
        }
        let server = rig.server
        try await rig.wait("credit returned") { (rig.core.lock.withLock { server?.credits[watcher] } ?? 0) > 0 }
        try await rig.wait("the guard closed it") { !rig.frames(on: watcher, .close).isEmpty }
        // What it had stays for the return: the terminal is just no longer watched.
        let again = try await returnToT1(rig)
        XCTAssertEqual(again.first?.graphics.count, 2)
        await rig.stop()
    }

    @MainActor
    func testNoMoreThanEightWatchersAtOnce() async throws {
        let rig = Rig(focused: true, owner: self, watches: true, terminals: 10, claude: true)
        defer { Task { await rig.stop() } }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        try await rig.wait("t1 on screen") { !rig.surfaces(of: "t1").isEmpty }
        for index in 2...10 {
            rig.presentation.focus(tabID: "tab-t\(index)")
            try await rig.wait("t\(index)") { !rig.surfaces(of: "t\(index)").isEmpty }
            try await Task.sleep(for: .milliseconds(120))
        }
        try await rig.wait("a watcher for each terminal left") { rig.observerChannels().count == 9 }
        try await Task.sleep(for: .milliseconds(300))
        let watchers = rig.observerChannels()
        XCTAssertEqual(watchers.count, 9, "Every terminal that was left had a watcher started")
        let open = watchers.filter { rig.frames(on: $0, .close).isEmpty }
        XCTAssertLessThanOrEqual(open.count, 8)
        await rig.stop()
    }

    @MainActor
    func testAnImageInTheInboxWhenTheDrainIsHeldIsKept() async throws {
        let rig = Rig(focused: true, owner: self)
        defer { Task { await rig.stop() } }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        let before = rig.presentation.ptyByteCounts.received
        rig.drainHeld.withLock { $0 = true }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the bytes") { rig.presentation.ptyByteCounts.received > before }
        // The connection counts a frame before it hands it to the presentation's inbox.
        try await Task.sleep(for: .milliseconds(150))
        rig.presentation.focus(tabID: "tab-t2")
        try await Task.sleep(for: .milliseconds(100))
        rig.drainHeld.withLock { $0 = false }
        rig.presentation.resize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
        try await rig.wait("t2") { rig.channels().count == 2 && !rig.surfaces(of: "t2").isEmpty }
        let mark = rig.surfaces.withLock { $0.count }
        rig.presentation.focus(tabID: "tab-t1")
        try await rig.wait("t1 again") { rig.channels().count == 3 && !rig.surfaces(of: "t1", after: mark).isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(rig.surfaces(of: "t1", after: mark).first?.graphics.count, 2, "The image only the inbox held is in the snapshot")
        await rig.stop()
    }

    // MARK: Scanner and headless emulator

    private func scanned(_ chunks: [Data], controls: Bool = false) -> [UInt8] {
        var scanner = CoreImageScanner()
        scanner.forwardsScreenControls = controls
        var out: [UInt8] = []
        for chunk in chunks { scanner.scan(chunk, into: &out) }
        return out
    }

    func testTheScannerKeepsOnlyKittyCommandsWhateverTheSplit() {
        let apc = transmit(7) + place(7)
        let stream = Data("hello \(Self.esc)[31mred\(Self.esc)[0m ".utf8) + apc + Data("tail\(Self.esc)_Xother\(Self.esc)\\ end".utf8)
        let whole = scanned([stream])
        XCTAssertEqual(Data(whole), apc, "Text, SGR and other APCs are dropped")
        for cut in 0...stream.count {
            XCTAssertEqual(scanned([stream.prefix(cut), stream.dropFirst(cut)]), whole, "Split at \(cut)")
        }
        // Byte by byte, too.
        XCTAssertEqual(scanned(stream.map { Data([$0]) }), whole)
    }

    func testTheScannerEndsACommandWithTheC1TerminatorAndOnlyInsideOne() {
        let c1 = Data("\(Self.esc)_Ga=d,d=I,i=3,q=2".utf8) + Data([0x9c])
        XCTAssertEqual(Data(scanned([Data([0xc3, 0x9c]) + c1])), c1, "0x9c outside a command is a UTF-8 continuation byte")
        XCTAssertEqual(scanned([Data([0xc3, 0x9f, 0xc3, 0x9c])]), [])
    }

    func testEveryC1ByteButStCancelsACommand() {
        for byte in UInt8(0x80)...UInt8(0x9f) {
            let out = scanned([Data("\(Self.esc)_Ga=t,i=1;AA".utf8) + Data([byte]) + Data("BB\(Self.esc)\\".utf8)])
            if byte == 0x9c {
                XCTAssertEqual(out.last, 0x9c, "ST ends it")
                XCTAssertFalse(out.contains(0x18))
            } else {
                XCTAssertEqual(out.last, 0x18, "0x\(String(byte, radix: 16)) cancels it")
                XCTAssertFalse(out.contains(UInt8(ascii: "B")), "Nothing of the cancelled command's rest goes on")
            }
        }
    }

    func testTheScannerCancelsACommandTheWayLibghosttyDoes() {
        for cancel: UInt8 in [0x18, 0x1a] {
            let stream = Data("\(Self.esc)_Ga=t,i=1;AAAA".utf8) + Data([cancel]) + Data("text".utf8)
            XCTAssertEqual(scanned([stream]).last, 0x18, "The forwarded command is aborted again")
        }
        let interrupted = Data("\(Self.esc)_Ga=t,i=1;AA\(Self.esc)[31mx".utf8)
        XCTAssertEqual(scanned([interrupted]).last, 0x18, "An ESC that is not ST cancels it")
    }

    func testTheScannerForwardsScreenSwitchesResetsAndEraseOnlyWhenAsked() {
        let stream = Data("\(Self.esc)[?1049h\(Self.esc)[?25l\(Self.esc)[2J\(Self.esc)c\(Self.esc)[?47l\(Self.esc)[H".utf8)
        XCTAssertEqual(scanned([stream]), [])
        XCTAssertEqual(String(decoding: scanned([stream], controls: true), as: UTF8.self),
                       "\(Self.esc)[?1049h\(Self.esc)[2J\(Self.esc)c\(Self.esc)[?47l")
        var scanner = CoreImageScanner()
        var out: [UInt8] = []
        scanner.scan(Data("\(Self.esc)[?1049h".utf8), into: &out)
        XCTAssertTrue(scanner.alternateScreen)
    }

    func testAHeadlessEmulatorSeededWithTheSnapshotFollowsTheLiveOne() throws {
        let live = try terminal()
        live.write(transmit(31)); live.write(place(31)); live.write(placeholders(31))
        let seed = live.snapshotImages()
        let headless = try terminal()
        headless.restoreImages(seed)
        // What happens while away: noise, a retransmission with other pixels, a new image, a delete.
        let away = Data("noise \(Self.esc)[31m".utf8) + transmit(31, value: 90) + place(31)
            + transmit(52) + place(52) + Data("more".utf8)
            + Data("\(Self.esc)_Ga=d,d=I,i=52,q=2\(Self.esc)\\".utf8) + transmit(61, width: 3, height: 3) + place(61)
        live.write(away)
        var scanner = CoreImageScanner()
        var forwarded: [UInt8] = []
        scanner.scan(away, into: &forwarded)
        headless.withoutReplies { headless.write(Data(forwarded)) }
        let expected = live.snapshotImages(), actual = headless.snapshotImages()
        XCTAssertEqual(actual.images.map(\.id), expected.images.map(\.id))
        XCTAssertEqual(actual.images.map(\.pixels), expected.images.map(\.pixels))
        XCTAssertEqual(actual.images.map(\.placements), expected.images.map(\.placements))
    }

    /// What leaving a terminal with a full 32 MB of images costs under the presentation's lock
    /// (`snapshotImages` in `retire`), and what the restore costs (encode plus write).
    func testCostOfA32MegabyteSnapshotAndRestore() throws {
        let live = try terminal()
        let side = 1024                           // 1024 × 1024 × 3 = 3 MB each
        let pixelData = Data((0..<(side * side * 3)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        for id in 1...10 {
            let body = pixelData.base64EncodedString()
            var offset = body.startIndex
            var first = true
            while offset < body.endIndex {
                let end = body.index(offset, offsetBy: 4096, limitedBy: body.endIndex) ?? body.endIndex
                let more = end < body.endIndex ? 1 : 0
                let header = first ? "a=t,f=24,s=\(side),v=\(side),i=\(id),q=2,m=\(more)" : "q=2,m=\(more)"
                live.write(Data("\(Self.esc)_G\(header);\(body[offset..<end])\(Self.esc)\\".utf8))
                first = false
                offset = end
            }
            live.write(place(UInt32(id)))
        }
        let clock = ContinuousClock()
        var snapshot = TerminalImageSet(images: [])
        let snapshotTime = clock.measure { snapshot = live.snapshotImages().trimmed(toBytes: Int(KittyImageBudget.storageLimit)) }
        let fresh = try terminal()
        let restoreTime = clock.measure { fresh.restoreImages(snapshot) }
        let encodeTime = clock.measure { _ = VTTerminal.restoreSequence(for: snapshot, alternate: false) }
        print("KITTYBENCH images=\(snapshot.images.count) bytes=\(snapshot.byteCount) snapshot=\(snapshotTime) restore(total)=\(restoreTime) encode=\(encodeTime)")
        XCTAssertGreaterThan(snapshot.byteCount, 20 << 20)
        XCTAssertLessThan(snapshotTime, .seconds(2))
    }

    /// Waits for a semaphore without blocking the cooperative pool.
    private static func awaiting(_ semaphore: DispatchSemaphore) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { semaphore.wait(); continuation.resume() }
        }
    }

    private func kittyChunks(_ body: String, header: String) -> [Data] {
        var out: [Data] = []
        var offset = body.startIndex
        var first = true
        while offset < body.endIndex {
            let end = body.index(offset, offsetBy: 4096, limitedBy: body.endIndex) ?? body.endIndex
            let more = end < body.endIndex ? 1 : 0
            let head = first ? "\(header),q=2,m=\(more)" : "q=2,m=\(more)"
            out.append(Data("\(Self.esc)_G\(head);\(body[offset..<end])\(Self.esc)\\".utf8))
            first = false
            offset = end
        }
        return out
    }

    /// A 1920 × 1080 PNG of a gradient with some noise (about what a screenshot weighs), as kitty chunks.
    private func screenshotChunks(id: Int) -> [Data] {
        let width = 1920, height = 1080
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        var seed: UInt32 = 1
        for y in 0..<height { for x in 0..<width {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let i = (y * width + x) * 4
            rgba[i] = UInt8((x * 255) / width); rgba[i + 1] = UInt8((y * 255) / height); rgba[i + 2] = UInt8(truncatingIfNeeded: seed >> 28)
        } }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32)!
        rgba.withUnsafeBufferPointer { rep.bitmapData!.update(from: $0.baseAddress!, count: rgba.count) }
        return kittyChunks(rep.representation(using: .png, properties: [:])!.base64EncodedString(), header: "a=t,f=100,i=\(id)")
    }

    /// W2: what `receive` costs on the connection's reader thread for a real image.
    func testCostOfAWatcherReceivingAnImage() throws {
        let pngChunks = screenshotChunks(id: 1)
        let rgb = Data((0..<(1826 * 1826 * 3)).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let rgbChunks = kittyChunks(rgb.base64EncodedString(), header: "a=t,f=24,s=1826,v=1826,i=2")
        for (name, list, place) in [("png", pngChunks, 1), ("rgb10MB", rgbChunks, 2)] {
            let watcher = try CoreImageWatcher(terminal: "t", core: "c", cols: 100, rows: 30, cellWidth: 8, cellHeight: 16,
                                               seed: TerminalImageSet(images: []), detachedAt: 0)
            var worst = Duration.zero, total = Duration.zero
            let clock = ContinuousClock()
            for chunk in list {
                let took = clock.measure { watcher.receive(chunk) }
                worst = max(worst, took); total += took
            }
            let placed = clock.measure { watcher.receive(Data("\(Self.esc)_Ga=p,U=1,i=\(place),c=10,r=5,q=2\(Self.esc)\\".utf8)) }
            print("WATCHERBENCH \(name) chunks=\(list.count) bytes=\(list.reduce(0) { $0 + $1.count }) worstReceive=\(worst) total=\(total) place=\(placed)")
            XCTAssertEqual(watcher.images().images.count, 1)
        }
    }

    // MARK: Corrections of 39253ca

    func testTheWatcherKeepsTheAlternateScreenImagesItWasSeededWith() throws {
        let live = try terminal()
        live.write(transmit(31)); live.write(place(31)); live.write(placeholders(31))
        live.write(Data("\(Self.esc)[?1049h".utf8))
        live.write(transmit(41)); live.write(place(41)); live.write(placeholders(41))
        let seed = live.snapshotImages()
        let watcher = try CoreImageWatcher(terminal: "t", core: "c", cols: 80, rows: 24, cellWidth: 8, cellHeight: 16, seed: seed, detachedAt: 0)
        // Core's paint ends with the program on the alternate screen: the watcher follows it there.
        watcher.receive(Data("\(Self.esc)[!p\(Self.esc)[?1049h\(Self.esc)[?9001l".utf8))
        let kept = watcher.finish()
        XCTAssertEqual(kept.images.map { [$0.id, $0.alternateScreen ? 1 : 0] }, [[31, 0], [41, 1]])
    }

    @MainActor
    func testAnImageStaysWhenTheNinthWatcherEvictsTheFirst() async throws {
        let rig = Rig(focused: true, owner: self, watches: true, terminals: 10, claude: true)
        defer { Task { await rig.stop() } }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        for index in 2...10 {
            rig.clock.withLock { $0 += 1 }
            rig.presentation.focus(tabID: "tab-t\(index)")
            try await rig.wait("t\(index)") { !rig.surfaces(of: "t\(index)").isEmpty }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await rig.wait("a watcher for each terminal left") { rig.observerChannels().count == 9 }
        try await rig.wait("the first watcher gave way") { !rig.frames(on: rig.observerChannels(of: "t1")[0], .close).isEmpty }
        let again = try await returnToT1(rig, channels: 1)
        XCTAssertEqual(again.first?.graphics.count, 2, "Its images went to the store, not nowhere")
        await rig.stop()
    }

    @MainActor
    func testAWatcherThatEndedBeforeTheServicePassStillGivesItsImages() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        rig.watchersHeld.withLock { $0 = true }
        rig.server?.send(transmit(51) + place(51), on: watcher)
        try await Task.sleep(for: .milliseconds(100))
        rig.server?.closeChannel(watcher)
        try await Task.sleep(for: .milliseconds(150))
        rig.extraPaintIDs.withLock { $0 = [51] }
        let again = try await returnToT1(rig, channels: 3)
        XCTAssertEqual(again.first?.graphics.count, 4)
        await rig.stop()
    }

    @MainActor
    func testTheTailOfAStreamThatReturnedBeforeItsWatcherStartedIsKept() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        rig.watchersHeld.withLock { $0 = true }
        rig.presentation.focus(tabID: "tab-t2")
        try await rig.wait("t2") { rig.channels().count == 2 && !rig.surfaces(of: "t2").isEmpty }
        // The old stream is still open: its output after the snapshot is the request's tail.
        let before = rig.presentation.ptyByteCounts.received
        rig.server?.send(transmit(51) + place(51), on: rig.channels()[0])
        try await rig.wait("the tail") { rig.presentation.ptyByteCounts.received > before }
        try await Task.sleep(for: .milliseconds(150))
        rig.extraPaintIDs.withLock { $0 = [51] }
        let mark = rig.surfaces.withLock { $0.count }
        rig.presentation.focus(tabID: "tab-t1")
        try await rig.wait("t1 again") { rig.channels().count >= 3 && !rig.surfaces(of: "t1", after: mark).isEmpty }
        rig.watchersHeld.withLock { $0 = false }
        rig.presentation.resize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
        try await rig.wait("both images") { rig.surfaces(of: "t1").last?.graphics.count == 4 }
        await rig.stop()
    }

    @MainActor
    func testTheTailOfTheOldStreamReachesTheWatcher() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        rig.core.holdReplyIf = { call in
            call.method == "terminal.attach" && call.params["observe"] as? Bool == true && call.params["history"] as? Int == 0
                && call.params["terminal"] as? String == "t1"
        }
        rig.start()
        try await rig.wait("first attach") { rig.channels().count == 1 }
        rig.server?.send(transmit(31) + place(31) + placeholders(31), on: rig.channels()[0])
        try await rig.wait("the image on screen") { rig.surfaces(of: "t1").contains { $0.graphics.count == 2 } }
        rig.presentation.focus(tabID: "tab-t2")
        try await Task.sleep(for: .milliseconds(300))
        let before = rig.presentation.ptyByteCounts.received
        rig.server?.send(transmit(51) + place(51), on: rig.channels()[0])
        try await rig.wait("the tail") { rig.presentation.ptyByteCounts.received > before }
        try await Task.sleep(for: .milliseconds(150))
        rig.core.holdReplyIf = nil
        rig.server?.releaseReplies()
        try await rig.wait("the old stream closed") { !rig.frames(on: rig.channels()[0], .close).isEmpty }
        // A watcher that attached first kept t2 waiting for its reply.
        try await rig.wait("t2") { !rig.surfaces(of: "t2").isEmpty }
        rig.extraPaintIDs.withLock { $0 = [51] }
        let again = try await returnToT1(rig, channels: 4)
        XCTAssertEqual(again.first?.graphics.count, 4)
        await rig.stop()
    }

    @MainActor
    private func reconnectWithAWatcher(coreID: String) async throws -> [HerdrSurface] {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        rig.server?.send(transmit(51) + place(51), on: watcher)
        try await Task.sleep(for: .milliseconds(150))
        rig.server?.close()
        _ = try? await rig.worker?.value
        rig.core.coreID = coreID
        let next = Rig(backendOf: rig, owner: self)
        next.extraPaintIDs.withLock { $0 = [51] }
        defer { Task { await next.stop() } }
        next.start()
        try await next.wait("the attach after reconnecting") { !next.surfaces(of: "t1").isEmpty }
        try await Task.sleep(for: .milliseconds(150))
        return next.surfaces(of: "t1")
    }

    @MainActor
    func testALostConnectionPutsAWatchersImagesInTheBox() async throws {
        let again = try await reconnectWithAWatcher(coreID: "0123456789abcdef")
        XCTAssertEqual(again.first?.graphics.count, 4)
    }

    @MainActor
    func testACoreIdChangeDropsAWatchersImages() async throws {
        let again = try await reconnectWithAWatcher(coreID: "fedcba9876543210")
        XCTAssertFalse(again.isEmpty)
        XCTAssertTrue(again.allSatisfy { $0.graphics.isEmpty })
    }

    @MainActor
    func testATerminalLeavingTheTreeClosesItsWatcherAndKeepsNothing() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        rig.core.lock.withLock { rig.core.terminals.removeAll { $0.address == "t1" } }
        rig.server?.emit(type: "terminal.closed", terminal: "t1")
        try await rig.wait("the watcher closed") { !rig.frames(on: watcher, .close).isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(rig.backend.imageBox.withStore { $0.isEmpty }, "Nothing of a terminal that is gone")
        await rig.stop()
    }

    // MARK: Corrections (Q1 to Q4)

    func testEndingOrAbandoningAWatcherDoesNotWaitForItsQueue() throws {
        let watcher = try CoreImageWatcher(terminal: "t", core: "c", cols: 80, rows: 24, cellWidth: 8, cellHeight: 16,
                                           seed: TerminalImageSet(images: []), detachedAt: 0)
        let started = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
        CoreImageWatcher.occupyQueueForTesting { started.signal(); gate.wait() }
        started.wait()
        let took = ContinuousClock().measure {
            watcher.receive(Data("text".utf8) + transmit(5) + place(5))
            watcher.markEnded()
            watcher.abandon()
        }
        XCTAssertLessThan(took, .milliseconds(100), "The reader thread's calls never wait behind a decode")
        XCTAssertTrue(watcher.isFinished)
        gate.signal()
    }

    @MainActor
    func testAnExpiredWatcherIsClosedWhileTheQueueIsBusy() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        let watcher = try await leaveWatched(rig)
        let started = DispatchSemaphore(value: 0), gate = DispatchSemaphore(value: 0)
        CoreImageWatcher.occupyQueueForTesting { started.signal(); gate.wait() }
        // Also when the wait below fails: every watcher has this queue, and the tests that follow would hang.
        defer { gate.signal() }
        await Self.awaiting(started)
        rig.clock.withLock { $0 += CoreImageStore.retention + 1 }
        rig.presentation.resize(cols: 80, rows: 24, cellWidth: 8, cellHeight: 16)
        try await rig.wait("the watcher closed with the queue busy") { !rig.frames(on: watcher, .close).isEmpty }
        gate.signal()
        await rig.stop()
    }

    private static func residentBytes() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.resident_size) : 0
    }

    /// Four panes with a full history, each with a 10 MB image whose snapshot is kept as retire() does.
    private func fourFullPanes(scrollbackBytes bytes: Int, textBytes: Int = 25 << 20, image: Bool = true) throws -> (emulators: [VTTerminal], snapshots: [TerminalImageSet]) {
        var emulators: [VTTerminal] = []
        var snapshots: [TerminalImageSet] = []
        let rgb = image ? Data((0..<(1826 * 1826 * 3)).map { UInt8(truncatingIfNeeded: $0 &* 7) }) : Data()
        let imageChunks = image ? kittyChunks(rgb.base64EncodedString(), header: "a=t,f=24,s=1826,v=1826,i=1") : []
        for pane in 0..<4 {
            let vt = try VTTerminal(cols: 200, rows: 50, scrollbackBytes: bytes)
            var written = 0
            var index = 0
            while written < textBytes {
                var block = ""
                for _ in 0..<200 {
                    index += 1
                    let label = String(format: "p%d %07d ", pane, index)
                    let words = (0..<14).map { w in "\u{1b}[\(31 + (index + w) % 7);\(w % 3 == 0 ? 1 : 0)m" + String(repeating: Character(UnicodeScalar(97 + UInt8((index + w) % 26))), count: 6) }
                    block += label + words.joined(separator: " ") + "\u{1b}[0m\r\n"
                }
                let data = Data(block.utf8)
                vt.write(data)
                written += data.count
            }
            if image {
                for chunk in imageChunks { vt.write(chunk) }
                vt.write(Data("\u{1b}_Ga=p,U=1,i=1,c=20,r=10,q=2\u{1b}\\".utf8))
                snapshots.append(vt.snapshotImages())
            }
            emulators.append(vt)
        }
        return (emulators, snapshots)
    }

    /// Each of four full panes keeps more than 5,000 rows at the default cap: a structural check, not memory.
    func testFourFullPanesEachKeepMoreThanFiveThousandRows() throws {
        let (emulators, _) = try fourFullPanes(scrollbackBytes: VTTerminal.defaultScrollbackBytes, textBytes: 3 << 20, image: false)
        let rows = emulators.map { $0.scrollPosition.total }
        XCTAssertTrue(rows.allSatisfy { $0 > 5000 }, "10 MB holds thousands of lines: \(rows)")
    }

    /// Memory with real content: the same panes, RSS before and after (about 100 MB transient, so only on request).
    /// `WOOLOO_MEMBENCH=<scrollback bytes>` (TEST_RUNNER_ prefix under xcodebuild; 10000 is libghostty's default,
    /// the cap before 10 MB) runs it and prints MEMBENCH.
    func testMemoryOfFourFullPanes() throws {
        guard let value = ProcessInfo.processInfo.environment["WOOLOO_MEMBENCH"], let bytes = Int(value) else {
            throw XCTSkip("set WOOLOO_MEMBENCH=<scrollback bytes>")
        }
        let before = Self.residentBytes()
        let (emulators, snapshots) = try fourFullPanes(scrollbackBytes: bytes)
        let after = Self.residentBytes()
        print("MEMBENCH scrollbackBytes=\(bytes) rss=\((after - before) >> 20) MB rows=\(emulators.map { $0.scrollPosition.total }) snapshotBytes=\(snapshots.map(\.byteCount))")
    }

    /// A watcher's emulator holds no history: only the attachments' emulators show a terminal.
    func testTheWatcherEmulatorKeepsNoScrollback() throws {
        XCTAssertEqual(CoreImageWatcher.emulatorScrollbackBytes, 0)
        XCTAssertGreaterThan(VTTerminal.defaultScrollbackBytes, 0)
        let vt = try VTTerminal(cols: 200, rows: 24, scrollbackBytes: CoreImageWatcher.emulatorScrollbackBytes)
        let line = String(repeating: "z", count: 200)
        vt.write(Data((1...3000).map { _ in line }.joined(separator: "\r\n").utf8))
        XCTAssertLessThan(vt.scrollPosition.total, 400)
    }

    /// A burst of more output than one step of an open search reads: the presentation goes on with the search once the
    /// output stops, with nothing else to wake it.
    @MainActor
    func testASearchCatchesUpOnceTheOutputStops() async throws {
        let rig = Rig(focused: true, owner: self, watches: true)
        defer { Task { await rig.stop() } }
        _ = try await leaveWatched(rig)
        let visible = try XCTUnwrap(rig.windowChannels(of: "t2").first)
        rig.server?.send(Data((1...300).map { "needle \($0)" }.joined(separator: "\r\n").utf8), on: visible)
        try await rig.wait("output in") { rig.surfaces(of: "t2").count > 1 }
        let presentation = rig.presentation
        let found: TerminalFindResult? = await withCheckedContinuation { continuation in
            Thread.detachNewThread { continuation.resume(returning: presentation.find("needle", in: "t2", older: true, request: 1)) }
        }
        XCTAssertNotNil(found)
        let before = presentation.withEmulator("t2") { $0.searchStatus()?.total ?? 0 } ?? 0
        let wakes = presentation.withEmulator("t2") { emulator in
            emulator.searchStepCells = 50 * emulator.cols
            return presentation.followTimerWakes
        } ?? 0
        let burst = String(repeating: "\r\nneedle", count: 300)
        rig.server?.send(Data(burst.utf8), on: visible)
        try await rig.wait("the search caught up") {
            presentation.withEmulator("t2") { $0.searchStatus()?.complete == true && $0.searchStatus()?.total == before + 300 } == true
        }
        XCTAssertGreaterThanOrEqual(presentation.followTimerWakes, wakes + 3, "The scheduled wake-ups are what ran it")
    }

    /// Typing in the visible pane with Find open (a one-letter query) over a full 10 MB history, against no search.
    /// Heavy (about 10 s a run), so only with `WOOLOO_FINDBENCH=1` (TEST_RUNNER_ prefix under xcodebuild).
    @MainActor
    func testTypingLatencyWithFindOpenOverAFullHistory() async throws {
        guard ProcessInfo.processInfo.environment["WOOLOO_FINDBENCH"] != nil else { throw XCTSkip("set WOOLOO_FINDBENCH=1") }
        func run(search: Bool, settled: Bool = false, pauses: Bool = false, noisy: Bool = false) async throws -> [Double] {
            let rig = Rig(focused: true, owner: self, watches: true)
            defer { Task { await rig.stop() } }
            _ = try await leaveWatched(rig)
            let visible = try XCTUnwrap(rig.windowChannels(of: "t2").first)
            var written = 0, index = 0
            while written < 12 << 20 {
                var block = ""
                for _ in 0..<200 {
                    index += 1
                    block += String(format: "e %07d ", index) + (0..<14).map { w in "\u{1b}[\(31 + (index + w) % 7)m" + String(repeating: "eab", count: 2) }.joined(separator: " ") + "\u{1b}[0m\r\n"
                }
                let data = Data(block.utf8)
                rig.server?.send(data, on: visible)
                written += data.count
            }
            // An optimized build draws the whole history in a few surfaces.
            try await rig.wait("history in") { rig.surfaces(of: "t2").count > 2 }
            try await Task.sleep(for: .seconds(3))
            let presentation = rig.presentation
            if search {
                let done = DispatchSemaphore(value: 0)
                Thread.detachNewThread { _ = presentation.find("e", in: "t2", older: true, request: 1); done.signal() }
                if settled { await Self.awaiting(done); try await Task.sleep(for: .milliseconds(300)) }
            }
            // A status line redrawn every 100 ms, as an agent's TUI does: the terminal is never quiet.
            let redraw = Task.detached {
                guard noisy else { return }
                var n = 0
                while !Task.isCancelled {
                    n += 1
                    rig.server?.send(Data("\u{1b}7\u{1b}[1;1Hstatus \(n)\u{1b}8".utf8), on: visible)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            defer { redraw.cancel() }
            var latencies: [Double] = []
            for index in 0..<60 {
                let mark = rig.surfaces(of: "t2").count
                let start = ContinuousClock.now
                rig.server?.send(Data("k\(index)".utf8), on: visible)
                try await rig.wait("an echo") { rig.surfaces(of: "t2").count > mark }
                latencies.append(Double((ContinuousClock.now - start).components.attoseconds) / 1e15)
                try await Task.sleep(for: .milliseconds(pauses && index % 10 == 9 ? 262 : 40))
            }
            await rig.stop()
            return latencies.sorted()
        }
        for (search, settled, pauses, noisy) in [(false, false, false, false), (true, true, false, false),
                                                  (false, false, false, true), (true, true, false, true)] {
            var lines: [String] = []
            for _ in 0..<3 {
                let l = try await run(search: search, settled: settled, pauses: pauses, noisy: noisy)
                lines.append(String(format: "median %.1f p95 %.1f worst %.1f slow(>20ms) %d/%d", l[l.count / 2], l[Int(Double(l.count) * 0.95)], l.last ?? 0, l.filter { $0 > 20 }.count, l.count))
            }
            let name = !search ? "no search" : settled ? "find open, search finished" : "find open, while it searches"
            print("FINDBENCH \(name)\(noisy ? ", status line redrawn every 100 ms" : ""): " + lines.joined(separator: " | "))
        }
    }

    /// Typing in the visible pane while a hidden terminal's watcher takes in screenshots: the latency
    /// of the visible pane's surface after each key, for the runs that tell the transport, the scanner
    /// and the decoding apart. One run each, 3 with `WOOLOO_TYPINGBENCH=1` (TEST_RUNNER_ prefix under xcodebuild): nothing
    /// judges the times, so more runs only make them easier to compare.
    @MainActor
    func testTypingLatencyWhileAHiddenWatcherDecodes() async throws {
        enum Load: String, CaseIterable { case none, current, noScan = "discard-in-handler", scanOnly = "scan-no-apply", decodeOnly = "decode-only" }
        func run(_ load: Load) async throws -> [Double] {
            let rig = Rig(focused: true, owner: self, watches: true)
            defer { Task { await rig.stop() } }
            let watcher = try await leaveWatched(rig)
            let visible = try XCTUnwrap(rig.windowChannels(of: "t2").first)
            let shots = (1...4).map { screenshotChunks(id: 100 + $0) }
            CoreImageWatcher.diagnosticMode = load == .noScan ? .discard : load == .scanOnly ? .scanOnly : .normal
            defer { CoreImageWatcher.diagnosticMode = .normal }
            let gate = DispatchSemaphore(value: 0)
            if load == .decodeOnly {
                // The chunks pile up behind a busy queue; the typing starts as it is released.
                let started = DispatchSemaphore(value: 0)
                CoreImageWatcher.occupyQueueForTesting { started.signal(); gate.wait() }
                await Self.awaiting(started)
            }
            let server = rig.server
            let sender = Task.detached {
                guard load != .none else { return }
                for shot in shots { for chunk in shot { server?.send(chunk, on: watcher) }; try? await Task.sleep(for: .milliseconds(20)) }
            }
            if load == .decodeOnly {
                _ = await sender.result
                try await Task.sleep(for: .milliseconds(300))
                gate.signal()
            }
            var latencies: [Double] = []
            for index in 0..<60 {
                let mark = rig.surfaces(of: "t2").count
                let start = ContinuousClock.now
                rig.server?.send(Data("k\(index)".utf8), on: visible)
                try await rig.wait("an echo") { rig.surfaces(of: "t2").count > mark }
                latencies.append(Double((ContinuousClock.now - start).components.attoseconds) / 1e15)
                try await Task.sleep(for: .milliseconds(25))
            }
            _ = await sender.result
            await rig.stop()
            return latencies.sorted()
        }
        let runs = ProcessInfo.processInfo.environment["WOOLOO_TYPINGBENCH"] == "1" ? 3 : 1
        for load in Load.allCases {
            var lines: [String] = []
            for _ in 0..<runs {
                let l = try await run(load)
                lines.append(String(format: "median %.1f p95 %.1f worst %.1f", l[l.count / 2], l[Int(Double(l.count) * 0.95)], l.last ?? 0))
            }
            print("TYPINGBENCH \(load.rawValue): " + lines.joined(separator: " | "))
        }
    }
}
