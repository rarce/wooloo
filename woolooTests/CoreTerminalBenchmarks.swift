import AppKit
import XCTest
import WoolooTerminalEngine
@testable import wooloo

/// Per-stage timings of the Core terminal pipeline over synthetic VT workloads. Skipped unless
/// `WOOLOO_BENCH=1`; `scripts/core-terminal-bench.sh` runs it in an optimized build and compares
/// the JSON lines it writes to `WOOLOO_BENCH_OUT` with a saved baseline.
///
/// Stages: `emulate` (`VTTerminal.write` + `frame` + `CoreTerminalPresentation` row encoding and
/// composition), `layout` (surface to grid, reusing rows), `layout-cold` (no reuse, unshaped text),
/// `layout-seen` (no reuse, warm shape cache), `draw` (grid to 2x pixels) and `burst` (every frame
/// through emulate, show and draw in turn).
@MainActor
final class CoreTerminalBenchmarks: XCTestCase {
    private struct Samples {
        var nanos: [UInt64] = []

        mutating func time<T>(_ body: () throws -> T) rethrows -> T {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try body()
            nanos.append(DispatchTime.now().uptimeNanoseconds - start)
            return result
        }

        func json(scenario: String, stage: String, extra: String = "") -> String {
            let sorted = nanos.sorted()
            func micros(_ value: UInt64) -> String { String(format: "%.1f", Double(value) / 1000) }
            func percentile(_ p: Double) -> UInt64 {
                sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
            }
            let mean = sorted.isEmpty ? 0 : sorted.reduce(0, +) / UInt64(sorted.count)
            return #"{"scenario":"\#(scenario)","stage":"\#(stage)","n":\#(sorted.count),"p50_us":\#(micros(percentile(0.5))),"p95_us":\#(micros(percentile(0.95))),"mean_us":\#(micros(mean)),"max_us":\#(micros(sorted.last ?? 0))\#(extra)}"#
        }
    }

    private struct StreamWorkload {
        let name: String
        let width: Int
        let height: Int
        let preamble: Data
        let frames: [Data]
        var totalBytes: Int { frames.reduce(0) { $0 + $1.count } }
    }

    private struct TabSwitchWorkload {
        let name: String
        let width: Int
        let height: Int
        let payload: Data
    }

    private let environment = ProcessInfo.processInfo.environment
    private var columns: Int { Int(environment["WOOLOO_BENCH_COLS"] ?? "") ?? 200 }
    private var rows: Int { Int(environment["WOOLOO_BENCH_ROWS"] ?? "") ?? 60 }
    private var frameCount: Int { Int(environment["WOOLOO_BENCH_FRAMES"] ?? "") ?? 240 }
    private var repetitions: Int { Int(environment["WOOLOO_BENCH_REPEAT"] ?? "") ?? 3 }

    private func report(_ line: String) {
        print("WOOLOO-BENCH " + line)
        guard let path = environment["WOOLOO_BENCH_OUT"], !path.isEmpty else { return }
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }

