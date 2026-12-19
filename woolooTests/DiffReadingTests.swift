import XCTest
@testable import wooloo

/// The reading model (#391): context in steps, readable hunk headers and ignoring whitespace.
final class DiffReadingTests: XCTestCase {
    // MARK: Fixtures

    /// A file of `total` lines with one changed line at each of `changes`, each hunk two lines of context either side.
    private func diff(total: Int = 100, changes: [Int], loaded: Bool = true, context: String = "") -> ParsedDiff {
        var patch = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n"
        for line in changes {
            patch += "@@ -\(line - 2),5 +\(line - 2),5 @@\(context)\n"
            patch += " line \(line - 2)\n line \(line - 1)\n-line \(line)\n+LINE \(line)\n line \(line + 1)\n line \(line + 2)\n"
        }
        var parsed = ParsedDiff(patch)
        if loaded { parsed.files[0].newLines = (1...total).map { n in changes.contains(n) ? "LINE \(n)" : "line \(n)" } }
        return parsed
    }

    private func rows(_ diff: ParsedDiff, _ expansion: DiffExpansion, mode: DiffDisplayMode = .unified) -> [DiffRow] {
        DiffRows.build(diff, mode: mode, inputs: DiffRowInputs(expansion: expansion)).map(\.row)
    }

    /// The new-side line numbers shown, in order, with `gap(n)` for a gap row of n lines.
    private func shown(_ rows: [DiffRow]) -> [String] {
        rows.compactMap { row in
            switch row {
            case .gap(_, let count): return "gap(\(count))"
            case .line(let line, _) where line.kind != .removed: return String(line.newNumber ?? 0)
            default: return nil
            }
        }
    }

    private func numbers(_ rows: [DiffRow]) -> [Int] { shown(rows).compactMap(Int.init) }

    private func shape(_ rows: [DiffRow]) -> [String] {
        rows.map {
            switch $0 {
            case .file(let file): "file \(file.path)"
            case .hunk(let title): "hunk \(title)"
            case .gap(_, let count): "gap \(count)"
            case .line(let line, _): "line \(line.kind) \(line.text)"
            case .pair(let old, let new, _): "pair \(old?.text ?? "-") | \(new?.text ?? "-")"
            }
        }
    }

    // MARK: Steps

    /// Lines 8–57 between the hunks at 5 (lines 3–7) and 60 (lines 58–62) of a 100-line file.
    func testAStepUpRevealsTwentyLinesAboveTheLaterHunk() {
        let d = diff(changes: [5, 60])
        let gap = DiffExpansion.gaps(of: d.files[0])[1]
        XCTAssertEqual(gap.size, 50)
        var expansion = DiffExpansion()
        expansion.expand(gap.key, .up, size: gap.size)
        let built = rows(d, expansion)
        XCTAssertTrue(shown(built).contains("gap(30)"))
        XCTAssertEqual(numbers(built).filter { (8...57).contains($0) }, Array(38...57))
        expansion.expand(gap.key, .up, size: gap.size)
        XCTAssertEqual(numbers(rows(d, expansion)).filter { (8...57).contains($0) }, Array(18...57))
        expansion.expand(gap.key, .up, size: gap.size)
        let all = rows(d, expansion)
        XCTAssertEqual(numbers(all).filter { (8...57).contains($0) }, Array(8...57))
        XCTAssertFalse(shown(all).contains { $0.hasPrefix("gap(") && $0 != "gap(2)" && $0 != "gap(38)" }, "no gap row is left in the middle")
        XCTAssertEqual(expansion.reveal(of: gap.key), .all)
    }

    func testAStepDownRevealsTwentyLinesBelowTheEarlierHunk() {
        let d = diff(changes: [5, 60])
        let gap = DiffExpansion.gaps(of: d.files[0])[1]
        var expansion = DiffExpansion()
        expansion.expand(gap.key, .down, size: gap.size)
        let built = rows(d, expansion)
        XCTAssertEqual(numbers(built).filter { (8...57).contains($0) }, Array(8...27))
        XCTAssertTrue(shown(built).contains("gap(30)"))
    }

