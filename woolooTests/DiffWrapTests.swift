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

    func testThePlaceholderHeaderNamesTheCommitOfACommitsDiff() {
        XCTAssertEqual(DiffFilePlaceholder.headerPath("src/a.txt", commit: "1234567890abcdef"), "src/a.txt · Commit 1234567")
        XCTAssertEqual(DiffFilePlaceholder.headerPath("src/a.txt", commit: nil), "src/a.txt")
        XCTAssertEqual(DiffFilePlaceholder.headerPath("src/a.txt", commit: ""), "src/a.txt")
    }

    func testTheSizeInTheTooLargeBannerIsInDecimalMegabytes() {
        XCTAssertEqual(DiffFilePlaceholder.sizeText(bytes: 2_000_000), "2 MB")
        XCTAssertEqual(DiffFilePlaceholder.sizeText(bytes: 1_500_000), "1.5 MB")
        XCTAssertEqual(DiffFilePlaceholder.tooLarge(DiffFilePlaceholder.sizeText(bytes: 2_000_000)), "Too large to show (2 MB)")
    }
}

#if os(macOS)
import AppKit

/// The host of the diff table: the mode a narrow table shows, and that nothing it does feeds back into its width.
@MainActor
final class DiffReadingHostTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        MainActor.assumeIsolated {
            windows.forEach { $0.close() }
            windows = []
        }
        super.tearDown()
    }

    private func patch(_ lines: [String]) -> ParsedDiff {
        ParsedDiff("diff --git a/a.txt b/a.txt\nnew file mode 100644\n--- /dev/null\n+++ b/a.txt\n@@ -0,0 +1,\(lines.count) @@\n"
                   + lines.map { "+\($0)" }.joined(separator: "\n") + "\n")
    }

    private func long(_ count: Int) -> [String] {
        (0..<count).map { String(repeating: "word\($0 % 7) ", count: 18 + ($0 * 5) % 30) }
    }

    private struct Hosted {
        var host: DiffTableHost
        var coordinator: DiffTableHost.Coordinator
        var table: DiffTableView
        var window: NSWindow
    }

    private func makeHosted(_ diff: ParsedDiff, mode: DiffDisplayMode, wraps: Bool, width: CGFloat, height: CGFloat = 400,
                        inputs: DiffRowInputs = DiffRowInputs(), legacy: Bool = false) async throws -> Hosted {
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let host = DiffTableHost(identity: 1, diff: diff, mode: mode, wraps: wraps, inputs: inputs, controller: DiffTableController())
        let coordinator = host.makeCoordinator()
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        if legacy { table.scrollerStyle = .legacy }
        let window = NSWindow(contentRect: table.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = table
        windows.append(window)
        host.wire(table, to: coordinator)
        host.update(table, coordinator: coordinator, theme: theme, typography: WoolooTypography())
        table.layoutSubtreeIfNeeded()
        await finishPass(table)
        return Hosted(host: host, coordinator: coordinator, table: table, window: window)
    }

    /// A pass ends on the main queue, which an async test holds: `waitForPass`, which runs the run loop, would use up its whole
    /// time. This lets go of the queue, and not at all when no pass is pending (an unwrapped table has none).
    private func finishPass(_ table: DiffTableView) async {
        await waitUntil("the pass over the row heights") { !table.passPending }
    }

    /// Lets the width the table reported (a hop to the main queue after its layout) arrive and be acted on.
    private func settle() async {
        for _ in 0..<4 { try? await Task.sleep(for: .milliseconds(25)) }
    }

    private func layout(_ hosted: Hosted, times: Int = 3) async {
        for _ in 0..<times {
            hosted.table.needsLayout = true
            hosted.table.layoutSubtreeIfNeeded()
            await finishPass(hosted.table)
            await settle()
        }
    }

    private func resize(_ hosted: Hosted, to width: CGFloat) async {
        hosted.table.setFrameSize(NSSize(width: width, height: hosted.table.frame.height))
        await layout(hosted)
    }

    private func isFile(_ item: DiffRowItem) -> Bool {
        if case .file = item.row { return true }
        return false
    }

    func testCrossingNineHundredRebuildsOnceAndKeepsTheSelectionAndThePositionAndTheStoredPreference() async throws {
        let defaults = UserDefaults.standard
        let stored = defaults.string(forKey: DiffDisplayMode.storageKey)
        let hosted = try await makeHosted(patch(long(80)), mode: .split, wraps: true, width: 1000)
        await layout(hosted)
        XCTAssertEqual(hosted.coordinator.effectiveMode, .split)
        XCTAssertEqual(hosted.table.content?.mode, .split)
        let first = hosted.coordinator.refreshes
        // Select a line and scroll into the middle.
        let selectedRow = 3
        let rect = hosted.table.table.rect(ofRow: selectedRow)
        hosted.table.mouseDown(at: CGPoint(x: rect.maxX - 40, y: rect.midY), extending: false)
        let selected = hosted.table.selection.selectedLines(in: DiffLineIndex(hosted.table.content!.diff))
        XCTAssertFalse(selected.isEmpty)
        hosted.table.scroll(to: try XCTUnwrap(hosted.table.content?.items[40].id), align: .top)
        let scrolled = hosted.table.contentView.bounds.origin.y
        XCTAssertGreaterThan(scrolled, 0)

        await resize(hosted, to: 800)
        XCTAssertEqual(hosted.coordinator.effectiveMode, .unified)
        XCTAssertEqual(hosted.table.content?.mode, .unified)
        XCTAssertEqual(hosted.coordinator.refreshes, first + 1, "crossing 900 rebuilds the rows once")
        XCTAssertEqual(hosted.table.selection.selectedLines(in: DiffLineIndex(hosted.table.content!.diff)), selected, "the selection follows its lines")
        XCTAssertGreaterThan(hosted.table.contentView.bounds.origin.y, 0, "the position is kept, not reset to the top")

        await resize(hosted, to: 1000)
        XCTAssertEqual(hosted.coordinator.effectiveMode, .split)
        XCTAssertEqual(hosted.coordinator.refreshes, first + 2)
        XCTAssertEqual(defaults.string(forKey: DiffDisplayMode.storageKey), stored, "the stored preference is never written")
    }

    func testAWidthNotKnownYetShowsThePreferenceAndUnifiedNeverChanges() async throws {
        let split = try await makeHosted(patch(long(10)), mode: .split, wraps: false, width: 500)
        XCTAssertEqual(split.coordinator.tableWidth, 0, "nothing reported yet")
        XCTAssertEqual(split.coordinator.effectiveMode, .split)
        XCTAssertEqual(split.table.content?.mode, .split, "the first rows are built in the preference")
        let unified = try await makeHosted(patch(long(10)), mode: .unified, wraps: true, width: 500)
        await layout(unified)
        XCTAssertEqual(unified.coordinator.effectiveMode, .unified)
        XCTAssertEqual(unified.coordinator.refreshes, 1)
    }

    /// The reviewer's case: legacy scrollers, an autohiding table at 905 points whose Split overflows vertically and
    /// whose Unified fits. A mode that depended on the clip view's width would flip back and forth here.
    func testAScrollerAppearingOrGoingNeverChangesTheModeAndNothingRebuildsInALoop() async throws {
        let diff = patch(long(12))
        // A height between the two modes' content heights at 905 points.
        var heights: [Double] = []
        for mode in [DiffDisplayMode.split, .unified] {
            heights.append(try await makeHosted(diff, mode: mode, wraps: true, width: 905, legacy: true).table.heightList.reduce(0, +))
        }
        guard heights[1] < heights[0] else { return XCTFail("fixture: unified \(heights[1]) must be shorter than split \(heights[0])") }
        let height = CGFloat((heights[0] + heights[1]) / 2)
        let hosted = try await makeHosted(diff, mode: .split, wraps: true, width: 905, height: height, legacy: true)
        await layout(hosted, times: 3)
        XCTAssertEqual(hosted.coordinator.effectiveMode, .split, "905 points is Split whether or not a scroller shows")
        XCTAssertEqual(hosted.coordinator.refreshes, 1, "no refresh after the first, however many layouts")
        XCTAssertFalse(hosted.table.verticalScroller?.isHidden ?? true, "the Split content overflows, so the scroller shows")
        XCTAssertLessThan(hosted.table.contentView.bounds.width, 900, "the clip view is below the threshold: the decision does not read it")
        // 899 and 901 points are on either side whatever the scroller does.
        await resize(hosted, to: 899)
        XCTAssertEqual(hosted.coordinator.effectiveMode, .unified)
        let atNarrow = hosted.coordinator.refreshes
        await layout(hosted, times: 3)
        XCTAssertEqual(hosted.coordinator.refreshes, atNarrow, "settled")
        await resize(hosted, to: 901)
        XCTAssertEqual(hosted.coordinator.effectiveMode, .split)
        XCTAssertEqual(hosted.coordinator.refreshes, atNarrow + 1)
    }

    func testAHostThatLeavesTheFileHeadersOutHasNoFileRowAndOthersKeepThem() async throws {
        let without = try await makeHosted(patch(["a", "b"]), mode: .unified, wraps: true, width: 800, inputs: DiffRowInputs(showsFileHeaders: false))
        XCTAssertTrue(without.table.content?.items.filter(isFile).isEmpty ?? false)
        let with = try await makeHosted(patch(["a", "b"]), mode: .unified, wraps: true, width: 800)
        XCTAssertEqual(with.table.content?.items.filter(isFile).count, 1)
        XCTAssertFalse(WorkspaceDiskComparisonView.showsFileHeaders, "Compare with Disk's host leaves the header out")
    }

    func testAnUnwrappedSplitScrollsSidewaysWithTheSeparatorInTheMiddleOfTheViewport() async throws {
        var lines = long(6)
        lines.append(String(repeating: "x", count: 400))
        let hosted = try await makeHosted(patch(lines), mode: .split, wraps: false, width: 1000)
        await layout(hosted)
        let range = hosted.table.splitRange
        XCTAssertGreaterThan(range, 0)
        XCTAssertEqual(Double(hosted.table.table.tableColumns[0].width), Double(hosted.table.contentView.bounds.width) + range, accuracy: 1)
        XCTAssertFalse(hosted.table.contentView.copiesOnScroll, "gutters would smear if the clip view blitted")
        // Scrolled to the end: the layout of a row puts the separator in the middle of the visible width.
        hosted.table.contentView.scroll(to: NSPoint(x: range, y: 0))
        hosted.table.reflectScrolledClipView(hosted.table.contentView)
        let row = hosted.table.table.view(atColumn: 0, row: 3, makeIfNecessary: true) as? DiffLineView
        let layout = try XCTUnwrap(row).splitLayout
        XCTAssertEqual(layout.separator.minX - layout.offset, layout.half, accuracy: 0.5)
        XCTAssertEqual(layout.offset, hosted.table.contentView.bounds.minX, accuracy: 0.5)
    }
}

