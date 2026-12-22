import XCTest
@testable import wooloo

/// The jump history's stack: jumps, back, forward, a new branch, a closed tab (#453). Foundation only.
final class EditorJumpHistoryTests: XCTestCase {
    private func place(_ id: String, _ line: Int?, _ column: Int? = 1) -> EditorJumpPlace {
        EditorJumpPlace(documentID: id, line: line, column: line == nil ? nil : column)
    }
    private let open: (String) -> Bool = { _ in true }

    func testBackAndForwardWalkTheJumps() {
        // At a:40, jump to a:200, then to b:7.
        var history = EditorJumpHistory()
        history.record(origin: place("a", 40))
        history.record(origin: place("a", 200))
        XCTAssertEqual(history.back(from: place("b", 7), isOpen: open), place("a", 200))
        XCTAssertEqual(history.back(from: place("a", 200), isOpen: open), place("a", 40))
        XCTAssertNil(history.back(from: place("a", 40), isOpen: open), "nothing before the first place")
        XCTAssertEqual(history.forward(from: place("a", 40), isOpen: open), place("a", 200))
        XCTAssertEqual(history.forward(from: place("a", 200), isOpen: open), place("b", 7), "the live position, kept when going back")
        XCTAssertNil(history.forward(from: place("b", 7), isOpen: open))
    }

    func testANewJumpAfterGoingBackForgetsWhatWasAhead() {
        var history = EditorJumpHistory()
        history.record(origin: place("a", 1))
        history.record(origin: place("a", 10))
        XCTAssertEqual(history.back(from: place("a", 50), isOpen: open), place("a", 10))
        history.record(origin: place("a", 10))
        XCTAssertFalse(history.canGoForward(from: place("a", 10), isOpen: open), "the branch ahead is gone")
        XCTAssertEqual(history.back(from: place("c", 3), isOpen: open), place("a", 10))
    }

    func testTheSamePlaceTwiceIsOneEntry() {
        var history = EditorJumpHistory()
        history.record(origin: place("a", 5, 1))
        history.record(origin: place("a", 5, 9))
        XCTAssertEqual(history.entries, [place("a", 5, 9)], "the column moved on the same line")
        XCTAssertFalse(history.canGoBack(from: place("a", 5), isOpen: open), "the only place is where the person already is")
    }

    func testTheEntryThatWasLeftTakesTheCurrentPosition() {
        var history = EditorJumpHistory()
        history.record(origin: place("a", 1))
        XCTAssertEqual(history.back(from: place("b", 4), isOpen: open), place("a", 1))
        // The person moved on in a before pressing Forward.
        XCTAssertEqual(history.forward(from: place("a", 30), isOpen: open), place("b", 4))
        XCTAssertEqual(history.back(from: place("b", 4), isOpen: open), place("a", 30), "where they had moved to")
    }

    func testAClosedTabIsSkipped() {
        var history = EditorJumpHistory()
        history.record(origin: place("a", 1))
        history.record(origin: place("gone", 8))
        history.record(origin: place("c", 2))
        let alive: (String) -> Bool = { $0 != "gone" }
        XCTAssertEqual(history.back(from: place("d", 9), isOpen: alive), place("c", 2))
        XCTAssertEqual(history.back(from: place("c", 2), isOpen: alive), place("a", 1), "gone is skipped")
        XCTAssertEqual(history.forward(from: place("a", 1), isOpen: alive), place("c", 2))
        XCTAssertEqual(history.forward(from: place("c", 2), isOpen: alive), place("d", 9))
        XCTAssertFalse(history.entries.contains { $0.documentID == "gone" })
    }

    /// Back, then the tab under the cursor closes: Forward still has the place that was ahead.
    func testClosingTheTabOfTheCurrentEntryDoesNotLoseTheNextOne() {
        var history = EditorJumpHistory()
        history.record(origin: place("a", 1))
        history.record(origin: place("b", 2))
        history.record(origin: place("c", 3))
        XCTAssertEqual(history.back(from: place("d", 4), isOpen: open), place("c", 3))
        XCTAssertEqual(history.back(from: place("c", 3), isOpen: open), place("b", 2))
        let withoutB: (String) -> Bool = { $0 != "b" }
        // The person is "at" b, which closes; they are shown a:1 now.
        XCTAssertEqual(history.forward(from: place("a", 1), isOpen: withoutB), place("c", 3), "c was ahead and is kept")
        XCTAssertEqual(history.forward(from: place("c", 3), isOpen: withoutB), place("d", 4))
        XCTAssertEqual(history.back(from: place("d", 4), isOpen: withoutB), place("c", 3))
        XCTAssertEqual(history.back(from: place("c", 3), isOpen: withoutB), place("a", 1), "the place that was shown instead of b")
    }

    func testNothingChangesWhenThereIsNowhereToGo() {
        var history = EditorJumpHistory()
        XCTAssertNil(history.back(from: place("a", 1), isOpen: open))
        XCTAssertNil(history.forward(from: place("a", 1), isOpen: open))
        XCTAssertEqual(history, EditorJumpHistory())
        history.record(origin: place("a", 3))
        let before = history
        XCTAssertNil(history.back(from: place("a", 3), isOpen: open))
        XCTAssertEqual(history, before, "a refused back leaves the history as it was")
    }

    /// A review is a place with no line: file → ⌃− → Review.
    func testATabWithNoLineIsAPlace() {
        var history = EditorJumpHistory()
        history.record(origin: place("review", nil))
        XCTAssertEqual(history.back(from: place("a", 12), isOpen: open), place("review", nil))
        XCTAssertNil(history.back(from: place("review", nil), isOpen: open))
        XCTAssertEqual(history.forward(from: place("review", nil), isOpen: open), place("a", 12))
        var again = EditorJumpHistory()
        again.record(origin: place("review", nil))
        again.record(origin: place("review", nil))
        XCTAssertEqual(again.entries.count, 1, "the same tab with no line twice is one place")
    }

    func testItKeepsTheLastHundred() {
        var history = EditorJumpHistory()
        for line in 1...150 { history.record(origin: place("a", line)) }
        XCTAssertEqual(history.entries.count, 100)
        XCTAssertEqual(history.entries.first, place("a", 51))
        XCTAssertEqual(history.entries.last, place("a", 150))
    }

    func testBackAndForwardAnswerWhatTheyWouldDo() {
        var history = EditorJumpHistory()
        history.record(origin: place("a", 1))
        XCTAssertTrue(history.canGoBack(from: place("b", 2), isOpen: open))
        XCTAssertFalse(history.canGoForward(from: place("b", 2), isOpen: open))
        _ = history.back(from: place("b", 2), isOpen: open)
        XCTAssertTrue(history.canGoForward(from: place("a", 1), isOpen: open))
        XCTAssertFalse(history.canGoBack(from: place("a", 1), isOpen: open))
    }
}
