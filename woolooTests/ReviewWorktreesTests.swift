import XCTest
@testable import wooloo

final class ReviewWorktreesTests: XCTestCase {
    private func listed(_ path: String, _ branch: String?, bare: Bool = false, prunable: Bool = false) -> ReviewWorktrees.Listed {
        .init(path: path, branch: branch, isBare: bare, isPrunable: prunable)
    }

    func testTheCheckoutIsFirstEvenWhenNothingElseBelongs() {
        let entries = ReviewWorktrees.entries(.init(checkout: "/work/app", listed: [listed("/work/app", "main")]))
        XCTAssertEqual(entries.map(\.path), ["/work/app"])
        XCTAssertTrue(entries[0].isCheckout)
        XCTAssertEqual(entries[0].label, "main")
    }

    func testARoleWorktreeIsLabelledWithTheRoleAndAnUnrelatedOneIsLeftOut() {
        let entries = ReviewWorktrees.entries(.init(
            checkout: "/work/app",
            listed: [listed("/work/app", "main"), listed("/work/app-a", "feat/a"), listed("/work/other", "x")],
            roles: [(name: "dev", path: "/work/app-a/")]))
        XCTAssertEqual(entries.map(\.path), ["/work/app", "/work/app-a"])
        XCTAssertEqual(entries[1].label, "dev")
        XCTAssertEqual(entries[1].branch, "feat/a")
    }

    func testAPaneInAWorktreeOffersItWithItsAgentAndState() {
        let entries = ReviewWorktrees.entries(.init(
            checkout: "/work/app",
            listed: [listed("/work/app", "main"), listed("/work/app-b", "feat/b")],
            panes: [.init(cwd: "/work/app-b/src", agent: "claude", agentStatus: "working")]))
        XCTAssertEqual(entries.map(\.label), ["main", "claude"])
        XCTAssertEqual(entries[1].agentStatus, "working")
    }

    func testANestedWorktreeTakesThePaneOfTheInnermost() {
        let entries = ReviewWorktrees.entries(.init(
            checkout: "/work/app",
            listed: [listed("/work/app", "main"), listed("/work/app/.wt/inner", "inner")],
            panes: [.init(cwd: "/work/app/.wt/inner/lib", agent: "codex", agentStatus: "idle")]))
        XCTAssertEqual(entries.map(\.path), ["/work/app", "/work/app/.wt/inner"])
        XCTAssertNil(entries[0].agentStatus, "The outer checkout does not get the pane")
        XCTAssertEqual(entries[1].agentStatus, "idle")
    }

    func testBareAndPrunableWorktreesAreNotOffered() {
        let entries = ReviewWorktrees.entries(.init(
            checkout: "/work/app",
            listed: [listed("/work/app", "main"), listed("/work/bare", nil, bare: true), listed("/work/gone", "g", prunable: true)],
            roles: [(name: "a", path: "/work/bare"), (name: "b", path: "/work/gone")]))
        XCTAssertEqual(entries.map(\.path), ["/work/app"])
    }

    func testRolesKeepTheCrewOrderAndTheRestFollowByPath() {
        let entries = ReviewWorktrees.entries(.init(
            checkout: "/w/app",
            listed: [listed("/w/app", "main"), listed("/w/z", "z"), listed("/w/a", "a"), listed("/w/m", "m")],
            roles: [(name: "second", path: "/w/z"), (name: "first", path: "/w/m")],
            panes: [.init(cwd: "/w/a", agent: nil, agentStatus: nil)]))
        XCTAssertEqual(entries.map(\.path), ["/w/app", "/w/z", "/w/m", "/w/a"])
    }

    func testThePaneWithoutACwdIsIgnoredAndAPathPrefixIsNotInside() {
        XCTAssertTrue(ReviewWorktrees.contains("/w/app", "/w/app/src"))
        XCTAssertFalse(ReviewWorktrees.contains("/w/app", "/w/application"))
        let entries = ReviewWorktrees.entries(.init(
            checkout: "/w/app", listed: [listed("/w/app", "main"), listed("/w/app2", "b")],
            panes: [.init(cwd: nil, agent: "x", agentStatus: nil), .init(cwd: "/w/application", agent: "y", agentStatus: nil)]))
        XCTAssertEqual(entries.count, 1)
    }
}
