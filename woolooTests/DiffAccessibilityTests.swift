import XCTest
@testable import wooloo

/// What VoiceOver moves through and acts on in the diff table (issue #396). Foundation-only, so these also run on Linux.
final class DiffAccessibilityTests: XCTestCase {
    private let patch = """
    diff --git a/a.txt b/a.txt
    --- a/a.txt
    +++ b/a.txt
    @@ -1,2 +1,2 @@
    -one
    +ONE
     two
    @@ -9,3 +9,3 @@
     nine
    -ten
    +TEN
     eleven
    diff --git a/b.txt b/b.txt
    --- a/b.txt
    +++ b/b.txt
    @@ -1,2 +1,3 @@
     keep
    +added
     tail

    """

    private func build(_ mode: DiffDisplayMode = .unified) -> (ParsedDiff, [DiffRowItem]) {
        let diff = ParsedDiff(patch)
        return (diff, DiffRows.build(diff, mode: mode))
    }

    private func kinds(_ items: [DiffRowItem], _ rows: [Int]) -> [String] {
        rows.map { index -> String in
            switch items[index].id.kind {
            case .fileHeader: "file"
            case .hunkHeader: "hunk"
            case .line: "line"
            case .pair: "pair"
            default: "other"
            }
        }
    }

    // MARK: Rotor items

    private func rows(_ kind: DiffAccessibilityModel.RotorKind, _ mode: DiffDisplayMode = .unified,
                      absent: [DiffFileKey: DiffAbsentFile] = [:], inputs: DiffRowInputs = DiffRowInputs()) -> (ParsedDiff, [DiffRowItem], [DiffRotorItem]) {
        let diff = ParsedDiff(patch)
        let items = DiffRows.build(diff, mode: mode, inputs: inputs)
        return (diff, items, DiffAccessibilityModel.rotorItems(kind, items: items, diff: diff, absent: absent))
    }

    func testTheFilesRotorListsTheFileHeaders() {
        let (_, items, rotor) = rows(.files)
        XCTAssertEqual(rotor.count, 2)
        XCTAssertEqual(kinds(items, rotor.map(\.row)), ["file", "file"])
        XCTAssertEqual(rotor.map(\.row), rotor.map(\.row).sorted())
        XCTAssertTrue(rotor.allSatisfy { $0.standIn == nil })
    }

    func testTheChangesRotorListsEveryHunkWithAChange() {
        let (_, items, rotor) = rows(.changes)
        XCTAssertEqual(kinds(items, rotor.map(\.row)), ["hunk", "hunk", "hunk"])
    }

    func testAHunkWithOnlyContextIsNotAChange() {
        var diff = ParsedDiff(patch)
        diff.files[0].hunks[0].lines = diff.files[0].hunks[0].lines.map {
            DiffLine(kind: .context, text: $0.text, oldNumber: $0.oldNumber, newNumber: $0.newNumber)
        }
        let items = DiffRows.build(diff, mode: .unified)
        XCTAssertEqual(DiffAccessibilityModel.rotorItems(.changes, items: items, diff: diff).count, 2)
    }

    func testTheChangedLinesRotorListsAddedAndRemovedLinesOnly() {
        let (_, items, rotor) = rows(.changedLines)
        XCTAssertEqual(rotor.count, 5, "-one +ONE -ten +TEN +added")
        for item in rotor {
            guard case .line(let line, _) = items[item.row].row else { return XCTFail("a line row") }
            XCTAssertNotEqual(line.kind, .context)
        }
    }

    func testASplitRowWithOneChangedSideIsAChangedLine() {
        let (_, items, rotor) = rows(.changedLines, .split)
        // Pairs: -one/+ONE, -ten/+TEN, and +added with no old side.
        XCTAssertEqual(kinds(items, rotor.map(\.row)), ["pair", "pair", "pair"])
    }

    // MARK: Stand-ins

    private func absentFiles(_ diff: ParsedDiff, collapsed: Int? = nil, notLoaded: Int? = nil) -> [DiffFileKey: DiffAbsentFile] {
        var result: [DiffFileKey: DiffAbsentFile] = [:]
        if let collapsed { result[diff.files[collapsed].key] = DiffAbsentFile(reason: .collapsed, path: diff.files[collapsed].path, additions: 3, deletions: 1) }
        if let notLoaded { result[diff.files[notLoaded].key] = DiffAbsentFile(reason: .notLoaded, path: diff.files[notLoaded].path, additions: nil, deletions: nil) }
        return result
    }

