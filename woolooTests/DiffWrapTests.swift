import XCTest
@testable import wooloo

/// The reading options of the diff table (issue #395): when Split reads as Unified, where an unwrapped Split puts its
/// halves, the header-less rows of Compare with Disk and the placeholders of files with no text diff.
final class DiffWrapTests: XCTestCase {
    private let metrics = DiffRowMetrics(cellWidth: 8, cellHeight: 16, wraps: false, fileHeaderHeight: 30, hunkHeaderHeight: 20, gapHeight: 22)

    // MARK: Effective mode

    func testSplitReadsAsUnifiedBelowNineHundredPointsAndAsSplitFromThem() {
        XCTAssertEqual(DiffDisplayMode.effective(preferred: .split, width: 899.5), .unified)
        XCTAssertEqual(DiffDisplayMode.effective(preferred: .split, width: 900), .split)
        XCTAssertEqual(DiffDisplayMode.effective(preferred: .split, width: 1400), .split)
        XCTAssertEqual(DiffDisplayMode.sideBySideMinimumWidth, 900)
    }

    func testAWidthNotKnownYetIsThePreferenceAndUnifiedNeverChanges() {
        for width in [0.0, -1, 10, 899, 900, 2000] {
            XCTAssertEqual(DiffDisplayMode.effective(preferred: .unified, width: width), .unified, "\(width)")
        }
        XCTAssertEqual(DiffDisplayMode.effective(preferred: .split, width: 0), .split)
        XCTAssertEqual(DiffDisplayMode.effective(preferred: .split, width: -3), .split)
    }

    func testNoHostForcesWrappingForSplit() {
        for mode in DiffDisplayMode.allCases {
            XCTAssertTrue(DiffWrapping.wraps(option: true, mode: mode))
            XCTAssertFalse(DiffWrapping.wraps(option: false, mode: mode), "\(mode) unwrapped scrolls sideways")
        }
    }

    // MARK: The split layout

    func testAtOffsetZeroTheHalvesAreTheGeometryOfASplitRowOfTheViewportsWidth() {
        let layout = DiffSplitLayout(viewport: 1001, offset: 0, range: 0)
        XCTAssertEqual(layout.half, 500)
        XCTAssertEqual(layout.old, .init(minX: 0, maxX: 500))
        XCTAssertEqual(layout.separator, .init(minX: 500, maxX: 501))
        XCTAssertEqual(layout.new, .init(minX: 501, maxX: 1001))
        XCTAssertEqual(layout.side(atX: 499.9), .old)
        XCTAssertEqual(layout.side(atX: 500.5), .new)
    }

    func testTheHalvesAndTheSeparatorFollowTheVisibleRectWhileTheTextKeepsItsPlace() {
        let at0 = DiffSplitLayout(viewport: 1001, offset: 0, range: 300)
        let at100 = DiffSplitLayout(viewport: 1001, offset: 100, range: 300)
        XCTAssertEqual(at100.old, .init(minX: 100, maxX: 600))
        XCTAssertEqual(at100.separator, .init(minX: 600, maxX: 601))
        XCTAssertEqual(at100.new, .init(minX: 601, maxX: 1101))
        // The separator stays in the middle of what is on screen: its distance from the visible left edge is fixed.
        XCTAssertEqual(at100.separator.minX - 100, at0.separator.minX - 0)
        // Texts are where a native scroll leaves them in the row, for every offset.
        let textX = metrics.sideTextX(digits: 3)
        for side in [DiffAnchor.Side.old, .new] {
            XCTAssertEqual(at100.textOrigin(of: side, textX: textX), at0.textOrigin(of: side, textX: textX))
        }
        XCTAssertEqual(at0.textOrigin(of: .old, textX: textX), textX)
        XCTAssertEqual(at0.textOrigin(of: .new, textX: textX), 500 + 1 + textX)
        // The text clip is the half's text area: right of the gutter, left of the trailing padding.
        XCTAssertEqual(at100.textClip(of: .old, textX: textX), .init(minX: 100 + textX, maxX: 600 - DiffRowMetrics.trailingPadding))
        XCTAssertEqual(at100.textClip(of: .new, textX: textX), .init(minX: 601 + textX, maxX: 1101 - DiffRowMetrics.trailingPadding))
    }