    func testTheTwoEndsGrowWithoutOverlapping() {
        let d = diff(changes: [5, 80])
        let gap = DiffExpansion.gaps(of: d.files[0])[1]
        XCTAssertEqual(gap.size, 70)
        var expansion = DiffExpansion()
        expansion.expand(gap.key, .down, size: gap.size)
        expansion.expand(gap.key, .up, size: gap.size)
        XCTAssertEqual(expansion.reveal(of: gap.key), DiffGapReveal(fromTop: 20, fromBottom: 20))
        let built = rows(d, expansion)
        XCTAssertTrue(shown(built).contains("gap(30)"))
        XCTAssertEqual(numbers(built).filter { (8...77).contains($0) }, Array(8...27) + Array(58...77))
    }

    func testTheTwoEndsMeetWithoutShowingALineTwice() {
        let d = diff(changes: [5, 40])
        let gap = DiffExpansion.gaps(of: d.files[0])[1]
        XCTAssertEqual(gap.size, 30)
        var expansion = DiffExpansion()
        expansion.expand(gap.key, .down, size: gap.size)
        expansion.expand(gap.key, .up, size: gap.size)
        let built = rows(d, expansion)
        XCTAssertEqual(numbers(built).filter { (8...37).contains($0) }, Array(8...37))
        XCTAssertEqual(Set(numbers(built)).count, numbers(built).count, "no line twice")
        XCTAssertEqual(expansion.reveal(of: gap.key), .all, "a gap that is fully shown stays open")
        let before = expansion
        expansion.expand(gap.key, .up, size: gap.size)
        expansion.expand(gap.key, .down, size: gap.size)
        XCTAssertEqual(expansion, before, "one more step changes nothing")
    }

    func testAShortGapRevealsOnlyWhatIsLeft() {
        let d = diff(changes: [5, 35])
        let gap = DiffExpansion.gaps(of: d.files[0])[1]
        XCTAssertEqual(gap.size, 25)
        var expansion = DiffExpansion()
        expansion.expand(gap.key, .up, size: gap.size)
        XCTAssertEqual(expansion.hidden(in: gap), 5)
        expansion.expand(gap.key, .up, size: gap.size)
        XCTAssertEqual(expansion.hidden(in: gap), 0)
        XCTAssertEqual(numbers(rows(d, expansion)).filter { (8...32).contains($0) }, Array(8...32))
    }

    func testEachGapOffersTheDirectionsItCanGrowIn() {
        let d = diff(changes: [5, 60])
        let file = d.files[0]
        let gaps = DiffExpansion.gaps(of: file)
        XCTAssertEqual(gaps.map(\.position), [.leading, .between, .trailing])
        var expansion = DiffExpansion()
        XCTAssertEqual(expansion.directions(of: gaps[0].key, in: file), [.up])
        XCTAssertEqual(expansion.directions(of: gaps[1].key, in: file), [.up, .down])
        XCTAssertEqual(expansion.directions(of: gaps[2].key, in: file), [.down])
        for gap in gaps { expansion.revealAll(gap.key) }
        for gap in gaps { XCTAssertEqual(expansion.directions(of: gap.key, in: file), []) }
    }

    func testTheWholeFileIsEveryLineInOrder() {
        let d = diff(changes: [5, 60])
        var expansion = DiffExpansion()
        XCTAssertFalse(expansion.isFullyExpanded(d.files[0]))
        expansion.expandFile(d.files[0])
        XCTAssertTrue(expansion.isFullyExpanded(d.files[0]))
        for mode in DiffDisplayMode.allCases {
            let built = rows(d, expansion, mode: mode)
            let numbers: [Int] = built.compactMap { row in
                switch row {
                case .line(let line, _) where line.kind != .removed: return line.newNumber
                case .pair(_, let new?, _): return new.newNumber
                default: return nil
                }
            }
            XCTAssertEqual(numbers, Array(1...100), "\(mode)")
            XCTAssertFalse(built.contains { if case .gap = $0 { true } else { false } })
        }
    }

    func testFoldingBackGivesTheDefaultRows() {
        let d = diff(changes: [5, 60])
        let file = d.files[0]
        let gaps = DiffExpansion.gaps(of: file)
        for mode in DiffDisplayMode.allCases {
            let plain = shape(rows(d, DiffExpansion(), mode: mode))
            var expansion = DiffExpansion()
            expansion.expandFile(file)
            expansion.collapse(file: file.key)
            XCTAssertEqual(expansion, DiffExpansion())
            XCTAssertEqual(shape(rows(d, expansion, mode: mode)), plain)

            expansion.expand(gaps[1].key, .up, size: 50)
            expansion.collapse(gaps[1].key)
            XCTAssertEqual(shape(rows(d, expansion, mode: mode)), plain)

            expansion.expandFile(file)
            expansion.collapseAll()
            XCTAssertEqual(shape(rows(d, expansion, mode: mode)), plain)
        }
    }

