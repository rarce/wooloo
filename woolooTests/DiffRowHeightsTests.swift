import XCTest
@testable import wooloo

/// The cell rule and the arithmetic row heights (#388). Foundation-only, so these also run on Linux.
final class DiffRowHeightsTests: XCTestCase {
    private func cells(_ text: String, marker: Bool = false) -> [DiffCell] { DiffCellRule.cells(of: text, marker: marker) }
    private func count(_ text: String) -> Int { DiffCellRule.cellCount(of: text) }

    // MARK: The cell rule

    func testPrintableASCIIIsOneCellEach() {
        XCTAssertEqual(count("let x = 1"), 9)
        XCTAssertEqual(count(""), 0)
        XCTAssertTrue(DiffCellRule.isPrintableASCII("a ~"))
        XCTAssertFalse(DiffCellRule.isPrintableASCII("a\tb"))
        XCTAssertFalse(DiffCellRule.isPrintableASCII("é"))
    }

    func testATabIsFourFixedCellsEvenAtColumnOne() {
        let line = cells("a\tb")
        XCTAssertEqual(line.map(\.cells), [1, 4, 1])
        XCTAssertEqual(line.map(\.display), ["a", "    ", "b"])
        // b starts at column 5, not at a tab stop (column 4).
        XCTAssertEqual(line.dropLast().reduce(0) { $0 + $1.cells }, 5)
    }

    func testWideClustersTakeTwoAndCombiningMarksNone() {
        XCTAssertEqual(count("日本"), 4)
        XCTAssertEqual(count("e\u{0301}"), 1)
        XCTAssertEqual(count("🙂"), 2)
    }

    func testControlCharactersDrawAsOneCellSymbols() {
        XCTAssertEqual(cells("\u{0}").first?.display, "\u{2400}")
        XCTAssertEqual(cells("\u{1B}").first?.display, "\u{241B}")
        XCTAssertEqual(cells("\u{7F}").first?.display, "\u{2421}")
        XCTAssertEqual(cells("\u{85}").first?.display, "\u{2370}")
        for text in ["\u{0}", "\u{1B}", "\u{7F}", "\u{85}"] {
            XCTAssertEqual(cells(text).map(\.cells), [1], text.debugDescription)
            XCTAssertEqual(cells(text).first?.kind, .symbol)
        }
    }

    func testBidiControlsAreEscapedWithTheirLengthAndTheTextKeepsLogicalOrder() {
        let line = cells("a\u{202E}b")
        XCTAssertEqual(line.map(\.display), ["a", "\\u{202E}", "b"])
        XCTAssertEqual(line.map(\.cells), [1, 8, 1], "U+202E escapes to eight characters")
        XCTAssertEqual(line[1].kind, .escape)
        XCTAssertEqual(line.map(\.source), [0..<1, 1..<2, 2..<3], "Source ranges are the original UTF-16 offsets")
        XCTAssertEqual(cells("\u{2066}").first?.display, "\\u{2066}")
        XCTAssertEqual(cells("\u{200E}").first?.display, "\\u{200E}")
    }

    func testEscapeWidthIsTheEscapeTextsLength() {
        XCTAssertEqual(cells("\u{AD}").map(\.display), ["\\u{AD}"])
        XCTAssertEqual(cells("\u{AD}").map(\.cells), [6], "A soft hyphen escapes to six characters")
        XCTAssertEqual(cells("\u{200B}").map(\.cells), [8])
        XCTAssertEqual(cells("\u{E0041}").map(\.cells), ["\\u{E0041}".count])
    }

    func testEveryFormatCharacterOutsideAnEmojiClusterIsEscaped() {
        for value: UInt32 in [0x200B, 0x2060, 0x2062, 0x206A, 0x180E, 0xFEFF, 0xFFF9, 0x061C, 0x00AD] {
            let scalar = Unicode.Scalar(value)!
            XCTAssertEqual(cells("x\(scalar)y").map(\.kind), [.text, .escape, .text], String(value, radix: 16))
        }
        XCTAssertEqual(cells("\u{2028}").first?.kind, .escape)
        XCTAssertEqual(cells("\u{2029}").first?.display, "\\u{2029}")
    }

