import XCTest
@testable import wooloo

/// Review notes (epic #385, issue #393): anchoring, the message, the list and its sends, the file, the target
/// and the Add Note action. Everything above the macOS section is Foundation-only.
enum NoteFixture {
    /// A unified diff of `old` to `new` as git prints it with three lines of context.
    static func unified(_ path: String, old: [String], new: [String], context: Int = 3) -> String {
        // Longest common subsequence, then the edit script.
        var table = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                table[i][j] = old[i] == new[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var ops: [(mark: Character, text: String)] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, old[i] == new[j] { ops.append((" ", old[i])); i += 1; j += 1 }
            else if i < old.count, j == new.count || table[i + 1][j] >= table[i][j + 1] { ops.append(("-", old[i])); i += 1 }
            else { ops.append(("+", new[j])); j += 1 }
        }
        let changed = ops.indices.filter { ops[$0].mark != " " }
        guard !changed.isEmpty else { return "" }
        // Hunks: runs of changes whose gaps are at most twice the context.
        var groups: [[Int]] = [[changed[0]]]
        for index in changed.dropFirst() {
            if index - groups[groups.count - 1].last! - 1 <= 2 * context { groups[groups.count - 1].append(index) }
            else { groups.append([index]) }
        }
        var text = "diff --git a/\(path) b/\(path)\nindex 1111111..2222222 100644\n--- a/\(path)\n+++ b/\(path)\n"
        for group in groups {
            let from = max(group.first! - context, 0), to = min(group.last! + context, ops.count - 1)
            var oldStart = 1, newStart = 1
            for op in ops[..<from] {
                if op.mark != "+" { oldStart += 1 }
                if op.mark != "-" { newStart += 1 }
            }
            let body = ops[from...to]
            let oldCount = body.filter { $0.mark != "+" }.count, newCount = body.filter { $0.mark != "-" }.count
            text += "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\n"
            for op in body { text += "\(op.mark)\(op.text)\n" }
        }
        return text
    }

    static func diff(_ path: String = "a.swift", old: [String], new: [String]) -> ParsedDiff {
        ParsedDiff(unified(path, old: old, new: new))
    }

    /// The id of the hunk line with `text` and `kind`, the `nth` such line.
    static func id(_ text: String, _ kind: DiffLine.Kind, in diff: ParsedDiff, nth: Int = 0) -> DiffLineID {
        var seen = 0
        for file in diff.files {
            for hunk in file.hunks {
                for (ordinal, line) in hunk.lines.enumerated() where line.text == text && line.kind == kind {
                    if seen == nth { return .hunkLine(hunk.id, ordinal: ordinal) }
                    seen += 1
                }
            }
        }
        preconditionFailure("no \(kind) line \(text)")
    }

    static func lines(_ prefix: String, _ range: ClosedRange<Int>) -> [String] { range.map { "\(prefix)\($0)" } }

    nonisolated(unsafe) private static var nextCreated: TimeInterval = 1_000

    static func note(_ text: String = "Why?", path: String = "a.swift", scope: ReviewScope = .unstaged,
                     kind: ReviewNote.Kind = .line, start: (ReviewNoteAnchor.Side, Int) = (.new, 12),
                     end: (ReviewNoteAnchor.Side, Int)? = nil, quote: [(String, String)] = [("+", "let x = 1")],
                     id: UUID = UUID(), created: TimeInterval? = nil) -> ReviewNote {
        let last = end ?? start
        // Notes written one after another have distinct times unless a test says otherwise, so no order hangs on a tie.
        nextCreated += 1
        return ReviewNote(id: id, created: Date(timeIntervalSince1970: created ?? nextCreated), text: text, path: path, scope: scope, kind: kind,
                          start: ReviewNoteAnchor(side: start.0, line: start.1, text: "t", before: []),
                          end: ReviewNoteAnchor(side: last.0, line: last.1, text: "t", before: []),
                          quote: quote.map { ReviewNoteQuotedLine(mark: $0.0, text: $0.1) }, omittedQuoteLines: 0)
    }

