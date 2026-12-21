import XCTest
@testable import wooloo

/// `ReviewRepositoryPaths` (#458): the one conversion between the paths a listing names, from the repository's top level,
/// and the paths from a Space's folder.
final class ReviewRepositoryPathsTests: XCTestCase {
    private let inFolder = ReviewRepositoryPaths(toplevel: "/work/repo", prefix: "app/")
    private let atTop = ReviewRepositoryPaths(toplevel: "/work/repo", prefix: "")
    private let space = WorkspaceFileLocation(machine: nil, session: "s", workspaceID: "w", workspaceLabel: "w", root: "/work/repo/app")

    func testAPathFromTheFolderIsListedUnderThePrefixAndComesBack() {
        XCTAssertEqual(inFolder.listed("x.swift"), "app/x.swift")
        XCTAssertEqual(inFolder.listed("src/y.swift"), "app/src/y.swift")
        XCTAssertEqual(inFolder.inSpace("app/x.swift"), "x.swift")
        XCTAssertEqual(inFolder.inSpace(inFolder.listed("src/y.swift")), "src/y.swift")
    }

    func testAFileOutsideTheFolderIsNotInTheSpace() {
        XCTAssertNil(inFolder.inSpace("top.txt"))
        XCTAssertNil(inFolder.inSpace("application/x.swift"), "a folder that only starts with the same letters")
        XCTAssertNil(inFolder.inSpace("app/"), "the folder itself is not a file of it")
    }

    func testAtTheTopEveryConversionIsTheIdentity() {
        XCTAssertTrue(atTop.isAtTop)
        XCTAssertEqual(atTop.listed("x.swift"), "x.swift")
        XCTAssertEqual(atTop.inSpace("x.swift"), "x.swift")
        XCTAssertEqual(atTop.topLocation(in: space), space)
        XCTAssertEqual(atTop.opening("x.swift", in: space).path, "x.swift")
        XCTAssertEqual(atTop.opening("x.swift", in: space).location, space)
    }

    func testThePrefixAlwaysEndsWithASlash() {
        XCTAssertEqual(ReviewRepositoryPaths(toplevel: "/r", prefix: "app").prefix, "app/")
        XCTAssertEqual(ReviewRepositoryPaths(toplevel: "/r", prefix: "a/b/").prefix, "a/b/")
    }

    func testOpeningAFileOfTheFolderUsesTheSpaceAndOneOutsideItTheTopLevel() {
        let inside = inFolder.opening("app/x.swift", in: space)
        XCTAssertEqual(inside.location, space, "the tab the explorer opens from the Space")
        XCTAssertEqual(inside.path, "x.swift")
        let outside = inFolder.opening("top.txt", in: space)
        XCTAssertEqual(outside.location.root, "/work/repo")
        XCTAssertEqual(outside.location.workspaceID, space.workspaceID)
        XCTAssertEqual(outside.path, "top.txt")
        XCTAssertEqual(inFolder.topLocation(in: space).root, "/work/repo")
    }

    func testTheRevParseAnswerIsParsed() {
        let found = ReviewRepositoryPaths.parse(Data("/work/repo\napp/\n".utf8))
        XCTAssertEqual(found, inFolder)
        XCTAssertEqual(ReviewRepositoryPaths.parse(Data("/work/repo\n\n".utf8)), atTop)
        XCTAssertNil(ReviewRepositoryPaths.parse(Data()))
        XCTAssertNil(ReviewRepositoryPaths.parse(Data("\napp/\n".utf8)))
        XCTAssertNil(ReviewRepositoryPaths.parse(Data("/work/repo".utf8)))
    }

    func testTheHashCacheForgetsWhatIsOutsideAFolder() {
        var cache = ReviewHashCache()
        for path in ["app/x.swift", "app/src/y.swift", "top.txt", "other/z.txt"] { cache.store("h-" + path, for: path, signature: "s") }
        cache.invalidate(outside: "app/")
        XCTAssertEqual(cache.hash(for: "app/x.swift", signature: "s"), "h-app/x.swift")
        XCTAssertEqual(cache.hash(for: "app/src/y.swift", signature: "s"), "h-app/src/y.swift")
        XCTAssertNil(cache.hash(for: "top.txt", signature: "s"))
        XCTAssertNil(cache.hash(for: "other/z.txt", signature: "s"))
    }

    func testTheHashCacheKeepsEverythingAtTheTop() {
        var cache = ReviewHashCache()
        cache.store("h", for: "top.txt", signature: "s")
        cache.invalidate(outside: "")
        XCTAssertEqual(cache.hash(for: "top.txt", signature: "s"), "h")
    }
}