    func testABOMAtTheStartOfTheFirstLineIsEscapedToo() {
        let line = cells("\u{FEFF}import Foundation")
        XCTAssertEqual(line.first?.display, "\\u{FEFF}")
        XCTAssertEqual(line.first?.source, 0..<1)
        XCTAssertEqual(line.count, 1 + "import Foundation".count)
    }

    func testUnicodeTagCharactersThatSmuggleTextAreEscapedOneByOne() {
        // "hi" followed by the tag characters spelling "AI" (U+E0041, U+E0049), invisible in most editors.
        let hidden = "hi\u{E0041}\u{E0049}"
        let line = cells(hidden)
        XCTAssertEqual(line.map(\.display), ["h", "i", "\\u{E0041}", "\\u{E0049}"])
        XCTAssertTrue(line.dropFirst(2).allSatisfy { $0.kind == .escape })
        XCTAssertEqual(line.last?.source, 4..<6, "A tag character is two UTF-16 units")
        XCTAssertEqual(cells("\u{E0001}").first?.kind, .escape, "The language tag too")
    }

    func testAFlagSequenceKeepsItsTagsButAStrayBlackFlagTagDoes() {
        let england = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}"
        XCTAssertEqual(cells(england).count, 1, "One cluster, not marked")
        XCTAssertEqual(cells(england).first?.kind, .text)
        XCTAssertTrue(cells("a\u{E0067}").contains { $0.kind == .escape })
    }

    func testEmojiJoinersAndVariationSelectorsStayInsideTheirClusters() {
        let family = "👨\u{200D}👩\u{200D}👧"
        XCTAssertEqual(cells(family).count, 1)
        XCTAssertEqual(cells(family).first?.kind, .text)
        XCTAssertEqual(cells("❤\u{FE0F}").map(\.kind), [.text])
        XCTAssertEqual(cells("1\u{FE0F}\u{20E3}").map(\.kind), [.text], "A keycap")
        XCTAssertEqual(cells("a\u{200D}").map(\.kind), [.text, .escape], "A joiner after a letter is marked")
        XCTAssertEqual(cells("a\u{FE0F}").map(\.kind), [.text, .escape], "So is a variation selector after a letter")
    }

    func testIdeographicVariationSelectorsAreKept() {
        XCTAssertEqual(cells("\u{8FBB}\u{E0100}").map(\.kind), [.text])
        XCTAssertEqual(cells("x\u{E0100}").last?.kind, .escape)
    }

    func testTheNoNewlineMarkerAddsItsCells() {
        let line = cells("abc", marker: true)
        XCTAssertEqual(line.filter { $0.kind == .marker }.count, DiffCellRule.markerCells)
        XCTAssertEqual(DiffCellRule.cellCount(of: "abc", marker: true), 3 + DiffCellRule.markerCells)
    }

    // MARK: Rows of a line

    func testRowsOfAnASCIILineAreTheCeilingOfCellsOverColumns() {
        XCTAssertEqual(DiffCellRule.rowCount(of: "", columns: 10), 1)
        XCTAssertEqual(DiffCellRule.rowCount(of: String(repeating: "a", count: 10), columns: 10), 1)
        XCTAssertEqual(DiffCellRule.rowCount(of: String(repeating: "a", count: 11), columns: 10), 2)
        XCTAssertEqual(DiffCellRule.rowCount(of: String(repeating: "a", count: 25), columns: 10), 3)
        XCTAssertEqual(DiffCellRule.rowCount(of: "abc", columns: 1), 3)
        XCTAssertEqual(DiffCellRule.rowCount(of: "abc", columns: 0), 3, "Columns are at least one")
    }

    func testAWideClusterNeverStraddlesTheEdge() {
        // Four columns: "abc" fills three, the two-cell 日 does not fit in the one left and starts row two.
        XCTAssertEqual(DiffCellRule.rowCount(of: "abc日", columns: 4), 2)
        XCTAssertEqual(DiffCellRule.rowCount(of: "ab日", columns: 4), 1)
        XCTAssertEqual(DiffCellRule.rowCount(of: "日日日", columns: 4), 2)
        // A cluster wider than the row takes a row of its own.
        XCTAssertEqual(DiffCellRule.rowCount(of: "a日b", columns: 1), 3)
    }

    func testTheFastPathAndTheClusterWalkAgree() {
        for text in ["", "a", "hello world", String(repeating: "xy", count: 77)] {
            for columns in [1, 2, 7, 40, 200] {
                XCTAssertEqual(DiffCellRule.rowCount(of: text, columns: columns),
                               DiffCellRule.rowCount(cells: cells(text), columns: columns), "\(text.count) in \(columns)")
            }
        }
    }

    func testATabAtColumnOneChangesWhereTheRowBreaks() {
        // a, tab(4), b = 6 cells: in 5 columns the b goes to the second row.
        XCTAssertEqual(DiffCellRule.rowCount(of: "a\tb", columns: 5), 2)
        XCTAssertEqual(DiffCellRule.rowCount(of: "a\tb", columns: 6), 1)
    }

    func testRowStartsMatchTheCount() {
        let line = cells("abc日def")
        let starts = DiffCellRule.rowStarts(cells: line, columns: 4)
        XCTAssertEqual(starts.count, DiffCellRule.rowCount(cells: line, columns: 4))
        XCTAssertEqual(starts.first, 0)
        XCTAssertEqual(starts, starts.sorted())
    }

    // MARK: Heights

    private let metrics = DiffRowMetrics(cellWidth: 7, cellHeight: 15, wraps: true, fileHeaderHeight: 30,
                                         hunkHeaderHeight: 20, gapHeight: 22)

    private func rows(_ lines: [String], mode: DiffDisplayMode = .unified) -> [DiffRowItem] {
        let body = lines.map { "+\($0)" }.joined(separator: "\n")
        let patch = "diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -0,0 +1,\(lines.count) @@\n\(body)\n"
        return DiffRows.build(ParsedDiff(patch), mode: mode)
    }

    /// The gutter digits the model gives these rows (it has a minimum), so widths below fit whatever it is.
    private func digits(_ items: [DiffRowItem]) -> Int {
        for item in items {
            switch item.row {
            case .line(_, let digits), .pair(_, _, let digits): return digits
            default: continue
            }
        }
        return 1
    }

    func testMetricsColumnsAreWhatFitsAfterTheGutter() {
        // 1 digit: number 7 + 16 = 23; unified text starts at 2 × 23 + (7 + 8) = 61; trailing 10.
        XCTAssertEqual(metrics.unifiedTextX(digits: 1), 61)
        XCTAssertEqual(metrics.unifiedColumns(width: 61 + 10 + 7 * 10, digits: 1), 10)
        XCTAssertEqual(metrics.unifiedColumns(width: 61 + 10 + 7 * 10 - 0.5, digits: 1), 9)
        XCTAssertEqual(metrics.unifiedColumns(width: 5, digits: 1), 1, "Never fewer than one column")
        XCTAssertEqual(metrics.lineHeight(rows: 3), 3 * 15 + 2)
    }

    func testHeightsOfEveryRowKindAndPrefixSums() {
        let items = rows(["short", String(repeating: "x", count: 25), ""])
        var heights = DiffRowHeights(rows: items, mode: .unified)
        let width = metrics.unifiedTextX(digits: digits(items)) + 10 + 7 * 10  // ten columns
        let list = try! XCTUnwrap(heights.heights(metrics: metrics, width: width))
        XCTAssertEqual(list, [30, 20, 17, 3 * 15 + 2.0, 17])
        let offsets = DiffRowHeights.offsets(list)
        XCTAssertEqual(offsets, [0, 30, 50, 67, 114, 131])
        XCTAssertEqual(DiffRowHeights.row(atY: 0, in: offsets), 0)
        XCTAssertEqual(DiffRowHeights.row(atY: 49.9, in: offsets), 1)
        XCTAssertEqual(DiffRowHeights.row(atY: 50, in: offsets), 2)
        XCTAssertEqual(DiffRowHeights.row(atY: 113, in: offsets), 3)
        XCTAssertEqual(DiffRowHeights.row(atY: 9999, in: offsets), 4, "Clamped to the last row")
    }

    func testUnwrappedRowsAreOneLineHigh() {
        var flat = metrics
        flat.wraps = false
        var heights = DiffRowHeights(rows: rows([String(repeating: "x", count: 500)]), mode: .unified)
        XCTAssertEqual(heights.heights(metrics: flat, width: 100)?[2], 17)
    }

    func testASplitRowIsAsHighAsItsTallerSide() {
        let patch = "diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -1,2 +1,2 @@\n-" + String(repeating: "o", count: 30) + "\n+n\n"
        let items = DiffRows.build(ParsedDiff(patch), mode: .split)
        var heights = DiffRowHeights(rows: items, mode: .split)
        // Each side gets (width - 1) / 2, less its gutter and the trailing padding: ten columns here.
        let width = 2 * (metrics.sideTextX(digits: digits(items)) + 10 + 7 * 10) + 1
        let list = try! XCTUnwrap(heights.heights(metrics: metrics, width: width))
        XCTAssertEqual(list.last, metrics.lineHeight(rows: 3), "30 cells in 10 columns beats the one-row side")
    }

    func testAWidthThatKeepsTheColumnsRecomputesNothingAndAChangeDoes() {
        let items = rows([String(repeating: "x", count: 25)])
        var heights = DiffRowHeights(rows: items, mode: .unified)
        let ten = metrics.unifiedTextX(digits: digits(items)) + 10 + 7 * 10
        let first = heights.heights(metrics: metrics, width: ten)
        XCTAssertEqual(heights.heights(metrics: metrics, width: ten + 3), first, "Same columns, same heights")
        XCTAssertNotEqual(heights.heights(metrics: metrics, width: ten - 7 * 5)?[2], first?[2])
    }

    func testACancelledPassReturnsNil() {
        var heights = DiffRowHeights(rows: rows(Array(repeating: "x", count: 1200)), mode: .unified)
        XCTAssertNil(heights.heights(metrics: metrics, width: 300, isCancelled: { true }))
        XCTAssertNotNil(heights.heights(metrics: metrics, width: 300))
    }

    func testPartialPassesGiveTheSameHeightsAsAFullOne() {
        let lines = (0..<40).map { String(repeating: "w", count: $0 * 3) }
        var whole = DiffRowHeights(rows: rows(lines), mode: .unified)
        var partial = DiffRowHeights(rows: rows(lines), mode: .unified)
        let all = whole.heights(metrics: metrics, width: 200)!
        XCTAssertEqual(partial.heights(of: 10..<20, metrics: metrics, width: 200), Array(all[10..<20]))
        XCTAssertEqual(partial.heights(metrics: metrics, width: 200), all)
    }

    /// #397: the row count of a line that is not all printable ASCII is counted without building its cells; it
    /// must match the count over `cells(of:)` for every kind of character.
    func testRowCountWithoutCellsMatchesTheCellRule() {
        var seed: UInt64 = 11
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        let pieces = ["a", "Z", " ", "\t", "日本", "e\u{301}", "👩‍👩‍👧", "🇨🇱", "\u{7}", "\u{7F}", "\u{85}", "\u{2028}",
                      "\u{FE0F}", "☃\u{FE0F}", "\u{E0041}", "\r\n", "\r", "\u{200B}", "x\u{20E3}", "\u{AD}"]
        for _ in 0..<3_000 {
            let text = (0..<(1 + next(30))).map { _ in pieces[next(pieces.count)] }.joined()
            let marker = next(4) == 0
            let columns = 1 + next(12)
            XCTAssertEqual(DiffCellRule.rowCount(of: text, marker: marker, columns: columns),
                           DiffCellRule.rowCount(cells: DiffCellRule.cells(of: text, marker: marker), columns: columns),
                           "\(text.debugDescription) in \(columns) columns")
        }
    }
}