    /// A snapshot of one Space `w1` whose panes, each with an agent, are at the given directories.
    static func snapshot(panes: [(id: String, cwd: String)]) throws -> HerdrSnapshot {
        let object: [String: Any] = [
            "workspaces": [["workspace_id": "w1", "label": "one"]],
            "tabs": [["tab_id": "t1", "workspace_id": "w1", "label": "t"]],
            "panes": panes.map { ["pane_id": $0.id, "workspace_id": "w1", "tab_id": "t1", "cwd": $0.cwd, "agent_status": "idle"] },
            "agents": panes.map { ["pane_id": $0.id, "workspace_id": "w1", "agent": "claude", "name": "agent-\($0.id)", "agent_status": "idle"] },
            "layouts": [], "focused_workspace_id": "w1", "focused_tab_id": "t1", "focused_pane_id": panes.first?.id ?? "",
        ]
        return try JSONDecoder().decode(HerdrSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
    }

    static func temporaryDirectory() -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wooloo-notes-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private extension ReviewNoteResolution {
    var isLocated: Bool { if case .located = self { true } else { false } }
}

final class ReviewNoteAnchorTests: XCTestCase {
    private let base = NoteFixture.lines("l", 1...10)

    private func edited(_ changes: [Int: String]) -> [String] {
        base.enumerated().map { changes[$0.offset + 1] ?? $0.element }
    }

    private func make(_ ids: [DiffLineID], in diff: ParsedDiff, scope: ReviewScope = .unstaged) throws -> ReviewNote {
        try XCTUnwrap(ReviewNoteAnchors.make(lines: ids, text: "Why?", scope: scope, in: diff))
    }

    func testANoteOnOneLineIsALineNoteWithItsSideAndNumber() throws {
        let diff = NoteFixture.diff(old: base, new: edited([5: "X5"]))
        let note = try make([NoteFixture.id("X5", .added, in: diff)], in: diff)
        XCTAssertEqual(note.kind, .line)
        XCTAssertEqual(note.path, "a.swift")
        XCTAssertEqual(note.start, ReviewNoteAnchor(side: .new, line: 5, text: "X5", before: ["l3", "l4"]))
        XCTAssertEqual(note.end, note.start)
        XCTAssertEqual(note.quote, [ReviewNoteQuotedLine(mark: "+", text: "X5")])
    }

    func testARemovedLineIsAnchoredOnTheOldSide() throws {
        let diff = NoteFixture.diff(old: base, new: edited([5: "X5"]))
        let note = try make([NoteFixture.id("l5", .removed, in: diff)], in: diff)
        XCTAssertEqual(note.start.side, .old)
        XCTAssertEqual(note.start.line, 5)
    }

    func testALineMovedByCodeAboveIsFoundAtItsNewNumber() throws {
        let diff = NoteFixture.diff(old: base, new: edited([5: "X5"]))
        let note = try make([NoteFixture.id("X5", .added, in: diff)], in: diff)
        let moved = NoteFixture.diff(old: base, new: ["h1", "h2"] + edited([5: "X5"]))
        guard case .located(let start, let end) = ReviewNoteAnchors.resolve(note, in: moved, loadedPaths: ["a.swift"]) else {
            return XCTFail("not located")
        }
        XCTAssertEqual(start.line, 7)
        XCTAssertEqual(start, end)
        XCTAssertEqual(start.side, .new)
    }

    func testAnEditedLineIsOutdated() throws {
        let diff = NoteFixture.diff(old: base, new: edited([5: "X5"]))
        let note = try make([NoteFixture.id("X5", .added, in: diff)], in: diff)
        let edited = NoteFixture.diff(old: base, new: edited([5: "X5!"]))
        XCTAssertEqual(ReviewNoteAnchors.resolve(note, in: edited, loadedPaths: ["a.swift"]), .outdated)
    }

    func testANoteOnABraceWhoseLineIsGoneDoesNotLandOnAnotherBrace() throws {
        let file = ["a {", "  x", "}", "b {", "  y", "}"]
        let added = file[0...2] + ["c {", "  z", "}"] + file[3...]
        let diff = NoteFixture.diff(old: file, new: Array(added))
        let note = try make([NoteFixture.id("}", .added, in: diff)], in: diff)
        XCTAssertEqual(note.start.line, 6)
        // Another change: a header is added on top, and the `}` of the first block shows as context.
        let other = NoteFixture.diff(old: file, new: ["// header"] + file)
        XCTAssertEqual(ReviewNoteAnchors.resolve(note, in: other, loadedPaths: ["a.swift"]), .outdated)
        // The scrolling anchor of #386 would have taken that brace; a note must not.
        let anchor = try XCTUnwrap(DiffAnchor(NoteFixture.id("}", .added, in: diff), side: .new, in: diff))
        XCTAssertNotNil(anchor.resolve(in: other))
    }

    /// Two hunks that both start with a context `}`: a note at the start of the second has no lines before it, so it
    /// must not land on the first when lines are inserted between them.
    func testANoteAtTheStartOfAHunkDoesNotLandOnAnotherHunkThatStartsTheSame() throws {
        let old = ["}", "p1", "q1", "r1"] + NoteFixture.lines("f", 1...20) + ["}", "p2", "q2", "r2"]
        func changed(inserting: Bool = false) -> [String] {
            var new = old
            new[3] = "R1"
            new[old.count - 1] = "R2"
            if inserting { new.insert(contentsOf: NoteFixture.lines("ins", 1...10), at: 14) }
            return new
        }
        let diff = NoteFixture.diff(old: old, new: changed())
        XCTAssertEqual(diff.files[0].hunks.count, 2)
        let start = NoteFixture.id("}", .context, in: diff, nth: 1)
        let note = try make([start, NoteFixture.id("R2", .added, in: diff)], in: diff)
        XCTAssertEqual(note.start.before, [], "a hunk's first line has no lines before it")
        XCTAssertTrue(ReviewNoteAnchors.resolve(note, in: diff, loadedPaths: ["a.swift"]).isLocated)
        let moved = NoteFixture.diff(old: old, new: changed(inserting: true))
        XCTAssertEqual(ReviewNoteAnchors.resolve(note, in: moved, loadedPaths: ["a.swift"]), .outdated)
    }

    func testAPathTheCompleteListDoesNotHaveIsSettledSoItsNoteIsOutdatedNotPending() {
        let paths: Set<String> = ["listed-loaded", "listed-loading", "gone"]
        let listed: Set<String> = ["listed-loaded", "listed-loading"]
        let settled = ReviewNoteAnchors.settledPaths(paths, listIsComplete: true, isListed: listed.contains, isLoaded: { $0 == "listed-loaded" })
        XCTAssertEqual(settled, ["listed-loaded", "gone"])
        let loading = ReviewNoteAnchors.settledPaths(paths, listIsComplete: false, isListed: listed.contains, isLoaded: { $0 == "listed-loaded" })
        XCTAssertEqual(loading, ["listed-loaded"], "while the list is loading nothing is known about the others")
    }

    func testARangeWhoseInsideChangedButWhoseEndsRemainIsLocated() throws {
        let diff = NoteFixture.diff(old: base, new: edited([4: "L4", 5: "L5", 6: "L6"]))
        let ids = ["L4", "L5", "L6"].map { NoteFixture.id($0, .added, in: diff) }
        let note = try make(ids, in: diff)
        XCTAssertEqual(note.kind, .range)
        let inside = NoteFixture.diff(old: base, new: edited([4: "L4", 5: "M5", 6: "L6"]))
        guard case .located(let start, let end) = ReviewNoteAnchors.resolve(note, in: inside, loadedPaths: ["a.swift"]) else {
            return XCTFail("not located")
        }
        XCTAssertEqual([start.line, end.line], [4, 6])
        XCTAssertEqual(note.quote.map(\.text), ["L4", "L5", "L6"], "the quotation is what the person saw")
    }

    func testARangeWhoseEndIsFoundBeforeItsStartIsOutdated() throws {
        // Lines 10 and 11 repeat lines 2 and 3, so the start can be found again at 12 with the same lines before it.
        var repeated = base + NoteFixture.lines("l", 11...20)
        repeated[9] = "l2"
        repeated[10] = "l3"
        func changed(_ edits: [Int: String]) -> [String] { repeated.enumerated().map { edits[$0.offset + 1] ?? $0.element } }
        let diff = NoteFixture.diff(old: repeated, new: changed([4: "A", 8: "B"]))
        let note = try make(["A", "B"].map { NoteFixture.id($0, .added, in: diff) }, in: diff)
        XCTAssertEqual(note.start.before, ["l2", "l3"])
        let moved = NoteFixture.diff(old: repeated, new: changed([8: "B", 12: "A"]))
        XCTAssertEqual(ReviewNoteAnchors.resolve(note, in: moved, loadedPaths: ["a.swift"]), .outdated)
        XCTAssertEqual(ReviewNoteAnchors.resolve(note, in: diff, loadedPaths: ["a.swift"]).isLocated, true)
    }

    func testAFileThatIsNotLoadedIsPendingAndOneThatIsLoadedWithoutTheLinesIsOutdated() throws {
        let diff = NoteFixture.diff(old: base, new: edited([5: "X5"]))
        let note = try make([NoteFixture.id("X5", .added, in: diff)], in: diff)
        let empty = ParsedDiff("")
        XCTAssertEqual(ReviewNoteAnchors.resolve(note, in: empty, loadedPaths: []), .pending)
        XCTAssertEqual(ReviewNoteAnchors.resolve(note, in: empty, loadedPaths: ["a.swift"]), .outdated)
        let elsewhere = NoteFixture.diff("b.swift", old: base, new: edited([5: "X5"]))
        XCTAssertEqual(ReviewNoteAnchors.resolve(note, in: elsewhere, loadedPaths: ["b.swift"]), .pending)
    }

    func testAHunkNoteIsAnchoredOnItsFirstAndLastChangedLinesAndQuotesTheWholeHunk() throws {
        let diff = NoteFixture.diff(old: base, new: edited([4: "L4", 6: "L6"]))
        let hunk = try XCTUnwrap(diff.files.first?.hunks.first?.id)
        let note = try XCTUnwrap(ReviewNoteAnchors.make(hunk: hunk, text: "Hunk", scope: .all, in: diff))
        XCTAssertEqual(note.kind, .hunk)
        XCTAssertEqual([note.start.side, note.end.side], [.old, .new])
        XCTAssertEqual(note.start.text, "l4")
        XCTAssertEqual(note.end.text, "L6")
        XCTAssertEqual(note.quote.count, diff.files[0].hunks[0].lines.count)
        XCTAssertEqual(note.scope, .all)
    }

    func testAMixedRangeIsAnchoredOnEachEndsOwnSide() throws {
        let diff = NoteFixture.diff(old: base, new: edited([5: "X5"]))
        let ids = [NoteFixture.id("l5", .removed, in: diff), NoteFixture.id("X5", .added, in: diff)]
        let note = try make(ids, in: diff)
        XCTAssertEqual([note.start.side, note.end.side], [.old, .new])
        XCTAssertEqual(ReviewNoteAnchors.resolve(note, in: diff, loadedPaths: ["a.swift"]),
                       .located(start: ReviewNotePlace(id: ids[0], side: .old, line: 5), end: ReviewNotePlace(id: ids[1], side: .new, line: 5)))
    }

    func testALongQuotationIsKeptToFortyLinesOfThreeHundredCharacters() throws {
        let long = String(repeating: "é", count: 400)
        let old = NoteFixture.lines("o", 1...60).enumerated().map { $0.offset == 0 ? long : $0.element }
        let new = NoteFixture.lines("n", 1...60)
        let diff = NoteFixture.diff(old: old, new: new)
        let hunk = try XCTUnwrap(diff.files.first?.hunks.first?.id)
        let note = try XCTUnwrap(ReviewNoteAnchors.make(hunk: hunk, text: "x", scope: .unstaged, in: diff))
        XCTAssertEqual(note.quote.count, 40)
        XCTAssertGreaterThan(note.omittedQuoteLines, 0)
        XCTAssertTrue(note.quote.allSatisfy { $0.text.count <= 301 })
        XCTAssertTrue(note.quote.contains { $0.text.hasSuffix("…") })
    }

    func testNothingIsNotedForNoLinesOrForALineTheDiffDoesNotHave() throws {
        let diff = NoteFixture.diff(old: base, new: edited([5: "X5"]))
        XCTAssertNil(ReviewNoteAnchors.make(lines: [], text: "x", scope: .unstaged, in: diff))
        let other = NoteFixture.diff(old: base, new: edited([2: "X2"]))
        XCTAssertNil(ReviewNoteAnchors.make(lines: [NoteFixture.id("X2", .added, in: other)], text: "x", scope: .unstaged, in: diff))
    }

    func testANoteSurvivesTheJSONRoundTrip() throws {
        let diff = NoteFixture.diff(old: base, new: edited([5: "X5"]))
        let note = try make([NoteFixture.id("X5", .added, in: diff)], in: diff, scope: .staged)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var whole = note
        whole.created = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(try decoder.decode(ReviewNote.self, from: encoder.encode(whole)), whole)
    }

    // MARK: #417 N4: marks in the margin

    func testALocatedNoteMarksItsLastLineAndAnOutdatedOneTheNearestLine() {
        var new = NoteFixture.lines("l", 1...20)
        new[9] = "changed"
        let diff = NoteFixture.diff(old: NoteFixture.lines("l", 1...20), new: new)
        let added = NoteFixture.id("changed", .added, in: diff)
        let removed = NoteFixture.id("l10", .removed, in: diff)
        let located = NoteFixture.note(start: (.new, 10)), twice = NoteFixture.note(start: (.new, 10))
        let outdated = NoteFixture.note(start: (.old, 10)), elsewhere = NoteFixture.note(path: "b.swift", start: (.new, 3))
        let place = ReviewNotePlace(id: added, side: .new, line: 10)
        let marks = ReviewNoteAnchors.markers([located, twice, outdated, elsewhere], resolutions: [
            located.id: .located(start: place, end: place), twice.id: .located(start: place, end: place),
            outdated.id: .outdated, elsewhere.id: .outdated,
        ], in: diff)
        XCTAssertEqual(marks[added], DiffLineDecoration(noteCount: 2, outdated: false))
        XCTAssertEqual(marks[removed], DiffLineDecoration(noteCount: 1, outdated: true), "the old line 10 is still there")
        XCTAssertEqual(marks.count, 2, "a file not in the diff has no line to mark")
    }
}

final class ReviewNoteFormatTests: XCTestCase {
    private func place(_ scope: ReviewScope, _ side: ReviewNoteAnchor.Side, _ line: Int, kind: ReviewNote.Kind = .line) -> String {
        let note = NoteFixture.note(scope: scope, kind: kind, start: (side, line))
        return ReviewNoteFormat.place(of: note, start: (side, line), end: (side, line))
    }

    func testAWorkTreeLineIsJustItsNumber() {
        XCTAssertEqual(place(.unstaged, .new, 12), "line 12")
        XCTAssertEqual(place(.all, .new, 12), "line 12")
        XCTAssertEqual(place(.branch, .new, 12), "line 12")
    }

    func testEachScopeNamesTheVersionItsNumberIsAbout() {
        XCTAssertEqual(place(.unstaged, .old, 7), "line 7 of the index")
        XCTAssertEqual(place(.staged, .new, 12), "line 12 of the staged version")
        XCTAssertEqual(place(.staged, .old, 7), "line 7 of HEAD")
        XCTAssertEqual(place(.all, .old, 7), "line 7 of HEAD")
        XCTAssertEqual(place(.branch, .old, 7), "line 7 of the branch point")
    }

    func testARangeOnOneSideAndAHunk() {
        let note = NoteFixture.note(scope: .staged, kind: .range, start: (.new, 12), end: (.new, 14))
        XCTAssertEqual(ReviewNoteFormat.place(of: note, start: (.new, 12), end: (.new, 14)), "lines 12-14 of the staged version")
        let hunk = NoteFixture.note(scope: .unstaged, kind: .hunk, start: (.new, 3), end: (.new, 9))
        XCTAssertEqual(ReviewNoteFormat.place(of: hunk, start: (.new, 3), end: (.new, 9)), "hunk, lines 3-9")
    }

    func testAMixedRangeNamesBothSides() {
        let note = NoteFixture.note(scope: .all, kind: .range, start: (.old, 12), end: (.new, 14))
        XCTAssertEqual(ReviewNoteFormat.place(of: note, start: (.old, 12), end: (.new, 14)),
                       "lines 12-14 (from old 12 to new 14; old is HEAD, new is the work tree)")
        let staged = NoteFixture.note(scope: .staged, kind: .range, start: (.old, 1), end: (.new, 2))
        XCTAssertEqual(ReviewNoteFormat.place(of: staged, start: (.old, 1), end: (.new, 2)),
                       "lines 1-2 (from old 1 to new 2; old is HEAD, new is the staged version)")
    }

    func testTheMessageHasTheHeaderEachNotesPlaceQuotationAndText() {
        let one = NoteFixture.note("Rename this to `displayName`.\nAnd say why.", path: "src/greet.swift", scope: .staged, kind: .range,
                                   start: (.new, 12), end: (.new, 13),
                                   quote: [("+", "    let name = user.name"), (" ", "    print(name)")], id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        let two = NoteFixture.note("Why was this removed?", path: "src/util.swift", scope: .all, start: (.old, 7), quote: [("-", "    return nil")],
                                   id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)
        let resolutions: [UUID: ReviewNoteResolution] = [one.id: .located(
            start: ReviewNotePlace(id: .revealed(DiffFileKey(old: nil, new: nil), old: 0, new: 0), side: .new, line: 12),
            end: ReviewNotePlace(id: .revealed(DiffFileKey(old: nil, new: nil), old: 0, new: 0), side: .new, line: 13)),
            two.id: .outdated]
        let message = ReviewNoteFormat.message(for: [one, two], worktree: "dev (feature/x)", resolutions: resolutions)
        XCTAssertEqual(message, """
        Review notes on dev (feature/x), 2 notes:

        1. src/greet.swift, lines 12-13 of the staged version
        > +    let name = user.name
        >      print(name)
        Rename this to `displayName`.
        And say why.

        2. src/util.swift, line 7 of HEAD (these lines are not in the diff any more; quoted as they were)
        > -    return nil
        Why was this removed?

        """)
    }

    func testAnUncheckedNoteSaysNothingAboutWhetherItsLinesRemain() {
        let note = NoteFixture.note(scope: .branch, start: (.old, 3))
        let message = ReviewNoteFormat.message(for: [note], worktree: "w", resolutions: [note.id: .unchecked])
        XCTAssertTrue(message.contains("a.swift, line 3 of the branch point\n"))
        XCTAssertFalse(message.contains("not in the diff"))
    }

    func testANoteWrittenInOtherScopeIsPlacedByTheNumbersItsOwnScopeFound() {
        let note = NoteFixture.note(scope: .unstaged, start: (.new, 40))
        let place = ReviewNotePlace(id: .revealed(DiffFileKey(old: nil, new: nil), old: 0, new: 0), side: .new, line: 44)
        let message = ReviewNoteFormat.message(for: [note], worktree: "w", resolutions: [note.id: .located(start: place, end: place)])
        XCTAssertTrue(message.contains("a.swift, line 44\n"), message)
        XCTAssertFalse(message.contains("not in the diff"))
    }

    func testALongQuotationShowsTwentyLinesChangedOnesFirstAndCountsTheRest() {
        var quote: [(String, String)] = (1...30).map { (" ", "ctx\($0)") }
        quote[25] = ("+", "added")
        quote[28] = ("-", "removed")
        let note = NoteFixture.note(kind: .hunk, quote: quote)
        let shown = ReviewNoteFormat.quoted(note)
        XCTAssertEqual(shown.lines.count, 20)
        XCTAssertEqual(shown.omitted, 10)
        XCTAssertTrue(shown.lines.contains { $0.text == "added" } && shown.lines.contains { $0.text == "removed" })
        XCTAssertEqual(shown.lines.prefix(3).map(\.text), ["ctx1", "ctx2", "ctx3"], "context fills the rest in patch order")
        let message = ReviewNoteFormat.message(for: [note], worktree: "w", resolutions: [:])
        XCTAssertTrue(message.contains("> … 10 more lines\n"))
    }

    func testTheMessageHoldsNoInstruction() {
        let note = NoteFixture.note("Just a note")
        let message = ReviewNoteFormat.message(for: [note], worktree: "w", resolutions: [:])
        XCTAssertEqual(message, "Review notes on w, 1 note:\n\n1. a.swift, line 12\n> +let x = 1\nJust a note\n")
    }

    func testTheSanitiserRunsAfterTheFormatOnWhatTheQuotationHolds() {
        let note = NoteFixture.note(quote: [("+", "x\u{1B}[201~y\u{202E}z")])
        let message = ReviewNoteSanitizer.sanitize(ReviewNoteFormat.message(for: [note], worktree: "w", resolutions: [:]))
        XCTAssertFalse(message.unicodeScalars.contains { $0.value == 0x1B })
        XCTAssertTrue(message.contains("\\u{202E}"))
    }
}

final class ReviewNoteListTests: XCTestCase {
    private func notes(_ count: Int) -> [ReviewNote] {
        (0..<count).map { NoteFixture.note("n\($0)", created: TimeInterval(1_000 + $0)) }
    }

    func testAddKeepsTheOrderAndRefusesEmptyLongAndTooMany() throws {
        var list = ReviewNoteList()
        let first = NoteFixture.note("one"), second = NoteFixture.note("two")
        try list.add(first)
        try list.add(second)
        XCTAssertEqual(list.notes.map(\.text), ["one", "two"])
        XCTAssertThrowsError(try list.add(NoteFixture.note("  \n "))) { XCTAssertEqual($0 as? ReviewNoteList.Refusal, .empty) }
        XCTAssertThrowsError(try list.add(NoteFixture.note(String(repeating: "a", count: ReviewNote.maximumTextBytes + 1)))) {
            XCTAssertEqual($0 as? ReviewNoteList.Refusal, .tooLong)
        }
        XCTAssertNoThrow(try list.add(NoteFixture.note(String(repeating: "a", count: ReviewNote.maximumTextBytes))))
        var full = ReviewNoteList(notes: notes(ReviewNoteList.maximumNotes))
        XCTAssertThrowsError(try full.add(NoteFixture.note("more"))) { XCTAssertEqual($0 as? ReviewNoteList.Refusal, .full) }
    }

    func testEditAndDelete() throws {
        var list = ReviewNoteList(notes: notes(3))
        let id = list.notes[1].id
        try list.setText("changed", of: id)
        XCTAssertEqual(list.notes[1].text, "changed")
        XCTAssertThrowsError(try list.setText("", of: id))
        try list.remove(id)
        XCTAssertEqual(list.notes.map(\.text), ["n0", "n2"])
        XCTAssertThrowsError(try list.remove(id)) { XCTAssertEqual($0 as? ReviewNoteList.Refusal, .unknown) }
        try list.removeAll()
        XCTAssertTrue(list.notes.isEmpty)
    }

    func testASendIsSingleFlightAndBlocksEditsButNotAdds() throws {
        var list = ReviewNoteList(notes: notes(2))
        let batch = try XCTUnwrap(list.beginSend())
        XCTAssertEqual(batch.count, 2)
        XCTAssertNil(list.beginSend(), "a second Send does nothing")
        XCTAssertThrowsError(try list.setText("x", of: batch[0].id)) { XCTAssertEqual($0 as? ReviewNoteList.Refusal, .busy) }
        XCTAssertThrowsError(try list.remove(batch[0].id)) { XCTAssertEqual($0 as? ReviewNoteList.Refusal, .busy) }
        XCTAssertThrowsError(try list.removeAll()) { XCTAssertEqual($0 as? ReviewNoteList.Refusal, .busy) }
        XCTAssertThrowsError(try list.restoreLastSent()) { XCTAssertEqual($0 as? ReviewNoteList.Refusal, .busy) }
        XCTAssertNoThrow(try list.add(NoteFixture.note("added meanwhile")))
    }

    func testAPastedSendRemovesExactlyTheNotesOfItsMessage() throws {
        var list = ReviewNoteList(notes: notes(3))
        let chosen = Set(list.notes.prefix(2).map(\.id))
        let batch = try XCTUnwrap(list.beginSend(ids: chosen))
        try list.add(NoteFixture.note("added meanwhile"))
        list.finishSend(pasted: true)
        XCTAssertEqual(list.notes.map(\.text), ["n2", "added meanwhile"])
        XCTAssertEqual(list.lastSent.map(\.id), batch.map(\.id))
        XCTAssertFalse(list.isSending)
    }

    func testAnyOtherOutcomeKeepsEveryNote() throws {
        var list = ReviewNoteList(notes: notes(2))
        _ = list.beginSend()
        list.finishSend(pasted: false)
        XCTAssertEqual(list.notes.count, 2)
        XCTAssertTrue(list.lastSent.isEmpty)
        XCTAssertNotNil(list.beginSend(), "a send can start again")
    }

    func testNothingToSendDoesNotStartASend() {
        var list = ReviewNoteList()
        XCTAssertNil(list.beginSend())
        XCTAssertFalse(list.isSending)
        var some = ReviewNoteList(notes: notes(1))
        XCTAssertNil(some.beginSend(ids: [UUID()]))
    }

    func testRestoreLastSentPutsTheNotesBackInTheOrderTheyWereWrittenAndClearsTheBatch() throws {
        var list = ReviewNoteList(notes: notes(4))
        let chosen = Set([list.notes[0].id, list.notes[2].id])
        _ = list.beginSend(ids: chosen)
        list.finishSend(pasted: true)
        XCTAssertEqual(list.notes.map(\.text), ["n1", "n3"])
        try list.restoreLastSent()
        XCTAssertEqual(list.notes.map(\.text), ["n0", "n1", "n2", "n3"])
        XCTAssertTrue(list.lastSent.isEmpty)
    }

    func testMergeAddsOnlyTheNotesNotHereInTheOrderTheyWereWritten() {
        var list = ReviewNoteList(notes: [NoteFixture.note("b", created: 2_000)])
        let shared = list.notes[0]
        list.merge([NoteFixture.note("a", created: 1_000), shared, NoteFixture.note("c", created: 3_000)])
        XCTAssertEqual(list.notes.map(\.text), ["a", "b", "c"])
    }

    func testALaterPastedSendReplacesTheLastSentBatch() throws {
        var list = ReviewNoteList(notes: notes(3))
        _ = list.beginSend(ids: [list.notes[0].id])
        list.finishSend(pasted: true)
        _ = list.beginSend(ids: [list.notes[0].id])
        list.finishSend(pasted: true)
        XCTAssertEqual(list.lastSent.map(\.text), ["n1"])
    }
}

final class ReviewNotesFileTests: XCTestCase {
    private var directory: URL!
    private var file: ReviewNotesFile!

    override func setUp() {
        directory = NoteFixture.temporaryDirectory()
        file = ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json"))
    }

    override func tearDown() {
        ReviewNotesFile.flush()
        try? FileManager.default.removeItem(at: directory)
    }

    private func permissions(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
    }

    func testNotesRoundTripThroughTheFileWithOwnerOnlyPermissions() throws {
        let key = ReviewNotesFile.key(context: nil, root: "/r")
        let notes = [NoteFixture.note("one"), NoteFixture.note("two", scope: .staged)]
        file.saveLater(key: key, notes: notes)
        XCTAssertEqual(file.load(key: key).notes, notes)
        XCTAssertEqual(permissions(file.url), 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".tmp") }
        XCTAssertEqual(leftovers, [])
    }

    func testTwoWorktreesAndTwoMachinesKeepApart() {
        let local = ReviewNotesFile.key(context: nil, root: "/home/x/repo")
        let remote = ReviewNotesFile.key(context: "build-box", root: "/home/x/repo")
        let other = ReviewNotesFile.key(context: nil, root: "/home/x/other")
        file.saveLater(key: local, notes: [NoteFixture.note("local")])
        file.saveLater(key: remote, notes: [NoteFixture.note("remote")])
        file.saveLater(key: other, notes: [NoteFixture.note("other")])
        XCTAssertEqual(file.load(key: local).notes.map(\.text), ["local"])
        XCTAssertEqual(file.load(key: remote).notes.map(\.text), ["remote"])
        XCTAssertEqual(file.load(key: other).notes.map(\.text), ["other"])
    }

    func testWritesWaitingForTheQueueAreCoalescedAndTheLastValueWins() {
        let key = ReviewNotesFile.key(context: nil, root: "/r")
        for index in 0..<50 { file.saveLater(key: key, notes: [NoteFixture.note("v\(index)")]) }
        XCTAssertEqual(file.load(key: key).notes.map(\.text), ["v49"])
    }

    func testAnEmptyListRemovesTheWorktreesEntry() {
        let key = ReviewNotesFile.key(context: nil, root: "/r")
        file.saveLater(key: key, notes: [NoteFixture.note("one")])
        file.saveLater(key: key, notes: [])
        XCTAssertEqual(file.load(key: key).notes, [])
    }

    func testAFileThatCannotBeReadDisablesSavingAsAProblemThatMayPass() throws {
        let key = ReviewNotesFile.key(context: nil, root: "/r")
        file.save(key: key, notes: [NoteFixture.note("a")])
        XCTAssertEqual(chmod(file.url.path, 0o000), 0)
        let failing = file.load(key: key)
        XCTAssertTrue(failing.savingDisabled)
        XCTAssertTrue(failing.isTransient)
        XCTAssertEqual(failing.problem, ReviewNotesFile.unreadableMessage)
        XCTAssertEqual(chmod(file.url.path, 0o600), 0)
        XCTAssertFalse(file.load(key: key).savingDisabled)
    }

    func testAMissingFileIsEmpty() {
        let loaded = file.load(key: ReviewNotesFile.key(context: nil, root: "/r"))
        XCTAssertEqual(loaded.notes, [])
        XCTAssertFalse(loaded.savingDisabled)
    }

    func testAnUndecodableFileIsMovedAsideBeforeTheFirstWriteAndNotBefore() throws {
        try Data("not json".utf8).write(to: file.url)
        let key = ReviewNotesFile.key(context: nil, root: "/r")
        XCTAssertEqual(file.load(key: key).notes, [], "reading does not touch it")
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), "not json")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        file.save(key: key, notes: [NoteFixture.note("fresh")], now: now)
        let aside = directory.appendingPathComponent("review-notes.json.unreadable-20231114T221320Z")
        XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), "not json")
        XCTAssertEqual(permissions(aside), 0o600)
        XCTAssertEqual(file.load(key: key).notes.map(\.text), ["fresh"])
        // The next write finds a readable file and moves nothing.
        file.save(key: key, notes: [NoteFixture.note("again")], now: now.addingTimeInterval(60))
        let asides = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains(".unreadable-") }
        XCTAssertEqual(asides.count, 1)
    }

    func testOnlyTheThreeNewestUnreadableCopiesAreKept() throws {
        let key = ReviewNotesFile.key(context: nil, root: "/r")
        for index in 0..<5 {
            try Data("bad \(index)".utf8).write(to: file.url)
            file.save(key: key, notes: [NoteFixture.note("n")], now: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 60))
        }
        let asides = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains(".unreadable-") }.sorted()
        XCTAssertEqual(asides.count, 3)
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent(asides[0]), encoding: .utf8), "bad 2")
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent(asides[2]), encoding: .utf8), "bad 4")
    }

    func testAFileFromANewerVersionIsReadAsEmptyAndNeverWrittenOver() throws {
        let newer = #"{"version": 3, "worktrees": {"k": []}, "extra": true}"#
        try Data(newer.utf8).write(to: file.url)
        let key = ReviewNotesFile.key(context: nil, root: "/r")
        let loaded = file.load(key: key)
        XCTAssertEqual(loaded.notes, [])
        XCTAssertTrue(loaded.savingDisabled)
        file.save(key: key, notes: [NoteFixture.note("x")])
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), newer)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains(".unreadable-") }, [])
    }

    func testAReadErrorOtherThanAMissingFileNeverWipesTheOtherWorktrees() throws {
        let a = ReviewNotesFile.key(context: nil, root: "/a"), b = ReviewNotesFile.key(context: nil, root: "/b")
        file.save(key: a, notes: [NoteFixture.note("a")])
        // The file is there but cannot be read (as a transient EACCES or EIO): a save must not treat it as empty.
        XCTAssertEqual(chmod(file.url.path, 0o000), 0)
        file.save(key: b, notes: [NoteFixture.note("b")])
        XCTAssertEqual(file.load(key: a).notes, [], "unreadable now")
        XCTAssertEqual(chmod(file.url.path, 0o600), 0)
        XCTAssertEqual(file.load(key: a).notes.map(\.text), ["a"], "the other worktree's notes are still there")
        XCTAssertEqual(file.load(key: b).notes, [], "the refused save is retried with the next change")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.contains(".unreadable-") }, [])
        file.save(key: b, notes: [NoteFixture.note("b")])
        XCTAssertEqual(file.load(key: b).notes.map(\.text), ["b"])
        XCTAssertEqual(file.load(key: a).notes.map(\.text), ["a"])
    }

    func testSavingOneWorktreeLeavesTheOthersAlone() {
        let a = ReviewNotesFile.key(context: nil, root: "/a"), b = ReviewNotesFile.key(context: nil, root: "/b")
        file.saveLater(key: a, notes: [NoteFixture.note("a")])
        file.saveLater(key: b, notes: [NoteFixture.note("b")])
        file.saveLater(key: a, notes: [NoteFixture.note("a2")])
        XCTAssertEqual(file.load(key: a).notes.map(\.text), ["a2"])
        XCTAssertEqual(file.load(key: b).notes.map(\.text), ["b"])
    }
}