    func testTheOffsetIsClampedSoARubberBandDoesNotPullTheGuttersOffTheirEdges() {
        XCTAssertEqual(DiffSplitLayout(viewport: 1001, offset: -40, range: 300).offset, 0)
        XCTAssertEqual(DiffSplitLayout(viewport: 1001, offset: -40, range: 300).old.minX, 0)
        XCTAssertEqual(DiffSplitLayout(viewport: 1001, offset: 340, range: 300).offset, 300)
        XCTAssertEqual(DiffSplitLayout(viewport: 1001, offset: 340, range: 300).new.maxX, 1301)
        XCTAssertEqual(DiffSplitLayout(viewport: 1001, offset: 25, range: 0).offset, 0, "nothing to scroll")
    }

    func testOneVeryLongLineOverflowsOneSideNotTwoAndTheSeparatorStaysInTheMiddle() {
        // M1's case: a 400-cell line in a 1,001 pt viewport at 8 pt cells.
        let range = DiffSplitLayout.scrollRange(widestCells: 400, maxDigits: 3, viewport: 1001, metrics: metrics)
        let area = 500 - metrics.sideTextX(digits: 3) - DiffRowMetrics.trailingPadding
        XCTAssertEqual(range, 400 * 8 - area)
        XCTAssertLessThan(range, 400 * 8, "one side's overflow, not the line twice")
        let atEnd = DiffSplitLayout(viewport: 1001, offset: range, range: range)
        XCTAssertEqual(atEnd.separator.minX - atEnd.offset, 500, "the separator is in the middle of the visible width")
        // The widest line ends exactly at the right edge of its half's text area when scrolled to the end.
        let textX = metrics.sideTextX(digits: 3)
        let lineEnd = atEnd.textOrigin(of: .old, textX: textX) + 400 * 8
        XCTAssertEqual(lineEnd, atEnd.textClip(of: .old, textX: textX).maxX, accuracy: 0.001)
    }

    func testNothingScrollsWhenEveryLineFits() {
        XCTAssertEqual(DiffSplitLayout.scrollRange(widestCells: 20, maxDigits: 3, viewport: 1001, metrics: metrics), 0)
        XCTAssertEqual(DiffSplitLayout.scrollRange(widestCells: 0, maxDigits: 3, viewport: 1001, metrics: metrics), 0)
        // A wider gutter leaves less text area, so a line that just fits with 3 digits needs a range with 6.
        let edge = Int((500 - metrics.sideTextX(digits: 3) - DiffRowMetrics.trailingPadding) / 8)
        XCTAssertEqual(DiffSplitLayout.scrollRange(widestCells: edge, maxDigits: 3, viewport: 1001, metrics: metrics), 0)
        XCTAssertGreaterThan(DiffSplitLayout.scrollRange(widestCells: edge, maxDigits: 6, viewport: 1001, metrics: metrics), 0)
    }

    func testAClickIsOnTheSideOfTheVisibleHalfAtEveryOffset() {
        for offset in [0.0, 120, 300] {
            let layout = DiffSplitLayout(viewport: 1001, offset: offset, range: 300)
            XCTAssertEqual(layout.side(atX: offset + 10), .old, "\(offset)")
            XCTAssertEqual(layout.side(atX: offset + 990), .new, "\(offset)")
        }
    }

    // MARK: Rows without a file header (Compare with Disk)

    private func patch() -> ParsedDiff {
        ParsedDiff("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,3 +1,3 @@\n one\n-two\n+TWO\n three\n")
    }

    func testFileHeaderRowsAreLeftOutWhenTheHostSaysSoAndEverythingElseIsTheSame() {
        for mode in DiffDisplayMode.allCases {
            let with = DiffRows.build(patch(), mode: mode)
            let without = DiffRows.build(patch(), mode: mode, inputs: DiffRowInputs(showsFileHeaders: false))
            func isFile(_ item: DiffRowItem) -> Bool { if case .file = item.row { return true } else { return false } }
            XCTAssertEqual(with.filter(isFile).count, 1, "\(mode) default")
            XCTAssertTrue(without.filter(isFile).isEmpty, "\(mode) has no .file row")
            XCTAssertEqual(without.map(\.id), with.filter { !isFile($0) }.map(\.id), "\(mode) the other rows are the same ones")
        }
    }

