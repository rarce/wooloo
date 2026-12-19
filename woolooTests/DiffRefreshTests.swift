import XCTest
@testable import wooloo

final class DiffRefreshTests: XCTestCase {
    private func patch(_ path: String, _ lines: [String]) -> String {
        let body = lines.map { "-old \($0)\n+new \($0)\n" }.joined()
        return "diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n@@ -1,\(lines.count) +1,\(lines.count) @@\n" + body
    }

    private func gap(_ diff: ParsedDiff, _ file: Int) -> DiffGapKey {
        DiffGapKey(file: diff.files[file].key, before: diff.files[file].hunks.first?.id)
    }

    func testARefreshThatChangesOneFileKeepsTheRevealAndSidesOfAnother() {
        let first = ParsedDiff(patch("a.txt", ["1"]) + patch("b.txt", ["2"]))
        var current = first
        current.files[0].newLines = ["loaded", "sides"]
        var expansion = DiffExpansion()
        expansion.revealAll(gap(first, 0))
        var sections = DiffFileSections()
        _ = sections.needing(visible: Set(first.files.map(\.key)), collapsed: [])
        sections.finish(first.files[0].key)
        sections.finish(first.files[1].key)

        let incoming = ParsedDiff(patch("a.txt", ["1"]) + patch("b.txt", ["2", "3"]))
        let result = DiffRefresh.merge(current: current, incoming: incoming, expansion: expansion, sections: sections)
        XCTAssertEqual(result.diff.files[0].newLines ?? [], ["loaded", "sides"], "The unchanged file keeps its sides")
        XCTAssertNil(result.diff.files[1].newLines)
        XCTAssertEqual(result.sections.sides[first.files[0].key], .loaded, "Its sides are not fetched again")
        XCTAssertNil(result.sections.sides[first.files[1].key], "The changed file loads again")
        XCTAssertEqual(result.expansion.reveal(of: gap(first, 0)), .all, "The reveal in the unchanged file stays")
    }

    func testARevealGoesWhenItsFileOrHunkIsGone() {
        let first = ParsedDiff(patch("a.txt", ["1"]) + patch("b.txt", ["2"]))
        var expansion = DiffExpansion()
        expansion.revealAll(gap(first, 0))
        expansion.revealAll(gap(first, 1))
        let incoming = ParsedDiff(patch("a.txt", ["9"]))
        let result = DiffRefresh.merge(current: first, incoming: incoming, expansion: expansion, sections: DiffFileSections())
        XCTAssertEqual(result.expansion.revealed.count, 0, "b.txt is gone; a.txt's hunk now has another id")
    }

    func testTheSameDiffChangesNothing() {
        let first = ParsedDiff(patch("a.txt", ["1"]))
        var expansion = DiffExpansion()
        expansion.revealAll(gap(first, 0))
        let result = DiffRefresh.merge(current: first, incoming: ParsedDiff(patch("a.txt", ["1"])), expansion: expansion,
                                       sections: DiffFileSections())
        XCTAssertEqual(result.expansion, expansion)
    }

    /// #397 (found on the Mac pass): a file shown by its header alone loads its sides; its patch arrives while the sides
    /// are merged. The finished merge is of the header-only file and must not put it back over the patch.
    func testSidesMergedIntoAFileThatChangedMeanwhileAreDropped() throws {
        let placeholder = ParsedDiff("diff --git a/a.txt b/a.txt\n" + patch("b.txt", ["2"]))
        let loaded = ParsedDiff(patch("a.txt", ["1"]) + patch("b.txt", ["2"]))
        let key = placeholder.files[0].key
        XCTAssertEqual(loaded.files[0].key, key, "The header-only file and its patch are the same file")
        XCTAssertTrue(placeholder.files[0].hunks.isEmpty)
        let merged = placeholder.withSides(file: 0, old: "old 1\n", new: "new 1\n")
        let accepted = DiffRefresh.merge(current: placeholder, incoming: loaded, expansion: DiffExpansion(),
                                         sections: DiffFileSections()).diff
        guard case .stale = DiffRefresh.sides(of: key, at: 0, merged: merged, readFrom: placeholder, now: accepted) else {
            return XCTFail("The merge of the header-only file is stale once its patch is shown")
        }

        // Nothing changed meanwhile: the sides apply.
        let sided = loaded.withSides(file: 0, old: "old 1\n", new: "new 1\n")
        guard case .apply(let file) = DiffRefresh.sides(of: key, at: 0, merged: sided, readFrom: loaded, now: loaded) else {
            return XCTFail("The sides of an unchanged file apply")
        }
        XCTAssertEqual(file.hunks.map(\.raw), loaded.files[0].hunks.map(\.raw))
        // Another file is at that index now: it stays as it is.
        let other = ParsedDiff(patch("b.txt", ["2"]))
        guard case .keep = DiffRefresh.sides(of: key, at: 0, merged: sided, readFrom: loaded, now: other) else {
            return XCTFail("A file that moved stays as it is")
        }
    }
}