final class ReviewNoteTargetTests: XCTestCase {
    private struct Pane {
        let id: String
        let cwd: String
        var agent: String? = "claude"
        var status = "idle"
        var space = "w1"
        /// The tab in `w1`, by its label.
        var tab = "t"
    }

    private func snapshot(_ panes: [Pane]) throws -> HerdrSnapshot {
        let object: [String: Any] = [
            "workspaces": [["workspace_id": "w1", "label": "one"], ["workspace_id": "w2", "label": "two"]],
            "tabs": Set(panes.map(\.tab)).map { ["tab_id": "t1-\($0)", "workspace_id": "w1", "label": $0] }
                + [["tab_id": "t2", "workspace_id": "w2", "label": "t"]],
            "panes": panes.map { ["pane_id": $0.id, "workspace_id": $0.space, "tab_id": $0.space == "w1" ? "t1-\($0.tab)" : "t2", "cwd": $0.cwd, "agent_status": $0.status] },
            "agents": panes.compactMap { pane in
                pane.agent.map { ["pane_id": pane.id, "workspace_id": pane.space, "agent": $0, "name": $0, "agent_status": pane.status] }
            },
            "layouts": [],
            "focused_workspace_id": "w1", "focused_tab_id": "t1", "focused_pane_id": "p1",
        ]
        return try JSONDecoder().decode(HerdrSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func inputs(_ panes: [Pane], worktree: String = "/r/.worktrees/dev", others: [String] = ["/r"],
                        roles: [(name: String, path: String)] = [], terminals: [ReviewNoteTargets.Terminal] = [],
                        history: [String] = []) throws -> ReviewNoteTargets.Inputs {
        ReviewNoteTargets.Inputs(snapshot: try snapshot(panes), workspaceID: "w1", worktree: worktree, otherRoots: others,
                                 roles: roles, terminals: terminals, focusHistory: history)
    }

    private let dev = (name: "dev", path: "/r/.worktrees/dev")

    func testTheCrewRolesRecordedTerminalWinsOverAnAgentInTheSameWorktree() throws {
        let panes = [Pane(id: "p1", cwd: "/r"), Pane(id: "p2", cwd: "/r/.worktrees/dev"), Pane(id: "p3", cwd: "/r/.worktrees/dev")]
        let choice = try ReviewNoteTargets.choose(inputs(panes, roles: [dev], terminals: [.init(address: "p3", role: "dev")]))
        XCTAssertEqual(choice?.paneID, "p3")
        XCTAssertEqual(choice?.why, .crewRole("dev"))
    }

    /// #575: with several agents, the button and its menu say which one, and no two read the same.
    func testAgentsThatShareANameAreToldApartByTabElseByPane() throws {
        func names(_ panes: [Pane], terminals: [ReviewNoteTargets.Terminal] = []) throws -> [String] {
            try ReviewNoteTargets.candidates(inputs(panes, terminals: terminals)).map(\.name)
        }
        func pane(_ id: String, _ tab: String, agent: String = "claude-code") -> Pane {
            var pane = Pane(id: id, cwd: "/r")
            pane.tab = tab
            pane.agent = agent
            return pane
        }
        XCTAssertEqual(try names([pane("p1", "api")]), ["claude-code"], "one agent needs nothing more")
        XCTAssertEqual(try names([pane("p1", "api"), pane("p2", "web"), pane("p3", "web", agent: "codex")]),
                       ["claude-code · api", "claude-code · web", "codex"])
        XCTAssertEqual(try names([pane("p1", "2"), pane("p2", "3")]), ["claude-code · tab 2", "claude-code · tab 3"])
        XCTAssertEqual(try names([pane("p1", "api"), pane("p2", "api"), pane("p3", "web")]),
                       ["claude-code · p1", "claude-code · p2", "claude-code · web"])
        XCTAssertEqual(try names([pane("p1", "api"), pane("p2", "api")], terminals: [.init(address: "p2", role: "dev")]),
                       ["claude-code", "dev"], "a crew role is called by its role")
        let same = try names([pane("p1", "api"), pane("p2", "web"), pane("p3", "x", agent: "claude-code · api")])
        XCTAssertEqual(Set(same).count, 3, "\(same)")
    }

    func testALongNameIsCutWhereShownAndWholeBesides() throws {
        let long = "the agent that refactors the whole payment pipeline"
        var first = Pane(id: "p1", cwd: "/r"), second = Pane(id: "p2", cwd: "/r")
        first.agent = long
        second.agent = long + " again, the second"
        second.tab = "web"
        let choices = try ReviewNoteTargets.candidates(inputs([first, second]))
        XCTAssertEqual(choices.map(\.name), [long, long + " again, the second"])
        XCTAssertTrue(choices.allSatisfy { $0.shortName.count <= 40 && $0.shortName.contains("…") }, "\(choices.map(\.shortName))")
        XCTAssertNotEqual(choices[0].shortName, choices[1].shortName)
    }

    func testAnAgentNamedLikeTheRoleOnAnotherPaneDoesNotTakeItsPlace() throws {
        var checkout = Pane(id: "p1", cwd: "/r")
        checkout.agent = "dev"
        let panes = [checkout, Pane(id: "p3", cwd: "/r/.worktrees/dev")]
        let choice = try ReviewNoteTargets.choose(inputs(panes, roles: [dev], terminals: [.init(address: "p3", role: "dev")]))
        XCTAssertEqual(choice?.paneID, "p3")
    }

    func testARoleWithTwoTerminalsOrNoneFallsToTheAgentInTheWorktree() throws {
        let panes = [Pane(id: "p2", cwd: "/r/.worktrees/dev"), Pane(id: "p3", cwd: "/r/.worktrees/dev")]
        let two = try ReviewNoteTargets.choose(inputs(panes, roles: [dev], terminals: [.init(address: "p2", role: "dev"), .init(address: "p3", role: "dev")]))
        XCTAssertEqual(two?.why, .worktree)
        XCTAssertEqual(two?.paneID, "p2")
        let none = try ReviewNoteTargets.choose(inputs(panes, roles: [dev], terminals: []))
        XCTAssertEqual(none?.why, .worktree)
    }

    func testATerminalOfAnotherSpaceDoesNotCount() throws {
        var elsewhere = Pane(id: "p9", cwd: "/r/.worktrees/dev")
        elsewhere.space = "w2"
        let panes = [elsewhere, Pane(id: "p2", cwd: "/r/.worktrees/dev")]
        let choice = try ReviewNoteTargets.choose(inputs(panes, roles: [dev], terminals: [.init(address: "p9", role: "dev")]))
        XCTAssertEqual(choice?.paneID, "p2")
        XCTAssertEqual(choice?.why, .worktree)
    }

    func testAPaneBelongsToTheInnermostWorktreeThatHoldsIt() throws {
        let panes = [Pane(id: "p1", cwd: "/r/src"), Pane(id: "p2", cwd: "/r/.worktrees/dev/src")]
        let forCheckout = try ReviewNoteTargets.choose(inputs(panes, worktree: "/r", others: ["/r/.worktrees/dev"]))
        XCTAssertEqual(forCheckout?.paneID, "p1")
        let forDev = try ReviewNoteTargets.choose(inputs(panes, worktree: "/r/.worktrees/dev", others: ["/r"]))
        XCTAssertEqual(forDev?.paneID, "p2")
    }

    func testSeveralAgentsInOneWorktreePreferTheOneThatHadFocusThenOneNotBlockedThenTheFirst() throws {
        var blocked = Pane(id: "p2", cwd: "/r/.worktrees/dev")
        blocked.status = "blocked"
        let panes = [blocked, Pane(id: "p3", cwd: "/r/.worktrees/dev"), Pane(id: "p4", cwd: "/r/.worktrees/dev")]
        XCTAssertEqual(try ReviewNoteTargets.choose(inputs(panes))?.paneID, "p3", "not blocked before the first")
        XCTAssertEqual(try ReviewNoteTargets.choose(inputs(panes, history: ["p4", "p2"]))?.paneID, "p4", "focus first")
        XCTAssertEqual(try ReviewNoteTargets.choose(inputs(panes, history: ["p2"]))?.paneID, "p2", "even a blocked one that had focus")
    }

    func testWithNoPaneInTheWorktreeTheLastFocusedAgentOfTheSpaceIsTheTarget() throws {
        let panes = [Pane(id: "p1", cwd: "/elsewhere"), Pane(id: "p5", cwd: "/elsewhere")]
        let choice = try ReviewNoteTargets.choose(inputs(panes, history: ["gone", "p5", "p1"]))
        XCTAssertEqual(choice?.paneID, "p5")
        XCTAssertEqual(choice?.why, .lastFocused)
    }

    func testAPaneWithoutAnAgentIsNotATarget() throws {
        var shell = Pane(id: "p2", cwd: "/r/.worktrees/dev")
        shell.agent = nil
        XCTAssertNil(try ReviewNoteTargets.choose(inputs([shell], history: ["p2"])))
    }

    func testAgentsOfAnotherSpaceAreNeverChosen() throws {
        var other = Pane(id: "p9", cwd: "/r/.worktrees/dev")
        other.space = "w2"
        XCTAssertNil(try ReviewNoteTargets.choose(inputs([other], history: ["p9"])))
    }

    func testNoSnapshotAndNoAgentGiveNoTarget() throws {
        XCTAssertNil(ReviewNoteTargets.choose(ReviewNoteTargets.Inputs(snapshot: nil, workspaceID: "w1", worktree: "/r")))
        XCTAssertNil(try ReviewNoteTargets.choose(inputs([])))
    }

    func testTheMenuListsEveryLiveAgentOfTheSpace() throws {
        var shell = Pane(id: "p3", cwd: "/x")
        shell.agent = nil
        var other = Pane(id: "p4", cwd: "/x")
        other.space = "w2"
        let list = try ReviewNoteTargets.candidates(inputs([Pane(id: "p1", cwd: "/r"), Pane(id: "p2", cwd: "/r"), shell, other]))
        XCTAssertEqual(list.map(\.paneID), ["p1", "p2"])
    }

    /// A real herdr-core terminal list after a crew started roles in worktrees.
    func testTheCrewsOwnTerminalListFindsTheRolesPane() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Crew/worktree/terminals-after-start.json")
        let records = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        let terminals: [ReviewNoteTargets.Terminal] = records.compactMap { record in
            guard let address = record["address"] as? String, let labels = record["labels"] as? [String: String],
                  let role = labels["crew.tab"] else { return nil }
            return .init(address: address, role: role)
        }
        XCTAssertEqual(terminals.map(\.role).sorted(), ["wt-dev", "wt-lead"])
        let byRole = Dictionary(uniqueKeysWithValues: terminals.map { ($0.role, $0.address) })
        let root = "/tmp/crew-root"
        let panes = [Pane(id: byRole["wt-lead"]!, cwd: root), Pane(id: "pX", cwd: root + "/.worktrees/wt-dev"),
                     Pane(id: byRole["wt-dev"]!, cwd: root + "/.worktrees/wt-dev")]
        let choice = try ReviewNoteTargets.choose(inputs(panes, worktree: root + "/.worktrees/wt-dev", others: [root],
                                                         roles: [(name: "wt-dev", path: root + "/.worktrees/wt-dev")], terminals: terminals))
        XCTAssertEqual(choice?.paneID, byRole["wt-dev"])
        XCTAssertEqual(choice?.why, .crewRole("wt-dev"))
    }
}

final class ReviewNoteActionsTests: XCTestCase {
    private let diff = NoteFixture.diff(old: NoteFixture.lines("l", 1...10), new: ["x"] + NoteFixture.lines("l", 1...10))

