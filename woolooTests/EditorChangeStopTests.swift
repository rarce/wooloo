import CodeEditSourceEditor
import XCTest
@testable import wooloo

/// The gutter's changes as the keyboard walks them (#445), from real diffs.
final class EditorChangeStopTests: XCTestCase {
    private func lines(_ values: [String]) -> String { values.joined(separator: "\n") + "\n" }
    private let base = (1...10).map(String.init)

    private func stops(text: [String], head: [String]? = nil, index: [String]? = nil) -> [EditorChangeStop] {
        let changes = EditorLineChanges.changes(text: lines(text), head: lines(head ?? base), index: lines(index ?? base))
        return EditorChangeStop.stops(from: changes, lineCount: text.count + 1)
    }

    func testStagedAndUnstagedChangesAreWalkedInLineOrderAndWrap() {
        var index = base
        index[2] = "staged"
        var text = index
        text[7] = "unstaged"
        let stops = stops(text: text, head: base, index: index)
        XCTAssertEqual(stops.map(\.line), [2, 7], "the staged one is a stop too")
        XCTAssertEqual(stops.map(\.kind), [.modified, .modified])

        var line = 0
        var visited: [Int] = []
        for _ in 0..<4 {
            let next = EditorChangeWalk.next(from: line, in: stops, lineCount: 11)!
            visited.append(next)
            line = stops[next].landing(lineCount: 11)
        }
        XCTAssertEqual(visited, [0, 1, 0, 1], "in order, and back to the first after the last")
        XCTAssertEqual(EditorChangeWalk.previous(from: 2, in: stops, lineCount: 11), 1, "before the first, the last")
    }

    func testAnAddedRangeAndADeletionAreStops() {
        var text = base
        text.removeSubrange(1..<3)               // lines 2 and 3 removed: a deletion before the new line 2
        text.insert(contentsOf: ["a", "b", "c"], at: 6)
        let stops = stops(text: text)
        XCTAssertEqual(stops.map(\.kind), [.deleted, .added])
        XCTAssertEqual(stops[0].count, 0)
        XCTAssertEqual(stops[1].count, 3)
        XCTAssertEqual(EditorChangeWalk.next(from: stops[0].line, in: stops, lineCount: 12), 1)
    }

    func testADeletionAtTheEndIsAnchoredOnTheLineAfterTheLastOne() {
        // The text ends with a newline, so its last line is the empty one the removed lines were before.
        let text = Array(base.dropLast(2))
        let stops = stops(text: text)
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(stops.first?.kind, .deleted)
        XCTAssertEqual(stops.first?.line, text.count)
        XCTAssertEqual(EditorChangeWalk.current(line: text.count, in: stops, lineCount: text.count + 1), 0, "the cursor on that line is on the change")
    }

    func testTheStopsOfTheChangesAreWhatTheRulerAndTheStatusReadAndNothingElse() {
        // A file with no index version has no changes, and a file that matches has none either.
        XCTAssertEqual(EditorChangeStop.stops(from: EditorLineChanges.changes(text: lines(base), head: nil, index: nil), lineCount: 11), [])
        XCTAssertEqual(stops(text: base), [])
    }

    func testTrackingIsPublishedFromTheBases() {
        let coordinator = EditorLineChangeCoordinator()
        XCTAssertEqual(coordinator.tracking, .unknown)
        coordinator.setBases(head: nil, index: nil)
        XCTAssertEqual(coordinator.tracking, .untracked)
        coordinator.setBases(head: "a\n", index: "a\n")
        XCTAssertEqual(coordinator.tracking, .tracked)
        coordinator.setBases(head: nil, index: "a\n")
        XCTAssertEqual(coordinator.tracking, .tracked, "a new file that is staged is tracked")
    }
}