    func testACollapsedFileIsOneStandInInPlaceOfItsChanges() {
        let diff = ParsedDiff(patch)
        var inputs = DiffRowInputs()
        inputs.collapsedFiles = [diff.files[0].key]
        let items = DiffRows.build(diff, mode: .unified, inputs: inputs)
        let absent = absentFiles(diff, collapsed: 0)
        let changes = DiffAccessibilityModel.rotorItems(.changes, items: items, diff: diff, absent: absent)
        XCTAssertEqual(changes.count, 2, "a.txt's stand-in, then b.txt's hunk")
        XCTAssertEqual(changes[0].standIn?.reason, .collapsed)
        XCTAssertEqual(DiffAccessibilityModel.label(of: changes[0], kind: .changes, items: items, diff: diff), "a.txt, collapsed, 3 added, 1 removed")
        let lines = DiffAccessibilityModel.rotorItems(.changedLines, items: items, diff: diff, absent: absent)
        XCTAssertEqual(lines.count, 2, "the stand-in and b.txt's one added line")
        XCTAssertEqual(DiffAccessibilityModel.rotorItems(.files, items: items, diff: diff, absent: absent).count, 2, "Files lists the headers, no stand-ins")
    }

    func testANotLoadedFileReadsWithoutCountsWhenTheyAreUnknown() {
        let diff = ParsedDiff(patch)
        // b.txt's patch is not loaded: only its header row is in the table.
        let items = DiffRows.build(diff, mode: .unified).filter { $0.id.file != diff.files[1].key || $0.id.kind == .fileHeader }
        let absent = absentFiles(diff, notLoaded: 1)
        let changes = DiffAccessibilityModel.rotorItems(.changes, items: items, diff: diff, absent: absent)
        XCTAssertEqual(changes.last?.standIn?.reason, .notLoaded)
        XCTAssertEqual(DiffAccessibilityModel.label(of: changes.last!, kind: .changes, items: items, diff: diff), "b.txt, changes not loaded yet")
        let known = DiffAbsentFile(reason: .notLoaded, path: "src/b.txt", additions: 3, deletions: 1)
        XCTAssertEqual(known.label, "src/b.txt, changes not loaded yet, 3 added, 1 removed")
    }

    /// The reviewer's R1: a search that reaches the end of one file's changes goes on into the next file's stand-in.
    func testTheSearchAfterTheLastHunkOfOneFileLandsOnTheNextFilesStandIn() {
        let diff = ParsedDiff(patch)
        let items = DiffRows.build(diff, mode: .unified)
        // b.txt's patch is not loaded: only its header row is in the table.
        let rowsWithoutB = items.filter { $0.id.file != diff.files[1].key || $0.id.kind == .fileHeader }
        let absent = absentFiles(diff, notLoaded: 1)
        let rotor = DiffAccessibilityModel.rotorItems(.changes, items: rowsWithoutB, diff: diff, absent: absent)
        XCTAssertEqual(rotor.map { $0.standIn != nil }, [false, false, true])
        let lastHunk = rotor[1]
        let next = DiffAccessibilityModel.step(rotor, from: lastHunk.row, forward: true)
        XCTAssertEqual(next, rotor[2], "file 2's stand-in, not nil")
        XCTAssertNil(DiffAccessibilityModel.step(rotor, from: rotor[2].row, forward: true), "the real end")
    }

    func testItemLabelsNameTheirFile() {
        let (diff, items, rotor) = rows(.changes)
        XCTAssertEqual(DiffAccessibilityModel.label(of: rotor[1], kind: .changes, items: items, diff: diff),
                       "a.txt, hunk 2 of 2, old lines 9 to 11, new lines 9 to 11, 1 added, 1 removed")
        let (diff2, items2, lines) = rows(.changedLines)
        XCTAssertEqual(DiffAccessibilityModel.label(of: lines[0], kind: .changedLines, items: items2, diff: diff2), "a.txt, line 1 removed: one")
        let (diff3, items3, files) = rows(.files)
        XCTAssertEqual(DiffAccessibilityModel.label(of: files[0], kind: .files, items: items3, diff: diff3),
                       "File a.txt, expanded, modified, 2 added, 2 removed")
    }

    // MARK: Stepping

    private func fake(_ rows: [Int]) -> [DiffRotorItem] { rows.map { DiffRotorItem(row: $0) } }

    func testSteppingForwardAndBack() {
        let items = fake([2, 5, 9])
        XCTAssertEqual(DiffAccessibilityModel.step(items, from: 2, forward: true)?.row, 5)
        XCTAssertEqual(DiffAccessibilityModel.step(items, from: 5, forward: false)?.row, 2)
        XCTAssertNil(DiffAccessibilityModel.step(items, from: 9, forward: true), "the end says nothing more")
        XCTAssertNil(DiffAccessibilityModel.step(items, from: 2, forward: false))
    }