    private func actions(ignoresWhitespace: Bool = false) -> ReviewNoteActions {
        ReviewNoteActions(options: DiffOptions(ignoresWhitespace: ignoresWhitespace), begin: { _ in })
    }

    func testALineSelectionOfOneFileAndAHunkCanBeNoted() throws {
        let line = NoteFixture.id("x", .added, in: diff)
        XCTAssertEqual(actions().availability(of: .addNote, for: .lines([line])), .available)
        let hunk = try XCTUnwrap(diff.files.first?.hunks.first?.id)
        XCTAssertEqual(actions().availability(of: .addNote, for: .hunk(hunk)), .available)
    }

    func testNothingARevealedLineOrAFileCanBeNotedAndTheAnswerHasNoReason() throws {
        let file = try XCTUnwrap(diff.files.first?.key)
        let revealed = DiffLineID.revealed(file, old: 1, new: 1)
        for target in [DiffTarget.lines([]), .lines([revealed]), .file(file)] {
            XCTAssertEqual(actions().availability(of: .addNote, for: target), .unavailable(reason: nil))
        }
    }

    func testLinesOfTwoFilesCannotBeNoted() {
        let one = NoteFixture.diff("a.swift", old: ["a"], new: ["b"])
        let two = NoteFixture.diff("b.swift", old: ["a"], new: ["b"])
        let target = DiffTarget.lines([NoteFixture.id("b", .added, in: one), NoteFixture.id("b", .added, in: two)])
        XCTAssertEqual(actions().availability(of: .addNote, for: target), .unavailable(reason: nil))
    }

