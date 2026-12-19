import XCTest
@testable import wooloo

final class DiffRowsTests: XCTestCase {
    private let patch = """
    diff --git a/a.txt b/a.txt
    --- a/a.txt
    +++ b/a.txt
    @@ -5,3 +5,3 @@
     five
    -six
    +SIX
     seven
    @@ -20,2 +20,2 @@
    -x
    +y
     z

    """

    private func diff() -> ParsedDiff {
        var diff = ParsedDiff(patch)
        diff.files[0].newLines = (1...30).map { "line \($0)" }
        return diff
    }

    func testDefaultInputsGiveTheRowsTheViewHadBeforeWithReadableHunkTitles() {
        let d = diff()
        func shape(_ rows: [DiffRow]) -> [String] {
            rows.map {
                switch $0 {
                case .file(let file): "file \(file.path)"
                case .hunk(let title): "hunk \(title)"
                case .gap(let gap, let count): "gap \(gap.file).\(gap.hunk) \(count)"
                case .line(let line, _): "line \(line.kind) \(line.text)"
                case .pair(let old, let new, _): "pair \(old?.text ?? "-") | \(new?.text ?? "-")"
                }
            }
        }
        for mode in DiffDisplayMode.allCases {
            XCTAssertEqual(shape(DiffRows.build(d, mode: mode).map(\.row)), shape(d.rows(mode, expanded: [])))
        }
        XCTAssertEqual(shape(d.rows(.unified, expanded: [])), [
            "file a.txt", "gap 0.0 4", "hunk Lines 5–7", "line context five", "line removed six", "line added SIX",
            "line context seven", "gap 0.1 12", "hunk Lines 20–21", "line removed x", "line added y", "line context z",
            "gap 0.2 9",
        ])
    }

    func testRawHeadersAreStillThereWhenAskedForByName() {
        var inputs = DiffRowInputs()
        inputs.headers = RawDiffHunkHeader()
        let titles = DiffRows.build(diff(), mode: .unified, inputs: inputs).compactMap { item -> String? in
            if case .hunk(let title) = item.row { title } else { nil }
        }
        XCTAssertEqual(titles, ["@@ -5,3 +5,3 @@", "@@ -20,2 +20,2 @@"])
        XCTAssertTrue(DiffRowInputs().headers is HunkHeaderFormatter, "the default of every host")
    }

    func testRowIdsAreUniqueInBothModes() {
        let d = diff()
        for mode in DiffDisplayMode.allCases {
            let ids = DiffRows.build(d, mode: mode).map(\.id)
            XCTAssertEqual(Set(ids).count, ids.count, "\(mode)")
        }
    }

    func testIdsDoNotDependOnTheMode() {
        let d = diff()
        let unified = Set(DiffRows.build(d, mode: .unified).compactMap { item -> DiffHunkID? in
            if case .hunkHeader = item.id.kind { return item.id.hunk } else { return nil }
        })
        let split = Set(DiffRows.build(d, mode: .split).compactMap { item -> DiffHunkID? in
            if case .hunkHeader = item.id.kind { return item.id.hunk } else { return nil }
        })
        XCTAssertEqual(unified, split)
    }

    func testGapCountsAndPartialReveal() {
        var d = diff()
        d.files[0].newLines = (1...30).map { "line \($0)" }
        func gaps(_ inputs: DiffRowInputs) -> [Int] {
            DiffRows.build(d, mode: .unified, inputs: inputs).compactMap { if case .gap(_, let count) = $0.row { count } else { nil } }
        }
        XCTAssertEqual(gaps(DiffRowInputs()), [4, 12, 9])
        let second = d.files[0].hunks[1].id
        var inputs = DiffRowInputs()
        inputs.expansion.revealed[DiffGapKey(file: d.files[0].key, before: second)] = DiffGapReveal(fromTop: 3, fromBottom: 2)
        XCTAssertEqual(gaps(inputs), [4, 7, 9])
        let revealed = DiffRows.build(d, mode: .unified, inputs: inputs).filter {
            if case .line(.revealed) = $0.id.kind { return true } else { return false }
        }
        XCTAssertEqual(revealed.count, 5)
    }

    func testRevealingEverythingMatchesTheLegacyExpandedSet() {
        let d = diff()
        let expanded = Set([DiffGap(file: 0, hunk: 0), DiffGap(file: 0, hunk: 1), DiffGap(file: 0, hunk: 2)])
        let rows = d.rows(.unified, expanded: expanded)
        XCTAssertFalse(rows.contains { if case .gap = $0 { true } else { false } })
        let lines = rows.filter { if case .line = $0 { true } else { false } }
        XCTAssertEqual(lines.count, (4 + 12 + 9) + (4 + 3), "revealed gap lines plus the hunks' lines")
    }

