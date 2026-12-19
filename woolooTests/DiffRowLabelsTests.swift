import XCTest
@testable import wooloo

/// What VoiceOver reads for each kind of diff row (#388). Foundation-only, so these also run on Linux.
final class DiffRowLabelsTests: XCTestCase {
    private let patch = """
    diff --git a/src/a.swift b/src/a.swift
    index 1..2 100644
    --- a/src/a.swift
    +++ b/src/a.swift
    @@ -5,3 +5,4 @@ func f()
     keep
    -old
    +new
    +
     tail
    """ + "\n"

    private func rows(_ mode: DiffDisplayMode = .unified, text: String? = nil) -> (ParsedDiff, [DiffRowItem]) {
        let diff = ParsedDiff(text ?? patch)
        return (diff, DiffRows.build(diff, mode: mode))
    }

    private func labels(_ mode: DiffDisplayMode = .unified, text: String? = nil) -> [String] {
        let (diff, items) = rows(mode, text: text)
        return items.map { DiffRowLabels.label(for: $0, in: diff) }
    }

    func testFileHunkAndLinesInUnifiedMode() {
        XCTAssertEqual(labels(), [
            "File src/a.swift, expanded, modified, 2 added, 1 removed",
            "Hunk 1 of 1, old lines 5 to 7, new lines 5 to 8, 2 added, 1 removed",
            "Line 5: keep",
            "Line 6 removed: old",
            "Line 6 added: new",
            "Line 7 added: empty line",
            "Line 8: tail",
        ])
    }

    func testAContextLineReadsItsNewNumber() {
        let text = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -3,2 +8,2 @@\n ctx\n-x\n+y\n"
        XCTAssertEqual(labels(text: text)[2], "Line 8: ctx")
    }

    func testSplitRowsReadBothSidesAndSayNoLine() {
        let l = labels(.split)
        XCTAssertEqual(l[2], "Line 5: keep", "A context pair is one line")
        XCTAssertEqual(l[3], "Line 6 removed: old, line 6 added: new")
        XCTAssertEqual(l[4], "No line, line 7 added: empty line")
        let removalOnly = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,2 +1 @@\n-gone\n keep\n"
        XCTAssertEqual(labels(.split, text: removalOnly)[2], "Line 1 removed: gone, no line")
    }

    func testFileLabelsSaySpecialStatesAndNotes() {
        let added = "diff --git a/n b/n\nnew file mode 100644\n--- /dev/null\n+++ b/n\n@@ -0,0 +1 @@\n+x\n"
        XCTAssertEqual(labels(text: added)[0], "File n, expanded, added, 1 added, 0 removed")
        let renamed = "diff --git a/old b/new\nrename from old\nrename to new\n--- a/old\n+++ b/new\n@@ -1 +1 @@\n-a\n+b\n"
        XCTAssertEqual(labels(text: renamed)[0], "File new, expanded, renamed from old, 1 added, 1 removed")
        let lossy = "diff --git a/a b/a\n\(ParsedDiff.notUTF8Mark)\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-a\n+b\n"
        XCTAssertTrue(labels(text: lossy)[0].hasSuffix(DiffFile.notUTF8Note))
    }

    func testHunkRangesOfEmptySides() {
        let text = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1,2 @@\n+a\n+b\n"
        XCTAssertEqual(labels(text: text)[1], "Hunk 1 of 1, no old lines, new lines 1 to 2, 2 added, 0 removed")
        let one = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -4 +4 @@\n-a\n+b\n"
        XCTAssertEqual(labels(text: one)[1], "Hunk 1 of 1, old line 4, new line 4, 1 added, 1 removed")
    }

    func testAContextOnlyHunkReadsWithZeroCounts() {
        let text = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,2 +1,2 @@\n a\n b\n"
        XCTAssertEqual(labels(text: text)[1], "Hunk 1 of 1, old lines 1 to 2, new lines 1 to 2, 0 added, 0 removed")
    }

    func testGapsReadAsAButton() {
        XCTAssertEqual(DiffRowLabels.gapLabel(count: 12), "Show 12 unchanged lines")
        XCTAssertEqual(DiffRowLabels.gapLabel(count: 1), "Show 1 unchanged line")
    }

    func testLongTextIsCutAndShortTextIsNot() {
        let long = String(repeating: "x", count: 500)
        let text = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1 @@\n+\(long)\n"
        let label = labels(text: text)[2]
        XCTAssertEqual(label, "Line 1 added: " + String(repeating: "x", count: DiffRowLabels.textLimit) + "…")
        let exact = String(repeating: "y", count: DiffRowLabels.textLimit)
        let fits = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1 @@\n+\(exact)\n"
        XCTAssertFalse(labels(text: fits)[2].hasSuffix("…"))
    }

    func testACollapsedFileSaysSoAndHiddenCharactersAreSpokenAsTheirEscapes() {
        let (diff, items) = rows()
        XCTAssertEqual(DiffRowLabels.label(for: items[0], in: diff, collapsed: [diff.files[0].key]),
                       "File src/a.swift, collapsed, modified, 2 added, 1 removed")
        let hidden = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -0,0 +1 @@\n+a\u{202E}b\u{AD}\t\u{1B}\n"
        XCTAssertEqual(labels(text: hidden)[2], "Line 1 added: a\\u{202E}b\\u{AD}\t\u{241B}")
    }

    func testAFileHeaderSaysItsReviewState() {
        let diff = ParsedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\n")
        let file = diff.files[0]
        let decoration = DiffFileDecoration(viewed: true, struckOut: true, banner: "Binary file")
        let label = DiffRowLabels.fileLabel(file, decoration: decoration)
        XCTAssertTrue(label.hasSuffix(", Binary file, viewed, no changes left"), label)
        XCTAssertEqual(DiffRowLabels.fileLabel(file), DiffRowLabels.fileLabel(file, decoration: DiffFileDecoration()))
    }
}