    func testWhileWhitespaceIsIgnoredAddNoteIsRefusedWithTheHunkActionsReason() throws {
        let line = NoteFixture.id("x", .added, in: diff)
        let hunk = try XCTUnwrap(diff.files.first?.hunks.first?.id)
        for target in [DiffTarget.lines([line]), .hunk(hunk)] {
            XCTAssertEqual(actions(ignoresWhitespace: true).availability(of: .addNote, for: target),
                           .unavailable(reason: DiffOptions.hunkActionsOffReason))
        }
    }

    func testOtherActionsAreNotOffered() {
        let line = NoteFixture.id("x", .added, in: diff)
        for action in DiffAction.allCases where action != .addNote {
            XCTAssertEqual(actions().availability(of: action, for: .lines([line])), .unavailable(reason: nil))
        }
    }

    @MainActor
    func testPerformBeginsTheNoteOnTheMainActorOnlyWhenAvailable() async throws {
        let box = TargetBox()
        let line = NoteFixture.id("x", .added, in: diff)
        let live = ReviewNoteActions(options: DiffOptions(), begin: { box.targets.append($0) })
        try await live.perform(.addNote, on: .lines([line]))
        try await live.perform(.addNote, on: .lines([]))
        try await live.perform(.stage, on: .lines([line]))
        let off = ReviewNoteActions(options: DiffOptions(ignoresWhitespace: true), begin: { box.targets.append($0) })
        try await off.perform(.addNote, on: .lines([line]))
        XCTAssertEqual(box.targets.count, 1)
    }
}

@MainActor
private final class TargetBox {
    var targets: [DiffTarget] = []
}

#if os(macOS)
import Combine

/// The observable inbox and the registry that shares it between windows.
@MainActor
final class ReviewNoteInboxTests: XCTestCase {
    private var directory: URL!
    private var file: ReviewNotesFile!

