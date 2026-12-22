import XCTest
@testable import wooloo

/// Walking the editor's uncommitted changes (#445): the order, the wrap, and what is said. Foundation only.
final class EditorChangeWalkTests: XCTestCase {
    private func stop(_ line: Int, _ count: Int = 1, _ kind: EditorChangeStop.Kind = .modified) -> EditorChangeStop {
        EditorChangeStop(line: line, count: count, kind: kind)
    }

    private let lines = 100

    private var stops: [EditorChangeStop] { [stop(2, 3), stop(10), stop(20, 0, .deleted)] }

    // MARK: Walking

    func testNextFromBetweenChangesGoesToTheFirstThatStartsAfter() {
        XCTAssertEqual(EditorChangeWalk.next(from: 5, in: stops, lineCount: lines), 1)
        XCTAssertEqual(EditorChangeWalk.next(from: 0, in: stops, lineCount: lines), 0)
        XCTAssertEqual(EditorChangeWalk.next(from: 15, in: stops, lineCount: lines), 2)
    }

    func testPreviousFromBetweenChangesGoesToTheLastThatStartsBefore() {
        XCTAssertEqual(EditorChangeWalk.previous(from: 5, in: stops, lineCount: lines), 0)
        XCTAssertEqual(EditorChangeWalk.previous(from: 15, in: stops, lineCount: lines), 1)
        XCTAssertEqual(EditorChangeWalk.previous(from: 30, in: stops, lineCount: lines), 2)
    }

    func testNextAndPreviousWrapAround() {
        XCTAssertEqual(EditorChangeWalk.next(from: 20, in: stops, lineCount: lines), 0, "after the last, the first")
        XCTAssertEqual(EditorChangeWalk.next(from: 30, in: stops, lineCount: lines), 0, "past the last stop")
        XCTAssertEqual(EditorChangeWalk.previous(from: 2, in: stops, lineCount: lines), 2, "before the first, the last")
        XCTAssertEqual(EditorChangeWalk.previous(from: 0, in: stops, lineCount: lines), 2, "above the first stop")
    }

    func testFromTheMiddleOfAChangeTheCurrentOneIsLeftNotRestarted() {
        // Line 4 is the third line of the change that covers 2...4.
        XCTAssertEqual(EditorChangeWalk.current(line: 4, in: stops, lineCount: lines), 0)
        XCTAssertEqual(EditorChangeWalk.next(from: 4, in: stops, lineCount: lines), 1)
        XCTAssertEqual(EditorChangeWalk.previous(from: 4, in: stops, lineCount: lines), 2, "not to line 2 of the same change")
        XCTAssertEqual(EditorChangeWalk.previous(from: 10, in: stops, lineCount: lines), 0)
    }

    func testAMoveLandsOnTheStopItWentTo() {
        // Going to a stop puts the cursor on its first line: that is the stop it is then on, whichever way it goes.
        for forward in [true, false] {
            var line = 7
            var visited: [Int] = []
            for _ in 0..<7 {
                let index = (forward ? EditorChangeWalk.next : EditorChangeWalk.previous)(line, stops, lines)!
                visited.append(index)
                line = stops[index].line
                XCTAssertEqual(EditorChangeWalk.current(line: line, in: stops, lineCount: lines), index)
            }
            XCTAssertEqual(visited.count, 7)
            XCTAssertEqual(Set(visited), [0, 1, 2], "visits every change")
        }
    }

    func testOneChangeStaysOnItWhicheverWay() {
        let one = [stop(5, 2)]
        XCTAssertEqual(EditorChangeWalk.next(from: 5, in: one, lineCount: lines), 0)
        XCTAssertEqual(EditorChangeWalk.previous(from: 5, in: one, lineCount: lines), 0)
        XCTAssertEqual(EditorChangeWalk.next(from: 0, in: one, lineCount: lines), 0)
        XCTAssertEqual(EditorChangeWalk.previous(from: 9, in: one, lineCount: lines), 0)
    }

    func testNoChangesNoMove() {
        XCTAssertNil(EditorChangeWalk.next(from: 0, in: [], lineCount: lines))
        XCTAssertNil(EditorChangeWalk.previous(from: 0, in: [], lineCount: lines))
        XCTAssertNil(EditorChangeWalk.current(line: 0, in: [], lineCount: lines))
    }

