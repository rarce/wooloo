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

    func testTheSwitchWaitsForTheSameOutputAndOnlyAMomentWithNothingToLose() {
        func switches(_ level: Bool, _ losesPlace: Bool, _ now: Double) -> Bool {
            CoreFindWidening.switches(level: level, losesPlace: losesPlace, now: now, paintedAt: 5)
        }
        XCTAssertTrue(switches(true, true, 5))
        XCTAssertFalse(switches(false, false, 6.9))
        XCTAssertTrue(switches(false, false, 7))
        XCTAssertFalse(switches(false, true, 1000))
    }

    /// A time that has passed would have the layout loop go round without a pause.
    func testNothingThatHasPassedIsWaitedFor() {
        func next(_ now: Double) -> Double? { CoreFindWidening.nextCheck(quietUntil: 6, started: 0, paintedAt: 5, now: now) }
        XCTAssertEqual(next(5.5), 6)
        XCTAssertEqual(next(6), 7)
        XCTAssertNil(next(7))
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