    override func setUp() {
        directory = NoteFixture.temporaryDirectory()
        file = ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json"))
    }

    override func tearDown() {
        ReviewNotesFile.flush()
        try? FileManager.default.removeItem(at: directory)
    }

    func testTwoSessionsOnOneWorktreeShareOneInboxAndBothNotesSurvive() throws {
        let registry = ReviewNoteInboxes()
        let first = registry.inbox(context: nil, root: "/r", file: file)
        let second = registry.inbox(context: nil, root: "/r", file: file)
        XCTAssertTrue(first === second)
        try first.add(NoteFixture.note("from the first window"))
        try second.add(NoteFixture.note("from the second window"))
        XCTAssertEqual(first.notes.map(\.text), ["from the first window", "from the second window"])
        ReviewNotesFile.flush()
        // A new process starts with what was saved: both notes.
        let reopened = ReviewNoteInboxes().inbox(context: nil, root: "/r", file: file)
        XCTAssertEqual(reopened.notes.map(\.text), ["from the first window", "from the second window"])
    }

    func testAnotherWorktreeOrMachineIsAnotherInbox() throws {
        let registry = ReviewNoteInboxes()
        let local = registry.inbox(context: nil, root: "/r", file: file)
        XCTAssertFalse(local === registry.inbox(context: nil, root: "/other", file: file))
        XCTAssertFalse(local === registry.inbox(context: "box", root: "/r", file: file))
    }

    func testChangesAreSavedAndASentBatchLeavesTheFile() throws {
        let inbox = ReviewNoteInboxes().inbox(context: nil, root: "/r", file: file)
        try inbox.add(NoteFixture.note("one"))
        try inbox.add(NoteFixture.note("two"))
        let batch = try XCTUnwrap(inbox.beginSend(ids: [inbox.notes[0].id]))
        inbox.finishSend(pasted: true)
        XCTAssertEqual(batch.map(\.text), ["one"])
        XCTAssertEqual(file.load(key: inbox.key).notes.map(\.text), ["two"])
        try inbox.restoreLastSent()
        XCTAssertEqual(file.load(key: inbox.key).notes.map(\.text), ["one", "two"])
    }

    func testAFileFromANewerVersionKeepsTheInboxInMemoryOnly() throws {
        let newer = #"{"version": 3, "worktrees": {}}"#
        try Data(newer.utf8).write(to: file.url)
        let inbox = ReviewNoteInboxes().inbox(context: nil, root: "/r", file: file)
        XCTAssertTrue(inbox.savingDisabled)
        try inbox.add(NoteFixture.note("kept in memory"))
        ReviewNotesFile.flush()
        XCTAssertEqual(inbox.notes.count, 1)
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), newer)
    }

    func testNotesThatCouldNotBeReadAreMergedAndSavingResumesOnceTheFileCanBeRead() throws {
        let key = ReviewNotesFile.key(context: nil, root: "/r")
        file.save(key: key, notes: [NoteFixture.note("on disk", created: 1_000)])
        XCTAssertEqual(chmod(file.url.path, 0o000), 0)
        let inbox = ReviewNoteInboxes().inbox(context: nil, root: "/r", file: file)
        XCTAssertEqual(inbox.savingProblem, ReviewNotesFile.unreadableMessage)
        XCTAssertTrue(inbox.notes.isEmpty)
        // Still unreadable: the note stays in memory and nothing is written.
        try inbox.add(NoteFixture.note("in memory", created: 2_000))
        ReviewNotesFile.flush()
        XCTAssertTrue(inbox.savingDisabled)
        XCTAssertEqual(chmod(file.url.path, 0o600), 0)
        XCTAssertEqual(file.load(key: key).notes.map(\.text), ["on disk"])
        // Readable again: the next add reads it, merges and saves both.
        try inbox.add(NoteFixture.note("later", created: 3_000))
        ReviewNotesFile.flush()
        XCTAssertFalse(inbox.savingDisabled)
        XCTAssertEqual(inbox.notes.map(\.text), ["on disk", "in memory", "later"])
        XCTAssertEqual(file.load(key: key).notes.map(\.text), ["on disk", "in memory", "later"])
    }

    func testAnUnreadableFileThatBecomesANewerOneChangesTheProblemTheTraySays() throws {
        let key = ReviewNotesFile.key(context: nil, root: "/r")
        file.save(key: key, notes: [NoteFixture.note("a")])
        XCTAssertEqual(chmod(file.url.path, 0o000), 0)
        let inbox = ReviewNoteInboxes().inbox(context: nil, root: "/r", file: file)
        XCTAssertEqual(inbox.savingProblem, ReviewNotesFile.unreadableMessage)
        XCTAssertEqual(chmod(file.url.path, 0o600), 0)
        try Data(#"{"version": 3, "worktrees": {}}"#.utf8).write(to: file.url)
        inbox.retryLoad()
        XCTAssertEqual(inbox.savingProblem, ReviewNotesFile.newerMessage)
        try inbox.add(NoteFixture.note("kept in memory"))
        ReviewNotesFile.flush()
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), #"{"version": 3, "worktrees": {}}"#)
    }

    func testARefusedChangePublishesNothing() throws {
        let inbox = ReviewNoteInboxes().inbox(context: nil, root: "/r", file: file)
        var changes = 0
        let subscription = inbox.objectWillChange.sink { changes += 1 }
        XCTAssertThrowsError(try inbox.add(NoteFixture.note("")))
        XCTAssertEqual(changes, 0)
        withExtendedLifetime(subscription) {}
    }
}

