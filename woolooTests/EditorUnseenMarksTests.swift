import XCTest
@testable import wooloo

/// The rules of the gutter's rings for a change on disk not seen yet (#481 N10). Foundation only.
final class EditorUnseenMarksTests: XCTestCase {
    private func span(_ newLine: Int, _ newCount: Int, _ oldLine: Int, _ oldCount: Int) -> EditorUnseenSpan {
        EditorUnseenSpan(newLine: newLine, newCount: newCount, oldLine: oldLine, oldCount: oldCount)
    }

    private func hunk(_ line: Int, _ count: Int, _ identity: String) -> EditorUnseenHunk {
        EditorUnseenHunk(line: line, count: count, identity: identity)
    }

    // MARK: Identity

    func testAHunkIsToldByItsNewTextNotByItsLine() {
        let old = ["a", "b", "c"]
        let first = EditorUnseenMarks.hunks(of: [span(1, 1, 1, 1)], old: old, new: ["a", "B", "c"])
        // The same change after two lines were added above it.
        let moved = EditorUnseenMarks.hunks(of: [span(3, 1, 1, 1)], old: old, new: ["x", "y", "a", "B", "c"])
        XCTAssertEqual(first[0].identity, moved[0].identity)
        XCTAssertNotEqual(first[0].line, moved[0].line)
    }

    func testAReloadThatChangesAHunkGivesItAnotherIdentity() {
        let old = ["a", "b", "c"]
        let one = EditorUnseenMarks.hunks(of: [span(1, 1, 1, 1)], old: old, new: ["a", "B", "c"])
        let two = EditorUnseenMarks.hunks(of: [span(1, 1, 1, 1)], old: old, new: ["a", "BB", "c"])
        XCTAssertNotEqual(one[0].identity, two[0].identity)
    }

    func testIdenticalHunksAreToldByTheirOrder() {
        let new = ["x", "k", "x", "k"]
        let found = EditorUnseenMarks.hunks(of: [span(1, 1, 1, 1), span(3, 1, 3, 1)], old: ["x", "j", "x", "j"], new: new)
        XCTAssertEqual(found.count, 2)
        XCTAssertNotEqual(found[0].identity, found[1].identity)
        XCTAssertTrue(found[0].identity.hasSuffix("#0"))
        XCTAssertTrue(found[1].identity.hasSuffix("#1"))
        XCTAssertEqual(found[0].identity.dropLast(2), found[1].identity.dropLast(2), "the same text, counted")
    }

    func testAPureDeletionIsToldByItsOldSide() {
        let old = ["a", "gone", "b"]
        let found = EditorUnseenMarks.hunks(of: [span(1, 0, 1, 1)], old: old, new: ["a", "b"])
        XCTAssertTrue(found[0].isDeletion)
        XCTAssertTrue(found[0].identity.hasPrefix("d:"))
        let other = EditorUnseenMarks.hunks(of: [span(1, 0, 1, 1)], old: ["a", "else", "b"], new: ["a", "b"])
        XCTAssertNotEqual(found[0].identity, other[0].identity)
    }

    func testTheHashSeparatesLines() {
        XCTAssertNotEqual(EditorUnseenMarks.hash(["ab", "c"]), EditorUnseenMarks.hash(["a", "bc"]))
        XCTAssertEqual(EditorUnseenMarks.hash(["a"]), EditorUnseenMarks.hash(["a"]))
    }

    // MARK: Which hunk a caret is in

    func testACaretInAHunkSeesIt() {
        let hunks = [hunk(4, 3, "a"), hunk(10, 0, "d"), hunk(20, 1, "b")]
        XCTAssertEqual(EditorUnseenMarks.hunks(at: [5], in: hunks), ["a"])
        XCTAssertEqual(EditorUnseenMarks.hunks(at: [4], in: hunks), ["a"], "its first line")
        XCTAssertEqual(EditorUnseenMarks.hunks(at: [6], in: hunks), ["a"], "its last line")
        XCTAssertEqual(EditorUnseenMarks.hunks(at: [7], in: hunks), [])
        XCTAssertEqual(EditorUnseenMarks.hunks(at: [10], in: hunks), ["d"], "a deletion is on the line it precedes")
        XCTAssertEqual(EditorUnseenMarks.hunks(at: [5, 20], in: hunks), ["a", "b"], "several cursors")
        XCTAssertEqual(EditorUnseenMarks.hunks(at: [], in: hunks), [])
    }

    // MARK: The rings

    private func rings(_ hunks: [EditorUnseenHunk], seen: Set<String> = [], notes: Set<Int> = [], lines: Int = 100,
                       dirty: Bool = false) -> [EditorUnseenRing] {
        EditorUnseenMarks.rings(for: hunks, seen: seen, noteLines: notes, lineCount: lines, isDirty: dirty)
    }

