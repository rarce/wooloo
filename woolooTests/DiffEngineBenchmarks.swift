import AppKit
import XCTest
@testable import wooloo

/// Timings of the diff engine on 10,000 wrapped rows (#388), run by `scripts/diff-bench.sh` in a Release
/// build on a Mac. Gated by `WOOLOO_BENCH_DIFF=1`; the budgets are advisory (the delivery reports the numbers),
/// and the test asserts only that the harness ran and the answers are right.
@MainActor
final class DiffEngineBenchmarks: XCTestCase {
    /// 200 files of mixed rows: about a third added or removed, lines of 0 to 400 cells with some wide
    /// clusters and tabs, and a few of 4,000 cells.
    private func syntheticPatch() -> Data {
        var text = ""
        var seed: UInt64 = 12_345
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        for file in 0..<200 {
            text += "diff --git a/f\(file).swift b/f\(file).swift\n--- a/f\(file).swift\n+++ b/f\(file).swift\n"
            for hunk in 0..<2 {
                let start = hunk * 100 + 1
                var body = ""
                var (old, new) = (0, 0)
                for line in 0..<25 {
                    var content = String(repeating: "x", count: next(40) == 0 ? 4_000 : next(400))
                    if next(10) == 0 { content = "日本語 \t" + content }
                    switch next(3) {
                    case 0: body += "-\(content)\n"; old += 1
                    case 1: body += "+\(content)\n"; new += 1
                    default: body += " \(content)\n"; old += 1; new += 1
                    }
                    _ = line
                }
                text += "@@ -\(start),\(old) +\(start),\(new) @@\n" + body
            }
        }
        return Data(text.utf8)
    }

    /// An unwrapped Split (issue #395): the gutters and the separator are drawn at the visible rect, so a sideways scroll
    /// redraws every visible row. A 10,000-cell line sets the scroll range; the budgets are the wrapped table's.
    private func unwrappedSplit(data: Data, theme: WoolooTheme, typography: WoolooTypography,
                                record: (String, Double) -> Void) throws {
        let long = String(repeating: "x", count: 10_000)
        let extra = "diff --git a/long.txt b/long.txt\nnew file mode 100644\n--- /dev/null\n+++ b/long.txt\n@@ -0,0 +1,1 @@\n+\(long)\n"
        let diff = ParsedDiff(data + Data(extra.utf8))
        let items = DiffRows.build(diff, mode: .split)
        let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let window = NSWindow(contentRect: table.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = table
        defer { window.close() }
        var start = DispatchTime.now().uptimeNanoseconds
        table.apply(DiffTableContent(diff: diff, items: items, mode: .split, wraps: false, typography: typography,
                                     palette: DiffPalette(theme: theme)))
        table.layoutSubtreeIfNeeded()
        table.displayIfNeeded()
        record("split-unwrapped-first-paint", Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        table.waitForPass(timeout: 30)
        XCTAssertGreaterThan(table.splitRange, 0)
        var worst = 0.0
        for step in 0..<120 {
            let target = CGFloat(step) / 119 * CGFloat(table.splitRange)
            start = DispatchTime.now().uptimeNanoseconds
            table.contentView.scroll(to: NSPoint(x: target, y: table.contentView.bounds.minY))
            table.reflectScrolledClipView(table.contentView)
            table.displayIfNeeded()
            worst = max(worst, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        record("split-unwrapped-hscroll-worst-frame", worst)
    }

    func testDiffEnginePerformance() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["WOOLOO_BENCH_DIFF"] == "1" else { throw XCTSkip("Run scripts/diff-bench.sh") }
        let output = try XCTUnwrap(environment["WOOLOO_BENCH_OUT"])
        let repetitions = max(1, Int(environment["WOOLOO_BENCH_REPEAT"] ?? "") ?? 5)
        func report(_ record: [String: Any]) throws {
            let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: output))
            defer { try? handle.close() }
            try handle.seekToEnd()
            handle.write(data + Data([10]))
        }
        try report(["config": ["rows": "10000", "width": 1200, "height": 800, "resize_width": 900, "wrapping": true,
                                "repeat": repetitions, "theme": WoolooTheme.fallbackID]])
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        let data = syntheticPatch()
        var samples: [String: [Double]] = [:]
        func time<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
            let start = DispatchTime.now().uptimeNanoseconds
            let value = try body()
            samples[name, default: []].append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            return value
        }
        for _ in 0..<repetitions {
            let typography = WoolooTypography()
            let (diff, items) = time("model") { () -> (ParsedDiff, [DiffRowItem]) in
                let diff = ParsedDiff(data)
                let items = DiffRows.build(diff, mode: .split)
                var heights = DiffRowHeights(rows: items, mode: .split)
                let metrics = DiffRowMetrics(fonts: DiffFonts(typography.codeFont), typography: typography, wraps: true)
                _ = heights.heights(metrics: metrics, width: 1200)
                return (diff, items)
            }
            let table = DiffTableView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
            let window = NSWindow(contentRect: table.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = table
            time("first-paint") {
                table.apply(DiffTableContent(diff: diff, items: items, mode: .split, wraps: true, typography: typography,
                                             palette: DiffPalette(theme: theme)))
                table.layoutSubtreeIfNeeded()
                table.displayIfNeeded()
            }
            table.waitForPass(timeout: 30)
            var worst = 0.0
            for step in 0..<120 {
                let target = CGFloat(step) / 119 * max(0, table.table.frame.height - 800)
                let start = DispatchTime.now().uptimeNanoseconds
                table.contentView.scroll(to: NSPoint(x: 0, y: target))
                table.reflectScrolledClipView(table.contentView)
                table.displayIfNeeded()
                worst = max(worst, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
            samples["scroll-worst-frame", default: []].append(worst)
            time("resize") {
                table.setFrameSize(NSSize(width: 900, height: 800))
                table.layoutSubtreeIfNeeded()
                table.displayIfNeeded()
            }
            table.waitForPass(timeout: 30)
            XCTAssertEqual(table.rowCount, items.count)
            XCTAssertEqual(Double(table.table.frame.height), table.heightList.reduce(0, +), accuracy: 1)
            window.close()
            try unwrappedSplit(data: data, theme: theme, typography: typography, record: { name, value in
                samples[name, default: []].append(value)
            })
        }
        for (name, values) in samples.sorted(by: { $0.key < $1.key }) {
            let sorted = values.sorted()
            try report(["name": name, "median_ms": sorted[sorted.count / 2], "min_ms": sorted[0], "max_ms": sorted[sorted.count - 1],
                        "samples": sorted])
        }
    }
}