/// A review session over a disposable repository: starting a note, finding it again, resolving it in its own
/// scope and sending it.
@MainActor
final class ReviewNoteSessionTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var directory: URL!
    private var viewedFile: ReviewViewedFile!
    private var notesFile: ReviewNotesFile!
    private let original = (1...10).map { "line \($0)" }

    private func text(_ lines: [String]) -> String { lines.joined(separator: "\n") + "\n" }

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": text(original)])
        directory = NoteFixture.temporaryDirectory()
        viewedFile = ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json"))
        notesFile = ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json"))
    }

    override func tearDown() {
        ReviewNotesFile.flush()
        try? FileManager.default.removeItem(at: directory)
        sandbox.tearDown()
    }

    private func edit(_ changes: [Int: String], top: [String] = []) throws {
        let lines = original.enumerated().map { changes[$0.offset + 1] ?? $0.element }
        try sandbox.write(["a.txt": text(top + lines)], in: "repo")
    }

    private func openSession() async throws -> ReviewSession {
        let session = ReviewSession(location: repo, viewedFile: viewedFile, notesFile: notesFile, inboxes: ReviewNoteInboxes())
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        // Patches are read only for the files the table shows: no table is hosted here, so say they are visible.
        session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
        await waitUntil("patch read") { session.diff.files.first?.hunks.isEmpty == false }
        return session
    }

    private func addNote(_ session: ReviewSession, on line: String, kind: DiffLine.Kind = .added, text: String = "Why?") throws {
        session.beginNote(for: .lines([NoteFixture.id(line, kind, in: session.diff)]))
        let draft = try XCTUnwrap(session.composer)
        session.addNote(draft, text: text)
        XCTAssertNil(session.composer)
    }

    func testANoteIsFoundAgainWhenTheCodeMovesAndIsOutdatedWhenTheLinesAreReverted() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        try addNote(session, on: "X5")
        XCTAssertEqual(session.notes.notes.count, 1)
        XCTAssertEqual(session.display(of: session.notes.notes[0]).place, "line 5")

        try edit([5: "X5"], top: ["h1", "h2"])
        session.refresh(manual: true)
        await waitUntil("moved") { session.display(of: session.notes.notes[0]).place == "line 7" }
        XCTAssertNotNil(session.display(of: session.notes.notes[0]).located)

        try edit([:])
        session.refresh(manual: true)
        await waitUntil("outdated") { session.state.files.isEmpty && session.display(of: session.notes.notes[0]).state == "Not in this diff" }
        XCTAssertEqual(session.notes.notes.count, 1, "an outdated note stays")
        session.close()
    }

    func testANoteIsNotJudgedInAnotherScope() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        try addNote(session, on: "X5")
        session.select(.staged)
        await waitUntil("staged shown") { session.scope == .staged && !session.isLoading }
        XCTAssertEqual(session.display(of: session.notes.notes[0]).state, "Written in Unstaged")
        XCTAssertTrue(session.noteResolutions.isEmpty)
        session.close()
    }

    func testAddNoteIsRefusedWhileWhitespaceIsIgnored() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        session.toggleIgnoreWhitespace()
        await waitUntil("patch read again") { session.diff.files.first?.hunks.isEmpty == false }
        let line = NoteFixture.id("X5", .added, in: session.diff)
        XCTAssertEqual(session.canAddNote(for: .lines([line])), .unavailable(reason: DiffOptions.hunkActionsOffReason))
        session.beginNote(for: .lines([line]))
        XCTAssertNil(session.composer)
        session.close()
    }

    func testTheSendTimeResolutionReadsTheNotesOwnScopeNotTheShownOne() async throws {
        try edit([5: "X5"])
        _ = try sandbox.sh("git add a.txt", in: "repo")
        let session = try await openSession()
        XCTAssertEqual(session.scope, .staged, "the tab opens on the first scope with changes")
        try addNote(session, on: "X5")
        let note = session.notes.notes[0]
        XCTAssertEqual(note.scope, .staged)
        // Now another unstaged edit, and the Unstaged view is shown.
        try sandbox.write(["a.txt": text(original.enumerated().map { $0.offset == 5 ? "Y6" : $0.element == "line 5" ? "X5" : $0.element })], in: "repo")
        session.select(.unstaged)
        await waitUntil("unstaged shown") { session.scope == .unstaged && !session.isLoading }
        let resolutions = await session.resolveForSend([note])
        guard case .located(let start, _)? = resolutions[note.id] else { return XCTFail("\(String(describing: resolutions[note.id]))") }
        XCTAssertEqual(start.side, .new)
        XCTAssertEqual(start.line, 5)
        let message = ReviewNoteFormat.message(for: [note], worktree: "repo", resolutions: resolutions)
        XCTAssertTrue(message.contains("a.txt, line 5 of the staged version"), message)
        session.close()
    }

    func testANoteWhoseFileIsNoLongerInItsScopeIsOutdatedAtSendTime() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        try addNote(session, on: "X5")
        let note = session.notes.notes[0]
        try edit([:])
        let resolutions = await session.resolveForSend([note])
        XCTAssertEqual(resolutions[note.id], .outdated)
        session.close()
    }

    private final class Recorder {
        var messages: [String] = []
        var panes: [String?] = []
        var copied: [String] = []
        var gate: CheckedContinuation<Void, Never>?
    }

    private func context(_ recorder: Recorder, outcome: ReviewNoteDelivery.Outcome, suspend: Bool = false) throws -> ReviewNoteSendContext {
        // One agent whose pane had focus: the target of every send here.
        var inputs = ReviewNoteTargets.Inputs(snapshot: try NoteFixture.snapshot(panes: [("p1", "/elsewhere")]), workspaceID: "w1",
                                              worktree: "/not-a-pane-dir")
        inputs.focusHistory = ["p1"]
        let known = inputs
        return ReviewNoteSendContext(read: { .init(inputs: known, label: "repo") },
                              deliver: { message, agent in
            recorder.messages.append(message)
            recorder.panes.append(agent?.paneID)
            if suspend { await withCheckedContinuation { recorder.gate = $0 } }
            return outcome
        }, copy: { recorder.copied.append($0) })
    }

    func testAPastedSendRemovesTheNotesAndAFallbackKeepsThem() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        try addNote(session, on: "X5", text: "first")
        let recorder = Recorder()
        session.noteContext = try context(recorder, outcome: .clipboard(.agentBlocked))
        await session.refreshNoteTarget()
        await session.sendNotes()
        XCTAssertEqual(session.notes.notes.count, 1)
        XCTAssertEqual(session.noteStatus, ReviewNoteDelivery.Reason.agentBlocked.message)
        session.noteContext = try context(recorder, outcome: .pasted(agent: "claude"))
        await session.refreshNoteTarget()
        await session.sendNotes()
        XCTAssertTrue(session.notes.notes.isEmpty)
        XCTAssertEqual(session.notes.lastSent.count, 1)
        XCTAssertTrue(recorder.messages[1].hasPrefix("Review notes on repo, 1 note:\n"))
        XCTAssertTrue(recorder.messages[1].contains("a.txt, line 5\n> +X5\nfirst"), recorder.messages[1])
        session.restoreLastSentNotes()
        XCTAssertEqual(session.notes.notes.count, 1)
        session.close()
    }

    func testASecondSendDuringOneDoesNothingAndCopyTouchesNoTerminal() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        try addNote(session, on: "X5")
        let recorder = Recorder()
        session.noteContext = try context(recorder, outcome: .pasted(agent: "claude"), suspend: true)
        await session.refreshNoteTarget()
        let first = Task { await session.sendNotes() }
        await waitUntil("send under way") { recorder.gate != nil }
        XCTAssertTrue(session.notes.isSending)
        await session.sendNotes()
        await session.copyNotes()
        XCTAssertEqual(recorder.messages.count, 1)
        XCTAssertTrue(recorder.copied.isEmpty)
        recorder.gate?.resume()
        await first.value
        XCTAssertTrue(session.notes.notes.isEmpty)
        session.close()
    }

    func testCopyPutsTheSanitisedMessageOnTheClipboardAndKeepsTheNotes() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        try addNote(session, on: "X5")
        let recorder = Recorder()
        session.noteContext = try context(recorder, outcome: .pasted(agent: "claude"))
        await session.refreshNoteTarget()
        await session.copyNotes()
        XCTAssertEqual(recorder.copied.count, 1)
        XCTAssertTrue(recorder.messages.isEmpty)
        XCTAssertEqual(session.notes.notes.count, 1)
        XCTAssertFalse(session.notes.isSending)
        session.close()
    }

    /// A context whose `read` gives the focus history the closure says, so the agent the rules choose changes.
    private func focusContext(_ recorder: Recorder, history: @escaping () -> [String]) throws -> ReviewNoteSendContext {
        let snapshot = try NoteFixture.snapshot(panes: [("p1", "/elsewhere"), ("p2", "/elsewhere")])
        return ReviewNoteSendContext(
            read: {
                var inputs = ReviewNoteTargets.Inputs(snapshot: snapshot, workspaceID: "w1", worktree: "/not-a-pane-dir")
                inputs.focusHistory = history()
                return .init(inputs: inputs, label: "repo")
            },
            deliver: { message, agent in recorder.messages.append(message); recorder.panes.append(agent?.paneID); return .pasted(agent: "claude") },
            copy: { recorder.copied.append($0) })
    }

    func testSendNeverPastesIntoAnAgentOtherThanTheOneTheButtonNames() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        try addNote(session, on: "X5")
        let recorder = Recorder()
        var history = ["p1"]
        session.noteContext = try focusContext(recorder) { history }
        await session.refreshNoteTarget()
        XCTAssertEqual(session.noteTarget?.paneID, "p1", "the button names p1")
        // Focus moves to another agent before Send is pressed.
        history = ["p2", "p1"]
        await session.sendNotes()
        XCTAssertTrue(recorder.panes.isEmpty, "nothing is delivered on the press that finds the target changed")
        XCTAssertEqual(session.notes.notes.count, 1)
        XCTAssertEqual(session.noteTarget?.paneID, "p2", "the label now names the new target")
        XCTAssertTrue(session.noteStatus?.hasPrefix("The target changed to agent-p2") == true, session.noteStatus ?? "")
        await session.sendNotes()
        XCTAssertEqual(recorder.panes, ["p2"], "the second press sends to what is shown")
        XCTAssertTrue(session.notes.notes.isEmpty)
        session.close()
    }

    /// #576: another agent in the same pane is another target, although the button reads the same.
    func testSendGivesNothingToAnAgentThatReplacedTheOneShownInItsPane() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        try addNote(session, on: "X5")
        let recorder = Recorder()
        var pid: Int64 = 7
        var expected: [HerdrAgent.Identity?] = []
        let base = try NoteFixture.snapshot(panes: [("p1", "/elsewhere")])
        session.noteContext = ReviewNoteSendContext(
            read: {
                var snapshot = base
                snapshot.agents[0].processID = pid
                var inputs = ReviewNoteTargets.Inputs(snapshot: snapshot, workspaceID: "w1", worktree: "/not-a-pane-dir")
                inputs.focusHistory = ["p1"]
                return .init(inputs: inputs, label: "repo")
            },
            deliver: { message, agent in
                recorder.messages.append(message)
                expected.append(agent)
                return .clipboard(.agentReplaced)
            },
            copy: { recorder.copied.append($0) })
        await session.refreshNoteTarget()
        pid = 8
        await session.sendNotes()
        XCTAssertTrue(recorder.messages.isEmpty)
        XCTAssertEqual(session.notes.notes.count, 1)
        XCTAssertEqual(session.noteStatus, "agent-p1 is another agent now, in the same pane; press Send again")
        // The next press goes to the one that is there, and the delivery is told which, to compare it again.
        await session.sendNotes()
        XCTAssertEqual(expected.map { $0?.processID }, [8])
        XCTAssertEqual(session.notes.notes.count, 1, "replaced during the send: the notes stay")
        XCTAssertEqual(session.noteStatus, ReviewNoteDelivery.Reason.agentReplaced.message)
        session.close()
    }

    /// A context whose agents, by pane, have the pids the closure says, in full and in cheap reads. p1 had focus last.
    private func pidContext(_ recorder: Recorder, pids: @escaping () -> [(pane: String, pid: Int64)]) throws -> ReviewNoteSendContext {
        func inputs() -> ReviewNoteTargets.Inputs {
            let now = pids()
            var snapshot = try? NoteFixture.snapshot(panes: now.map { ($0.pane, "/elsewhere") })
            for (index, agent) in now.enumerated() { snapshot?.agents[index].processID = agent.pid }
            var inputs = ReviewNoteTargets.Inputs(snapshot: snapshot, workspaceID: "w1", worktree: "/not-a-pane-dir")
            inputs.focusHistory = ["p1", "p2"]
            return inputs
        }
        return ReviewNoteSendContext(
            read: { .init(inputs: inputs(), label: "repo") },
            deliver: { message, agent in
                recorder.messages.append(message)
                recorder.panes.append(agent.map { "\($0.paneID) \($0.processID ?? 0)" })
                return .pasted(agent: "claude")
            },
            copy: { recorder.copied.append($0) },
            refreshLive: { _ in inputs() })
    }

    /// #576: the tray, and the editor's popover, refresh the target by themselves while they are open, so by the time Send is
    /// pressed the target may already be the new agent.
    func testAnOpenTrayThatFollowedTheNewAgentStillSendsItNothingOnTheFirstPress() async throws {
        try edit([5: "X5"])
        let after: [(String, [[(pane: String, pid: Int64)]])] = [
            ("replaced between two refreshes", [[("p1", 8)]]),
            ("no agent for a moment", [[], [("p1", 8)]]),
            ("another pane's agent for a moment", [[("p2", 9)], [("p1", 8), ("p2", 9)]]),
        ]
        for (name, moments) in after {
            let session = try await openSession()
            if session.notes.notes.isEmpty { try addNote(session, on: "X5") }
            let recorder = Recorder()
            var pids: [(pane: String, pid: Int64)] = [("p1", 7)]
            session.noteContext = try pidContext(recorder) { pids }
            await session.refreshNoteTarget()
            for moment in moments {
                pids = moment
                await session.refreshNoteTarget(full: false)
            }
            await session.sendNotes()
            XCTAssertEqual(recorder.panes, [], name)
            XCTAssertEqual(session.notes.notes.count, 1, name)
            XCTAssertTrue(session.noteStatus?.contains("is another agent now, in the same pane; press Send again") == true,
                          "\(name): \(session.noteStatus ?? "")")
            await session.sendNotes()
            XCTAssertEqual(recorder.panes, ["p1 8"], name)
            XCTAssertTrue(session.notes.notes.isEmpty, name)
            session.close()
        }
    }

    /// Picking a target, or a send that went out, is what the person knows of who is there: nothing is refused for an older agent.
    func testAnOlderAgentIsForgottenOnceThePersonPicksATargetOrSends() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        try addNote(session, on: "X5")
        let recorder = Recorder()
        var pids: [(pane: String, pid: Int64)] = [("p1", 7), ("p2", 9)]
        session.noteContext = try pidContext(recorder) { pids }
        await session.refreshNoteTarget()
        pids = [("p1", 8), ("p2", 9)]
        await session.chooseNoteTarget("p1")
        await session.sendNotes()
        XCTAssertEqual(recorder.panes, ["p1 8"])
        session.restoreLastSentNotes()
        pids = [("p1", 10), ("p2", 9)]
        await session.refreshNoteTarget()
        await session.sendNotes()
        XCTAssertEqual(recorder.panes, ["p1 8", "p1 10"])
        session.close()
    }

    func testTheOpenTraysCheapRefreshReadsNoGitManifestOrTerminalsAndFollowsTheStore() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        let snapshot = try NoteFixture.snapshot(panes: [("p1", "/elsewhere"), ("p2", "/elsewhere")])
        var reads = 0
        var live = ["p1"]
        session.noteContext = ReviewNoteSendContext(
            read: {
                reads += 1
                var inputs = ReviewNoteTargets.Inputs(snapshot: snapshot, workspaceID: "w1", worktree: "/not-a-pane-dir")
                inputs.focusHistory = live
                return .init(inputs: inputs, label: "repo")
            },
            deliver: { _, _ in .pasted(agent: "claude") }, copy: { _ in },
            refreshLive: { inputs in var next = inputs; next.focusHistory = live; return next })
        await session.refreshNoteTarget()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(session.noteTarget?.paneID, "p1")
        live = ["p2"]
        await session.refreshNoteTarget(full: false)
        XCTAssertEqual(reads, 1, "no full read between opens and sends")
        XCTAssertEqual(session.noteTarget?.paneID, "p2")
        await session.refreshNoteTarget()
        XCTAssertEqual(reads, 2)
        session.close()
    }

    func testTheReviewsActionsOpenTheComposerForAHunkWithTheHunksQuotation() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        let hunk = try XCTUnwrap(session.diff.files.first?.hunks.first)
        XCTAssertTrue(session.actions.availability(of: .addNote, for: .hunk(hunk.id)).isAvailable)
        // The table's path: a button, menu item or custom action calls `perform`.
        session.perform(.addNote, on: .hunk(hunk.id))
        let draft = try XCTUnwrap(session.composer)
        XCTAssertEqual(draft.note.kind, .hunk)
        XCTAssertTrue(draft.note.quote.contains { $0.text == "X5" && $0.mark == "+" }, "\(draft.note.quote)")
        session.composer = nil
        // A hunk header is not a staging action: it does not start one or wait for one.
        XCTAssertFalse(session.isActing)
        session.toggleIgnoreWhitespace()
        await waitUntil("whitespace on") { session.options.ignoresWhitespace }
        XCTAssertEqual(session.actions.availability(of: .addNote, for: .hunk(hunk.id)), .unavailable(reason: DiffOptions.hunkActionsOffReason))
        session.perform(.addNote, on: .hunk(hunk.id))
        XCTAssertNil(session.composer)
        XCTAssertEqual(session.actionMessage, DiffOptions.hunkActionsOffReason)
        session.close()
    }

    func testAnAddRefusedByTheInboxKeepsTheComposerOpenWithTheReason() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        for index in 0..<ReviewNoteList.maximumNotes { try session.notes.add(NoteFixture.note("n\(index)")) }
        session.beginNote(for: .lines([NoteFixture.id("X5", .added, in: session.diff)]))
        let draft = try XCTUnwrap(session.composer)
        session.addNote(draft, text: "one too many")
        XCTAssertNotNil(session.composer, "the composer stays open")
        XCTAssertEqual(session.composerError, ReviewNoteList.Refusal.full.message)
        XCTAssertEqual(session.notes.notes.count, ReviewNoteList.maximumNotes)
        session.close()
    }

    /// The tray reveals a note that is located in the current scope's diff, so its file is listed: the reveal's lifetime
    /// (#415) never drops it and says nothing.
    func testRevealingALocatedNoteNeverSaysItsFileHasNoChanges() async throws {
        try edit([5: "X5"])
        let session = try await openSession()
        session.beginNote(for: .lines([NoteFixture.id("X5", .added, in: session.diff)]))
        let draft = try XCTUnwrap(session.composer)
        session.addNote(draft, text: "look here")
        let note = try XCTUnwrap(session.notes.notes.first)
        session.reveal(note)
        session.refresh(manual: true)
        await waitUntil("the read ends") { !session.isLoading }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(session.actionMessage)
        session.close()
    }

    func testTwoSessionsOfOneWorktreeInOneRegistryShareTheirNotes() async throws {
        try edit([5: "X5"])
        let registry = ReviewNoteInboxes()
        let first = ReviewSession(location: repo, viewedFile: viewedFile, notesFile: notesFile, inboxes: registry)
        let second = ReviewSession(location: repo, viewedFile: viewedFile, notesFile: notesFile, inboxes: registry)
        XCTAssertTrue(first.notes === second.notes)
        try first.notes.add(NoteFixture.note("one"))
        try second.notes.add(NoteFixture.note("two"))
        XCTAssertEqual(first.notes.notes.map(\.text), ["one", "two"])
    }
}