/// The over-limit outcome is typed, and the review and a file tab read it, not a message.
final class OutputTooLargeTests: XCTestCase {
    func testTheDescriptionIsTheMessageEveryoneSees() {
        XCTAssertEqual(WorkspaceFileError.outputTooLarge.localizedDescription, "Output is too large")
        XCTAssertNotEqual(WorkspaceFileError.outputTooLarge, WorkspaceFileError.message("Output is too large"))
    }

    func testAGitReadOverASmallLimitThrowsTheCaseAndAMessageThatSaysTooLargeIsNot() throws {
        let sandbox = try WorkspaceGitSandbox()
        defer { sandbox.tearDown() }
        let repo = try sandbox.repository("repo", files: ["a.txt": "one\n"])
        XCTAssertThrowsError(try WorkspaceFiles.git(repo, ["log", "--stat"], limit: 5)) {
            XCTAssertEqual($0 as? WorkspaceFileError, .outputTooLarge)
        }
        let batch = try WorkspaceFiles.gitBatch(repo, [WorkspaceFiles.GitSection(["log", "--stat"], limit: 5)])
        guard case .failure(let failure) = batch[0] else { return XCTFail("a section over its limit fails") }
        XCTAssertEqual(failure as? WorkspaceFileError, .outputTooLarge)
        XCTAssertNotEqual(WorkspaceFileError.message("File is too large"), .outputTooLarge)
    }