    func testNoCurrentRowStartsAtTheEnds() {
        let items = fake([2, 5, 9])
        XCTAssertEqual(DiffAccessibilityModel.step(items, from: nil, forward: true)?.row, 2)
        XCTAssertEqual(DiffAccessibilityModel.step(items, from: nil, forward: false)?.row, 9)
        XCTAssertNil(DiffAccessibilityModel.step([], from: nil, forward: true))
    }

    func testACurrentRowThatIsNotInTheListStepsByPosition() {
        let items = fake([2, 5, 9])
        XCTAssertEqual(DiffAccessibilityModel.step(items, from: 3, forward: true)?.row, 5, "a line inside a hunk")
        XCTAssertEqual(DiffAccessibilityModel.step(items, from: 3, forward: false)?.row, 2)
        XCTAssertNil(DiffAccessibilityModel.step(items, from: 100, forward: true))
        XCTAssertEqual(DiffAccessibilityModel.step(items, from: -1, forward: true)?.row, 2)
    }

    func testTheFilterKeepsItemsWhoseLabelContainsTheText() {
        let items = fake([0, 1, 2])
        let labels = [0: "Line 1 added: retry loop", 1: "Line 2 added: Other", 2: "Line 3 removed: RETRY"]
        func label(_ item: DiffRotorItem) -> String { labels[item.row] ?? "" }
        XCTAssertEqual(DiffAccessibilityModel.filter(items, text: "retry", label: label).map(\.row), [0, 2])
        XCTAssertEqual(DiffAccessibilityModel.filter(items, text: "  ", label: label).map(\.row), [0, 1, 2], "an empty filter keeps all")
        XCTAssertEqual(DiffAccessibilityModel.filter(items, text: "zzz", label: label), [])
    }

    func testTheRotorsAreNamed() {
        XCTAssertEqual(DiffAccessibilityModel.RotorKind.allCases.map(\.name), ["Files", "Changes", "Changed Lines"])
    }

    // MARK: Header row actions

    func testAFileHeaderOffersFileActionsAndAViewedActionWhereTheHostHasViewedState() {
        let (diff, items) = build()
        let header = items.first { $0.id.kind == .fileHeader }!
        let key = diff.files[0].key
        let specs = DiffRowActionSpecs.specs(for: header, viewed: false)
        XCTAssertEqual(specs.map(\.name), ["Stage File", "Unstage File", "Discard File", "Mark as viewed"], "no Add Note: a note refuses a file")
        XCTAssertEqual(specs.map(\.kind), [.action(.stage, .file(key)), .action(.unstage, .file(key)), .action(.discard, .file(key)), .markViewed(key)])
        XCTAssertEqual(DiffRowActionSpecs.specs(for: header, viewed: nil).map(\.name), ["Stage File", "Unstage File", "Discard File"],
                       "no viewed state in the host: no viewed action")
    }

    /// The reviewer's required fix: the action says what the toggle will do.
    func testTheViewedActionIsNamedForWhatItWillDo() {
        let (_, items) = build()
        let header = items.first { $0.id.kind == .fileHeader }!
        XCTAssertEqual(DiffRowActionSpecs.specs(for: header, viewed: true).last?.name, "Mark as not viewed")
        XCTAssertEqual(DiffRowActionSpecs.specs(for: header, viewed: false).last?.name, "Mark as viewed")
    }

    func testAHunkHeaderOffersHunkActionsWithAddNote() {
        let (diff, items) = build()
        let header = items.first { $0.id.kind == .hunkHeader }!
        let specs = DiffRowActionSpecs.specs(for: header, viewed: false)
        XCTAssertEqual(specs.map(\.name), ["Stage Hunk", "Unstage Hunk", "Discard Hunk", "Add Note"], "Mark Viewed is for files only")
        let target = DiffTarget.hunk(diff.files[0].hunks[0].id)
        XCTAssertEqual(specs.map(\.kind), [.action(.stage, target), .action(.unstage, target), .action(.discard, target), .action(.addNote, target)])
    }

    func testLinesAndGapsOfferNone() {
        let (_, items) = build()
        for item in items where item.id.kind != .fileHeader && item.id.kind != .hunkHeader {
            XCTAssertTrue(DiffRowActionSpecs.specs(for: item, viewed: false).isEmpty)
        }
    }

    // MARK: Selection origins

