import XCTest
@testable import wooloo

final class CoreFindWideningTests: XCTestCase {
    private func verdict(complete: Bool = true, rows: Int = 9000, columns: Int = 80, displayed: Int = 2024, displayedColumns: Int = 80,
                         margin: Int = 24, now: Double = 1, started: Double = 0, quiet: Double = 5) -> CoreFindWidening.Verdict {
        CoreFindWidening.verdict(paintComplete: complete, candidateRows: { rows }, candidateColumns: columns,
                                 displayedRows: { displayed }, displayedColumns: displayedColumns, margin: margin,
                                 now: now, started: started, quietUntil: quiet)
    }

    func testItSwitchesOnlyForMoreRowsOfTheSameWidth() {
        XCTAssertEqual(verdict(), .switchToCandidate)
        XCTAssertEqual(verdict(rows: 2024), .drop(.notMore), "equal")
        XCTAssertEqual(verdict(rows: 1500), .drop(.notMore), "fewer")
        XCTAssertEqual(verdict(rows: 2024 + 24), .drop(.notMore), "live output racing is within a screen")
        XCTAssertEqual(verdict(rows: 2024 + 25), .switchToCandidate)
        XCTAssertEqual(verdict(columns: 100), .drop(.otherColumns))
    }

    func testRowsAreReadOnlyOnceThePaintIsComplete() {
        var read = 0
        let result = CoreFindWidening.verdict(paintComplete: false, candidateRows: { read += 1; return 1 }, candidateColumns: 80,
                                              displayedRows: { read += 1; return 1 }, displayedColumns: 80, margin: 24,
                                              now: 0.1, started: 0, quietUntil: 0.2)
        XCTAssertEqual(result, .wait)
        XCTAssertEqual(read, 0)
    }

    func testALatePaintWaitsWhileBytesArriveAndIsDroppedWhenQuietOrPastTheLimit() {
        XCTAssertEqual(verdict(complete: false, now: 0.1, quiet: 0.2), .wait)
        XCTAssertEqual(verdict(complete: false, now: 0.2, quiet: 0.2), .drop(.late), "quiet for the whole interval")
        XCTAssertEqual(verdict(complete: false, now: 10, started: 0, quiet: 10.2), .drop(.late), "past the hard limit with bytes still coming")
        XCTAssertEqual(verdict(complete: false, now: 9.9, started: 0, quiet: 10.1), .wait)
    }

    func testTheQuietEndIsPushedBackByBytesAndCappedByTheLimit() {
        XCTAssertEqual(CoreFindWidening.Limits.find.quietUntil(now: 1, hadBytes: true, current: 0.2, started: 0), 1 + CoreFindWidening.Limits.find.quiet, accuracy: 1e-9)
        XCTAssertEqual(CoreFindWidening.Limits.find.quietUntil(now: 1, hadBytes: false, current: 0.2, started: 0), 0.2, accuracy: 1e-9)
        XCTAssertEqual(CoreFindWidening.Limits.find.quietUntil(now: 9.95, hadBytes: true, current: 9.9, started: 0), 10, accuracy: 1e-9)
        XCTAssertEqual(CoreFindWidening.nextCheck(quietUntil: 3, started: 0), 3)
        XCTAssertEqual(CoreFindWidening.nextCheck(quietUntil: 30, started: 0), 10)
    }

    func testTheDepthIsMoreThanTheEmulatorCanHold() {
        // 10 MB at 8 bytes a cell and 80 columns.
        XCTAssertGreaterThan(CoreFindWidening.history, (10 << 20) / (80 * 8))
    }

    // MARK: A switch that nobody sees (#561)

    func testAnAlternateScreenIsNotJudgedAndACutPaintIsNeverShown() {
        func verdict(cut: Bool = false, alternate: Bool = false, complete: Bool = true, quiet: Double = 5) -> CoreFindWidening.Verdict {
            CoreFindWidening.verdict(paintCut: cut, alternateScreen: alternate, paintComplete: complete, candidateRows: { 24 },
                                     candidateColumns: 80, displayedRows: { 24 }, displayedColumns: 80, margin: 24,
                                     now: 1, started: 0, quietUntil: quiet)
        }
        XCTAssertEqual(verdict(), .drop(.notMore))
        XCTAssertEqual(verdict(alternate: true), .wait)
        XCTAssertEqual(verdict(alternate: true, complete: false, quiet: 1), .drop(.late), "A paint that stops is late there too")
        XCTAssertEqual(verdict(cut: true), .drop(.cut))
        XCTAssertEqual(verdict(cut: true, alternate: true), .drop(.cut))
        XCTAssertEqual(verdict(cut: true, complete: false), .drop(.cut))
    }

