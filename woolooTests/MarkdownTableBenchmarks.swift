import AppKit
import CryptoKit
import MarkdownView
import SwiftUI
import XCTest
@testable import wooloo

/// Synthetic documents, independent of the developer's files, used by the table benchmarks
/// and the visual checks. Links, inline code, wrapping and alignment exercise real cell layout.
enum MarkdownTableFixtures {
    static func table(rows: Int, columns: Int, number: Int = 0) -> String {
        let header = "| " + (0..<columns).map { "Column \($0 + 1)" }.joined(separator: " | ") + " |"
        let alignment = "| " + (0..<columns).map { [":---", ":---:", "---:"][$0 % 3] }.joined(separator: " | ") + " |"
        let body = (0..<rows).map { row in
            "| " + (0..<columns).map { column in
                switch column % 4 {
                case 0: "**Rule \(number)-\(row)**: preserve the source and its version"
                case 1: "[Evidence](https://example.invalid/\(row)) with `field_\(row)` and Unicode: acción 日本語"
                case 2: "\(row * 17 + column).25"
                default: "A longer explanation that wraps across several lines in a narrow column."
                }
            }.joined(separator: " | ") + " |"
        }
        return ([header, alignment] + body).joined(separator: "\n")
    }

    static func paragraphs(_ count: Int) -> String {
        (0..<count).map { "Paragraph \($0). " + String(repeating: "Keep the source and evidence together. ", count: 8) }
            .joined(separator: "\n\n")
    }

    static let snapshot = "# Table layout\n\n" + table(rows: 3, columns: 4)
        + "\n\nParagraph after the table.\n\n" + table(rows: 1, columns: 3, number: 1)

    static var workloads: [(String, String)] {
        [
            ("prose", (0..<20).map { "## Section \($0)\n\nA paragraph with **emphasis**, `code` and [a link](https://example.invalid)." }.joined(separator: "\n\n")),
            ("many-tables", (0..<10).map { "## Section \($0)\n\n" + table(rows: 8, columns: 4, number: $0) }.joined(separator: "\n\n")),
            ("tall-table", table(rows: 100, columns: 4)),
            ("wide-table", table(rows: 12, columns: 12)),
        ]
    }
}

