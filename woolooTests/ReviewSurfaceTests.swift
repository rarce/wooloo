import SwiftUI
import XCTest
@testable import wooloo

/// A review session over a disposable repository: what it lists, how it keeps the viewed marks and what it
/// does with a scope change. The table is not hosted; the session is what the surface shows.
@MainActor
final class ReviewSurfaceTests: XCTestCase {
    private var sandbox: WorkspaceGitSandbox!
    private var repo: WorkspaceFileLocation!
    private var viewedFile: ReviewViewedFile!
    private var viewedDirectory: URL!

    override func setUpWithError() throws {
        sandbox = try WorkspaceGitSandbox()
        repo = try sandbox.repository("repo", files: ["a.txt": "one\n", "b.txt": "two\n"])
        try sandbox.write(["a.txt": "uno\n", "new.txt": "n\n"], in: "repo")
        viewedDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("review-viewed-\(UUID().uuidString)")
        viewedFile = ReviewViewedFile(url: viewedDirectory.appendingPathComponent("review-viewed.json"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: viewedDirectory)
        sandbox.tearDown()
    }

    private func session() -> ReviewSession { ReviewSession(location: repo, viewedFile: viewedFile) }

    /// The review as the window shows it, drawn at `size`.
    private func drawn(_ session: ReviewSession, label: String, size: NSSize, typography: WoolooTypography,
                       theme: WoolooTheme) throws -> NSBitmapImageRep {
        let suite = "review-surface-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let entry = ReviewWorktreeEntry(path: ReviewWorktrees.normalized(session.root), label: label, branch: nil, agentStatus: nil, isCheckout: true)
        let host = NSHostingView(rootView: ReviewSurfaceView(session: session, worktrees: [entry])
            .defaultAppStorage(defaults)
            .environment(\.woolooTheme, theme).environment(\.woolooTypography, typography)
            .preferredColorScheme(theme.colorScheme)
            .frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        window.contentView = host
        defer { window.close() }
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    /// #583: nothing of the toolbar is cut by the edge, from the narrowest main area (360 pt, or 400 at the smallest window
    /// with the sidebars as they come) to a wide one, at the largest text too: its margins stay empty.
    func testTheToolbarIsNeverCutByTheEdge() async throws {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        let theme = try XCTUnwrap(WoolooTheme.named(WoolooTheme.fallbackID))
        for base in [13.0, 17.0] {
            let typography = WoolooTypography(base: base)
            for width in [360.0, 400, 550, 740, 1000, 1400] {
                let image = try drawn(session, label: "feature/listening-ports-of-a-space-and-their-forwards",
                                      size: NSSize(width: width, height: 200), typography: typography, theme: theme)
                let scale = Double(image.pixelsWide) / width
                let ground = try XCTUnwrap(image.colorAt(x: 0, y: 0))
                var stray = 0
                for y in 0..<Int((typography.metric(34) - 1) * scale) {
                    for x in 0..<Int(8 * scale) {
                        for column in [x, image.pixelsWide - 1 - x] where image.colorAt(x: column, y: y) != ground { stray += 1 }
                    }
                }
                XCTAssertEqual(stray, 0, "\(width) pt, text \(base)")
            }
        }
        session.close()
    }

    /// The toolbar chooses its step by a width it works out, so that must not be less than what the row takes, or its ends are
    /// cut; nor much more, or it gives up its parts with room to spare.
    func testTheToolbarsWidthIsNeverUnderestimated() async throws {
        let session = session()
        session.open()
        for scope in [ReviewScope.unstaged, .staged, .all] {
            session.select(scope)
            await waitUntil("listing \(scope)") { !session.isLoading && (scope == .staged || !session.state.files.isEmpty) }
            for label in ["main", "feature/listening-ports", "feature/listening-ports-of-a-space-and-their-forwards", "WWWWWWWW", "日本語のブランチ"] {
                let entry = ReviewWorktreeEntry(path: ReviewWorktrees.normalized(session.root), label: label, branch: nil,
                                                agentStatus: nil, isCheckout: true)
                let view = ReviewSurfaceView(session: session, worktrees: [entry])
                for size in [11.0, 13, 17] {
                    for fit in ReviewToolbar.Fit.allCases {
                        let row = NSHostingView(rootView: view.headerRow(fit).font(.system(size: size)).fixedSize()).fittingSize.width
                        let expected = view.toolbar.width(fit, text: size)
                        XCTAssertGreaterThanOrEqual(expected, row, "\(scope), \(label), text \(size), \(fit)")
                        if size == 13 { XCTAssertLessThan(expected, row + 40, "\(scope), \(label), \(fit)") }
                    }
                }
            }
        }
        session.close()
    }

    /// The toolbar's layout ends at every width, in every scope: with `ViewThatFits` over its controls it went on for ever at
    /// some of them, which hangs the window. That can't fail an assertion, so a watchdog ends the process and names the place.
    func testTheToolbarsLayoutEndsAtEveryWidth() async throws {
        try sandbox.write(Dictionary(uniqueKeysWithValues: (0..<12).map { (String(format: "file%02d.txt", $0), "n\n") }), in: "repo")
        let watchdog = LayoutWatchdog(seconds: 30)
        defer { watchdog.stop() }
        for scope in [ReviewScope.unstaged, .staged, .all] {
            let session = session()
            session.open()
            session.select(scope)
            await waitUntil("listing \(scope)") { !session.isLoading && (scope == .staged || !session.state.files.isEmpty) }
            for (label, base) in [("feature/listening-ports", 13.0), ("feature/listening-ports", 11),
                                  ("feature/listening-ports-of-a-space-and-their-forwards", 13)] {
                let entry = ReviewWorktreeEntry(path: ReviewWorktrees.normalized(session.root), label: label, branch: nil,
                                                agentStatus: nil, isCheckout: true)
                let host = NSHostingView(rootView: ReviewSurfaceView(session: session, worktrees: [entry])
                    .environment(\.woolooTypography, WoolooTypography(base: base)))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 200), styleMask: .borderless,
                                      backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                for width in Array(stride(from: 1000.0, through: 360, by: -10)) + [460, 700, 440, 1000] {
                    watchdog.now("\(scope), \(label), text \(base), \(width) pt")
                    window.setContentSize(NSSize(width: width, height: 200))
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.001))
                }
                window.close()
            }
            session.close()
        }
    }