    func testAFileWithoutItsLinesOrHunksOffersNothing() {
        let unloaded = diff(changes: [5, 60], loaded: false).files[0]
        XCTAssertEqual(DiffExpansion.gaps(of: unloaded), [])
        XCTAssertEqual(DiffExpansion.expansionUnavailable(for: unloaded), "The whole file is not loaded")
        var expansion = DiffExpansion()
        expansion.expandFile(unloaded)
        XCTAssertEqual(expansion, DiffExpansion())

        var renamed = ParsedDiff("diff --git a/old b/new\nsimilarity index 100%\nrename from old\nrename to new\n").files[0]
        renamed.newLines = ["a", "b"]
        XCTAssertEqual(DiffExpansion.gaps(of: renamed), [])
        XCTAssertEqual(DiffExpansion.expansionUnavailable(for: renamed), "Nothing to expand")
        XCTAssertNil(DiffExpansion.expansionUnavailable(for: diff(changes: [5, 60]).files[0]))
        // A hunk that covers the whole file leaves no gap.
        var whole = ParsedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,2 +1,2 @@\n-x\n+y\n z\n").files[0]
        whole.newLines = ["y", "z"]
        XCTAssertEqual(DiffExpansion.expansionUnavailable(for: whole), "Nothing to expand")
    }

    func testPruningKeepsWhatStillExistsAndDropsTheRest() {
        let old = diff(changes: [5, 60])
        let gaps = DiffExpansion.gaps(of: old.files[0])
        var expansion = DiffExpansion()
        for gap in gaps { expansion.expand(gap.key, gap.position == .trailing ? .down : .up, size: gap.size) }

        // The hunk at 60 is gone: its gap and the one after the last hunk (now another hunk) go.
        let onlyFirst = diff(changes: [5])
        let afterFirst = expansion.pruned(from: old, to: onlyFirst)
        XCTAssertEqual(Set(afterFirst.revealed.keys), [gaps[0].key])

        // The hunk at 5 is gone: the one after it stays, and the gap after the last hunk, whose hunk is the same.
        let onlyLast = diff(changes: [60])
        let afterLast = expansion.pruned(from: old, to: onlyLast)
        XCTAssertEqual(Set(afterLast.revealed.keys), [gaps[1].key, gaps[2].key])

        // Unchanged: everything stays; a file that is gone takes its reveals with it.
        XCTAssertEqual(expansion.pruned(from: old, to: old), expansion)
        XCTAssertEqual(expansion.pruned(from: old, to: ParsedDiff("")), DiffExpansion())
    }

    func testAGapThatShrankShowsNoLineTwice() {
        let old = diff(changes: [5, 60])
        let gap = DiffExpansion.gaps(of: old.files[0])[1]
        var expansion = DiffExpansion()
        expansion.expand(gap.key, .down, size: gap.size)
        expansion.expand(gap.key, .up, size: gap.size)
        // The same hunks, closer together: lines 8–37 are the gap now (the second hunk is at 40).
        let newer = diff(changes: [5, 60].map { $0 == 60 ? 40 : $0 })
        // Hunk ids hash their first changed line, which differs, so the reveal is dropped and the rows are the defaults.
        let pruned = expansion.pruned(from: old, to: newer)
        XCTAssertEqual(shape(rows(newer, pruned)), shape(rows(newer, DiffExpansion())))
        // With a stored reveal larger than the new gap the builder clamps it.
        var big = DiffExpansion()
        let key = DiffExpansion.gaps(of: newer.files[0])[1].key
        big.revealed[key] = DiffGapReveal(fromTop: 40, fromBottom: 40)
        let numbers = self.numbers(rows(newer, big))
        XCTAssertEqual(Set(numbers).count, numbers.count)
    }

    func testTheModelsGapsAreTheGapRowsOfTheBuilder() {
        for changes in [[5], [5, 60], [1], [99], [1, 100], [3, 4], [50]] {
            let d = diff(changes: changes)
            let built = rows(d, DiffExpansion()).compactMap { row -> Int? in
                if case .gap(_, let count) = row { return count } else { return nil }
            }
            XCTAssertEqual(DiffExpansion.gaps(of: d.files[0]).map(\.size), built, "\(changes)")
        }
    }

