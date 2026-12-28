import SwiftUI
import XCTest
@testable import wooloo

/// Repositories for the pictures of the graph and the tests of its list, at 2024-03-15 12:00 UTC.
enum HistoryFixture {
    static let now = Date(timeIntervalSince1970: 1_710_504_000)
    static let space = WorkspaceFileLocation(machine: nil, session: "test", workspaceID: "repo", workspaceLabel: "repo", root: "/repo")

    static func commit(_ id: String, _ parent: String?, _ subject: String, minutes: Int, merging: String? = nil) -> HistoryCommit {
        HistoryCommit(id: id, shortHash: id, parents: [parent, merging].compactMap { $0 }, subject: subject, author: "Ada Lovelace",
                      date: now.addingTimeInterval(Double(-minutes * 60)))
    }

    private static let landed = ["Release 0.6.1: version and notes (#600)", "Terminal: the panes of a tab open together (#599)",
                                 "Tests: one that could hang, and the slow list with real times (#598)", "Docs: the crew's pages (#588)",
                                 "Search: results keep their place while a file is saved (#587)", "⌘F works in a terminal running Claude (#586)",
                                 "Explorer: the commit box only where the changes are (#585)", "Themes: text in a state colour reads on every ground (#584)",
                                 "Release 0.6.0 (#572)", "Crew: resume the sessions it recorded (#571)"]

    /// The base alone: `commits` of them, the newest an hour old. `extra` puts that many more on top.
    static func base(commits: Int = 10, extra: Int = 0) -> HistoryReading {
        var reading = HistoryReading()
        reading.signature = "\(commits)-\(extra)"
        reading.base = HistoryBase(name: "origin/main", branch: Data("main".utf8), isHead: false)
        (reading.mainLimit, reading.workLimit) = (200, 200)
        reading.checkout = "/repo"
        reading.repository = "/repo"
        reading.main = (-extra..<commits).map { index in
            commit("m\(index)", index == commits - 1 ? nil : "m\(index + 1)", index < 0 ? "New on main \(-index)" : landed[index % landed.count],
                   minutes: index < 0 ? 50 + index : 60 + index * index * 40)
        }
        return reading
    }

    /// The Space's own branch, one stacked on it, one squashed into the base, one with a long name and one that has just started.
    static func work(commits: Int = 10, extra: Int = 0) -> HistoryReading {
        var reading = base(commits: commits, extra: extra)
        reading.signature += "-work"
        reading.work = [
            commit("a3", "a2", "Detect the question screen of Codex 0.60", minutes: 4),
            commit("s1", "a3", "Next waiting agent: a shortcut", minutes: 12),
            commit("a2", "a1", "Record the prompts of Codex 0.60", minutes: 22),
            commit("l1", "m2", "Restart a role on a remote host without losing its session", minutes: 65),
            commit("a1", "m0", "Agent state: one rule for a question", minutes: 75),
            commit("l2", "l1", "Merge remote-tracking branch 'origin/main'", minutes: 50, merging: "m1"),
            commit("d2", "d1", "Say what a role may do", minutes: 500),
            commit("d1", "m5", "The crew's pages", minutes: 600),
        ].sorted { $0.date > $1.date }
        reading.worktrees = [("/repo", "a3", "fix/497-agent-questions"), ("/work/dev-2", "s1", "feature/next-waiting"),
                             ("/work/dev", "l2", "crew/440-restart-a-role-on-a-remote-host-with-its-session"), ("/work/new", "m0", "docs/site")]
            .map { HistoryWorktree(path: $0.0, head: $0.1, branch: Data($0.2.utf8)) }
        reading.branches = [("fix/497-agent-questions", "a3", true), ("feature/next-waiting", "s1", false),
                            ("crew/440-restart-a-role-on-a-remote-host-with-its-session", "l2", true), ("docs/crew-pages", "d2", true)]
            .map { HistoryBranch(name: Data($0.0.utf8), head: $0.1, hasUpstream: $0.2) }
        reading.branchCount = 6
        reading.unpushed = ["a3", "a2", "s1"]
        return reading
    }

    static let pictures = [("alone", base()), ("work", work())]
    static let panes = [ReviewWorktrees.Pane(cwd: "/repo/wooloo", agent: "dev-1", agentStatus: "blocked"),
                        .init(cwd: "/work/dev-2", agent: "dev-2", agentStatus: "working"),
                        .init(cwd: "/work/dev", agent: "restart-dev", agentStatus: "idle"),
                        .init(cwd: "/work/new", agent: "writer", agentStatus: "done")]

    @MainActor
    static func panel(_ model: WorkspaceHistoryModel) -> some View {
        WorkspaceRepositoryView(location: space, refreshVersion: 0, onChange: {}, onNewSpace: nil, onOpenCommitFile: { _, _, _ in },
                                historyPath: .constant(nil), history: model, panes: panes, selectedCommit: .constant(nil))
    }

    /// `docs/crew-pages` is the base's #588.
    static func patches(_ question: HistoryMerged.Question) -> HistoryPatches {
        var patches = HistoryPatches()
        for commit in question.forward { patches.forward[commit.id] = commit.id == "m3" ? "same" : "" }
        for commit in question.reverse { patches.reverse[commit.id] = "" }
        for branch in question.branches { patches.branches[branch] = branch.tip == "d2" ? "same" : "" }
        for pair in question.exact { patches.exact[pair] = true }
        return patches
    }

