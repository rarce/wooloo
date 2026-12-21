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
        XCTAssertEqual(CoreFindWidening.nextCheck(quietUntil: 3, started: 0), 3, accuracy: 1e-9)
        XCTAssertEqual(CoreFindWidening.nextCheck(quietUntil: 30, started: 0), 10, accuracy: 1e-9)
    }

    func testTheDepthIsMoreThanTheEmulatorCanHold() {
        // 10 MB at 8 bytes a cell and 80 columns.
        XCTAssertGreaterThan(CoreFindWidening.history, (10 << 20) / (80 * 8))
    }
}