    // MARK: Hunk headers

    private func hunk(_ header: String, _ body: [String]) -> (DiffHunk, DiffFile) {
        let file = ParsedDiff("diff --git a/f b/f\n--- a/f\n+++ b/f\n" + header + "\n" + body.joined(separator: "\n") + "\n").files[0]
        return (file.hunks[0], file)
    }

    private func title(_ header: String, _ body: [String]) -> String {
        let (hunk, file) = hunk(header, body)
        return HunkHeaderFormatter().title(for: hunk, in: file)
    }

    func testTheTitleNamesTheLinesAndTheFunction() {
        XCTAssertEqual(title("@@ -1,7 +1,7 @@ func greet(name: String) {", [" a", " b", " c", " d", "-e", "+E", " f", " g"]),
                       "Lines 1–7 · func greet(name: String) {")
        XCTAssertEqual(title("@@ -4 +4 @@", ["-x", "+y"]), "Line 4")
        XCTAssertEqual(title("@@ -0,0 +1,3 @@", ["+a", "+b", "+c"]), "Lines 1–3")
        XCTAssertEqual(title("@@ -4,3 +3,0 @@ class A", ["-a", "-b", "-c"]), "Deleted lines 4–6 · class A")
        XCTAssertEqual(title("@@ -4 +3,0 @@", ["-a"]), "Deleted line 4")
    }

    func testTheContextIsCleanedForATitle() {
        XCTAssertEqual(HunkHeaderFormatter.cleaned("\tfunc  a\u{7}b\u{7F}c\u{85}d\u{2028}e  "), "func a b c d e")
        let sixty = String(repeating: "x", count: 60)
        XCTAssertEqual(HunkHeaderFormatter.cleaned(sixty), sixty)
        XCTAssertEqual(HunkHeaderFormatter.cleaned(sixty + "y"), sixty + "…")
    }

    func testTheCutKeepsEachCharacterWhole() {
        let tone = "👍🏽"
        XCTAssertEqual(tone.unicodeScalars.count, 2)
        let cut = String(repeating: "x", count: 59) + tone + "yyy"
        XCTAssertEqual(HunkHeaderFormatter.cleaned(cut), String(repeating: "x", count: 59) + tone + "…")
        let accent = String(repeating: "x", count: 59) + "e\u{301}" + "yyy"
        XCTAssertEqual(HunkHeaderFormatter.cleaned(accent), String(repeating: "x", count: 59) + "e\u{301}…")
    }

    func testAJoinerBetweenPictographsStaysAndOtherJoinersShowAsText() {
        let family = "👨\u{200D}👩\u{200D}👧"
        XCTAssertEqual(HunkHeaderFormatter.cleaned("f " + family), "f " + family)
        XCTAssertEqual(HunkHeaderFormatter.cleaned("👍🏽\u{200D}🧑"), "👍🏽\u{200D}🧑", "after a skin tone")
        XCTAssertEqual(HunkHeaderFormatter.cleaned("a\u{200D}b"), "a\\u{200D}b")
        XCTAssertEqual(HunkHeaderFormatter.cleaned("👨\u{200D}"), "👨\\u{200D}", "nothing after it")
        XCTAssertEqual(HunkHeaderFormatter.cleaned("\u{200D}👩"), "\\u{200D}👩", "nothing before it")
        XCTAssertEqual(HunkHeaderFormatter.cleaned("1\u{200D}2"), "1\\u{200D}2", "digits are not pictographs")
    }

    func testTheCutIsTrimmedAndNeverFallsInsideAnEscape() {
        let x59 = String(repeating: "x", count: 59)
        XCTAssertEqual(HunkHeaderFormatter.cleaned(x59 + " yyy"), x59 + "…", "no space before the ellipsis")
        let x58 = String(repeating: "x", count: 58)
        XCTAssertEqual(HunkHeaderFormatter.cleaned(x58 + "\u{202E}yy"), x58 + "\\u{202E}y…", "an escape counts as one")
        XCTAssertEqual(HunkHeaderFormatter.cleaned(x58 + "yy\u{202E}zz"), x58 + "yy…")
        XCTAssertEqual(HunkHeaderFormatter.cleaned(x59 + "\u{202E}"), x59 + "\\u{202E}", "exactly 60 units is not cut")
        XCTAssertEqual(HunkHeaderFormatter.cleaned(x59 + "\u{202E}z"), x59 + "\\u{202E}…")
        for count in 55...65 {
            let cleaned = HunkHeaderFormatter.cleaned(String(repeating: "\u{202E}", count: count))
            XCTAssertFalse(cleaned.replacingOccurrences(of: "\\u{202E}", with: "").replacingOccurrences(of: "…", with: "").contains { $0 != " " }, "only whole escapes: \(cleaned)")
        }
    }