    func testWhatBecomesOfACandidateThatHoldsMore() {
        func step(_ same: Bool, keeps: Bool = false, holds: Bool = false, _ now: Double) -> CoreFindWidening.Step {
            CoreFindWidening.step(same: same, keeps: { keeps }, holds: holds, now: now, since: 5)
        }
        XCTAssertEqual(step(true, keeps: true, holds: true, 5), .change(keeping: true), "Nothing is lost")
        XCTAssertEqual(step(true, 6.9), .wait, "A search waits for its match")
        XCTAssertEqual(step(true, 7), .change(keeping: true), "and then starts again")
        XCTAssertEqual(step(false, keeps: true, 6.9), .wait)
        XCTAssertEqual(step(false, keeps: true, 7), .change(keeping: false))
        XCTAssertEqual(step(true, holds: true, 14.9), .wait, "Text the person chose is not given up")
        XCTAssertEqual(step(true, holds: true, 15), .drop(.place), "nor waited for without end")
        var asked = 0
        _ = CoreFindWidening.step(same: false, keeps: { asked += 1; return true }, holds: false, now: 5, since: 5)
        XCTAssertEqual(asked, 0, "Rows are compared only at the same output")
    }

    /// A time that has passed would have the layout loop go round without a pause.
    func testNothingThatHasPassedIsWaitedFor() {
        func next(_ now: Double) -> Double? {
            CoreFindWidening.nextCheck(quietUntil: 6, started: 0, painted: true, times: [7, 5.2], now: now)
        }
        XCTAssertEqual(next(5.1), 5.2)
        XCTAssertEqual(next(5.5), 6)
        XCTAssertEqual(next(6), 7)
        XCTAssertNil(next(7))
    }

    func testTheEndOfTheOutputSaysWhetherTwoStreamsAreLevel() {
        func tail(_ text: String, restarted: Bool = false) -> CoreOutputTail {
            var tail = CoreOutputTail()
            if restarted { tail.restart(now: 0) }
            // In pieces, as it comes.
            for start in stride(from: 0, to: text.utf8.count, by: 1000) { tail.append(Data(text.utf8.dropFirst(start).prefix(1000)), now: 1) }
            return tail
        }
        func relation(_ shown: String, _ second: String, restarted: Bool = false) -> CoreOutputTail.Relation {
            CoreOutputTail.relation(shown: tail(shown, restarted: restarted), second: tail(second, restarted: true))
        }
        let lines = (0..<9000).map { "output line \($0)\r\n" }, all = lines.joined()
        XCTAssertEqual(relation("", ""), .whenQuiet)
        XCTAssertEqual(relation("", "", restarted: true), .unknown, "The new picture of the first may hold more")
        XCTAssertEqual(relation("abc", ""), .unknown, "It may be in the picture")
        XCTAssertEqual(relation("", "abc"), .apart, "The second stream is ahead")
        XCTAssertEqual(relation("abc", "xabc"), .apart, "as it is when it has more")
        XCTAssertEqual(relation("abc", "bc"), .whenQuiet, "Too little to say")
        XCTAssertEqual(relation(all, lines.suffix(100).joined()), .same)
        XCTAssertEqual(relation(all, lines.suffix(8000).joined()), .same, "More than is kept")
        XCTAssertEqual(relation(all, lines.dropLast().suffix(100).joined()), .apart, "One line behind")
        XCTAssertEqual(relation(lines.dropLast().joined(), lines.suffix(100).joined()), .apart, "One line ahead")
        XCTAssertEqual(relation(String(repeating: "y\r\n", count: 500), String(repeating: "y\r\n", count: 400)), .whenQuiet, "It repeats")
        XCTAssertEqual(relation(all + "\u{1b}[6n", lines.suffix(100).joined()), .apart, "A query that one has not brought")
        // The end looks the same one or more repeats further on, however few of them each stream has brought.
        let repeated = "the same line, again\r\n"
        for (shown, second) in [(4, 4), (2, 2), (6, 5), (300, 300)] {
            XCTAssertEqual(relation(String(repeating: repeated, count: shown), String(repeating: repeated, count: second)), .whenQuiet,
                           "\(shown) and \(second) repeats")
        }
        let step = repeated + "and something else in between\r\n" + repeated
        XCTAssertEqual(relation("start\r\n" + step, step), .same, "Too little of it repeats")
        // Core painted the shown stream again: only what came after that is the same.
        XCTAssertEqual(relation(lines.suffix(50).joined(), lines.suffix(100).joined(), restarted: true), .same)
        XCTAssertEqual(relation("", lines.suffix(100).joined(), restarted: true), .unknown)
        XCTAssertLessThanOrEqual(tail(all).bytes.count, 2 * CoreOutputTail.kept)
    }