    /// A model that shows `reading` and whatever `replace` puts in its place.
    @MainActor
    static func model(_ reading: HistoryReading) -> (model: WorkspaceHistoryModel, replace: (HistoryReading) -> Void) {
        let current = Locked(reading)
        let model = WorkspaceHistoryModel(read: { _, request in
            let reading = current.value
            return .success(.init(graph: request.signature == reading.signature ? nil : HistoryGraph(reading)))
        }, readPatches: { _, question in patches(question) })
        return (model, { current.value = $0 })
    }
}

/// The list in a window. Its pictures are in `ViewSnapshotTests`.
@MainActor
final class WorkspaceHistoryViewTests: XCTestCase {
    private struct Host: View {
        let model: WorkspaceHistoryModel
        @FocusState private var focus: WorkspaceHistoryFocus?

        var body: some View {
            WorkspaceHistoryView(location: HistoryFixture.space, refresh: "", model: model, focus: $focus) { _ in }
                .environment(\.woolooTheme, WoolooTheme.named(WoolooTheme.fallbackID)!)
                .environment(\.woolooTypography, WoolooTypography())
        }
    }

    private var window: NSWindow!
    private let rowHeight = WoolooTypography().metric(23)

    override func tearDown() async throws { window?.close() }

    private func show(_ model: WorkspaceHistoryModel) throws -> NSScrollView {
        let host = NSHostingView(rootView: Host(model: model).frame(width: 244, height: 300))
        host.frame = NSRect(x: 0, y: 0, width: 244, height: 300)
        window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        settle()
        return try XCTUnwrap(Self.scrollView(in: host))
    }

    private func settle(_ seconds: TimeInterval = 0.6) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let found = view as? NSScrollView { return found }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    /// Commits that arrive above what a person is reading don't move it.
    func testARefreshKeepsTheRowsInPlace() throws {
        let (model, replace) = HistoryFixture.model(HistoryFixture.base(commits: 60))
        let list = try show(model)
        XCTAssertEqual(model.rows.count, 61)
        list.contentView.scroll(to: NSPoint(x: 0, y: rowHeight * 20 + 4))
        list.reflectScrolledClipView(list.contentView)
        settle()
        let before = list.contentView.bounds.minY
        XCTAssertGreaterThan(before, rowHeight * 15)

        replace(HistoryFixture.base(commits: 60, extra: 5))
        model.refresh(at: HistoryFixture.space)
        settle()
        XCTAssertEqual(model.rows.count, 66)
        XCTAssertEqual(list.contentView.bounds.minY - before, rowHeight * 5, accuracy: rowHeight / 2)
    }

    /// At the top, new commits show.
    func testAtTheTopTheNewCommitsShow() throws {
        let (model, replace) = HistoryFixture.model(HistoryFixture.base(commits: 60))
        let list = try show(model)
        let before = list.contentView.bounds.minY
        replace(HistoryFixture.base(commits: 60, extra: 5))
        model.refresh(at: HistoryFixture.space)
        settle()
        XCTAssertEqual(model.rows.count, 66)
        XCTAssertEqual(list.contentView.bounds.minY, before, accuracy: rowHeight / 2)
    }

    /// It opens at the Space's own branch, wherever that left the base.
    func testItOpensAtTheSpacesBranch() throws {
        var reading = HistoryFixture.base(commits: 120)
        reading.work = [HistoryFixture.commit("w", "m90", "Old work", minutes: 5)]
        reading.worktrees = [HistoryWorktree(path: "/repo", head: "w", branch: Data("old".utf8))]
        reading.branches = [HistoryBranch(name: Data("old".utf8), head: "w", hasUpstream: false)]
        for index in 0..<20 {
            reading.work.append(HistoryFixture.commit("o\(index)", "m\(index * 2)", "Other", minutes: 9))
            reading.branches.append(HistoryBranch(name: Data("other-\(index)".utf8), head: "o\(index)", hasUpstream: false))
        }
        let model = HistoryFixture.model(reading).model
        let list = try show(model)
        let index = try XCTUnwrap(model.rows.firstIndex { $0.id == model.currentHeader })
        XCTAssertGreaterThan(index, 60)
        let top = list.contentView.bounds.minY
        XCTAssertLessThanOrEqual(top, CGFloat(index) * rowHeight + 4 + rowHeight / 2)
        XCTAssertGreaterThan(top + 300, CGFloat(index + 1) * rowHeight)
    }

    /// TEMPORARY: keeps the pictures in the result bundle, to be looked at without a Mac.
    func testPrintPictures() throws {
        let saved = WorkspaceCommit.now
        WorkspaceCommit.now = { HistoryFixture.now }
        defer { WorkspaceCommit.now = saved }
        for (state, reading) in HistoryFixture.pictures {
            for width in [200, 244] {
                for id in [WoolooTheme.fallbackID, "catppuccin-latte"] {
                    let theme = try XCTUnwrap(WoolooTheme.named(id))
                    let model = HistoryFixture.model(reading).model
                    let size = NSSize(width: width, height: 640)
                    let host = NSHostingView(rootView: HistoryFixture.panel(model).environment(\.woolooTheme, theme)
                        .environment(\.woolooTypography, WoolooTypography()).preferredColorScheme(theme.colorScheme)
                        .frame(width: size.width, height: size.height))
                    host.frame = NSRect(origin: .zero, size: size)
                    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
                    window.contentView = host
                    settle(1.5)
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                                   uniformTypeIdentifier: "public.png")
                    attachment.name = "\(state)-\(width)-\(id)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    window.close()
                }
            }
        }
        XCTFail("TEMPORARY: a failure uploads the result bundle with the pictures")
    }
}