    func testFormatCharactersShowAsText() {
        XCTAssertEqual(HunkHeaderFormatter.cleaned("a\u{202E}b"), "a\\u{202E}b")
        for scalar in [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x200B, 0x200C, 0x200D, 0xFEFF] {
            let cleaned = HunkHeaderFormatter.cleaned("a" + String(UnicodeScalar(scalar)!) + "b")
            XCTAssertEqual(cleaned, "a\\u{" + String(scalar, radix: 16, uppercase: true) + "}b")
        }
        let (hunk, file) = hunk("@@ -1 +1 @@ f\u{202E}g", ["-x", "+y"])
        XCTAssertEqual(HunkHeaderFormatter().title(for: hunk, in: file), "Line 1 · f\\u{202E}g")
    }

    func testAHunkWithNoLinesOrImpossibleNumbersKeepsGitsHeader() {
        func raw(_ hunk: DiffHunk) -> String { HunkHeaderFormatter().title(for: hunk, in: DiffFile()) }
        // No lines on either side.
        XCTAssertEqual(raw(DiffHunk(header: "@@ -0,0 +0,0 @@", oldStart: 0, oldCount: 0, newStart: 0, newCount: 0)), "@@ -0,0 +0,0 @@")
        // A side with lines that starts at 0.
        var newZero = DiffHunk(header: "@@ -1,1 +0,1 @@", oldStart: 1, oldCount: 1, newStart: 0, newCount: 1)
        newZero.lines = [DiffLine(kind: .context, text: "x", oldNumber: 1, newNumber: 0)]
        XCTAssertEqual(raw(newZero), "@@ -1,1 +0,1 @@")
        var oldZero = DiffHunk(header: "@@ -0,1 +1,1 @@", oldStart: 0, oldCount: 1, newStart: 1, newCount: 1)
        oldZero.lines = [DiffLine(kind: .context, text: "x", oldNumber: 0, newNumber: 1)]
        XCTAssertEqual(raw(oldZero), "@@ -0,1 +1,1 @@")
        // Negative numbers.
        XCTAssertEqual(raw(DiffHunk(header: "@@ -1,-1 +1,1 @@", oldStart: 1, oldCount: -1, newStart: 1, newCount: 1)), "@@ -1,-1 +1,1 @@")
        // Lines that do not add up to the counts: a truncated patch.
        let (short, file) = hunk("@@ -1,3 +1,3 @@ f", [" a", "-b"])
        XCTAssertEqual(short.oldCount, 3)
        XCTAssertEqual(HunkHeaderFormatter().title(for: short, in: file), "@@ -1,3 +1,3 @@ f")
    }

    func testTheTooltipIsGitsHeaderAndTheHunkIsUntouched() {
        let (hunk, file) = hunk("@@ -1,2 +1,2 @@ func greet", [" a", "-b", "+c"])
        let formatter = HunkHeaderFormatter()
        XCTAssertEqual(formatter.tooltip(for: hunk), "@@ -1,2 +1,2 @@ func greet")
        _ = formatter.title(for: hunk, in: file)
        XCTAssertEqual(hunk.header, "@@ -1,2 +1,2 @@ func greet")
        XCTAssertTrue(String(decoding: hunk.raw, as: UTF8.self).hasPrefix("@@ -1,2 +1,2 @@ func greet\n"))
    }

    func testRowsCarryTheTitleByDefaultAndGitsHeaderWhenAskedFor() {
        let d = diff(changes: [5], context: " func greet")
        let titled = DiffRows.build(d, mode: .unified, inputs: DiffRowInputs(headers: HunkHeaderFormatter())).map(\.row)
        XCTAssertTrue(shape(titled).contains("hunk Lines 3–7 · func greet"), "\(shape(titled))")
        XCTAssertTrue(shape(rows(d, DiffExpansion())).contains("hunk Lines 3–7 · func greet"), "the default is the formatter")
        var raw = DiffRowInputs()
        raw.headers = RawDiffHunkHeader()
        XCTAssertTrue(shape(DiffRows.build(d, mode: .unified, inputs: raw).map(\.row)).contains("hunk @@ -3,5 +3,5 @@ func greet"))
    }