    /// Rows are named by their text here: `nil` is the blank row that Core leaves.
    func testEveryRowIsFoundInTheOtherAttachment() {
        func rows(_ printed: Range<Int>, blankAbove line: Int?) -> [Int?] {
            printed.flatMap { $0 == line ? [nil, $0] : [$0] }
        }
        for oldBlank in [nil, 80, 95] as [Int?] {
            for newBlank in [nil, 70, 80, 95] as [Int?] {
                let old = rows(60..<100, blankAbove: oldBlank), new = rows(0..<100, blankAbove: newBlank)
                // The numbers of the old rows start at 7, as after a trim.
                let move = HerdrHistoryMove(from: 1, shift: new.count - old.count - 7,
                                            oldBlankRow: old.firstIndex(of: nil).map { $0 + 7 }, newBlankRow: new.firstIndex(of: nil))
                for (index, line) in old.enumerated() {
                    let place = move.point(row: index + 7, column: 5)
                    if let line {
                        XCTAssertEqual(new[place.row], line, "blank above \(oldBlank ?? -1) and \(newBlank ?? -1)")
                        XCTAssertEqual(place.column, 5)
                    } else {
                        XCTAssertEqual(new[place.row], oldBlank, "The blank row is the start of the next line")
                        XCTAssertEqual(place.column, 0)
                    }
                }
            }
        }
    }

    // MARK: The history of a pane whose screen came first (#561)

    private typealias Pane = CoreHistoryTurn.Pane

    /// A pane whose picture is in and that is owed its history, last of the tab's by default.
    private func pane(_ id: String, picture: Bool = true, alternate: Bool = false, loading: Bool = false, received: Bool = false, owed: Bool = true,
                      held: Int = 0,
                      _ change: (inout CoreHistoryDebt) -> Void = { _ in }) -> Pane {
        var debt = CoreHistoryDebt()
        change(&debt)
        return Pane(id: id, hasPicture: picture, isOnAlternateScreen: alternate, isLoading: loading, isReceived: received, held: held,
                    debt: owed ? debt : nil)
    }

    private func next(_ panes: [Pane], lastKey: TimeInterval = 0, received: Int = 0, slow: Bool = false, now: TimeInterval = 100) -> [String] {
        CoreHistoryTurn.next(panes, lastKey: lastKey, received: received, lineIsSlow: slow, now: now).map { "\($0.id):\($0.lines)" }
    }