    /// #583: the notes stay open while the toolbar gives up or takes back its parts, as it also does at one
    /// width when the position's text grows.
    func testTheNotesStayOpenWhenTheToolbarChangesItsFit() async throws {
        try sandbox.write(Dictionary(uniqueKeysWithValues: (0..<12).map { (String(format: "file%02d.txt", $0), "n\n") }), in: "repo")
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.files.count == 14 }
        let suite = "review-surface-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = NSHostingView(rootView: ReviewSurfaceView(session: session, worktrees: []).defaultAppStorage(defaults))
        // On no screen, but visible, as a popover needs.
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 1400, height: 300), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        func settle(_ seconds: Double = 0.15) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        try await settle(0.5)
        session.notesShown = true
        try await settle(0.5)
        XCTAssertTrue(session.notesShown, "the notes did not open")
        // Through every step of the toolbar and back, by the window's width.
        for width in [1200.0, 1000, 900, 800, 700, 600, 500, 400, 700, 1000, 1400] {
            window.setContentSize(NSSize(width: width, height: 300))
            try await settle()
            XCTAssertTrue(session.notesShown, "\(width) pt")
        }
        session.notesShown = false
        try await settle(0.5)
        session.close()
    }

    /// #584: the counts of the selected file are read on the theme's selection, with the keyboard in the list or not, and
    /// not on the system's accent or gray.
    func testTheFileListDrawsItsSelectionInTheThemesColor() async throws {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        func outline(in view: NSView) -> NSOutlineView? { (view as? NSOutlineView) ?? view.subviews.lazy.compactMap(outline).first }
        for id in ["catppuccin", "catppuccin-latte"] {
            let theme = try XCTUnwrap(WoolooTheme.named(id))
            // Beside a swatch of the expected fills, drawn the same way.
            let host = NSHostingView(rootView: HStack(spacing: 0) {
                ReviewFileList(session: session).frame(width: 300)
                ZStack { theme.sidebarBackground; theme.rowSelected }.frame(width: 20)
            }.environment(\.woolooTheme, theme).preferredColorScheme(theme.colorScheme).frame(height: 160))
            host.frame = NSRect(x: 0, y: 0, width: 320, height: 160)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let list = try XCTUnwrap(outline(in: host))
            list.selectRowIndexes([0], byExtendingSelection: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            for emphasized in [false, true] {
                let row = try XCTUnwrap(list.rowView(atRow: 0, makeIfNecessary: false))
                row.isEmphasized = emphasized
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
                func color(at place: CGPoint) throws -> NSColor {
                    try XCTUnwrap(bitmap.colorAt(x: Int(place.x * scale), y: Int(place.y * scale)))
                }
                // Between the name and the counts.
                let drawn = try color(at: host.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), from: row))
                let expected = try color(at: CGPoint(x: 310, y: 80))
                for channel in [\NSColor.redComponent, \.greenComponent, \.blueComponent] {
                    XCTAssertEqual(drawn[keyPath: channel], expected[keyPath: channel], accuracy: 0.01, "\(id), emphasized \(emphasized)")
                }
            }
        }
        session.close()
    }

    /// The over-limit read is the typed outcome, so the file is a placeholder from the case and not from its message.
    func testAPatchOverTheReadLimitMarksTheFileTooLarge() async throws {
        try sandbox.write(["a.txt": String(repeating: "0123456789abcdef\n", count: 130_000)], in: "repo")
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
        await waitUntil("marked") { session.state.entry("a.txt")?.kind == .tooLarge }
        XCTAssertEqual(session.state.load("a.txt"), .loaded, "it is a placeholder, not a failed read")
        session.close()
    }

    /// #397 (Mac pass): a deleted file's key names /dev/null on its new side; the session reads it by its own path.
    func testADeletedFileOnScreenIsKnownByItsPath() async throws {
        _ = try sandbox.sh("rm b.txt", in: "repo")
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.entry("b.txt") != nil }
        session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
        await waitUntil("read") { session.state.load("b.txt") == .loaded }
        let deleted = try XCTUnwrap(session.diff.files.first { $0.path == "b.txt" })
        XCTAssertFalse(deleted.hunks.isEmpty)
        session.visibleFilesChanged([deleted.key])
        XCTAssertEqual(session.visiblePaths, ["b.txt"])
        session.close()
    }

    func testASessionOpensOnTheFirstScopeWithChangesAndListsThem() async {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading }
        XCTAssertEqual(session.scope, .unstaged)
        XCTAssertEqual(session.state.files.map(\.path), ["a.txt", "new.txt"])
        session.close()
    }

    func testAScopeWithNothingStaysEmptyAndAChangeOfScopeReloads() async throws {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading }
        session.select(.staged)
        await waitUntil("staged is empty") { session.scope == .staged && session.state.files.isEmpty && !session.isLoading }
        session.select(.all)
        await waitUntil("all lists") { session.state.files.count == 2 }
        session.close()
    }

    func testViewedMarksSurviveANewSessionAndStopWhenTheFileChanges() async throws {
        let first = session()
        first.open()
        await waitUntil("listing") { !first.isLoading && !first.state.files.isEmpty }
        first.toggleViewed("a.txt")
        XCTAssertTrue(first.isViewed("a.txt"))
        XCTAssertEqual(first.summary.viewed, 1)
        first.close()

        let second = session()
        second.open()
        await waitUntil("listing") { !second.isLoading && !second.state.files.isEmpty }
        XCTAssertTrue(second.isViewed("a.txt"), "The mark is kept")
        XCTAssertFalse(second.isViewed("new.txt"))

        try sandbox.write(["a.txt": "dos\n"], in: "repo")
        second.refresh(manual: true)
        await waitUntil("edit seen") { !second.isViewed("a.txt") }
        second.close()
    }

    func testARefreshInAnEmptyRepositoryDirectoryReportsAnError() async throws {
        let plain = WorkspaceFileLocation(machine: nil, session: repo.session, workspaceID: repo.workspaceID,
                                          workspaceLabel: repo.workspaceLabel, root: NSTemporaryDirectory())
        let session = ReviewSession(location: plain)
        session.open()
        await waitUntil("error shown") { !session.isLoading }
        XCTAssertNotNil(session.error)
        session.close()
    }

    /// A change of scope, and back, forgets nothing that was reviewed.
    func testSwitchingScopeKeepsTheViewedMarks() async {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        session.toggleViewed("a.txt")
        session.select(.staged)
        await waitUntil("staged is empty") { session.scope == .staged && !session.isLoading && session.state.files.isEmpty }
        session.select(.unstaged)
        await waitUntil("unstaged lists again") { session.state.files.count == 2 }
        XCTAssertTrue(session.isViewed("a.txt"))
        ReviewViewedFile.flush()
        XCTAssertTrue(viewedFile.load().marks[session.root] != nil, "The marks are saved beside the session files")
        session.close()
    }

    /// A viewed toggle redraws marks only: the table keeps its revealed gaps and sides.
    func testAViewedToggleChangesTheInputsAndNotTheDiff() async {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        let (identity, revision, inputs) = (session.diffIdentity, session.diffRevision, session.inputsRevision)
        session.toggleViewed("a.txt")
        XCTAssertEqual(session.diffIdentity, identity)
        XCTAssertEqual(session.diffRevision, revision)
        XCTAssertEqual(session.inputsRevision, inputs + 1)
        session.close()
    }

    /// Ignore Whitespace reads every patch again with `-w`, and every file of such a patch carries the mark that
    /// turns the hunk and line actions off; turning it off reads them without.
    func testIgnoringWhitespaceReadsThePatchesAgainMarked() async {
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && !session.state.files.isEmpty }
        func loaded(_ path: String) -> DiffFile? { session.diff.files.first { $0.path == path && !$0.hunks.isEmpty } }
        session.visibleFilesChanged(Set(session.diff.files.map(\.key)))
        await waitUntil("patches") { loaded("a.txt") != nil && loaded("new.txt") != nil }
        XCTAssertEqual(session.diff.files.map(\.ignoresWhitespace), [false, false])

        session.toggleIgnoreWhitespace()
        XCTAssertTrue(session.options.ignoresWhitespace)
        await waitUntil("patches again, marked") { loaded("a.txt")?.ignoresWhitespace == true && loaded("new.txt")?.ignoresWhitespace == true }

        session.toggleIgnoreWhitespace()
        await waitUntil("patches again, unmarked") { loaded("a.txt")?.ignoresWhitespace == false && loaded("new.txt") != nil }
        XCTAssertFalse(session.options.ignoresWhitespace)
        session.close()
    }

    /// With Ignore Whitespace on, the notice says what `-w` hides: the summary counts it, the file that changed only
    /// in indentation is named, and its banner is on its header row; turning it off clears all three.
    func testIgnoringWhitespaceCountsWhatItHidesAndBannersTheFile() async throws {
        try sandbox.write(["b.txt": "  two\n"], in: "repo")
        let session = session()
        session.open()
        await waitUntil("listing") { !session.isLoading && session.state.files.map(\.path).contains("b.txt") }
        XCTAssertNil(session.whitespace.summary, "nothing is counted while whitespace is shown")
        func banner(_ path: String) -> String? {
            session.diff.files.first { $0.path == path }.flatMap { session.decorations.files[$0.key]?.banner }
        }
        XCTAssertNil(banner("b.txt"))

        session.toggleIgnoreWhitespace()
        await waitUntil("the count") { session.whitespace.summary == "1 whitespace-only change hidden" }
        XCTAssertTrue(session.whitespace.onlyWhitespace("b.txt"))
        XCTAssertFalse(session.whitespace.onlyWhitespace("a.txt"))
        XCTAssertEqual(banner("b.txt"), "1 whitespace-only change hidden")
        XCTAssertNil(banner("a.txt"))

        session.toggleIgnoreWhitespace()
        XCTAssertNil(session.whitespace.summary)
        await waitUntil("the banner goes") { banner("b.txt") == nil }
        session.close()
    }

    /// Two requests that arrive together make two reads in sequence, not two at once, and neither is lost.
    func testARefreshDuringARefreshIsQueuedNotStartedTwice() async {
        let session = session()
        session.open()
        session.refresh(manual: true)
        session.refresh(manual: true, paths: ["a.txt"])
        await waitUntil("listing") { !session.isLoading && session.state.files.count == 2 }
        session.close()
    }
}

/// Ends the process when the main thread stays at one place for too long.
private final class LayoutWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var place = "", since = Date(), stopped = false

    init(seconds: Double) {
        Thread.detachNewThread { [self] in
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                let (place, since, stopped) = lock.withLock { (self.place, self.since, self.stopped) }
                if stopped { return }
                if !place.isEmpty, Date().timeIntervalSince(since) > seconds { fatalError("The layout does not end: \(place)") }
            }
        }
    }

    func now(_ place: String) { lock.withLock { self.place = place; since = Date() } }
    func stop() { lock.withLock { stopped = true } }
}