    // MARK: Whitespace

    private func counts(_ values: [String: (Int, Int)]) -> [String: WorkspaceLineCounts] {
        values.mapValues { WorkspaceLineCounts(additions: $0.0, deletions: $0.1) }
    }

    func testTheHiddenChangesAreWhatTheIgnoringCountsLose() {
        let plain = counts(["a.swift": (5, 3), "b.swift": (2, 2), "c.swift": (4, 4), "d.swift": (1, 0)])
        let ignoring = counts(["a.swift": (2, 0), "b.swift": (2, 2), "d.swift": (3, 0), "only-here.swift": (9, 9)])
        let hidden = WhitespaceOnlyChanges(plain: plain, ignoring: ignoring)
        XCTAssertEqual(hidden.byPath, ["a.swift": 3, "c.swift": 4])
        XCTAssertEqual(hidden.total, 7)
        XCTAssertEqual(hidden.banner(for: "a.swift"), "3 whitespace-only changes hidden")
        XCTAssertNil(hidden.banner(for: "b.swift"), "nothing hidden")
        XCTAssertNil(hidden.banner(for: "d.swift"), "never negative")
        XCTAssertNil(hidden.banner(for: "only-here.swift"))
        XCTAssertEqual(hidden.summary, "7 whitespace-only changes hidden")
    }

    func testAFileThatChangedOnlyInWhitespaceIsNamed() {
        let hidden = WhitespaceOnlyChanges(plain: counts(["a": (3, 3), "b": (1, 1), "c": (2, 2)]),
                                           ignoring: counts(["b": (1, 1), "c": (0, 0)]))
        XCTAssertTrue(hidden.onlyWhitespace("a"), "absent from the ignoring result, as a CRLF to LF file is")
        XCTAssertFalse(hidden.onlyWhitespace("b"))
        XCTAssertTrue(hidden.onlyWhitespace("c"), "present with no changes")
        XCTAssertFalse(hidden.onlyWhitespace("nowhere"))
        XCTAssertEqual(hidden.byPath, ["a": 3, "c": 2])
    }

    func testTheNoticeSaysOneChangeInTheSingular() {
        XCTAssertEqual(WhitespaceOnlyChanges(plain: counts(["a": (2, 2)]), ignoring: counts(["a": (1, 1)])).summary,
                       "1 whitespace-only change hidden")
        XCTAssertNil(WhitespaceOnlyChanges().summary)
        XCTAssertNil(WhitespaceOnlyChanges(plain: counts(["a": (2, 2)]), ignoring: counts(["a": (2, 2)])).summary)
    }

    func testTheBannerIsOnTheFileHeaderRowInBothModes() {
        let d = diff(changes: [5])
        let hidden = WhitespaceOnlyChanges(plain: counts(["a.txt": (4, 1)]), ignoring: counts(["a.txt": (1, 1)]))
        let decorations = hidden.decorations(for: d)
        for mode in DiffDisplayMode.allCases {
            let built = DiffRows.build(d, mode: mode, inputs: DiffRowInputs(decorations: decorations))
            XCTAssertEqual(built[0].decoration, .file(DiffFileDecoration(banner: "3 whitespace-only changes hidden")), "\(mode)")
            XCTAssertTrue(built.dropFirst().allSatisfy { $0.decoration == nil }, "\(mode)")
        }
        let none = WhitespaceOnlyChanges().decorations(for: d)
        XCTAssertEqual(none, DiffRowDecorations.none)
        var base = DiffRowDecorations()
        base.files[d.files[0].key] = DiffFileDecoration(viewed: true)
        XCTAssertEqual(hidden.decorations(for: d, base: base).files[d.files[0].key], DiffFileDecoration(viewed: true, banner: "3 whitespace-only changes hidden"))
    }

    func testHunkActionsAreOffWithAnExplanationWhileWhitespaceIsIgnored() {
        var options = DiffOptions()
        XCTAssertTrue(options.allowsHunkActions)
        XCTAssertNil(options.hunkActionsNote)
        options.ignoresWhitespace = true
        XCTAssertFalse(options.allowsHunkActions)
        XCTAssertEqual(options.hunkActionsNote, "Hunk and line actions are off while whitespace is ignored")
        XCTAssertEqual(options.hunkActionsNote, DiffOptions.hunkActionsOffReason)
    }