    func testAHistoryComesByItselfOneAtATimeOnceEveryPaneHasItsPictureAndItIsQuiet() {
        XCTAssertEqual(next([pane("a"), pane("b")]), ["a:2000"], "The first is the focused one")
        XCTAssertEqual(next([pane("a", owed: false), pane("b")]), ["b:2000"])
        XCTAssertEqual(next([pane("a", owed: false), pane("b", owed: false)]), [], "Nothing is owed")
        XCTAssertEqual(next([pane("a", loading: true), pane("b")]), [], "One at a time")
        XCTAssertEqual(next([pane("a", owed: false), pane("b"), pane("c", picture: false, owed: false)]), [], "c has no picture yet")
        // One that came and waits for a full-screen program to end is not on the line any more.
        XCTAssertEqual(next([pane("a", alternate: true, loading: true, received: true), pane("b")]), ["b:2000"])
        // The usual lines are those above what the pane has: core counts from the end.
        XCTAssertEqual(next([pane("a", held: 2500)]), ["a:4500"])
        XCTAssertEqual(next([pane("a", held: 2500) { $0.ask(deep: false) }]), ["a:4500"])
        XCTAssertEqual(next([pane("a", held: 2500) { $0.ask(deep: true) }]), ["a:50000"])
        XCTAssertEqual(next([pane("a", held: 60_000)]), ["a:49999"], "It is never taken for a find's")
        // A key, whatever pane it went to.
        XCTAssertEqual(next([pane("a")], lastKey: 99.51), [])
        XCTAssertEqual(next([pane("a")], lastKey: 99.5), ["a:2000"])
        // Output: an agent that redraws its status line does not hold it up, a build does.
        XCTAssertEqual(next([pane("a")], received: 64 * 1024 - 1), ["a:2000"])
        XCTAssertEqual(next([pane("a")], received: 64 * 1024), [])
        // Nobody can scroll there: another pane's turn, and its own when the program leaves.
        XCTAssertEqual(next([pane("a", alternate: true), pane("b")]), ["b:2000"])
        XCTAssertEqual(next([pane("a", alternate: true)]), [])
    }

    func testOnASlowLineAHistoryWaitsUntilSomeoneAsks() {
        XCTAssertEqual(next([pane("a"), pane("b")], slow: true), [])
        XCTAssertEqual(next([pane("a"), pane("b") { $0.ask(deep: false) }], slow: true), ["b:2000"])
        XCTAssertEqual(next([pane("a") { $0.ask(deep: true) }], slow: true), ["a:50000"])
    }

    func testWhatSomeoneAsksForWaitsForNothingButItsOwnPicture() {
        let asked = pane("b") { $0.ask(deep: false) }
        XCTAssertEqual(next([pane("a", loading: true), asked, pane("c", picture: false)], lastKey: 100, received: 1 << 20), ["b:2000"])
        XCTAssertEqual(next([pane("a"), asked]), ["b:2000"], "and goes first")
        XCTAssertEqual(next([pane("a", picture: false) { $0.ask(deep: false) }]), [])
        XCTAssertEqual(next([pane("a", alternate: true) { $0.ask(deep: true) }]), [])
        XCTAssertEqual(next([pane("a", loading: true) { $0.ask(deep: false) }]), [], "It is on its way")
        // A find reaches further than a scroll, whichever came first.
        XCTAssertEqual(next([pane("a") { $0.ask(deep: true); $0.ask(deep: false) }]), ["a:50000"])
        // The bar closed: what only the find wanted waits for its turn again, what a scroll asked for does not.
        XCTAssertEqual(next([pane("a") { $0.ask(deep: true); $0.withdrawDeep() }], slow: true), [])
        XCTAssertEqual(next([pane("a") { $0.ask(deep: true); $0.withdrawDeep() }]), ["a:2000"])
        XCTAssertEqual(next([pane("a") { $0.ask(deep: false); $0.ask(deep: true); $0.withdrawDeep() }], slow: true), ["a:2000"])
    }