    func testADeletionIsOnItsAnchorLineOnly() {
        let deletion = [stop(8, 0, .deleted), stop(12)]
        XCTAssertEqual(EditorChangeWalk.current(line: 8, in: deletion, lineCount: lines), 0)
        XCTAssertNil(EditorChangeWalk.current(line: 9, in: deletion, lineCount: lines))
        XCTAssertEqual(EditorChangeWalk.next(from: 8, in: deletion, lineCount: lines), 1)
        XCTAssertEqual(EditorChangeWalk.previous(from: 12, in: deletion, lineCount: lines), 0)
    }

    func testChangesOnTheSameLandingLineAreOnePlaceRepresentedByTheOneWithLines() {
        let places = EditorChangeWalk.normalized([stop(9), stop(4, 2, .added), stop(4, 0, .deleted), stop(1)], lineCount: lines)
        XCTAssertEqual(places, [stop(1), stop(4, 2, .added), stop(9)])
        XCTAssertEqual(EditorChangeWalk.normalized([stop(9, 0, .deleted), stop(9)], lineCount: lines), [stop(9)], "whichever order")
    }

    func testADeletionAtTheEndAndAChangeOnTheLastLineAreOnePlace() {
        // 10 lines (0...9): the last line is changed and lines were removed after it, so the deletion's anchor is 10, past the end.
        let end = EditorChangeWalk.normalized([stop(2), stop(9), stop(10, 0, .deleted)], lineCount: 10)
        XCTAssertEqual(end, [stop(2), stop(9)], "no place nobody can reach")
        XCTAssertEqual(EditorChangeWalk.next(from: 9, in: end, lineCount: 10), 0, "goes elsewhere, never to the same line")
        XCTAssertEqual(EditorChangeWalk.previous(from: 9, in: end, lineCount: 10), 0)
        XCTAssertEqual(EditorChangeWalk.next(from: 5, in: end, lineCount: 10), 1)
        // The only place stays put, as with one change.
        let only = EditorChangeWalk.normalized([stop(9), stop(10, 0, .deleted)], lineCount: 10)
        XCTAssertEqual(only.count, 1)
        XCTAssertEqual(EditorChangeWalk.next(from: 9, in: only, lineCount: 10), 0)
        XCTAssertEqual(EditorChangeWalk.previous(from: 9, in: only, lineCount: 10), 0)
        // A deletion alone at the end lands on the last line and is the current place there.
        let alone = EditorChangeWalk.normalized([stop(10, 0, .deleted)], lineCount: 10)
        XCTAssertEqual(EditorChangeWalk.current(line: 9, in: alone, lineCount: 10), 0)
        XCTAssertEqual(EditorChangeWalk.next(from: 9, in: alone, lineCount: 10), 0)
    }

    func testTheKeysApplyOnlyWithTheKeyboardAndChanges() {
        XCTAssertTrue(EditorChangeWalk.appliesToKeys(hasKeyboard: true, changes: 1))
        XCTAssertFalse(EditorChangeWalk.appliesToKeys(hasKeyboard: false, changes: 5), "the explorer or a field has the keyboard")
        XCTAssertFalse(EditorChangeWalk.appliesToKeys(hasKeyboard: true, changes: 0))
    }

    // MARK: Status

    func testStatusOnAChangeAndAtRest() {
        XCTAssertEqual(EditorChangeWalk.status(line: 10, stops: stops, lineCount: lines, tracking: .tracked), "Change 2 of 3")
        XCTAssertEqual(EditorChangeWalk.status(line: 4, stops: stops, lineCount: lines, tracking: .tracked), "Change 1 of 3", "in the middle of a change")
        XCTAssertEqual(EditorChangeWalk.status(line: 6, stops: stops, lineCount: lines, tracking: .tracked), "3 uncommitted changes")
        XCTAssertEqual(EditorChangeWalk.status(line: 0, stops: [stop(5)], lineCount: lines, tracking: .tracked), "1 uncommitted change")
    }