    func testCrewsAvailabilityReadTreatsTheCaseAsUnavailable() {
        // `yes` never stops: the read over its limit is the typed outcome, which that check calls unavailable.
        XCTAssertEqual(CrewClaudeAvailability.run("/usr/bin/yes", [], environment: [:], timeout: 5, limit: 64), .unavailable)
    }

    func testThePlaceholderStringsAreTheReviewsOwn() {
        XCTAssertEqual(ReviewFileKind.binary.banner(), DiffFilePlaceholder.binary)
        XCTAssertEqual(ReviewFileKind.lfsPointer.banner(), DiffFilePlaceholder.lfsPointer)
        XCTAssertEqual(ReviewFileKind.submodule.banner(detail: "a → b"), DiffFilePlaceholder.submodule("a → b"))
        XCTAssertEqual(ReviewFileKind.tooLarge.banner(detail: "2 MB"), DiffFilePlaceholder.tooLarge("2 MB"))
    }
}

/// Word emphasis against the text and syntax colours, in every included theme (issue #395, design 4).
final class DiffEmphasisTests: XCTestCase {
    private func f(_ value: Double, _ digits: Int = 2) -> String { String(format: "%.\(digits)f", value) }

    func testPlainTextKeepsItsContrastOnTheEmphasisInEveryTheme() {
        for theme in WoolooTheme.all {
            for kind in [DiffEmphasis.Kind.added, .removed] {
                let emphasis = theme.diffEmphasis(kind)
                guard let text = emphasis.text else { return XCTFail("\(theme.id) \(kind): no text colour checked") }
                XCTAssertGreaterThanOrEqual(text.onFill, DiffEmphasis.required(onLine: text.onLine, isText: true) - DiffEmphasis.tolerance,
                                            "\(theme.id) \(kind): the text colour has \(f(text.onLine)):1 on the line and \(f(text.onFill)):1 on the emphasis at alpha \(emphasis.alpha), below max(0.8 of its line contrast, its WCAG threshold) = \(f(text.required))")
            }
        }
    }