    func testAHistoryThatFailsIsTriedThreeTimesOrWhenSomeoneAsks() {
        // Cut on the way, or refused.
        XCTAssertEqual(next([pane("a") { $0.failed(.late, now: 95.1) }]), [])
        XCTAssertEqual(next([pane("a") { $0.failed(.late, now: 95) }]), ["a:2000"])
        XCTAssertEqual(next([pane("a") { $0.failed(.late, now: 95.1) }, pane("b")]), ["b:2000"], "Nobody waits for it")
        // Core painted the screen again, or the text had no place: at the next quiet moment.
        for drop in [CoreFindWidening.Drop.cut, .place, .otherColumns] {
            XCTAssertEqual(next([pane("a") { $0.failed(drop, now: 99.5) }]), ["a:2000"], "\(drop)")
            XCTAssertEqual(next([pane("a") { $0.failed(drop, now: 99.6) }]), [], "\(drop)")
        }
        func afterThree(_ change: (inout CoreHistoryDebt) -> Void) -> Pane {
            pane("a") { debt in
                for time in [10.0, 20, 30] { debt.failed(.late, now: time) }
                change(&debt)
            }
        }
        XCTAssertEqual(next([afterThree { _ in }]), [])
        XCTAssertEqual(next([afterThree { $0.ask(deep: false) }]), ["a:2000"])
        XCTAssertEqual(next([afterThree { $0.ask(deep: false); $0.failed(.late, now: 40) }]), [], "Once for each time someone asks")
        // Asking again and again, as a scroll does, asks core no more often.
        XCTAssertEqual(next([pane("a") { $0.failed(.late, now: 98); $0.ask(deep: false) }]), [])
        // What a person waits for goes on being tried, and the notice stays; after the third time it goes.
        var debt = CoreHistoryDebt()
        debt.ask(deep: false)
        for time in [10.0, 20] { debt.failed(.late, now: time); XCTAssertTrue(debt.isAsked) }
        debt.failed(.late, now: 30)
        XCTAssertFalse(debt.isAsked)
        // Core could not send everything it keeps: the usual history then.
        XCTAssertEqual(next([pane("a") { $0.ask(deep: true); $0.failed(.cut, now: 90) }], slow: true), ["a:2000"])
        XCTAssertEqual(next([pane("a") { $0.ask(deep: true); $0.failed(.late, now: 90) }], slow: true), ["a:50000"])
    }

    func testAHistoryWaitsUntilTheSizeIsStill() {
        XCTAssertEqual(next([pane("a") { $0.resized(now: 99.6) }]), [])
        XCTAssertEqual(next([pane("a") { $0.resized(now: 99.5) }]), ["a:2000"])
        XCTAssertEqual(next([pane("a") { $0.ask(deep: false); $0.resized(now: 99.6) }]), [], "Asked for or not")
        XCTAssertEqual(next([pane("a") { debt in for time in 1...9 { debt.resized(now: Double(time)) } }]), ["a:2000"], "It is no failure")
        XCTAssertEqual(next([pane("a") { $0.failed(.late, now: 99); $0.resized(now: 99.2) }]), [], "Nor does it bring one forward")
    }

    /// Histories recorded over ssh, as the presentation got them: herdr-core 0.1.23 in a container whose network was limited with
    /// netem, terminals of 71×34, four tabs of one connection after another. `idle` is the pause between two of them in seconds.
    /// `random` is base64, which ssh makes a quarter smaller; it shrinks the other texts to a tenth and less.
    private struct Recording: Decodable {
        let idle: Int, rate: Int, roundTrip: Int, text: String
        /// Milliseconds since the history was asked for, and bytes.
        let histories: [[[Double]]]

        var isSlow: Bool { text.hasPrefix("random") && rate <= 150 }
        var name: String { "\(text) at \(rate) KB/s and \(roundTrip) ms, \(idle) s apart" }
    }