    func testOnlyAPersonsMoveTellsVoiceOverAndOnlyWhileItRuns() {
        XCTAssertTrue(DiffSelectionOrigin.person.postsFocus(voiceOverEnabled: true))
        XCTAssertFalse(DiffSelectionOrigin.person.postsFocus(voiceOverEnabled: false))
        XCTAssertFalse(DiffSelectionOrigin.review.postsFocus(voiceOverEnabled: true), "a refresh never steals the cursor")
        XCTAssertFalse(DiffSelectionOrigin.assistive.postsFocus(voiceOverEnabled: true), "VoiceOver's own move does not echo")
    }

    func testOnlyAPersonsMoveDropsAPendingAndNext() {
        XCTAssertTrue(DiffSelectionOrigin.person.dropsPendingNext)
        XCTAssertFalse(DiffSelectionOrigin.review.dropsPendingNext)
        XCTAssertFalse(DiffSelectionOrigin.assistive.dropsPendingNext)
    }

    // MARK: The review's file list

    private func fileLabel(_ path: String, original: String? = nil, index: Character = " ", worktree: Character = "M", untracked: Bool = false,
                           counts: (Int, Int)? = (3, 1), viewed: Bool = false, struck: Bool = false) -> String {
        ReviewFileRowLabel.label(path: path, originalPath: original, indexStatus: index, worktreeStatus: worktree, isUntracked: untracked,
                                 additions: counts?.0, deletions: counts?.1, viewed: viewed, struckOut: struck)
    }

    func testAModifiedFileInADirectory() {
        XCTAssertEqual(fileLabel("src/a.txt"), "a.txt in src, modified, 3 added, 1 removed, not viewed")
    }

    func testAFileAtTheRootHasNoDirectory() {
        XCTAssertEqual(fileLabel("a.txt", viewed: true), "a.txt, modified, 3 added, 1 removed, viewed")
    }

    func testStatesAreWords() {
        XCTAssertTrue(fileLabel("n", worktree: " ", untracked: true).contains("untracked"))
        XCTAssertTrue(fileLabel("n", index: "A", worktree: " ").contains(", added,"))
        XCTAssertTrue(fileLabel("n", index: "M", worktree: "D").contains(", deleted,"), "the worktree's letter wins")
        XCTAssertTrue(fileLabel("n", index: "M", worktree: " ").contains(", modified,"))
        XCTAssertTrue(fileLabel("n", index: "R", worktree: " ").contains(", renamed,"))
        XCTAssertTrue(fileLabel("n", index: "U", worktree: "U").contains(", conflicted,"))
    }

    func testARenameNamesTheOldPathAndUnknownCountsAreLeftOut() {
        XCTAssertEqual(fileLabel("b/new.txt", original: "a/old.txt", index: "R", worktree: " ", counts: nil),
                       "new.txt in b, renamed, from a/old.txt, not viewed")
    }

    func testAStruckOutFileSaysNoChangesLeft() {
        XCTAssertEqual(fileLabel("a.txt", viewed: true, struck: true), "a.txt, modified, 3 added, 1 removed, no changes left, viewed")
    }

    /// The same answers on Linux and macOS: the split is by hand, not `NSString`'s.
    func testThePathSplit() {
        func split(_ path: String) -> [String] { let (directory, name) = ReviewFileRowLabel.split(path); return [directory, name] }
        XCTAssertEqual(split("b"), ["", "b"], "no directory")
        XCTAssertEqual(split("a/b"), ["a", "b"])
        XCTAssertEqual(split("a/b/c"), ["a/b", "c"])
        XCTAssertEqual(split("a/b/"), ["a", "b"], "a trailing slash is stripped first")
        XCTAssertEqual(split("a/b//"), ["a", "b"])
        XCTAssertEqual(split("a//b"), ["a/", "b"], "git never produces it; the split is at the last slash")
        XCTAssertEqual(split("/b"), ["/", "b"], "a root-level name has the directory /")
        XCTAssertEqual(split("x"), ["", "x"], "a single character")
        XCTAssertEqual(split("/"), ["", "/"])
        XCTAssertEqual(split("dir with space/my file.txt"), ["dir with space", "my file.txt"])
        XCTAssertEqual(split("a\\b"), ["", "a\\b"], "a backslash is part of the name")
        XCTAssertEqual(split("src/a\\b c"), ["src", "a\\b c"])
        XCTAssertEqual(fileLabel("/b"), "b in /, modified, 3 added, 1 removed, not viewed")
        XCTAssertEqual(fileLabel("x"), "x, modified, 3 added, 1 removed, not viewed")
    }

    func testTheViewedActionNameFollowsTheState() {
        XCTAssertEqual(ReviewFileRowLabel.viewedActionName(viewed: false), "Mark as viewed")
        XCTAssertEqual(ReviewFileRowLabel.viewedActionName(viewed: true), "Mark as not viewed")
    }
}