    // MARK: Arguments

    func testWhitespaceIsOffByDefaultAndTheArgumentsAddItOnce() {
        XCTAssertEqual(DiffOptions().gitArguments, ["--unified=3"])
        XCTAssertFalse(WorkspaceFiles.pinnedDiff("diff", ["--cached"]).contains("-w"))
        XCTAssertFalse(WorkspaceFiles.pinnedNumstat(["--numstat"]).contains("-w"))

        let patch = WorkspaceFiles.pinnedDiff("diff", ["--cached"], options: DiffOptions(ignoresWhitespace: true))
        XCTAssertEqual(patch.filter { $0 == "-w" }.count, 1)
        XCTAssertGreaterThan(try XCTUnwrap(patch.firstIndex(of: "-w")), try XCTUnwrap(patch.firstIndex(of: "diff")))
        let numstat = WorkspaceFiles.pinnedNumstat(["--numstat", "-z"], ignoresWhitespace: true)
        XCTAssertEqual(numstat, WorkspaceFiles.diffPins + ["diff", "--no-color", "-w", "--numstat", "-z"])
        XCTAssertEqual(WorkspaceFiles.pinnedNumstat(["--numstat", "-z"]), WorkspaceFiles.diffPins + ["diff", "--no-color", "--numstat", "-z"])
    }

    // MARK: The mark of a -w patch

    private let twoFiles = "diff --git a/a b/a\nindex 1..2 100644\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\n"
        + "diff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +1 @@\n-x\n+y\n"

    func testPatchTextMarksEveryFileOfAPatchMadeWithWhitespaceIgnored() {
        let ignoring = DiffOptions(ignoresWhitespace: true)
        let text = WorkspaceFiles.patchText(Data(twoFiles.utf8), options: ignoring)
        XCTAssertTrue(text.hasPrefix("diff --git a/a b/a\n\(ParsedDiff.ignoresWhitespaceMark)\nindex 1..2"), text)
        let parsed = ParsedDiff(text)
        XCTAssertEqual(parsed.files.map(\.ignoresWhitespace), [true, true])
        XCTAssertEqual(parsed.files.map(\.hunks.count), [1, 1])
        for file in parsed.files {
            XCTAssertFalse(String(decoding: file.headerRaw, as: UTF8.self).contains("wooloo-note"))
            XCTAssertFalse(file.hunks.contains { String(decoding: $0.raw, as: UTF8.self).contains("wooloo-note") })
            XCTAssertFalse(file.notes.contains { $0.contains("wooloo-note") })
        }
        XCTAssertEqual(ParsedDiff(WorkspaceFiles.patchText(Data(twoFiles.utf8))).files.map(\.ignoresWhitespace), [false, false])
        XCTAssertEqual(WorkspaceFiles.patchText(Data(twoFiles.utf8)), twoFiles, "the default leaves a valid patch alone")
    }

    func testBothMarksAndBytesBeforeTheFirstFile() {
        var data = Data("commit 0123\n".utf8)
        data.append(Data("diff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +1 @@\n-x\n+caf".utf8))
        data.append(0xE9)
        data.append(Data("\n".utf8))
        let text = WorkspaceFiles.patchText(data, options: DiffOptions(ignoresWhitespace: true))
        XCTAssertTrue(text.hasPrefix("commit 0123\ndiff --git a/b b/b\n"), text)
        let file = ParsedDiff(text).files[0]
        XCTAssertFalse(file.isLossless)
        XCTAssertTrue(file.ignoresWhitespace)
        // Without -w only the not-UTF-8 mark is written.
        XCTAssertFalse(ParsedDiff(WorkspaceFiles.patchText(data)).files[0].ignoresWhitespace)
    }

    func testAFileWithOnlyAHeaderLineIsMarkedToo() {
        let text = WorkspaceFiles.patchText(Data("diff --git a/a b/a".utf8), options: DiffOptions(ignoresWhitespace: true))
        XCTAssertEqual(text, "diff --git a/a b/a\n\(ParsedDiff.ignoresWhitespaceMark)\n")
        XCTAssertTrue(ParsedDiff(text).files[0].ignoresWhitespace)
    }
}