    private func recordings() throws -> [Recording] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/CoreHistory/ssh-arrivals.json.xz")
        return try JSONDecoder().decode([Recording].self, from: (Data(contentsOf: file) as NSData).decompressed(using: .lzma) as Data)
    }

    private func add(_ history: [[Double]], to line: inout CoreLineSpeed) {
        line.began(1)
        for piece in history { line.received(Int(piece[1]), now: piece[0] / 1000) }
        line.ended(1)
    }

    /// How many of a connection's histories came by themselves, had each tab waited for its turn.
    private func byThemselves(_ histories: [[[Double]]]) -> Int {
        var line = CoreLineSpeed()
        return histories.reduce(0) { count, history in
            let isSlow = line.isSlow
            add(history, to: &line)
            return count + (isSlow ? 0 : 1)
        }
    }

    func testARecordedSlowLineIsKnownByItsSecondHistoryAndNoFastOneIsCalledSlow() throws {
        let recordings = try recordings()
        XCTAssertEqual(recordings.count, 110)
        XCTAssertEqual(Set(recordings.map(\.rate)), [60, 100, 150, 400, 1000, 5000])
        XCTAssertEqual(Set(recordings.map(\.roundTrip)), [20, 100, 200, 300])
        for recording in recordings {
            if !recording.isSlow {
                XCTAssertEqual(byThemselves(recording.histories), 4, recording.name)
                // Not even the slowest of them, one after another.
                for history in recording.histories { XCTAssertEqual(byThemselves([history, history, history]), 3, recording.name) }
            } else if recording.text == "random" {
                XCTAssertEqual(byThemselves(recording.histories), recording.rate == 60 ? 1 : 2, recording.name)
            } else if recording.rate == 60 {
                // The first of these are 34 and 54 KiB, and hold the line for half a second at most.
                XCTAssertLessThanOrEqual(byThemselves(Array(recording.histories.dropFirst(2)) + recording.histories.suffix(1)), 2, recording.name)
            }
        }
    }

    /// The pieces that came together.
    private func bursts(_ history: [[Double]]) -> [[[Double]]] {
        history.reduce(into: []) { bursts, piece in
            if let last = bursts.last?.last, piece[0] - last[0] < CoreLineSpeed.together * 1000 {
                bursts[bursts.count - 1].append(piece)
            } else {
                bursts.append([piece])
            }
        }
    }

    /// `history` with one stall, such as a lost packet: the burst `place` comes only with the next one. Nil without a next one.
    private func stalled(_ history: [[Double]], at place: Int) -> [[Double]]? {
        var bursts = bursts(history)
        guard place + 1 < bursts.count else { return nil }
        bursts[place] = bursts[place].map { [bursts[place + 1][0][0], $0[1]] }
        return Array(bursts.joined())
    }

    /// Two bursts that a stall brought together are one quick read. A line that a history held for over a second needs two.
    func testAStallDoesNotMakeASlowLineFast() throws {
        var tried = 0, all = 0, known = 0
        for recording in try recordings() where recording.text == "random" && (recording.rate == 60 || !recording.isSlow) {
            for place in 0..<8 {
                for index in recording.histories.indices {
                    guard let stall = stalled(recording.histories[index], at: place) else { continue }
                    var histories = recording.histories
                    histories[index] = stall
                    tried += 1
                    if recording.isSlow {
                        XCTAssertLessThanOrEqual(byThemselves(histories), 2, "\(recording.name), stall \(place) of history \(index)")
                    } else {
                        XCTAssertEqual(byThemselves(histories), 4, "\(recording.name), stall \(place) of history \(index)")
                    }
                }
                let stalls = recording.histories.compactMap { stalled($0, at: place) }
                guard recording.isSlow, stalls.count == 4 else { continue }
                // One in every history.
                all += 1
                if byThemselves(stalls) == 1 { known += 1 }
                XCTAssertLessThanOrEqual(byThemselves(stalls), 2, "\(recording.name), stall \(place)")
            }
        }
        XCTAssertGreaterThan(tried, 400)
        XCTAssertGreaterThanOrEqual(known * 4, all * 3, "Mostly by the first history")
    }

    /// Nothing came for a second, and then the tab was changed: that says little of the line. What did come over a second says it.
    func testSilenceBeforeADropDoesNotCallALineSlowAtOnce() throws {
        for recording in try recordings() {
            for history in recording.histories {
                for count in 1...3 {
                    var line = CoreLineSpeed()
                    let came = Array(bursts(history).prefix(count).joined())
                    guard came.count < history.count, let first = came.first, let last = came.last, last[0] - first[0] <= 1000 else { continue }
                    line.began(1)
                    for piece in came { line.received(Int(piece[1]), now: piece[0] / 1000) }
                    line.ended(1, droppedAt: last[0] / 1000 + 1.1)
                    XCTAssertFalse(line.isSlow, "\(recording.name), \(count) bursts")
                }
                guard recording.text == "random", recording.rate == 60 else { continue }
                var line = CoreLineSpeed()
                line.began(1)
                for piece in history { line.received(Int(piece[1]), now: piece[0] / 1000) }
                line.ended(1, droppedAt: history.last![0] / 1000 + 0.2)
                XCTAssertTrue(line.isSlow, recording.name)
            }
        }
    }

    func testAPauseALineThatChangesAndADroppedHistory() {
        func add(_ line: inout CoreLineSpeed, _ speed: Double, reads: Int = 5, pause: Double = 0) {
            line.began(1)
            for index in 0..<reads { line.received(32_768, now: Double(index) * 32_768 / speed + (index > 1 ? pause : 0)) }
            line.ended(1)
        }
        var line = CoreLineSpeed()
        XCTAssertFalse(line.isSlow, "Not known: the first history comes by itself")
        add(&line, 5_000_000, pause: 2)
        XCTAssertFalse(line.isSlow)
        // With too few reads to show the line's speed, a pause counts once.
        add(&line, 5_000_000, reads: 3, pause: 0.6)
        add(&line, 5_000_000)
        add(&line, 5_000_000, reads: 3, pause: 0.6)
        XCTAssertFalse(line.isSlow)
        for _ in 0..<4 { add(&line, 60_000, reads: 1) }
        XCTAssertFalse(line.isSlow, "Too little to tell")
        add(&line, 60_000)
        XCTAssertTrue(line.isSlow, "Over a second: at once")
        add(&line, 5_000_000)
        add(&line, 60_000)
        add(&line, 5_000_000)
        XCTAssertTrue(line.isSlow, "One text that compresses well is not a faster line")
        add(&line, 5_000_000)
        XCTAssertFalse(line.isSlow)
        // With less, one pause of over a second is taken for the line's speed.
        add(&line, 5_000_000, reads: 3, pause: 1.1)
        XCTAssertTrue(line.isSlow)
        add(&line, 5_000_000)
        add(&line, 5_000_000)
        XCTAssertFalse(line.isSlow)
        // The end of a read can come a little after the rest of it: that is no fast line.
        line.began(1)
        for index in 0..<5 {
            line.received(32_768, now: Double(index) / 2)
            line.received(1000, now: Double(index) / 2 + 0.003)
        }
        line.ended(1)
        XCTAssertTrue(line.isSlow)
        add(&line, 5_000_000)
        add(&line, 5_000_000)
        XCTAssertFalse(line.isSlow)
        // The whole of it at once.
        add(&line, 60_000)
        for _ in 0..<2 {
            line.began(1)
            for _ in 0..<7 { line.received(16_384, now: 5) }
            line.ended(1)
        }
        XCTAssertFalse(line.isSlow)

        // Dropped before a second read came, twice: it held the line all the same.
        for time in [0.0, 10] {
            XCTAssertFalse(line.isSlow)
            line.began(3)
            line.received(16_384, now: time)
            line.ended(4, droppedAt: time + 5)
            line.ended(3, droppedAt: time + 0.7)
        }
        XCTAssertTrue(line.isSlow)
        line = CoreLineSpeed()
        for time in [0.0, 10, 20] {
            line.began(3)
            line.received(16_384, now: time)
            line.ended(3, droppedAt: time + 0.3)
            line.began(3)
            line.ended(3, droppedAt: time + 5)
        }
        XCTAssertFalse(line.isSlow)
        // After the first window it is held back, and says nothing of the line.
        line.began(1)
        for index in 0..<256 { line.received(4096, now: index < 70 ? Double(index) / 200 : Double(index)) }
        line.ended(1)
        XCTAssertFalse(line.isSlow)
    }

    func testTheOutputOfTheLastHalfSecond() {
        var recent = CoreRecentBytes()
        recent.add(1000, now: 10)
        recent.add(500, now: 10.3)
        XCTAssertEqual(recent.total(now: 10.3), 1500)
        XCTAssertEqual(recent.total(now: 10.5), 500)
        XCTAssertEqual(recent.total(now: 11), 0)
    }

    /// A slow line takes long, and that is no reason to throw away what came.
    func testAHistoryEndsOnlyWhenNothingComes() {
        let limits = CoreFindWidening.Limits.history
        XCTAssertEqual(limits.quietUntil(now: 60, hadBytes: true, current: 50, started: 0), 70)
        XCTAssertEqual(limits.quietUntil(now: 60, hadBytes: false, current: 65, started: 0), 65)
        func verdict(_ now: TimeInterval, quiet: TimeInterval) -> CoreFindWidening.Verdict {
            CoreFindWidening.verdict(paintComplete: false, candidateRows: { 0 }, candidateColumns: 80, displayedRows: { 0 }, displayedColumns: 80,
                                     margin: 1, now: now, started: 0, quietUntil: quiet, limits: limits)
        }
        XCTAssertEqual(verdict(60, quiet: 60.1), .wait)
        XCTAssertEqual(verdict(60, quiet: 60), .drop(.late))
        XCTAssertEqual(CoreFindWidening.nextCheck(quietUntil: 60, started: 0, limits: limits), 60)
    }
}
