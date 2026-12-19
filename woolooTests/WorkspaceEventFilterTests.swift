import XCTest
@testable import wooloo

final class WorkspaceEventFilterTests: XCTestCase {
    private let root = "/w/app"
    private let git = ["/w/app/.git"]

    private func affects(_ paths: [String], rescan: Bool = false, quiet: @escaping (String) -> Bool = { _ in false }) -> Bool {
        WorkspaceEventFilter.affects(paths.map { .init(path: $0, requiresRescan: rescan) }, root: root, gitPaths: git, isQuiet: quiet)
    }

    func testAFileInTheWorktreeCounts() {
        XCTAssertTrue(affects(["/w/app/src/a.swift"]))
        XCTAssertTrue(affects(["/w/app"]))
    }

    func testAPathOutsideTheRootDoesNot() {
        XCTAssertFalse(affects(["/w/application/a.swift", "/elsewhere/x"]))
    }

    func testGitMetadataCountsExceptLocksObjectsAndLogs() {
        XCTAssertTrue(affects(["/w/app/.git/index"]))
        XCTAssertTrue(affects(["/w/app/.git/HEAD"]))
        XCTAssertTrue(affects(["/w/app/.git/refs/heads/main"]))
        XCTAssertFalse(affects(["/w/app/.git/index.lock"]))
        XCTAssertFalse(affects(["/w/app/.git/objects/ab/cdef"]))
        XCTAssertFalse(affects(["/w/app/.git/logs/HEAD"]))
    }

    func testAQuietFolderIsIgnoredButOneEventThatCountsStillRefreshes() {
        let quiet: (String) -> Bool = { $0.hasPrefix("node_modules/") }
        XCTAssertFalse(affects(["/w/app/node_modules/x/y.js", "/w/app/node_modules/z.js"], quiet: quiet))
        XCTAssertTrue(affects(["/w/app/node_modules/x/y.js", "/w/app/src/a.swift"], quiet: quiet))
    }

    func testARescanAlwaysRefreshes() {
        XCTAssertTrue(affects(["/elsewhere"], rescan: true))
    }
}