/// The store's pane focus history against a fake Herdr server.
@MainActor
final class ReviewNoteFocusHistoryTests: XCTestCase {
    private final class State {
        let lock = NSLock()
        var focus = "w1:p1"

        func snapshot() -> [String: Any] {
            lock.lock()
            defer { lock.unlock() }
            let panes = ["w1:p1", "w1:p2", "w1:p3"].map { ["pane_id": $0, "workspace_id": "w1", "tab_id": "w1:t1", "cwd": "/r"] }
            return ["result": ["snapshot": [
                "workspaces": [["workspace_id": "w1", "label": "project", "active_tab_id": "w1:t1"]],
                "tabs": [["tab_id": "w1:t1", "workspace_id": "w1", "label": "1"]],
                "panes": panes, "agents": [], "layouts": [],
                "focused_workspace_id": "w1", "focused_tab_id": "w1:t1", "focused_pane_id": focus,
            ] as [String: Any]]]
        }

        func setFocus(_ id: String) { lock.withLock { focus = id } }
    }

    private let state = State()
    private var root: URL!
    private var savedRoot: URL!
    private let suite = "test-note-focus-\(UUID().uuidString)"
    private var defaults: UserDefaults!
    private var server: FakeHerdrServer!
    private var store: HerdrStore!

    private func makeServer() throws -> FakeHerdrServer {
        try FakeHerdrServer(path: store.socketPath) { [state] method, _ in
            method == "session.snapshot" ? state.snapshot() : ["result": [:]]
        }
    }

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/private/tmp/wooloo-tests/\(UUID().uuidString.prefix(8))")
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        savedRoot = HerdrStore.sessionRoot
        HerdrStore.sessionRoot = root
        store = HerdrStore(sessionDefaults: defaults)
        server = try makeServer()
    }

    override func tearDown() async throws {
        store.stop()
        server.stop()
        HerdrStore.sessionRoot = savedRoot
        defaults?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    func testTheSnapshotsFocusIsRecordedWhenItChangesAndNotWhenItRepeats() async {
        store.start()
        await waitUntil("connected") { store.isConnected }
        XCTAssertEqual(store.paneFocusHistory["w1"], ["w1:p1"])
        state.setFocus("w1:p2")
        server.emit(["event": "pane.focused"])
        await waitUntil("second focus") { store.paneFocusHistory["w1"] == ["w1:p2", "w1:p1"] }
        // The person selects the first again; a snapshot that still says p2 must not take it back.
        store.selectedPaneID = "w1:p1"
        XCTAssertEqual(store.paneFocusHistory["w1"], ["w1:p1", "w1:p2"])
        server.emit(["event": "pane.focused"])
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(store.paneFocusHistory["w1"], ["w1:p1", "w1:p2"])
    }

    func testSelectingAPaneRecordsItOnceAndKeepsTheHistoryShort() async {
        store.start()
        await waitUntil("connected") { store.isConnected }
        for pane in ["w1:p2", "w1:p3", "w1:p2", "w1:p2"] { store.selectedPaneID = pane }
        XCTAssertEqual(store.paneFocusHistory["w1"], ["w1:p2", "w1:p3", "w1:p1"])
        for index in 0..<20 { store.recordPaneFocus("x\(index)", workspaceID: "w1") }
        XCTAssertEqual(store.paneFocusHistory["w1"]?.count, HerdrStore.paneFocusHistoryLimit)
        XCTAssertEqual(store.paneFocusHistory["w1"]?.first, "x19")
    }

    func testAStoppedAndRestartedServerStartsFromAnEmptyHistory() async throws {
        store.start()
        await waitUntil("connected") { store.isConnected }
        store.selectedPaneID = "w1:p3"
        XCTAssertEqual(store.paneFocusHistory["w1"], ["w1:p3", "w1:p1"])
        server.stop()
        await waitUntil("snapshot lost") { store.snapshot == nil }
        XCTAssertTrue(store.paneFocusHistory.isEmpty, "pane ids a new server reuses must inherit no focus")
        state.setFocus("w1:p2")
        server = try makeServer()
        await waitUntil("reconnected") { store.isConnected }
        XCTAssertEqual(store.paneFocusHistory["w1"], ["w1:p2"])
    }
}
#endif