    func testCorePipelineStages() throws {
        guard environment["WOOLOO_BENCH"] == "1" else { throw XCTSkip("Set WOOLOO_BENCH=1 to run benchmarks") }
        guard frameCount > 0 else {
            XCTFail("WOOLOO_BENCH_FRAMES must be positive")
            return
        }
        report(#"{"config":{"cols":\#(columns),"rows":\#(rows),"frames":\#(frameCount),"repeat":\#(repetitions),"font":"\#(TerminalPaneView.terminalFont.fontName)"}}"#)
        for workload in [asciiScroll(width: columns, height: rows, frames: frameCount),
                         colorScroll(width: columns, height: rows, frames: frameCount),
                         unicodeScroll(width: columns, height: rows, frames: frameCount),
                         typing(width: columns, height: rows, frames: frameCount)] {
            try measureStream(workload)
        }
        let attachLines = CoreTerminalPresentation.attachHistory
        for (label, lines) in [("tab-switch-attach-\(attachLines)", attachLines), ("tab-switch-10000", 10_000)] {
            try measureTabSwitch(TabSwitchWorkload(name: label, width: columns, height: rows,
                                                   payload: mixedHistoryPayload(lines: lines, seed: UInt64(lines))))
        }
        // #483: what a new find's deeper attach replays: the history Core keeps at its default 5 MB (about 8 bytes a cell), at
        // 80 and 200 columns. The candidate also holds the displayed pane's emulator (up to 10 MB) beside it for up to 10 s.
        for (width, height) in [(80, 24), (200, 60)] {
            let lines = min(CoreFindWidening.history, (5 << 20) / (width * 8))
            try measureTabSwitch(TabSwitchWorkload(name: "find-history-\(width)x\(height)", width: width, height: height,
                                                   payload: mixedHistoryPayload(lines: lines, seed: UInt64(lines))))
        }
    }

    /// Typing in a pane with a full 10 MB scrollback and a one-letter search open (the hottest query), against
    /// the same typing with no search: what each frame costs while the bar is open. The search follows each
    /// frame as the drain does (`followMatch`, which feeds at the pace #472 set).
    func testTypingWithAHotSearchOpen() throws {
        guard environment["WOOLOO_BENCH"] == "1" else { throw XCTSkip("Set WOOLOO_BENCH=1 to run benchmarks") }
        for (width, height) in [(80, 24), (columns, rows)] {
            let area = HerdrRect(x: 0, y: 0, width: width, height: height)
            // Enough full-width lines to fill the 10 MB cap, with plenty of "e".
            var random = SplitMix64(seed: 7)
            var history = Data()
            // A row costs about 8 bytes a cell, whatever its text.
            let lineCount = (VTTerminal.defaultScrollbackBytes * 12 / 10) / (max(width, 1) * 8) + 1
            for _ in 0..<lineCount { history.append(Data((random.sentence(maxLength: width - 2) + "\r\n").utf8)) }
            let workload = typing(width: width, height: height, frames: frameCount)
            var preamble = history
            preamble.append(workload.preamble)
            for (label, searching) in [("no-search", false), ("hot-search", true)] {
                let name = "typing-scrollback-\(label)-\(width)x\(height)"
                var frames = Samples()
                var index = Samples()
                var total = 0
                for _ in 0..<repetitions {
                    var (emulator, grid) = try makeEmulator(width: width, height: height, preamble: preamble)
                    var revision: UInt64 = 0
                    if searching {
                        XCTAssertTrue(emulator.beginFind("e"))
                        index.time { while !emulator.continueFind() {} }
                        _ = emulator.selectMatch(older: true)
                        total = emulator.searchStatus()?.total ?? 0
                        emulator.scrollToBottom()
                    }
                    for chunk in workload.frames {
                        frames.time {
                            emulator.write(chunk)
                            var cursor: TerminalCursor?
                            if let frame = emulator.frame() {
                                for (y, cells) in frame.rows where y < grid.count {
                                    grid[y] = CoreTerminalPresentation.row(cells, width: frame.cols)
                                }
                                cursor = emulator.isAtBottom ? frame.cursor : nil
                                if emulator.isSearching { _ = emulator.followMatch() }
                            }
                            revision += 1
                            _ = CoreTerminalPresentation.composeForBenchmark(terminal: "t1", emulator: emulator, grid: grid,
                                                                             cursor: cursor, area: area, bootID: "core-bench",
                                                                             revision: revision)
                        }
                    }
                }
                report(frames.json(scenario: name, stage: "frame"))
                if searching { report(index.json(scenario: name, stage: "index", extra: #","matches":\#(total)"#)) }
            }
        }
    }

    /// Typing while the index still runs, and streaming log lines at the scrollback cap with the hot query open:
    /// the frame time (p95, p99, max) and the longest single hold of the lock (a frame, or a search step, which
    /// the real `find()` separates by a rest of three steps).
    func testHotSearchWhileIndexingAndWhileStreamingAtTheCap() throws {
        guard environment["WOOLOO_BENCH"] == "1" else { throw XCTSkip("Set WOOLOO_BENCH=1 to run benchmarks") }
        func micros(_ value: UInt64) -> String { String(format: "%.1f", Double(value) / 1000) }
        func percentile(_ sorted: [UInt64], _ p: Double) -> UInt64 {
            sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
        }
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        func fill(width: Int) -> Data {
            var random = SplitMix64(seed: 11)
            var data = Data()
            let count = (VTTerminal.defaultScrollbackBytes * 12 / 10) / (width * 8) + 1
            for _ in 0..<count { data.append(Data((random.sentence(maxLength: width - 2) + "\r\n").utf8)) }
            return data
        }
        func logLine(_ index: Int, _ random: inout SplitMix64) -> Data {
            let kinds = ["GET /api/v1/items/\(index % 977) 200 \(random.next(900))ms", "worker-\(random.next(16)) took lock 0x\(String(random.next(1 << 30), radix: 16))",
                         "/Users/dev/project/src/\(random.word())/\(random.word()).swift:\(random.next(900)): warning: \(random.sentence(maxLength: 30))",
                         "\(index) \(random.sentence(maxLength: 60))"]
            let text = String(format: "%06d ", index % 1_000_000) + kinds[random.next(kinds.count)]
            return Data((String(text.prefix(78)) + "\r\n").utf8)
        }
        for (width, height) in [(80, 24), (columns, rows)] {
            let area = HerdrRect(x: 0, y: 0, width: width, height: height)
            let history = fill(width: width)
            let typed = typing(width: width, height: height, frames: frameCount)
            // (a) Typing while the index runs: one search step between frames, as `find()` paces them.
            var frameTimes: [UInt64] = [], holds: [UInt64] = []
            var stepsBeforeComplete = 0
            for _ in 0..<repetitions {
                var (emulator, grid) = try makeEmulator(width: width, height: height, preamble: history + typed.preamble)
                var revision: UInt64 = 0
                XCTAssertTrue(emulator.beginFind("e"))
                var complete = false
                for chunk in typed.frames {
                    let started = now()
                    emulator.write(chunk)
                    var cursor: TerminalCursor?
                    if let frame = emulator.frame() {
                        for (y, cells) in frame.rows where y < grid.count { grid[y] = CoreTerminalPresentation.row(cells, width: frame.cols) }
                        cursor = emulator.isAtBottom ? frame.cursor : nil
                        if emulator.isSearching { _ = emulator.followMatch() }
                    }
                    revision += 1
                    _ = CoreTerminalPresentation.composeForBenchmark(terminal: "t1", emulator: emulator, grid: grid, cursor: cursor,
                                                                     area: area, bootID: "core-bench", revision: revision)
                    let frameTime = now() - started
                    frameTimes.append(frameTime)
                    holds.append(frameTime)
                    if !complete {
                        let step = now()
                        complete = emulator.continueFind()
                        holds.append(now() - step)
                        stepsBeforeComplete += 1
                    }
                }
            }
            var sortedFrames = frameTimes.sorted()
            report(#"{"scenario":"typing-while-indexing-\#(width)x\#(height)","stage":"frame","n":\#(sortedFrames.count),"p50_us":\#(micros(percentile(sortedFrames, 0.5))),"p95_us":\#(micros(percentile(sortedFrames, 0.95))),"p99_us":\#(micros(percentile(sortedFrames, 0.99))),"max_us":\#(micros(sortedFrames.last ?? 0)),"longest_hold_us":\#(micros(holds.max() ?? 0)),"search_steps":\#(stepsBeforeComplete)}"#)
            // (b) Streaming at the cap.
            for linesPerSecond in [200, 2000] {
                var (emulator, grid) = try makeEmulator(width: width, height: height, preamble: history)
                XCTAssertTrue(emulator.beginFind("e"))
                while !emulator.continueFind() {}
                _ = emulator.selectMatch(older: true)
                emulator.scrollToBottom()
                var random = SplitMix64(seed: UInt64(linesPerSecond))
                var revision: UInt64 = 0, index = 0
                var times: [UInt64] = [], followHolds: [UInt64] = []
                let feedsBefore = emulator.searchFeedCount
                let perFrame = max(1, linesPerSecond / 60)
                let start = now()
                var next = start
                while now() - start < 5_000_000_000 {
                    var chunk = Data()
                    for _ in 0..<perFrame { chunk.append(logLine(index, &random)); index += 1 }
                    let started = now()
                    emulator.write(chunk)
                    var cursor: TerminalCursor?
                    if let frame = emulator.frame() {
                        for (y, cells) in frame.rows where y < grid.count { grid[y] = CoreTerminalPresentation.row(cells, width: frame.cols) }
                        cursor = emulator.isAtBottom ? frame.cursor : nil
                        let follow = now()
                        if emulator.isSearching { _ = emulator.followMatch() }
                        followHolds.append(now() - follow)
                    }
                    revision += 1
                    _ = CoreTerminalPresentation.composeForBenchmark(terminal: "t1", emulator: emulator, grid: grid, cursor: cursor,
                                                                     area: area, bootID: "core-bench", revision: revision)
                    times.append(now() - started)
                    next += 16_666_667
                    let wait = Int64(next) - Int64(now())
                    if wait > 0 { Thread.sleep(forTimeInterval: Double(wait) / 1e9) }
                }
                sortedFrames = times.sorted()
                let feeds = emulator.searchFeedCount - feedsBefore
                report(#"{"scenario":"stream-\#(linesPerSecond)lps-at-cap-\#(width)x\#(height)","stage":"frame","n":\#(sortedFrames.count),"p50_us":\#(micros(percentile(sortedFrames, 0.5))),"p95_us":\#(micros(percentile(sortedFrames, 0.95))),"p99_us":\#(micros(percentile(sortedFrames, 0.99))),"max_us":\#(micros(sortedFrames.last ?? 0)),"longest_hold_us":\#(micros(followHolds.max() ?? 0)),"feeds":\#(feeds),"frames":\#(sortedFrames.count),"slow_feeds_over_3ms":\#(followHolds.filter { $0 > 3_000_000 }.count),"lines":\#(index)}"#)
            }
        }
    }

    // MARK: Measurement

    private func makeEmulator(width: Int, height: Int, preamble: Data = Data()) throws -> (emulator: VTTerminal, grid: [[HerdrCell]]) {
        let emulator = try VTTerminal(cols: width, rows: height)
        let theme = TerminalRenderHarness.theme
        func rgb(_ color: UInt32) -> TerminalRGB {
            TerminalRGB(UInt8((color >> 16) & 255), UInt8((color >> 8) & 255), UInt8(color & 255))
        }
        emulator.setColors(foreground: rgb(theme.foreground), background: rgb(theme.background),
                           cursor: rgb(theme.cursor))
        emulator.setPalette(theme.ansi.map(rgb))
        var grid = CoreTerminalPresentation.blankGrid(cols: width, rows: height)
        if !preamble.isEmpty {
            emulator.write(preamble)
            if let frame = emulator.frame() {
                if grid.count != frame.rowCount || grid.first?.count != frame.cols {
                    grid = CoreTerminalPresentation.blankGrid(cols: frame.cols, rows: frame.rowCount)
                }
                for (y, cells) in frame.rows where y < grid.count {
                    grid[y] = CoreTerminalPresentation.row(cells, width: frame.cols)
                }
            }
        }
        return (emulator, grid)
    }

    private func emulateStep(_ chunk: Data, emulator: VTTerminal, grid: inout [[HerdrCell]],
                             area: HerdrRect, revision: inout UInt64) -> HerdrSurface {
        emulator.write(chunk)
        var cursor: TerminalCursor?
        if let frame = emulator.frame() {
            if grid.count != frame.rowCount || grid.first?.count != frame.cols {
                grid = CoreTerminalPresentation.blankGrid(cols: frame.cols, rows: frame.rowCount)
            }
            for (y, cells) in frame.rows where y < grid.count {
                grid[y] = CoreTerminalPresentation.row(cells, width: frame.cols)
            }
            cursor = emulator.isAtBottom ? frame.cursor : nil
        }
        revision += 1
        return CoreTerminalPresentation.composeForBenchmark(terminal: "t1", emulator: emulator, grid: grid,
                                                            cursor: cursor, area: area, bootID: "core-bench",
                                                            revision: revision)
    }

    private func measureStream(_ workload: StreamWorkload) throws {
        let bytesPerFrame = workload.totalBytes / max(1, workload.frames.count)
        let area = HerdrRect(x: 0, y: 0, width: workload.width, height: workload.height)

        var emulate = Samples()
        var states: [HerdrSurface] = []
        let stride = max(1, workload.frames.count / 60)
        for repetition in 0..<repetitions {
            var (emulator, grid) = try makeEmulator(width: workload.width, height: workload.height, preamble: workload.preamble)
            var revision: UInt64 = 0
            for (index, chunk) in workload.frames.enumerated() {
                let surface = emulate.time { emulateStep(chunk, emulator: emulator, grid: &grid, area: area, revision: &revision) }
                if repetition == 0, index % stride == 0 { states.append(surface) }
            }
        }
        report(emulate.json(scenario: workload.name, stage: "emulate", extra: #","bytes_per_frame":\#(bytesPerFrame)"#))

        var layout = Samples()
        var grids: [TerminalGrid] = []
        for repetition in 0..<repetitions {
            TerminalShapeCache.shared.removeAll()
            var previous: TerminalGrid?
            for state in states {
                let grid = layout.time {
                    TerminalPaneView.layoutGrid(state, theme: TerminalRenderHarness.theme, previous: previous)
                }
                previous = grid
                if repetition == 0 { grids.append(grid) }
            }
        }
        report(layout.json(scenario: workload.name, stage: "layout"))

        var cold = Samples()
        var seen = Samples()
        for _ in 0..<repetitions {
            for state in states.prefix(20) {
                TerminalShapeCache.shared.removeAll()
                _ = cold.time { TerminalPaneView.layoutGrid(state, theme: TerminalRenderHarness.theme) }
                _ = seen.time { TerminalPaneView.layoutGrid(state, theme: TerminalRenderHarness.theme) }
            }
        }
        report(cold.json(scenario: workload.name, stage: "layout-cold"))
        report(seen.json(scenario: workload.name, stage: "layout-seen"))

        var draw = Samples()
        let view = TerminalRenderHarness.makeView(width: workload.width, height: workload.height)
        let bitmap = TerminalRenderHarness.makeBitmap(for: view)
        for _ in 0..<repetitions {
            for (state, grid) in zip(states, grids) {
                view.surface = state
                view.applySurfaceGrid(grid)
                draw.time { TerminalRenderHarness.draw(view, into: bitmap) }
            }
        }
        report(draw.json(scenario: workload.name, stage: "draw"))

        var burst = Samples()
        var frame = Samples()
        for _ in 0..<repetitions {
            var (emulator, grid) = try makeEmulator(width: workload.width, height: workload.height, preamble: workload.preamble)
            var revision: UInt64 = 0
            view.show(nil)
            TerminalShapeCache.shared.removeAll()
            burst.time {
                for chunk in workload.frames {
                    frame.time {
                        let surface = emulateStep(chunk, emulator: emulator, grid: &grid, area: area, revision: &revision)
                        TerminalRenderHarness.show(surface, in: view)
                        TerminalRenderHarness.draw(view, into: bitmap)
                    }
                }
            }
        }
        let meanBurst = Double(burst.nanos.reduce(0, +)) / Double(max(1, burst.nanos.count))
        let fps = Double(workload.frames.count) / (meanBurst / 1_000_000_000)
        report(frame.json(scenario: workload.name, stage: "burst",
                          extra: String(format: #","frames":%d,"total_ms":%.1f,"fps":%.1f"#,
                                        workload.frames.count, meanBurst / 1_000_000, fps)))
    }

    private func measureTabSwitch(_ workload: TabSwitchWorkload) throws {
        let area = HerdrRect(x: 0, y: 0, width: workload.width, height: workload.height)
        let switches = max(6, repetitions * 4)

        var emulate = Samples()
        var states: [HerdrSurface] = []
        for repetition in 0..<switches {
            let surface = try emulate.time { () -> HerdrSurface in
                var (emulator, grid) = try makeEmulator(width: workload.width, height: workload.height)
                var revision = UInt64(repetition)
                return emulateStep(workload.payload, emulator: emulator, grid: &grid, area: area, revision: &revision)
            }
            if repetition == 0 { states.append(surface) }
        }
        report(emulate.json(scenario: workload.name, stage: "emulate", extra: #","bytes_per_frame":\#(workload.payload.count)"#))

        let sampleSurface = states[0]
        var layout = Samples()
        var sampleGrid: TerminalGrid?
        for repetition in 0..<switches {
            TerminalShapeCache.shared.removeAll()
            let grid = layout.time {
                TerminalPaneView.layoutGrid(sampleSurface, theme: TerminalRenderHarness.theme)
            }
            if repetition == 0 { sampleGrid = grid }
        }
        report(layout.json(scenario: workload.name, stage: "layout"))
        report(layout.json(scenario: workload.name, stage: "layout-cold"))

        var seen = Samples()
        for _ in 0..<switches {
            _ = seen.time { TerminalPaneView.layoutGrid(sampleSurface, theme: TerminalRenderHarness.theme) }
        }
        report(seen.json(scenario: workload.name, stage: "layout-seen"))

        var draw = Samples()
        let view = TerminalRenderHarness.makeView(width: workload.width, height: workload.height)
        let bitmap = TerminalRenderHarness.makeBitmap(for: view)
        let grid = try XCTUnwrap(sampleGrid)
        for _ in 0..<switches {
            view.surface = sampleSurface
            view.terminalGrid = nil
            view.applySurfaceGrid(grid)
            draw.time { TerminalRenderHarness.draw(view, into: bitmap) }
        }
        report(draw.json(scenario: workload.name, stage: "draw"))

        var frame = Samples()
        var revision: UInt64 = 100
        for _ in 0..<switches {
            view.show(nil)
            TerminalShapeCache.shared.removeAll()
            try frame.time {
                var (emulator, scratch) = try makeEmulator(width: workload.width, height: workload.height)
                let surface = emulateStep(workload.payload, emulator: emulator, grid: &scratch, area: area, revision: &revision)
                TerminalRenderHarness.show(surface, in: view)
                TerminalRenderHarness.draw(view, into: bitmap)
            }
        }
        let meanFrame = Double(frame.nanos.reduce(0, +)) / Double(max(1, frame.nanos.count))
        let totalMs = Double(frame.nanos.reduce(0, +)) / 1_000_000
        let fps = 1_000_000_000 / max(1, meanFrame)
        report(frame.json(scenario: workload.name, stage: "burst",
                          extra: String(format: #","frames":%d,"total_ms":%.1f,"fps":%.1f"#,
                                        switches, totalMs, fps)))
    }

    // MARK: Synthetic VT Workloads

    private func asciiScroll(width: Int, height: Int, frames: Int) -> StreamWorkload {
        var random = SplitMix64(seed: 1)
        func line(_ index: Int) -> Data {
            var text = String(format: "[%06d] ", index)
            while text.count < width - 14, random.next(8) != 0 {
                text += random.word() + " "
            }
            text += "\r\n"
            return Data(text.utf8)
        }
        var preamble = Data()
        for y in 0..<height { preamble.append(line(y)) }
        let chunks = (height..<(height + frames)).map { line($0) }
        return StreamWorkload(name: "ascii-scroll", width: width, height: height, preamble: preamble, frames: chunks)
    }

    private func colorScroll(width: Int, height: Int, frames: Int) -> StreamWorkload {
        var random = SplitMix64(seed: 2)
        let levels = [("\u{1b}[32mERROR\u{1b}[0m", true), ("\u{1b}[33mWARN \u{1b}[0m", false),
                      ("\u{1b}[36mINFO \u{1b}[0m", false), ("\u{1b}[35mDEBUG\u{1b}[0m", false),
                      ("\u{1b}[37mTRACE\u{1b}[0m", false), ("\u{1b}[34mNOTE \u{1b}[0m", false)]
        func line(_ index: Int) -> Data {
            let levelIndex = random.next(levels.count)
            let highlight = levels[levelIndex].1 ? "\u{1b}[41m" : ""
            var text = "\(highlight)\u{1b}[38;5;244m"
            text += String(format: "%02d:%02d:%02d ", index / 3600 % 24, index / 60 % 60, index % 60)
            text += highlight + levels[levelIndex].0 + highlight + " "
            text += "\u{1b}[4;38;2;137;180;250msrc/module\(random.next(40))/file\(random.next(200)).swift:\(random.next(900) + 1)\u{1b}[24m "
            var visible = 42
            while visible < width - 16, random.next(7) != 0 {
                let word = random.word()
                let fg = random.next(3) == 0 ? "\u{1b}[38;5;\(16 + random.next(216))m" : "\u{1b}[39m"
                let bold = random.next(9) == 0 ? "\u{1b}[1m" : "\u{1b}[22m"
                text += fg + bold + word + " "
                visible += word.count + 1
            }
            if levels[levelIndex].1 { text += "\u{1b}[K" }
            text += "\u{1b}[0m\r\n"
            return Data(text.utf8)
        }
        var preamble = Data()
        for y in 0..<height { preamble.append(line(y)) }
        let chunks = (height..<(height + frames)).map { line($0) }
        return StreamWorkload(name: "color-scroll", width: width, height: height, preamble: preamble, frames: chunks)
    }

    private func unicodeScroll(width: Int, height: Int, frames: Int) -> StreamWorkload {
        var random = SplitMix64(seed: 3)
        let fragments = ["│   ├── ", "└── ", "─────", "→ ", "✓ ", "✗ ", "\u{E0B0} ", "\u{F07C} ", "é", "ñ", "ü\u{0308}"]
        let wide = ["漢", "字", "テ", "ス", "ト", "한", "글", "🚀", "✅", "📦"]
        func line(_ index: Int) -> Data {
            var text = "\u{1b}[33m" + String(format: "%05d ", index) + "\u{1b}[0m"
            var approxWidth = 6
            while approxWidth < width - 14, random.next(10) != 0 {
                switch random.next(3) {
                case 0:
                    let fragment = fragments[random.next(fragments.count)]
                    text += "\u{1b}[35m\(fragment)\u{1b}[0m"
                    approxWidth += fragment.count
                case 1:
                    let symbol = wide[random.next(wide.count)]
                    text += "\u{1b}[36m\(symbol)\u{1b}[0m"
                    approxWidth += 2
                default:
                    let word = random.word()
                    text += word + " "
                    approxWidth += word.count + 1
                }
            }
            text += "\r\n"
            return Data(text.utf8)
        }
        var preamble = Data()
        for y in 0..<height { preamble.append(line(y)) }
        let chunks = (height..<(height + frames)).map { line($0) }
        return StreamWorkload(name: "unicode-scroll", width: width, height: height, preamble: preamble, frames: chunks)
    }

    private func typing(width: Int, height: Int, frames: Int) -> StreamWorkload {
        var random = SplitMix64(seed: 4)
        let prompt = "\u{1b}[1;33m~/project $ \u{1b}[0m"
        var preamble = Data()
        for _ in 0..<(height - 1) {
            preamble.append(Data((prompt + random.sentence(maxLength: width - 20) + "\r\n").utf8))
        }
        preamble.append(Data(prompt.utf8))
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-.")
        let wrap = max(20, width - 25)
        var chunks: [Data] = []
        var col = 0
        for _ in 0..<frames {
            if col >= wrap {
                chunks.append(Data(("\r\n" + prompt).utf8))
                col = 0
            } else {
                chunks.append(Data([letters[random.next(letters.count)].asciiValue!]))
                col += 1
            }
        }
        return StreamWorkload(name: "typing", width: width, height: height, preamble: preamble, frames: chunks)
    }

    private func mixedHistoryPayload(lines: Int, seed: UInt64) -> Data {
        var random = SplitMix64(seed: seed)
        var out = Data()
        out.reserveCapacity(lines * 96)
        for index in 0..<lines {
            var line = String(format: "\u{1b}[38;5;244m[%05d]\u{1b}[0m ", index)
            for _ in 0..<6 {
                line += random.word() + " "
            }
            if index % 7 == 0 {
                line += "\u{1b}[36m漢字\u{1b}[0m "
            }
            line += "\r\n"
            out.append(contentsOf: line.utf8)
        }
        return out
    }
}