    func testHeaderFormatterAndDecorationsReachTheRows() {
        struct Short: DiffHunkHeaderFormatting {
            func title(for hunk: DiffHunk, in file: DiffFile) -> String { "hunk at \(hunk.newStart)" }
        }
        let d = diff()
        var inputs = DiffRowInputs()
        inputs.headers = Short()
        inputs.decorations.files[d.files[0].key] = DiffFileDecoration(viewed: true)
        inputs.decorations.hunks[d.files[0].hunks[0].id] = DiffHunkDecoration(staged: .partial)
        let rows = DiffRows.build(d, mode: .unified, inputs: inputs)
        XCTAssertEqual(rows.compactMap { if case .hunk(let title) = $0.row { title } else { nil } }, ["hunk at 5", "hunk at 20"])
        XCTAssertEqual(rows[0].decoration, .file(DiffFileDecoration(viewed: true)))
        XCTAssertTrue(rows.contains { $0.decoration == .hunk(DiffHunkDecoration(staged: .partial)) })
    }

    func testOptionsGitArguments() {
        XCTAssertEqual(DiffOptions().gitArguments, ["--unified=3"])
        XCTAssertTrue(DiffOptions().allowsHunkActions)
        let wide = DiffOptions(ignoresWhitespace: true, contextLines: 10)
        XCTAssertEqual(wide.gitArguments, ["--unified=10", "-w"])
        XCTAssertFalse(wide.allowsHunkActions)
    }

    func testAnchorFindsALineAfterTheDiffChanges() {
        let before = ParsedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,3 +1,3 @@\n one\n-two\n+TWO\n three\n")
        let key = before.files[0].key
        let id = DiffLineID.hunkLine(before.files[0].hunks[0].id, ordinal: 2)
        let anchor = DiffAnchor(id, side: .new, in: before)!
        XCTAssertEqual(anchor.text, "TWO")
        // Three lines were added above, so the line moved from 2 to 5.
        let after = ParsedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -4,3 +4,3 @@\n one\n-two\n+TWO\n three\n")
        let found = anchor.resolve(in: after)
        XCTAssertEqual(found.flatMap { after.line($0)?.text }, "TWO")
        XCTAssertEqual(found?.file, key)
        // Edited: nothing matches.
        let edited = ParsedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,3 +1,3 @@\n one\n-two\n+2\n three\n")
        XCTAssertNil(anchor.resolve(in: edited))
    }

    func testACollapsedFileKeepsOnlyItsHeader() {
        let two = ParsedDiff(patch + "diff --git a/b.txt b/b.txt\n--- a/b.txt\n+++ b/b.txt\n@@ -1 +1 @@\n-a\n+b\n")
        let first = two.files[0].key
        for mode in DiffDisplayMode.allCases {
            let rows = DiffRows.build(two, mode: mode, inputs: DiffRowInputs(collapsedFiles: [first]))
            XCTAssertEqual(rows.first.map { $0.id.kind }, .fileHeader)
            XCTAssertEqual(rows.filter { $0.id.file == first }.count, 1, "Only the header of the collapsed file")
            XCTAssertGreaterThan(rows.filter { $0.id.file == two.files[1].key }.count, 1, "The other file is whole")
            let all = DiffRows.build(two, mode: mode)
            XCTAssertEqual(all.filter { $0.id.file == two.files[1].key }.map(\.id), rows.filter { $0.id.file == two.files[1].key }.map(\.id),
                           "Collapsing one file does not change the other's row identities")
        }
    }

    func testSidesLoadOnceForVisibleExpandedFilesOnly() {
        let two = ParsedDiff(patch + "diff --git a/b.txt b/b.txt\n--- a/b.txt\n+++ b/b.txt\n@@ -1 +1 @@\n-a\n+b\n")
        let (first, second) = (two.files[0].key, two.files[1].key)
        var sections = DiffFileSections()
        XCTAssertEqual(sections.needing(visible: [first, second], collapsed: [second]), [first], "A collapsed file loads nothing")
        XCTAssertEqual(sections.needing(visible: [first], collapsed: []), [], "A file already loading is not asked twice")
        XCTAssertEqual(sections.needing(visible: [second], collapsed: []), [second], "Expanding it later asks for it")
        sections.finish(second)
        XCTAssertEqual(sections.needing(visible: [first, second], collapsed: []), [])
        sections.reset()
        XCTAssertEqual(sections.needing(visible: [first], collapsed: []), [first])
    }
}