    func testEverySyntaxColourKeepsEightyPercentOfItsContrastAndTheEmphasisIsVisible() {
        var report: [String] = []
        var crossings: [String] = []
        for theme in WoolooTheme.all {
            for kind in [DiffEmphasis.Kind.added, .removed] {
                let emphasis = theme.diffEmphasis(kind)
                let worst = emphasis.worstSyntax
                report.append("\(theme.id) \(kind): alpha \(f(emphasis.alpha)) ratio \(f(emphasis.visibility)) deltaE \(f(emphasis.deltaE, 3)) "
                              + "worst syntax \(worst?.name ?? "-") \(f(worst?.onLine ?? 0)) -> \(f(worst?.onFill ?? 0)) "
                              + "(\(f((worst?.onFill ?? 0) / max(worst?.onLine ?? 1, 0.001)))) text \(f(emphasis.text?.onLine ?? 0)) -> \(f(emphasis.text?.onFill ?? 0))")
                for foreground in emphasis.syntax where foreground.crossesThreshold {
                    crossings.append("\(theme.id) \(kind): \(foreground.name) \(f(foreground.onLine)):1 on the line, \(f(foreground.onFill)):1 on the emphasis at alpha \(f(emphasis.alpha))")
                }
                for foreground in emphasis.failing {
                    XCTFail("\(theme.id) \(kind): \(foreground.name) has \(f(foreground.onLine)):1 on the line and \(f(foreground.onFill)):1 on the emphasis at alpha \(emphasis.alpha), below the required \(f(foreground.required))")
                }
                XCTAssertTrue(emphasis.isVisible, "\(theme.id) \(kind): at alpha \(emphasis.alpha) the emphasis is \(f(emphasis.visibility)):1 and deltaE \(f(emphasis.deltaE, 3)) from its line, below \(DiffEmphasis.minimumRatio):1 and \(DiffEmphasis.minimumDeltaE)")
                XCTAssertGreaterThanOrEqual(emphasis.alpha, 0.06, "\(theme.id) \(kind)")
            }
        }
        print("diff emphasis per theme and kind:\n" + report.joined(separator: "\n"))
        print("syntax colours that cross a WCAG threshold on the emphasis (reported, not failed):\n" + crossings.joined(separator: "\n"))
    }