    func testStatusWithNoChangesOrNotInGit() {
        XCTAssertEqual(EditorChangeWalk.status(line: 0, stops: [], lineCount: lines, tracking: .tracked), "No changes")
        XCTAssertEqual(EditorChangeWalk.status(line: 0, stops: [], lineCount: lines, tracking: .untracked), "Not tracked")
        XCTAssertEqual(EditorChangeWalk.status(line: 0, stops: stops, lineCount: lines, tracking: .untracked), "Not tracked")
        XCTAssertNil(EditorChangeWalk.status(line: 0, stops: stops, lineCount: lines, tracking: .unknown), "nothing until the bases are read")
    }

    func testShortStatusKeepsTheCountsAndNeverDropsThem() {
        XCTAssertEqual(EditorChangeWalk.shortStatus(line: 10, stops: stops, lineCount: lines, tracking: .tracked), "2/3")
        XCTAssertEqual(EditorChangeWalk.shortStatus(line: 6, stops: stops, lineCount: lines, tracking: .tracked), "3 changes")
        XCTAssertEqual(EditorChangeWalk.shortStatus(line: 0, stops: [], lineCount: lines, tracking: .tracked), "No changes")
        XCTAssertEqual(EditorChangeWalk.shortStatus(line: 0, stops: [], lineCount: lines, tracking: .untracked), "Not tracked")
        XCTAssertNil(EditorChangeWalk.shortStatus(line: 0, stops: stops, lineCount: lines, tracking: .unknown))
    }

    // MARK: Announcement

    func testAnnouncementNamesTheLinesAndTheKind() {
        let lines = 100
        XCTAssertEqual(EditorChangeWalk.announcement(index: 1, of: 5, stop: stop(11, 7), lineCount: lines), "Change 2 of 5, lines 12–18, modified")
        XCTAssertEqual(EditorChangeWalk.announcement(index: 2, of: 5, stop: stop(29, 1, .added), lineCount: lines), "Change 3 of 5, line 30, added")
        XCTAssertEqual(EditorChangeWalk.announcement(index: 3, of: 5, stop: stop(39, 0, .deleted), lineCount: lines),
                       "Change 4 of 5, lines removed above line 40")
        XCTAssertEqual(EditorChangeWalk.announcement(index: 4, of: 5, stop: stop(100, 0, .deleted), lineCount: lines),
                       "Change 5 of 5, lines removed at the end of the file")
        XCTAssertEqual(EditorChangeWalk.announcement(index: 4, of: 5, stop: stop(99, 0, .deleted), lineCount: lines),
                       "Change 5 of 5, lines removed at the end of the file", "the empty last line of a text that ends with a newline")
        XCTAssertEqual(EditorChangeWalk.announcement(index: 4, of: 5, stop: stop(98, 0, .deleted), lineCount: lines),
                       "Change 5 of 5, lines removed above line 99")
    }

    // MARK: The ruler's value

    func testRulerValueWithOneChange() {
        XCTAssertEqual(EditorChangeWalk.rulerValue(stops: [stop(11)], lineCount: 50), "1 change: line 12 modified")
    }

    func testRulerValueWithFiveChangesListsThemAll() {
        let five = [stop(11, 7), stop(29, 1, .added), stop(39, 0, .deleted), stop(50, 2), stop(60, 3, .added)]
        XCTAssertEqual(EditorChangeWalk.rulerValue(stops: five, lineCount: 100),
                       "5 changes: lines 12–18 modified, line 30 added, lines removed above line 40, lines 51–52 modified, lines 61–63 added")
    }

    func testRulerValueIsCappedWithManyChanges() {
        let many = (0..<38).map { stop(11 + $0 * 3) }
        XCTAssertEqual(EditorChangeWalk.rulerValue(stops: many, lineCount: 500), "38 changes; the first at line 12")
    }

    func testRulerValueListsUpToTheLimitAndNoMore() {
        let limit = EditorChangeWalk.rulerListLimit
        let listed = EditorChangeWalk.rulerValue(stops: (0..<limit).map { stop($0 * 2) }, lineCount: 500)
        XCTAssertTrue(listed.hasPrefix("\(limit) changes: line 1 modified"), listed)
        XCTAssertEqual(EditorChangeWalk.rulerValue(stops: (0..<(limit + 1)).map { stop($0 * 2) }, lineCount: 500),
                       "\(limit + 1) changes; the first at line 1")
    }

    func testRulerValueWithNoChanges() {
        XCTAssertEqual(EditorChangeWalk.rulerValue(stops: [], lineCount: 10), "No changes")
    }
}