    func testARingIsOnTheFirstLineOfTheHunk() {
        let found = rings([hunk(39, 5, "a")])
        XCTAssertEqual(found, [EditorUnseenRing(line: 40, identity: "a")], "1-based, the first line")
        XCTAssertEqual(found[0].label, "Changed on disk, not seen yet, line 40")
    }

    func testASeenHunkHasNoRing() {
        XCTAssertEqual(rings([hunk(1, 1, "a"), hunk(5, 1, "b")], seen: ["a"]).map(\.identity), ["b"])
    }

    func testANoteMarkKeepsItsLineAndTheRingMovesToTheNextFreeOne() {
        XCTAssertEqual(rings([hunk(39, 5, "a")], notes: [40]).map(\.line), [41])
        XCTAssertEqual(rings([hunk(39, 5, "a")], notes: [40, 41]).map(\.line), [42])
    }

    func testAHunkWhoseEveryLineHasANoteHasNoRing() {
        XCTAssertEqual(rings([hunk(39, 2, "a")], notes: [40, 41]), [])
        XCTAssertEqual(rings([hunk(39, 1, "a")], notes: [40]), [])
    }

    func testADeletionHasItsRingOnTheLineAfterTheWedgeOrNone() {
        XCTAssertEqual(rings([hunk(9, 0, "d")]).map(\.line), [10])
        XCTAssertEqual(rings([hunk(9, 0, "d")], notes: [10]), [], "a deletion has no next line of its own")
        XCTAssertEqual(rings([hunk(100, 0, "d")], lines: 100), [], "a deletion after the last line has no line")
    }

    func testUnsavedEditsHideTheRingsAndUndoBringsThemBack() {
        let hunks = [hunk(3, 1, "a")]
        XCTAssertEqual(rings(hunks, dirty: true), [])
        XCTAssertEqual(rings(hunks, dirty: false).count, 1)
    }

    func testNoBaselineMeansNoRings() {
        XCTAssertEqual(rings([]), [])
    }

    // MARK: When a caret counts

    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let one = UUID()
    private let two = UUID()
    private func place(_ location: Int) -> [NSRange] { [NSRange(location: location, length: 0)] }

    func testThePersonsOwnCaretCountsAtOnce() {
        var gate = EditorUnseenSeenGate()
        XCTAssertTrue(gate.admits(place(4), at: t0, marksGeneration: one, currentGeneration: one))
    }

    func testTheSelectionAReloadResetsBeforeItsMarksArriveIsNotTheirs() {
        // A first reload drew marks for `one`; a second began (`two`), its text replaced, its selection reset to the top.
        var gate = EditorUnseenSeenGate()
        gate.textReplaced(at: t0)
        XCTAssertFalse(gate.admits(place(0), at: t0.addingTimeInterval(0.05), marksGeneration: one, currentGeneration: two),
                       "the marks are of the text before")
        // Its marks arrive; the reset is long over, and a click counts.
        XCTAssertTrue(gate.admits(place(40), at: t0.addingTimeInterval(1), marksGeneration: two, currentGeneration: two))
    }

    func testTheSelectionThatComesWithAReplacementWaitsAMoment() {
        var gate = EditorUnseenSeenGate()
        gate.textReplaced(at: t0)
        XCTAssertFalse(gate.admits(place(0), at: t0.addingTimeInterval(0.1), marksGeneration: one, currentGeneration: one))
        XCTAssertTrue(gate.admits(place(0), at: t0.addingTimeInterval(EditorUnseenSeenGate.settling),
                                  marksGeneration: one, currentGeneration: one))
    }

    func testAReplacementEndsTheRestoredSelectionsSkip() {
        var gate = EditorUnseenSeenGate()
        gate.shown(with: place(12), at: t0)
        gate.textReplaced(at: t0.addingTimeInterval(1))
        // A selection equal to the restored one, after the text was replaced and the wait is over, is the person's.
        XCTAssertTrue(gate.admits(place(12), at: t0.addingTimeInterval(3), marksGeneration: one, currentGeneration: one))
    }

    func testAMarkSetThatNeverArrivedSeesNothing() {
        var gate = EditorUnseenSeenGate()
        XCTAssertFalse(gate.admits(place(3), at: t0, marksGeneration: nil, currentGeneration: one))
    }

    func testTheSelectionAShownTabWasRestoredWithIsNotThePerson() {
        var gate = EditorUnseenSeenGate()
        gate.shown(with: place(12), at: t0)
        // Applied late, well after the wait: still the restore.
        XCTAssertFalse(gate.admits(place(12), at: t0.addingTimeInterval(5), marksGeneration: one, currentGeneration: one))
        // The next change is the person's.
        XCTAssertTrue(gate.admits(place(30), at: t0.addingTimeInterval(6), marksGeneration: one, currentGeneration: one))
    }
}
