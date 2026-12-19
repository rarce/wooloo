import XCTest
@testable import wooloo

/// What reaches a review as a change: the file events of the worktree, minus the ignored folders and the nested
/// worktrees (epic #385, #390).
@MainActor
final class ReviewLiveUpdatesTests: XCTestCase {
    private let root = "/w/app"
    private let git = ["/w/app/.git"]

    private func makeUpdates() -> (ReviewLiveUpdates, () -> [[String]?]) {
        let location = WorkspaceFileLocation(machine: nil, session: "s", workspaceID: "w", workspaceLabel: "app", root: root)
        let updates = ReviewLiveUpdates(location: location)
        updates.isVisible = true
        updates.quietFolders = ["node_modules", ".worktrees/agent"]
        var calls: [[String]?] = []
        updates.onChange = { calls.append($0) }
        return (updates, { calls })
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(700)) }

    func testEventsUnderAnIgnoredFolderOrANestedWorktreeDoNotFire() async {
        let (updates, calls) = makeUpdates()
        updates.handle([.init(path: "/w/app/node_modules/x/y.js", requiresRescan: false),
                        .init(path: "/w/app/.worktrees/agent/src/a.swift", requiresRescan: false)], root: root, gitPaths: git)
        await settle()
        XCTAssertEqual(calls().count, 0)
    }

    func testAnEventOnTheFolderItselfOrANestedGitStillFiresAndKeepsOnlyTheRelevantPaths() async {
        let (updates, calls) = makeUpdates()
        updates.handle([.init(path: "/w/app/node_modules/x/y.js", requiresRescan: false),
                        .init(path: "/w/app/src/a.swift", requiresRescan: false),
                        .init(path: "/w/app/.worktrees/agent/.git", requiresRescan: false)], root: root, gitPaths: git)
        await settle()
        XCTAssertEqual(calls().count, 1)
        XCTAssertEqual(Set(calls().first.flatMap { $0 } ?? []), ["src/a.swift", ".worktrees/agent/.git"],
                       "The ignored folder's path is not carried")
    }

    func testAGitIndexChangeMeansEveryFileMayHaveChanged() async {
        let (updates, calls) = makeUpdates()
        updates.handle([.init(path: "/w/app/.git/index", requiresRescan: false)], root: root, gitPaths: git)
        await settle()
        XCTAssertEqual(calls().count, 1)
        XCTAssertNil(calls().first ?? [], "nil paths: rescan everything")
    }

    func testNothingIsReadWhileHiddenAndTheEventsWaitForTheTabToShow() async {
        let (updates, calls) = makeUpdates()
        updates.isVisible = false
        updates.handle([.init(path: "/w/app/src/a.swift", requiresRescan: false)], root: root, gitPaths: git)
        await settle()
        XCTAssertEqual(calls().count, 0)
        updates.isVisible = true
        XCTAssertEqual(calls().count, 1, "One refresh when shown again")
    }
}