    func testTheThresholdsByHand() {
        // Plain text at 4.6:1 on the line must stay at 4.5 or more; 0.8 of 4.6 is only 3.68.
        XCTAssertEqual(DiffEmphasis.required(onLine: 4.6, isText: true), 4.5)
        // At 3.2 it must stay at 3.0 (0.8 of it is 2.56); under 3.0 only the 0.8 bound applies.
        XCTAssertEqual(DiffEmphasis.required(onLine: 3.2, isText: true), 3.0)
        XCTAssertEqual(DiffEmphasis.required(onLine: 2.5, isText: true), 2.0, accuracy: 1e-12)
        // A high contrast keeps 0.8 of itself, which is above both thresholds.
        XCTAssertEqual(DiffEmphasis.required(onLine: 15, isText: true), 12, accuracy: 1e-12)
        // A syntax colour has no threshold: 4.6 may fall to 3.68.
        XCTAssertEqual(DiffEmphasis.required(onLine: 4.6, isText: false), 3.68, accuracy: 1e-12)
        XCTAssertEqual(DiffEmphasis.required(onLine: 3.2, isText: false), 2.56, accuracy: 1e-12)
        XCTAssertTrue(DiffEmphasis.Foreground(name: "text", isText: true, onLine: 4.6, onFill: 4.5).reads)
        XCTAssertFalse(DiffEmphasis.Foreground(name: "text", isText: true, onLine: 4.6, onFill: 4.4).reads)
        XCTAssertTrue(DiffEmphasis.Foreground(name: "types", isText: false, onLine: 4.6, onFill: 3.7).reads)
        XCTAssertFalse(DiffEmphasis.Foreground(name: "types", isText: false, onLine: 4.6, onFill: 3.6).reads)
        XCTAssertTrue(DiffEmphasis.Foreground(name: "types", isText: false, onLine: 4.6, onFill: 3.7).crossesThreshold)
        XCTAssertFalse(DiffEmphasis.Foreground(name: "types", isText: false, onLine: 2.9, onFill: 2.4).crossesThreshold, "it had no threshold to lose")
    }

    func testTheAlphasAreSearchedFromTheStrongestToTheWeakestEveryStep() {
        XCTAssertEqual(DiffEmphasis.alphas.count, 30)
        XCTAssertEqual(DiffEmphasis.alphas.first, 0.35)
        XCTAssertEqual(DiffEmphasis.alphas.last, 0.06)
        XCTAssertEqual(DiffEmphasis.alphas, DiffEmphasis.alphas.sorted(by: >))
    }

    func testOKLabDistance() {
        let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), black = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        XCTAssertEqual(DiffEmphasis.deltaE(white, white), 0, accuracy: 1e-9)
        XCTAssertEqual(DiffEmphasis.deltaE(white, black), 1, accuracy: 0.001)
    }

    func testVisibilityNeedsTheRatioOrTheDistance() {
        let hidden = DiffEmphasis(alpha: 0.06, visibility: 1.05, deltaE: 0.015, foregrounds: [])
        XCTAssertFalse(hidden.isVisible)
        XCTAssertTrue(DiffEmphasis(alpha: 0.06, visibility: 1.05, deltaE: 0.02, foregrounds: []).isVisible, "hue alone can make it visible")
        XCTAssertTrue(DiffEmphasis(alpha: 0.06, visibility: 1.1, deltaE: 0.0, foregrounds: []).isVisible)
    }
}
#endif
