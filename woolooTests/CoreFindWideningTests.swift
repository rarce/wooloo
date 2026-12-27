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
        XCTAssertEqual(CoreFindWidening.quietUntil(now: 1, hadBytes: true, current: 0.2, started: 0), 1 + CoreFindWidening.paintQuiet, accuracy: 1e-9)
        XCTAssertEqual(CoreFindWidening.quietUntil(now: 1, hadBytes: false, current: 0.2, started: 0), 0.2, accuracy: 1e-9)
        XCTAssertEqual(CoreFindWidening.quietUntil(now: 9.95, hadBytes: true, current: 9.9, started: 0), 10, accuracy: 1e-9)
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
}