/// Opt-in Release timings of the actual SwiftUI preview, including table geometry, layout
/// and painting. Run scripts/markdown-bench.sh; ordinary unit tests skip these timings.
@MainActor
final class MarkdownTableBenchmarks: XCTestCase {
    func testPreviewRendering() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["WOOLOO_BENCH_MARKDOWN"] == "1" else {
            throw XCTSkip("Run scripts/markdown-bench.sh to measure Markdown rendering")
        }
        let repetitions = max(1, Int(environment["WOOLOO_BENCH_REPEAT"] ?? "") ?? 3)
        let output = environment["WOOLOO_BENCH_OUT"]
        let theme = WoolooTheme.named(WoolooTheme.fallbackID)!
        let location = WorkspaceFileLocation(machine: nil, session: "wooloo-perf", workspaceID: "markdown-bench",
                                             workspaceLabel: "Markdown benchmark", root: "/private/tmp")
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: MarkdownPreviewStyle.storageKey)
        defer { defaults.set(saved, forKey: MarkdownPreviewStyle.storageKey) }
        var workloads = MarkdownTableFixtures.workloads
        var externalLocation: WorkspaceFileLocation?
        var externalPath = "benchmark.md"
        if let path = environment["WOOLOO_BENCH_MARKDOWN_FILE"], !path.isEmpty {
            guard path.hasPrefix("/") else { throw WorkspaceFileError.message("The benchmark document path must be absolute") }
            externalPath = (path as NSString).lastPathComponent
            let source = WorkspaceFileLocation(machine: nil, session: "wooloo-perf", workspaceID: "markdown-bench-file",
                                               workspaceLabel: "Markdown benchmark", root: (path as NSString).deletingLastPathComponent)
            externalLocation = source
            workloads.append(("external-document", try WorkspaceFiles.read(externalPath, at: source).text))
        }
        try report(["config": ["repeat": repetitions, "width": 1000, "height": 800, "resize_width": 780,
                                "scrollbars": Int(NSScroller.preferredScrollerStyle.rawValue), "theme": theme.id, "renderer": "MarkdownPreviewView", "capture": "AppKit-cacheDisplay-v1",
                                "base_font": WoolooTypography.defaultBase, "code_font": WoolooTypography.defaultCode]], to: output)
        for style in [MarkdownPreviewStyle.theme, .document] {
            defaults.set(style.rawValue, forKey: MarkdownPreviewStyle.storageKey)
            for (name, text) in workloads {
                let isExternal = name == "external-document"
                let renderedLocation = isExternal ? externalLocation! : location
                let renderedPath = isExternal ? externalPath : "benchmark.md"
                let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
                var samples: [String: [Double]] = [:]
                for _ in 0..<repetitions {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let host = NSHostingView(rootView: MarkdownPreviewView(text: text, path: renderedPath, location: renderedLocation, onOpenFile: { _ in })
                        .environment(\.woolooTheme, theme)
                        .environment(\.woolooTypography, WoolooTypography())
                        .preferredColorScheme(theme.colorScheme)
                        .frame(maxWidth: .infinity, maxHeight: .infinity))
                    host.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
                    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = host
                    defer { window.close() }
                    try draw(host)
                    samples["first-render", default: []].append(milliseconds(since: start))
                    // Let preference and geometry updates settle before measuring another size.
                    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    let resized = DispatchTime.now().uptimeNanoseconds
                    window.setContentSize(NSSize(width: 780, height: 800))
                    try draw(host)
                    XCTAssertEqual(host.bounds.width, 780, accuracy: 1, "The preview must actually resize")
                    samples["resize", default: []].append(milliseconds(since: resized))
                    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    let redrawn = DispatchTime.now().uptimeNanoseconds
                    try draw(host)
                    samples["cached-draw", default: []].append(milliseconds(since: redrawn))
                    let scrolled = DispatchTime.now().uptimeNanoseconds
                    let scroll = try XCTUnwrap(markdownScrollView(in: host))
                    let document = try XCTUnwrap(scroll.documentView)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.bounds.maxY - scroll.contentView.bounds.height)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    // Allow the bounds notification to instantiate newly visible lazy blocks.
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                    try draw(host)
                    samples["scroll", default: []].append(milliseconds(since: scrolled))
                }
                for stage in ["first-render", "resize", "cached-draw", "scroll"] {
                    let times = samples[stage]!.sorted()
                    func percentile(_ p: Double) -> Double { times[min(times.count - 1, max(0, Int(ceil(Double(times.count) * p)) - 1))] }
                    try report(["scenario": name, "style": style.rawValue, "stage": stage, "n": times.count,
                                "bytes": text.utf8.count, "sha256": digest, "p50_ms": percentile(0.5), "p95_ms": percentile(0.95),
                                "max_ms": times.last!], to: output)
                }
            }
        }
    }

    private func milliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func draw(_ host: NSView) throws {
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
    }

    private func report(_ record: [String: Any], to path: String?) throws {
        let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        print("WOOLOO-MARKDOWN " + String(decoding: data, as: UTF8.self))
        guard let path, !path.isEmpty else { return }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data + Data([10]))
    }
}