    func testTheDefaultStillDrawsEveryFilesHeader() {
        XCTAssertTrue(DiffRowInputs().showsFileHeaders)
    }

    // MARK: The widest line of a split table

    func testTheWidestLineOfASplitTableCountsBothSides() {
        let long = String(repeating: "x", count: 90)
        let text = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n one\n-two\n+\(long)\n"
        var heights = DiffRowHeights(rows: DiffRows.build(ParsedDiff(text), mode: .split), mode: .split)
        XCTAssertEqual(heights.widest(), 90)
        let flipped = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n one\n-\(long)\n+two\n"
        var other = DiffRowHeights(rows: DiffRows.build(ParsedDiff(flipped), mode: .split), mode: .split)
        XCTAssertEqual(other.widest(), 90)
    }
}

/// The placeholder of a file with no text diff in a file tab, a commit, Compare with Disk and the Settings preview.
final class DiffPlaceholderTests: XCTestCase {
    private func file(_ patch: String) -> DiffFile { ParsedDiff(patch).files[0] }

    func testABinaryPatchIsABinaryFile() {
        let binary = file("diff --git a/x.png b/x.png\nindex 1..2 100644\nBinary files a/x.png and b/x.png differ\n")
        XCTAssertEqual(DiffFilePlaceholder.banner(for: binary), "Binary file")
        XCTAssertEqual(DiffFilePlaceholder.banner(for: file("diff --git a/x.png b/x.png\nGIT binary patch\nliteral 3\n")), "Binary file")
    }

    func testAnLFSPointerPatchIsAPointerAndAnyOtherTextIsNot() {
        let pointer = file("""
        diff --git a/big.bin b/big.bin
        --- a/big.bin
        +++ b/big.bin
        @@ -1,3 +1,3 @@
         version https://git-lfs.github.com/spec/v1
        -oid sha256:aaaa
        +oid sha256:bbbb
         size 12

        """)
        XCTAssertEqual(DiffFilePlaceholder.banner(for: pointer), "Git LFS pointer")
        let text = file("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-a\n+b\n")
        XCTAssertNil(DiffFilePlaceholder.banner(for: text))
    }

    func testASubmoduleBumpNamesTheAbbreviatedCommits() {
        let bump = file("""
        diff --git a/sub b/sub
        index 1111111..2222222 160000
        --- a/sub
        +++ b/sub
        @@ -1 +1 @@
        -Subproject commit 1111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
        +Subproject commit 2222222bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

        """)
        XCTAssertEqual(DiffFilePlaceholder.banner(for: bump), "Submodule changed (1111111 → 2222222)")
        let added = file("diff --git a/sub b/sub\nnew file mode 160000\n--- /dev/null\n+++ b/sub\n@@ -0,0 +1 @@\n+Subproject commit 3333333ccc\n")
        XCTAssertEqual(DiffFilePlaceholder.banner(for: added), "Submodule changed (3333333)")
    }

    func testApplyingPlaceholdersRemovesTheHunksOfThoseFilesOnly() {
        let both = ParsedDiff("""
        diff --git a/big.bin b/big.bin
        --- a/big.bin
        +++ b/big.bin
        @@ -1 +1 @@
        -version https://git-lfs.github.com/spec/v1
        +version https://git-lfs.github.com/spec/v1
        diff --git a/a.txt b/a.txt
        --- a/a.txt
        +++ b/a.txt
        @@ -1 +1 @@
        -a
        +b

        """)
        let (result, banners) = DiffFilePlaceholder.apply(to: both)
        XCTAssertTrue(result.files[0].hunks.isEmpty)
        XCTAssertEqual(result.files[1].hunks.count, 1)
        XCTAssertEqual(banners, [result.files[0].key: "Git LFS pointer"])
    }

    func testTheSizeInTheTooLargeBannerIsInDecimalMegabytes() {
        XCTAssertEqual(DiffFilePlaceholder.sizeText(bytes: 2_000_000), "2 MB")
        XCTAssertEqual(DiffFilePlaceholder.sizeText(bytes: 1_500_000), "1.5 MB")
        XCTAssertEqual(DiffFilePlaceholder.tooLarge(DiffFilePlaceholder.sizeText(bytes: 2_000_000)), "Too large to show (2 MB)")
    }
}
