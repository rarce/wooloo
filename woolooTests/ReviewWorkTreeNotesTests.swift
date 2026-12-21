import XCTest
@testable import wooloo

/// Notes on the file in the work tree (editor epic #441, issue #447). Everything above the macOS section is
/// Foundation-only: the key and the file's version, how the lines are found again in the file, the message and the
/// marks.
private func fileText(_ lines: [String]) -> String { lines.joined(separator: "\n") + "\n" }

final class ReviewWorkTreeNoteCodingTests: XCTestCase {
    private let original = (1...10).map { "line \($0)" }

    private func encode(_ note: ReviewNote) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(note), as: UTF8.self)
    }

    private func decode(_ json: String) throws -> ReviewNote {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ReviewNote.self, from: Data(json.utf8))
    }

    private func workTreeNote(_ first: Int = 5, _ last: Int = 5) throws -> ReviewNote {
        try XCTUnwrap(ReviewNoteWorkTree.make(path: "src/a.swift", firstLine: first, lastLine: last, in: fileText(original),
                                              text: "Why?", created: Date(timeIntervalSince1970: 1_700_000_000)))
    }

    func testANoteOfADiffHasNoAnchoringKeyAndReadsBackTheSame() throws {
        let note = NoteFixture.note("x")
        XCTAssertEqual(note.anchoring, .diff)
        let json = try encode(note)
        XCTAssertFalse(json.contains("anchoring"))
        XCTAssertEqual(try decode(json), note)
    }

    func testANoteOnTheFileRecordsItsAnchoringAndRoundTrips() throws {
        let note = try workTreeNote(4, 6)
        let json = try encode(note)
        XCTAssertTrue(json.contains(#""anchoring":"workTree""#), json)
        let back = try decode(json)
        XCTAssertEqual(back, note)
        XCTAssertEqual(back.anchoring, .workTree)
    }

    func testANoteWrittenByAnEarlierWoolooHasNoKeyAndIsANoteOfADiff() throws {
        // Exactly what 0.5.x wrote: no `anchoring`.
        let json = #"""
        {"id":"7D3F1C52-1E0B-4C8E-9B52-0C5A5D3E8A11","created":"2023-11-14T22:13:20Z","text":"Why?","path":"a.swift","scope":"staged",
         "kind":"line","start":{"side":"new","line":3,"text":"t","before":[]},"end":{"side":"new","line":3,"text":"t","before":[]},
         "quote":[{"mark":"+","text":"x"}],"omittedQuoteLines":0}
        """#
        let note = try decode(json)
        XCTAssertEqual(note.anchoring, .diff)
        XCTAssertEqual(note.scope, .staged)
    }

    func testANoteOnTheFileKeepsScopeAllKindSideAndMarks() throws {
        let note = try workTreeNote(4, 6)
        XCTAssertEqual(note.anchoring, .workTree)
        XCTAssertEqual(note.scope, .all)
        XCTAssertEqual(note.kind, .range)
        XCTAssertEqual([note.start.side, note.end.side], [.new, .new])
        XCTAssertEqual([note.start.line, note.end.line], [4, 6])
        XCTAssertEqual(note.start.before, ["line 2", "line 3"])
        XCTAssertEqual(note.end.before, ["line 4", "line 5"])
        XCTAssertEqual(note.quote, ["line 4", "line 5", "line 6"].map { ReviewNoteQuotedLine(mark: " ", text: $0) })
        XCTAssertEqual(note.path, "src/a.swift")
        XCTAssertEqual(try workTreeNote(5, 5).kind, .line)
    }
}

final class ReviewWorkTreeNotesFileTests: XCTestCase {
    private var directory: URL!
    private var file: ReviewNotesFile!
    private let keyA = ReviewNotesFile.key(context: nil, root: "/a")
    private let keyB = ReviewNotesFile.key(context: nil, root: "/b")

    override func setUp() {
        directory = NoteFixture.temporaryDirectory()
        file = ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json"))
    }

    override func tearDown() {
        ReviewNotesFile.flush()
        try? FileManager.default.removeItem(at: directory)
    }

    private func onFile(_ text: String = "on file") throws -> ReviewNote {
        // Whole seconds: the file keeps dates to the second.
        var note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a.swift", firstLine: 1, lastLine: 1, in: "x\ny\n",
                                                         created: Date(timeIntervalSince1970: 1_700_000_000)))
        note.text = text
        return note
    }

    /// The file's version, and whether the key `anchoring` is anywhere in it.
    private func written() throws -> (version: Int, hasAnchoring: Bool) {
        let data = try Data(contentsOf: file.url)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (try XCTUnwrap(object["version"] as? Int), String(decoding: data, as: UTF8.self).contains("anchoring"))
    }

    func testAFileWithNoNoteOnAFileIsStillVersion1() throws {
        file.save(key: keyA, notes: [NoteFixture.note("one"), NoteFixture.note("two", scope: .staged)])
        let state = try written()
        XCTAssertEqual(state.version, 1)
        XCTAssertFalse(state.hasAnchoring)
    }

    func testANoteOnAFileMakesTheFileVersion2AndItReadsBack() throws {
        let note = try onFile()
        file.save(key: keyA, notes: [NoteFixture.note("one"), note])
        let state = try written()
        XCTAssertEqual(state.version, 2)
        XCTAssertTrue(state.hasAnchoring)
        XCTAssertEqual(file.load(key: keyA).notes.last, note)
    }

    func testTheVersionIsOfTheWholeFileNotOfTheWorktreeBeingSaved() throws {
        let note = try onFile()
        file.save(key: keyA, notes: [note])
        file.save(key: keyB, notes: [NoteFixture.note("only a diff note")])
        XCTAssertEqual(try written().version, 2, "B saved only notes of diffs and A's note is still there")
        XCTAssertEqual(file.load(key: keyA).notes, [note])
        XCTAssertEqual(file.load(key: keyB).notes.map(\.text), ["only a diff note"])
    }

    func testTheFileIsVersion1AgainWhenTheLastNoteOnAFileLeaves() throws {
        file.save(key: keyA, notes: [try onFile()])
        file.save(key: keyB, notes: [try onFile("b")])
        file.save(key: keyA, notes: [NoteFixture.note("diff only")])
        XCTAssertEqual(try written().version, 2, "B still has one")
        file.save(key: keyB, notes: [])
        let state = try written()
        XCTAssertEqual(state.version, 1)
        XCTAssertFalse(state.hasAnchoring, "the key appears only in a version 2 file")
        XCTAssertEqual(file.load(key: keyA).notes.map(\.text), ["diff only"])
    }

    func testAVersion1ReaderCallsVersion2NewerAndANewerOneIsNeverWrittenOver() throws {
        // 0.5.x reads versions up to `baseVersion` and treats a higher one as `.newer`: it shows nothing and writes nothing.
        XCTAssertGreaterThan(ReviewNotesFile.workTreeVersion, ReviewNotesFile.baseVersion)
        file.save(key: keyA, notes: [try onFile()])
        XCTAssertEqual(try written().version, ReviewNotesFile.workTreeVersion)
        let newer = #"{"version": 3, "worktrees": {"k": []}}"#
        try Data(newer.utf8).write(to: file.url)
        XCTAssertTrue(file.load(key: keyA).savingDisabled)
        file.save(key: keyA, notes: [try onFile()])
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), newer)
    }

    func testAVersionOfTheContentsIsDecidedByAnyNoteOfAnyWorktree() throws {
        let diff = NoteFixture.note("d")
        XCTAssertEqual(ReviewNotesFile.version(of: [:]), 1)
        XCTAssertEqual(ReviewNotesFile.version(of: ["a": [diff], "b": []]), 1)
        XCTAssertEqual(ReviewNotesFile.version(of: ["a": [diff], "b": [diff, try onFile()]]), 2)
    }
}

final class ReviewWorkTreeRelocationTests: XCTestCase {
    private let original = (1...10).map { "line \($0)" }

    private func note(_ first: Int, _ last: Int? = nil, in lines: [String]? = nil) throws -> ReviewNote {
        try XCTUnwrap(ReviewNoteWorkTree.make(path: "a.swift", firstLine: first, lastLine: last ?? first, in: fileText(lines ?? original)))
    }

    private func resolve(_ note: ReviewNote, _ lines: [String]) -> ReviewNoteResolution {
        ReviewNoteWorkTree.resolve(note, file: .lines(lines))
    }

    func testTheLinesAreSplitAtNewlineOnly() {
        XCTAssertEqual(ReviewNoteWorkTree.lines(of: "a\nb\n"), ["a", "b"])
        XCTAssertEqual(ReviewNoteWorkTree.lines(of: "a\nb"), ["a", "b"])
        XCTAssertEqual(ReviewNoteWorkTree.lines(of: "a\n\nb\n"), ["a", "", "b"])
        XCTAssertEqual(ReviewNoteWorkTree.lines(of: ""), [])
        XCTAssertEqual(ReviewNoteWorkTree.lines(of: "\n"), [""])
        XCTAssertEqual(ReviewNoteWorkTree.lines(of: "a\r\nb\r\n"), ["a\r", "b\r"], "a CR stays in its line")
    }

    func testTheSameNumberAndTextIsFoundWhateverPrecedesIt() throws {
        var edited = original
        edited[1] = "changed"
        XCTAssertEqual(resolve(try note(5), edited), .inFile(start: 5, end: 5))
    }

    func testALineThatMovedIsFoundByItsTextAndTheTwoLinesBeforeIt() throws {
        XCTAssertEqual(resolve(try note(5), ["h1", "h2"] + original), .inFile(start: 7, end: 7))
        XCTAssertEqual(resolve(try note(5, 7), ["h1", "h2"] + original), .inFile(start: 7, end: 9))
    }

    func testAMovedLineWhoseNeighboursChangedIsOutdated() throws {
        var edited = ["h1", "h2"] + original
        edited[5] = "line 4 edited"
        XCTAssertEqual(resolve(try note(5), edited), .outdated)
    }

    func testTheNearestOfSeveralMovedCopiesWins() throws {
        let block = ["a", "b", "c"]
        let lines = block + ["x"] + block + ["y", "z", "w", "v"] + block
        let note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a.swift", firstLine: 7, lastLine: 7, in: fileText(lines)))
        // Lines 3, 7 and 14 are "c" with "a", "b" before; the note was on 7. One line is added on top: 4, 8 and 15.
        XCTAssertEqual(resolve(note, ["q"] + lines), .inFile(start: 8, end: 8))
    }

    func testTheStartOfAFileIsNeverFoundByItsTextAlone() throws {
        // Line 1 has no line before it and line 2 has one: neither can use the second step.
        XCTAssertEqual(resolve(try note(1), ["new"] + original), .outdated)
        XCTAssertEqual(resolve(try note(2), ["new"] + original), .outdated)
        XCTAssertEqual(resolve(try note(1), original), .inFile(start: 1, end: 1))
        XCTAssertEqual(resolve(try note(3), ["new"] + original), .inFile(start: 4, end: 4), "two lines were kept")
    }

    func testABraceWhoseLineIsGoneDoesNotLandOnAnotherBrace() throws {
        let lines = ["func a() {", "  one()", "}", "func b() {", "  two()", "  three()", "}"]
        let brace = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a.swift", firstLine: 7, lastLine: 7, in: fileText(lines)))
        XCTAssertEqual(resolve(brace, Array(lines.prefix(6))), .outdated, "line 7 is gone; the other brace has other lines before it")
    }

    func testTextThatIsGoneADeletedFileAndAFileThatCannotBeReadAreToldApart() throws {
        let note = try self.note(5)
        var gone = original
        gone.remove(at: 4)
        XCTAssertEqual(resolve(note, gone), .outdated)
        XCTAssertEqual(ReviewNoteWorkTree.resolve(note, file: .missing), .outdated)
        XCTAssertEqual(ReviewNoteWorkTree.resolve(note, file: .unreadable), .unchecked)
        XCTAssertEqual(ReviewNoteWorkTree.resolve(note, file: nil), .pending)
    }

    func testARangeWithAnEditedInsideIsLocatedAndOneWhoseEndsCrossIsOutdated() throws {
        var edited = original
        edited[4] = "inside"
        XCTAssertEqual(resolve(try note(3, 7), edited), .inFile(start: 3, end: 7))
        var crossed = try note(3, 7)
        crossed.start = ReviewNoteAnchor(side: .new, line: 8, text: "line 8", before: [])
        crossed.end = ReviewNoteAnchor(side: .new, line: 2, text: "line 2", before: [])
        XCTAssertEqual(resolve(crossed, original), .outdated)
    }

    func testBeingInNoDiffIsNeverAReasonToBeOutdated() throws {
        let note = try self.note(5)
        XCTAssertEqual(ReviewNoteAnchors.resolve(note, in: ParsedDiff(""), loadedPaths: ["a.swift"]), .unchecked,
                       "a diff claims nothing about a note on the file")
        XCTAssertEqual(resolve(note, original), .inFile(start: 5, end: 5))
    }

    func testPathsAreTheNotesOnTheFileOnceEach() throws {
        let notes = [try note(1), try note(2), NoteFixture.note("diff", path: "z.swift")]
        XCTAssertEqual(ReviewNoteWorkTree.paths(of: notes), ["a.swift"])
    }
}

final class ReviewWorkTreeMakeTests: XCTestCase {
    private let original = (1...10).map { "line \($0)" }

    func testTheFirstLinesKeepFewerThanTwoLinesBefore() throws {
        let first = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a", firstLine: 1, lastLine: 2, in: fileText(original)))
        XCTAssertEqual(first.start.before, [])
        XCTAssertEqual(first.end.before, ["line 1"])
    }

    func testARangeOutsideTheFileMakesNoNote() {
        let text = fileText(original)
        XCTAssertNil(ReviewNoteWorkTree.make(path: "a", firstLine: 0, lastLine: 1, in: text))
        XCTAssertNil(ReviewNoteWorkTree.make(path: "a", firstLine: 5, lastLine: 4, in: text))
        XCTAssertNil(ReviewNoteWorkTree.make(path: "a", firstLine: 10, lastLine: 11, in: text))
        XCTAssertNil(ReviewNoteWorkTree.make(path: "a", firstLine: 1, lastLine: 1, in: ""))
    }

    func testANotedLineOverFourKiBMakesNoNoteButALongNeighbourDoesNot() throws {
        let long = String(repeating: "x", count: ReviewNoteWorkTree.maximumAnchorBytes + 1)
        let lines = ["a", "b", long, "c", "d"]
        XCTAssertNil(ReviewNoteWorkTree.make(path: "a", firstLine: 3, lastLine: 3, in: fileText(lines)))
        XCTAssertNil(ReviewNoteWorkTree.make(path: "a", firstLine: 2, lastLine: 3, in: fileText(lines)))
        // One line after it: its nearest line before is the long one, so no line before is kept.
        let after = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a", firstLine: 4, lastLine: 4, in: fileText(lines)))
        XCTAssertEqual(after.start.before, [])
        // Two after it: the line just before is kept and the long one beyond it is not: fewer than two.
        let two = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a", firstLine: 5, lastLine: 5, in: fileText(lines)))
        XCTAssertEqual(two.start.before, ["c"])
        XCTAssertEqual(ReviewNoteWorkTree.resolve(two, file: .lines(["new"] + lines)), .outdated, "text alone does not move it")
    }

    func testALongQuotationIsCutAtFortyLinesAndSaysHowManyAreLeft() throws {
        let many = (1...60).map { "l\($0)" }
        let note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a", firstLine: 1, lastLine: 60, in: fileText(many)))
        XCTAssertEqual(note.quote.count, 40)
        XCTAssertEqual(note.omittedQuoteLines, 20)
    }
}

final class ReviewWorkTreeMessageTests: XCTestCase {
    private let original = (1...50).map { "line \($0)" }

    private func note(_ first: Int, _ last: Int) throws -> ReviewNote {
        var note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "src/a.swift", firstLine: first, lastLine: last, in: fileText(original)))
        note.text = "Why?"
        return note
    }

    func testThePlaceIsTheLineOfTheFileWithNoScopeNamed() throws {
        let one = try note(42, 42), range = try note(42, 44)
        let message = ReviewNoteFormat.message(for: [one, range], worktree: "repo", resolutions: [
            one.id: .inFile(start: 44, end: 44), range.id: .inFile(start: 42, end: 44),
        ])
        XCTAssertTrue(message.contains("\n1. src/a.swift, line 44\n"), message)
        XCTAssertTrue(message.contains("\n2. src/a.swift, lines 42-44\n"), message)
        XCTAssertFalse(message.contains("work tree"), "a line of the work tree is just \"line 44\"")
        XCTAssertFalse(message.contains("All"))
    }

    func testALineThatIsGoneSaysItIsNotInTheFileAndAnUncheckedOneSaysNothing() throws {
        let gone = try note(42, 42), unchecked = try note(7, 7)
        let message = ReviewNoteFormat.message(for: [gone, unchecked], worktree: "repo", resolutions: [
            gone.id: .outdated, unchecked.id: .unchecked,
        ])
        XCTAssertTrue(message.contains("1. src/a.swift, line 42 (these lines are not in the file any more; quoted as they were)\n"), message)
        XCTAssertTrue(message.contains("2. src/a.swift, line 7\n"), message)
        XCTAssertFalse(message.contains("diff"))
    }
}

final class ReviewWorkTreeMarkTests: XCTestCase {
    private func diffOfLine10() -> (ParsedDiff, added: DiffLineID) {
        var new = NoteFixture.lines("l", 1...20)
        new[9] = "changed"
        let diff = NoteFixture.diff(old: NoteFixture.lines("l", 1...20), new: new)
        return (diff, NoteFixture.id("changed", .added, in: diff))
    }

    private func located(_ line: Int, path: String = "a.swift") -> (ReviewNote, [UUID: ReviewNoteResolution]) {
        var note = NoteFixture.note(path: path, scope: .all, start: (.new, line))
        note.anchoring = .workTree
        return (note, [note.id: .inFile(start: line, end: line)])
    }

    func testANoteOnTheFileIsMarkedWhereTheNewSideIsTheWorkTree() {
        let (diff, added) = diffOfLine10()
        let (note, resolutions) = located(10)
        for scope in [ReviewScope.unstaged, .all, .branch] {
            XCTAssertEqual(ReviewNoteAnchors.markers([note], resolutions: resolutions, scope: scope, in: diff)[added],
                           DiffLineDecoration(noteCount: 1, outdated: false), "\(scope)")
        }
    }

    func testItIsNotMarkedInStagedOrWithNoScope() {
        let (diff, _) = diffOfLine10()
        let (note, resolutions) = located(10)
        XCTAssertTrue(ReviewNoteAnchors.markers([note], resolutions: resolutions, scope: .staged, in: diff).isEmpty)
        XCTAssertTrue(ReviewNoteAnchors.markers([note], resolutions: resolutions, in: diff).isEmpty)
    }

    func testItIsMarkedAtWhereItsLastLineIsNowNotWhereItWas() {
        let (diff, added) = diffOfLine10()
        var (note, _) = located(3)
        note.end.line = 3
        XCTAssertEqual(ReviewNoteAnchors.markers([note], resolutions: [note.id: .inFile(start: 10, end: 10)], scope: .unstaged, in: diff)[added]?.noteCount, 1)
    }

    func testNothingIsMarkedForALineOutsideTheHunksAnOutdatedNoteOrAnotherFile() {
        let (diff, _) = diffOfLine10()
        let far = located(1), gone = located(10), other = located(10, path: "b.swift")
        let marks = ReviewNoteAnchors.markers([far.0, gone.0, other.0], resolutions: [
            far.0.id: .inFile(start: 1, end: 1), gone.0.id: .outdated, other.0.id: .inFile(start: 10, end: 10),
        ], scope: .unstaged, in: diff)
        XCTAssertTrue(marks.isEmpty)
    }

    func testScopesWhoseNewSideIsTheWorkTree() {
        XCTAssertEqual(ReviewScope.allCases.filter(\.newSideIsWorkTree), [.unstaged, .all, .branch])
    }
}

final class ReviewWorkTreeFilesCacheTests: XCTestCase {
    func testAFileIsReadAgainOnlyWhenItsHashChangesOrIsUnknown() {
        var cache = ReviewWorkTreeFiles()
        XCTAssertTrue(cache.needsRead("a", hash: "h1"))
        cache.store(.lines(["x"]), hash: "h1", for: "a")
        XCTAssertFalse(cache.needsRead("a", hash: "h1"))
        XCTAssertTrue(cache.needsRead("a", hash: "h2"))
        XCTAssertTrue(cache.needsRead("a", hash: nil))
        XCTAssertTrue(cache.needsRead("a", hash: ""))
        XCTAssertEqual(cache.file(for: "a"), .lines(["x"]))
    }

    func testFilesNoNoteIsOnAreForgotten() {
        var cache = ReviewWorkTreeFiles()
        cache.store(.missing, hash: "-", for: "a")
        cache.store(.unreadable, hash: "h", for: "b")
        cache.keep(only: ["b"])
        XCTAssertNil(cache.file(for: "a"))
        XCTAssertEqual(cache.file(for: "b"), .unreadable)
    }
}

#if os(macOS)
/// A review session over a disposable repository with notes on files, some of which the review does not list.
@MainActor
final class ReviewWorkTreeNoteSessionTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var directory: URL!
    private let a = (1...10).map { "a line \($0)" }
    private let b = (1...10).map { "b line \($0)" }

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": fileText(a), "b.txt": fileText(b)])
        directory = NoteFixture.temporaryDirectory()
        // a.txt has a change, b.txt none.
        try writeA([5: "X5"])
    }

    override func tearDown() {
        ReviewNotesFile.flush()
        try? FileManager.default.removeItem(at: directory)
        sandbox.tearDown()
    }

    private func writeA(_ changes: [Int: String]) throws {
        try sandbox.write(["a.txt": fileText(a.enumerated().map { changes[$0.offset + 1] ?? $0.element })], in: "repo")
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), description)
    }

    private func openSession() async -> ReviewSession {
        let session = ReviewSession(location: repo,
                                    viewedFile: ReviewViewedFile(url: directory.appendingPathComponent("review-viewed.json")),
                                    notesFile: ReviewNotesFile(url: directory.appendingPathComponent("review-notes.json")),
                                    inboxes: ReviewNoteInboxes())
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
        await waitUntil("patch read") { session.diff.files.first?.hunks.isEmpty == false }
        return session
    }

    private func noteOnB(_ line: Int, _ last: Int? = nil, of lines: [String]? = nil) throws -> ReviewNote {
        var note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "b.txt", firstLine: line, lastLine: last ?? line,
                                                         in: fileText(lines ?? b)))
        note.text = "Why?"
        return note
    }

    func testANoteOnAFileWithNoChangesIsLocatedAndTheFileDoesNotEnterTheList() async throws {
        let session = await openSession()
        let note = try noteOnB(3)
        try session.notes.add(note)
        await waitUntil("located") { session.noteResolutions[note.id] == .inFile(start: 3, end: 3) }
        XCTAssertEqual(session.state.files.map(\.path), ["a.txt"], "b.txt has no change: it is not listed")
        XCTAssertEqual(session.diff.files.map(\.path), ["a.txt"])
        XCTAssertEqual(session.summary.total, 1)
        let display = session.display(of: note)
        XCTAssertEqual(display.place, "line 3")
        XCTAssertEqual(display.state, "In the file")
        session.close()
    }

    func testANoteOnAFileThatIsNotReadShowsNoStateAndIsNeitherLocatedNorOutdated() async throws {
        // b.txt becomes binary after the note was made on it: it cannot be read as text.
        try sandbox.write(["b.txt": "a\u{0}b\n"], in: "repo")
        let session = await openSession()
        let note = try noteOnB(3)
        try session.notes.add(note)
        await waitUntil("unchecked") { session.noteResolutions[note.id] == .unchecked }
        let display = session.display(of: note)
        XCTAssertNil(display.state, "not in the file and not outdated: nothing is claimed")
        XCTAssertNil(display.located)
        XCTAssertEqual(display.place, "line 3")
        session.close()
    }

    func testGoToLineOpensTheFileAtTheLineWhereTheNoteIsNow() async throws {
        let session = await openSession()
        var opened: [(String, Int)] = []
        session.openFileAtLine = { opened.append(($0, $1)) }
        let note = try noteOnB(5)
        try session.notes.add(note)
        await waitUntil("located") { session.noteResolutions[note.id] == .inFile(start: 5, end: 5) }
        XCTAssertEqual(session.display(of: note).fileLine, 5)

        try sandbox.write(["b.txt": fileText(["h1", "h2"] + b)], in: "repo")
        session.refresh(manual: true)
        await waitUntil("moved") { session.noteResolutions[note.id] == .inFile(start: 7, end: 7) }
        session.goToLine(note)
        XCTAssertEqual(opened.map(\.0), ["b.txt"])
        XCTAssertEqual(opened.map(\.1), [7])

        try sandbox.write(["b.txt": fileText(b.filter { $0 != "b line 5" })], in: "repo")
        session.refresh(manual: true)
        await waitUntil("outdated") { session.noteResolutions[note.id] == .outdated }
        XCTAssertNil(session.display(of: note).fileLine, "an outdated note has no line to go to")
        session.goToLine(note)
        XCTAssertEqual(opened.count, 1)
        session.close()
    }

    func testTheNoteFollowsTheFileAndIsOutdatedOnlyWhenItsTextIsGone() async throws {
        let session = await openSession()
        let note = try noteOnB(5)
        try session.notes.add(note)
        await waitUntil("located") { session.noteResolutions[note.id] == .inFile(start: 5, end: 5) }

        try sandbox.write(["b.txt": fileText(["h1", "h2"] + b)], in: "repo")
        session.refresh(manual: true)
        await waitUntil("moved") { session.noteResolutions[note.id] == .inFile(start: 7, end: 7) }
        XCTAssertEqual(session.display(of: note).place, "line 7")

        try sandbox.write(["b.txt": fileText(b.filter { $0 != "b line 5" })], in: "repo")
        session.refresh(manual: true)
        await waitUntil("outdated") { session.noteResolutions[note.id] == .outdated }
        XCTAssertEqual(session.display(of: note).state, "Not in the file")
        XCTAssertEqual(session.notes.notes.count, 1, "an outdated note stays")

        _ = try sandbox.sh("rm b.txt", in: "repo")
        session.refresh(manual: true)
        await waitUntil("still outdated") { session.noteResolutions[note.id] == .outdated }
        session.close()
    }

    func testANoteOnTheFileNeverSaysWrittenInInAnyScope() async throws {
        let session = await openSession()
        let note = try noteOnB(3)
        try session.notes.add(note)
        await waitUntil("located") { session.noteResolutions[note.id] == .inFile(start: 3, end: 3) }
        for scope in [ReviewScope.staged, .all, .unstaged] {
            session.select(scope)
            await waitUntil("\(scope) shown") { session.scope == scope && !session.isLoading }
            let state = session.display(of: note).state
            XCTAssertEqual(state, "In the file", "\(scope)")
            XCTAssertEqual(session.noteResolutions[note.id], .inFile(start: 3, end: 3), "\(scope)")
        }
        session.close()
    }

    func testTheMarkIsInUnstagedAndAllAndNotInStaged() async throws {
        _ = try sandbox.sh("git add a.txt", in: "repo")
        let session = await openSession()
        var note = try XCTUnwrap(ReviewNoteWorkTree.make(path: "a.txt", firstLine: 5, lastLine: 5,
                                                         in: fileText(a.enumerated().map { $0.offset == 4 ? "X5" : $0.element })))
        note.text = "Why?"
        try session.notes.add(note)
        await waitUntil("located") { session.noteResolutions[note.id] == .inFile(start: 5, end: 5) }
        func marked() -> Bool { session.decorations.lines.values.contains { $0.noteCount == 1 } }
        XCTAssertEqual(session.scope, .staged, "a.txt is staged and nothing else is changed")
        await waitUntil("staged diff") { session.diff.files.first?.hunks.isEmpty == false }
        XCTAssertFalse(marked(), "the staged side is the index")
        session.select(.all)
        await waitUntil("all shown") { session.scope == .all && !session.isLoading }
        // The listing of All arrives after the scope changes, and a patch is read only for files that are visible:
        // tell the session which ones are, again on every wait, until the patch of this scope has been read.
        await waitUntil("marked in All") {
            session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
            return marked()
        }
        XCTAssertEqual(session.display(of: note).state, "In the file")
        session.close()
    }

    func testAFileIsReadAgainOnlyWhenItsContentChanged() async throws {
        let session = await openSession()
        var hooks = 0
        session.readHook = { hooks += 1 }
        let note = try noteOnB(3)
        try session.notes.add(note)
        await waitUntil("located") { session.noteResolutions[note.id] == .inFile(start: 3, end: 3) }
        let epoch = session.workTreeEpoch
        let before = hooks
        session.refresh(manual: true)
        await waitUntil("read again") { hooks > before }
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(session.workTreeEpoch, epoch, "the hash is the same: the file is not read again")
        try sandbox.write(["b.txt": fileText(["h1"] + b)], in: "repo")
        session.refresh(manual: true)
        await waitUntil("moved") { session.noteResolutions[note.id] == .inFile(start: 4, end: 4) }
        XCTAssertGreaterThan(session.workTreeEpoch, epoch)
        session.close()
    }

    func testTheNotesAreResolvedAgainstTheFileWhenTheyAreSent() async throws {
        let session = await openSession()
        let note = try noteOnB(5)
        try session.notes.add(note)
        try sandbox.write(["b.txt": fileText(["h1", "h2"] + b)], in: "repo")
        var resolutions = await session.resolveForSend([note])
        XCTAssertEqual(resolutions[note.id], .inFile(start: 7, end: 7))
        try sandbox.write(["b.txt": fileText(b.filter { $0 != "b line 5" })], in: "repo")
        resolutions = await session.resolveForSend([note])
        XCTAssertEqual(resolutions[note.id], .outdated)
        _ = try sandbox.sh("rm b.txt", in: "repo")
        resolutions = await session.resolveForSend([note])
        XCTAssertEqual(resolutions[note.id], .outdated)
        session.close()
    }

    func testHashesOfFilesThatHaveNoChangeComeBackApartFromTheEntries() async throws {
        let location = repo!
        let listing = try await WorkspaceFiles.blocking(at: location) {
            try WorkspaceFiles.reviewListing(scope: .unstaged, revision: "HEAD", head: "HEAD", cache: ReviewHashCache(),
                                             extraPaths: ["b.txt", "a.txt", "gone.txt"], at: location)
        }
        XCTAssertEqual(listing.entries.map(\.path), ["a.txt"])
        XCTAssertEqual(Set(listing.extraHashes.keys), ["b.txt", "gone.txt"], "a.txt is an entry, so it is not an extra")
        XCTAssertEqual(listing.extraHashes["gone.txt"], "-")
        XCTAssertNotEqual(listing.extraHashes["b.txt"], "-")
        XCTAssertEqual(listing.extraHashes["b.txt"]?.count, 40)
        XCTAssertEqual(listing.statusPaths, ["a.txt"])
    }

    func testTheFilesAreReadAsTextUpToTheLimit() async throws {
        try sandbox.write(["big.txt": String(repeating: "x\n", count: WorkspaceFiles.maximumFileBytes / 2 + 10)], in: "repo")
        _ = try sandbox.sh("printf 'a\\0b\\n' > bin.dat", in: "repo")
        let location = repo!
        let found = try await WorkspaceFiles.blocking(at: location) {
            WorkspaceFiles.reviewWorkTreeFiles([("b.txt", nil), ("big.txt", nil), ("bin.dat", nil), ("none.txt", nil)], at: location)
        }
        XCTAssertEqual(found["b.txt"]?.file, .lines(b))
        XCTAssertEqual(found["big.txt"]?.file, .unreadable)
        XCTAssertEqual(found["bin.dat"]?.file, .unreadable)
        XCTAssertEqual(found["none.txt"]?.file, .missing)
        XCTAssertEqual(found["b.txt"]?.hash.count, 40)
    }
}
#endif