/// Find must still reach blocks that have not been built by the lazy preview yet.
@MainActor
final class MarkdownPreviewRenderingTests: XCTestCase {
    /// Scroll a tall, wrapping table while its native selection overlays change appearance.
    /// The window stays non-key so running this regression does not take the user's keyboard focus.
    func testLargeTableKeepsScrollingAcrossFocusAndTypographyChanges() throws {
        let suite = "markdown-freeze-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(MarkdownPreviewStyle.document.rawValue, forKey: MarkdownPreviewStyle.storageKey)
        var text = "# Review\n\n" + MarkdownTableFixtures.table(rows: 5, columns: 4)
            + "\n\n## Findings\n\n" + MarkdownTableFixtures.table(rows: 58, columns: 3)
        XCTAssertFalse(MarkdownPreviewLayout.buildsWholeDocument(text), "This test is about the lazy layout")
        // Local reproduction only; CI always uses the synthetic document above.
        if let path = ProcessInfo.processInfo.environment["WOOLOO_MARKDOWN_REPRO_FILE"] {
            guard path.hasPrefix("/") else {
                throw WorkspaceFileError.message("The reproduction document path must be absolute")
            }
            text = try String(contentsOfFile: path, encoding: .utf8)
        }
        let location = WorkspaceFileLocation(machine: nil, session: "wooloo-ui-test-markdown-freeze",
                                             workspaceID: "table-freeze", workspaceLabel: "Table freeze", root: "/private/tmp")
        let memory = PreviewScrollMemory()
        var typeScale = WoolooTypography()
        func preview(active: ControlActiveState) -> some View {
            MarkdownPreviewView(text: text, path: "review.md", location: location,
                                onOpenFile: { _ in }, scroll: memory)
                .equatable()
                .defaultAppStorage(defaults)
                .environment(\.controlActiveState, active)
                .preferredColorScheme(.dark)
                .environment(\.woolooTheme, WoolooTheme.named(WoolooTheme.fallbackID)!)
                .environment(\.woolooTypography, typeScale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        let host = NSHostingView(rootView: preview(active: .key))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.close() }
        window.title = "Markdown scroll regression"
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        func wheel(_ delta: Int32, phase: Int64 = 0, momentum: Int64 = 0) throws {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                              wheel1: delta, wheel2: 0, wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            let liveScroll = try XCTUnwrap(markdownScrollView(in: host))
            liveScroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            host.layoutSubtreeIfNeeded()
        }
        // Mouse wheels can send a stream without gesture phases. Exercise the tall
        // Document viewport from the incident before resizing or changing focus.
        window.setContentSize(NSSize(width: 1201, height: 1502))
        host.layoutSubtreeIfNeeded()
        let initialScroll = try XCTUnwrap(markdownScrollView(in: host))
        let initialY = initialScroll.documentVisibleRect.minY
        for _ in 0..<80 { try wheel(-8) }
        XCTAssertGreaterThan(initialScroll.documentVisibleRect.minY, initialY + 200)
        for _ in 0..<80 { try wheel(8) }

        for width in [449.0, 780.5] {
            window.setContentSize(NSSize(width: width, height: 320))
            for delta: Int32 in [-50, 50, -50, 50] {
                let scroll = try XCTUnwrap(markdownScrollView(in: host))
                let start = scroll.documentVisibleRect.minY
                let canScrollDown = start + 500 < (scroll.documentView?.bounds.height ?? 0) - scroll.bounds.height
                try wheel(delta, phase: 1)
                for step in 0..<80 {
                    if step % 20 == 0 {
                        typeScale.base = step.isMultiple(of: 40) ? 13 : 17
                        host.rootView = preview(active: step.isMultiple(of: 40) ? .key : .inactive)
                    }
                    try wheel(delta, phase: 2)
                }
                try wheel(0, phase: 4)
                try wheel(delta, momentum: 1)
                for _ in 0..<80 { try wheel(delta, momentum: 2) }
                try wheel(0, momentum: 3)
                if delta < 0 && canScrollDown {
                    let liveScroll = try XCTUnwrap(markdownScrollView(in: host))
                    // Changing typography can shrink the document during the gesture.
                    // Reaching its new bottom is also a successful downward scroll.
                    let bottom = try XCTUnwrap(liveScroll.documentView).bounds.maxY - liveScroll.documentVisibleRect.height
                    XCTAssertGreaterThanOrEqual(liveScroll.documentVisibleRect.minY + 1, min(start + 200, bottom),
                                         "Scrolling must advance within the table instead of retargeting its top")
                }
            }
        }
        XCTAssertNotNil(memory.shownMarkdownBlock, "Scrolling must still remember the visible block")
    }

    /// A preview froze as a table reached the top: a lazy stack kept guessing new heights for the blocks
    /// it had not built. The document's height must be the real one from the start, whatever is scrolled.
    func testScrollingPastATableNeverChangesTheDocumentsHeight() throws {
        let text = "# Results\n\nBranch, base and the proposal they come from.\n\n## Summary\n\n"
            + MarkdownTableFixtures.table(rows: 16, columns: 5) + "\n\n> A note that wraps.\n\n## Changes\n\n"
            + MarkdownTableFixtures.paragraphs(6)
        XCTAssertTrue(MarkdownPreviewLayout.buildsWholeDocument(text))
        for style in [MarkdownPreviewStyle.theme, .document] {
            let memory = PreviewScrollMemory()
            let (window, scroll) = try openPreview(of: text, style: style, memory: memory)
            defer { window.close() }
            let height = try XCTUnwrap(scroll.documentView).bounds.height
            XCTAssertGreaterThan(height, 1000, "The table must be laid out for this check to mean anything")
            var blocks: Set<Int> = [], heights: Set<CGFloat> = []
            for _ in 0..<60 {
                let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                  wheel1: -9, wheel2: 0, wheel3: 0))
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
                RunLoop.main.run(until: Date().addingTimeInterval(0.004))
                heights.insert(try XCTUnwrap(scroll.documentView).bounds.height)
                if let block = memory.shownMarkdownBlock { blocks.insert(block.index) }
            }
            XCTAssertTrue(blocks.contains(3), "\(style): the table must have reached the top, not only \(blocks.sorted())")
            XCTAssertEqual(heights, [height], "\(style): scrolling must not change the height")
        }
    }

    /// A tab shown again starts at the block it was left at, whichever way its blocks are laid out.
    func testAPreviewOpensAtTheBlockItWasLeftAt() throws {
        for count in [60, 240] {
            // The diagram is drawn after the preview opens, and pushes down what is below it.
            let text = "```mermaid\ngraph TD\nA-->B\nB-->C\nC-->D\n```\n\n" + MarkdownTableFixtures.paragraphs(count)
            XCTAssertEqual(MarkdownPreviewLayout.buildsWholeDocument(text), count == 60)
            let memory = PreviewScrollMemory()
            memory.setMarkdownBlock(MarkdownBlockAnchor(index: 30), in: text)
            let (window, scroll) = try openPreview(of: text, style: .document, memory: memory)
            defer { window.close() }
            XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 500, "\(count) paragraphs")
            XCTAssertEqual(memory.shownMarkdownBlock?.index, 30, "\(count) paragraphs")
        }
    }

    /// An edit that takes the document past the limit, or back, swaps the layout under the reader.
    func testAnEditThatChangesTheLayoutKeepsThePlace() throws {
        let small = MarkdownTableFixtures.paragraphs(90), large = MarkdownTableFixtures.paragraphs(110)
        XCTAssertTrue(MarkdownPreviewLayout.buildsWholeDocument(small))
        XCTAssertFalse(MarkdownPreviewLayout.buildsWholeDocument(large))
        for (before, after) in [(small, large), (large, small)] {
            let memory = PreviewScrollMemory()
            memory.setMarkdownBlock(MarkdownBlockAnchor(index: 30), in: before)
            let (window, scroll) = try openPreview(of: before, edited: after, style: .document, memory: memory)
            defer { window.close() }
            let block = try XCTUnwrap(memory.shownMarkdownBlock).index
            XCTAssertEqual(Double(block), 30, accuracy: 1, "to \(after == large ? "lazy" : "plain")")
            XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 500, "to \(after == large ? "lazy" : "plain")")
        }
    }

    func testOnlyLargeDocumentsBuildTheirBlocksLazily() {
        let byte = "a", cell = "|"
        XCTAssertTrue(MarkdownPreviewLayout.buildsWholeDocument(""))
        XCTAssertTrue(MarkdownPreviewLayout.buildsWholeDocument(String(repeating: byte, count: MarkdownPreviewLayout.maxBytes)))
        XCTAssertFalse(MarkdownPreviewLayout.buildsWholeDocument(String(repeating: byte, count: MarkdownPreviewLayout.maxBytes + 1)))
        XCTAssertTrue(MarkdownPreviewLayout.buildsWholeDocument(String(repeating: cell, count: MarkdownPreviewLayout.maxCells)))
        XCTAssertFalse(MarkdownPreviewLayout.buildsWholeDocument(String(repeating: cell, count: MarkdownPreviewLayout.maxCells + 1)))
    }

    /// Opens a preview of `text`, then changes it to `edited` as typing beside it does.
    private func openPreview(of text: String, edited: String? = nil, style: MarkdownPreviewStyle,
                             memory: PreviewScrollMemory) throws -> (NSWindow, NSScrollView) {
        let suite = "markdown-layout-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set(style.rawValue, forKey: MarkdownPreviewStyle.storageKey)
        let location = WorkspaceFileLocation(machine: nil, session: "wooloo-perf", workspaceID: "layout",
                                             workspaceLabel: "Layout", root: "/private/tmp")
        func preview(_ text: String) -> some View {
            MarkdownPreviewView(text: text, path: "layout.md", location: location, onOpenFile: { _ in }, scroll: memory)
                .defaultAppStorage(defaults)
                .environment(\.woolooTheme, WoolooTheme.named(WoolooTheme.fallbackID)!)
                .environment(\.woolooTypography, WoolooTypography())
                .frame(width: 931, height: 600)
        }
        let host = NSHostingView(rootView: preview(text))
        host.frame = NSRect(x: 0, y: 0, width: 931, height: 600)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        if let edited {
            host.rootView = preview(edited)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        return (window, try XCTUnwrap(markdownScrollView(in: host)))
    }

    func testDifferentShapeStylesAreNotEqual() {
        let red = AnyShapeStyle(SwiftUI.Color.red)
        let blue = AnyShapeStyle(SwiftUI.Color.blue)
        let copy = red
        XCTAssertEqual(red, copy)
        XCTAssertNotEqual(red, blue, "A different style must invalidate the renderer's environment")
    }

    func testFindScrollsToATableOutsideTheInitialViewport() throws {
        // The second is long enough that its blocks are built lazily.
        for count in [80, 240] { try checkFindReachesATable(after: count) }
    }

    private func checkFindReachesATable(after count: Int) throws {
        let text = MarkdownTableFixtures.paragraphs(count) + "\n\n| Target | Value |\n| --- | --- |\n| NeedleAtTheEnd | 42 |"
        XCTAssertEqual(MarkdownPreviewLayout.buildsWholeDocument(text), count == 80)
        let find = DocumentFindModel()
        find.open(replace: false, query: "NeedleAtTheEnd")
        find.update(text: text, target: .preview, anchor: nil)
        let block = try XCTUnwrap(find.previewMatches.first?.block)
        let location = WorkspaceFileLocation(machine: nil, session: "wooloo-perf", workspaceID: "find-table",
                                             workspaceLabel: "Find table", root: "/private/tmp")
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: MarkdownPreviewStyle.storageKey)
        defer { defaults.set(saved, forKey: MarkdownPreviewStyle.storageKey) }
        for style in [MarkdownPreviewStyle.theme, .document] {
            defaults.set(style.rawValue, forKey: MarkdownPreviewStyle.storageKey)
            func preview(focus: MarkdownFindFocus?) -> some View {
                MarkdownPreviewView(text: text, path: "table.md", location: location, onOpenFile: { _ in }, focus: focus)
                    .environment(\.woolooTheme, WoolooTheme.named(WoolooTheme.fallbackID)!)
                    .environment(\.woolooTypography, WoolooTypography())
                    .frame(width: 1000, height: 500)
            }
            let host = NSHostingView(rootView: preview(focus: nil))
            host.frame = NSRect(x: 0, y: 0, width: 1000, height: 500)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let scroll = try XCTUnwrap(markdownScrollView(in: host))
            let start = scroll.documentVisibleRect.minY
            host.rootView = preview(focus: MarkdownFindFocus(block: block, match: 0))
            let deadline = Date().addingTimeInterval(3)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                host.layoutSubtreeIfNeeded()
            } while (scroll.documentVisibleRect.maxY < (scroll.documentView?.bounds.height ?? 0) - 300)
                && Date() < deadline
            XCTAssertGreaterThan(scroll.documentVisibleRect.minY, start + 800, "\(style) find must reveal the offscreen table")
            let document = try XCTUnwrap(scroll.documentView)
            XCTAssertGreaterThan(scroll.documentVisibleRect.maxY, document.bounds.height - 600,
                                 "Find must reach the last block, not just scroll partway")
        }
    }

}

@MainActor
private func markdownScrollView(in view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView { return scroll }
    return view.subviews.lazy.compactMap { markdownScrollView(in: $0) }.first
}
