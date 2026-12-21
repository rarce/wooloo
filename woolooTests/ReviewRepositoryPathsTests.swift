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

    func testOnlyAFileOutsideTheFolderOpensUnderTheReviewsRoot() {
        let spaceWithSlash = WorkspaceFileLocation(machine: nil, session: "s", workspaceID: "w", workspaceLabel: "w", root: "/work/repo/app/")
        XCTAssertEqual(inFolder.reviewRoot(for: "lib/y.swift", in: space), "/work/repo/app")
        XCTAssertEqual(inFolder.reviewRoot(for: "lib/y.swift", in: spaceWithSlash), "/work/repo/app", "the root as Review's location spells it")
        XCTAssertNil(inFolder.reviewRoot(for: "app/x.swift", in: space), "a file inside the folder is the Space's own tab")
        XCTAssertEqual(inFolder.reviewRoot(for: "application/x.swift", in: space), "/work/repo/app")
        XCTAssertNil(atTop.reviewRoot(for: "lib/y.swift", in: space), "at the top the tab's own location is the Review's root")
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

    // MARK: Tabs and reloads of a Space reached through a symlink

    func testTheUnsavedTabsOfASymlinkedSubfolderSpaceAreMatchedAsTheSpaceSpellsItsRoot() {
        // Over SSH nothing is resolved (`standardized`), and Git names the top level with its symlinks resolved.
        let linked = WorkspaceFileLocation(machine: nil, session: "s", workspaceID: "w", workspaceLabel: "w", root: "/work/link/app")
        let tabs: [(machine: String?, absolute: String)] = [(nil, "/work/link/app/x.swift"), (nil, "/work/real/top.txt"),
                                                            (nil, "/work/link/app/src/y.swift")]
        let found = ReviewTabPaths.unsavedPaths(tabs: tabs, space: linked, repository: inFolder.with(toplevel: "/work/real"),
                                                resolve: ReviewTabPaths.standardized)
        XCTAssertEqual(found, ["app/x.swift", "app/src/y.swift", "top.txt"])
    }

    func testTheUnsavedTabsOfASymlinkedTopLevelSpaceAreMatchedAsTheSpaceSpellsItsRoot() {
        let linked = WorkspaceFileLocation(machine: nil, session: "s", workspaceID: "w", workspaceLabel: "w", root: "/work/linkrepo")
        let tabs: [(machine: String?, absolute: String)] = [(nil, "/work/linkrepo/top.txt"), (nil, "/work/linkrepo/app/x.swift")]
        let found = ReviewTabPaths.unsavedPaths(tabs: tabs, space: linked, repository: atTop.with(toplevel: "/work/real"),
                                                resolve: ReviewTabPaths.standardized)
        XCTAssertEqual(found, ["top.txt", "app/x.swift"], "Git's spelling of the top level is not used for the Space's own files")
    }

    func testTheUnsavedTabsBeforeTheRepositoryIsKnownAreFromTheSpacesRoot() {
        let tabs: [(machine: String?, absolute: String)] = [(nil, "/work/repo/app/x.swift"), (nil, "/work/repo/top.txt")]
        XCTAssertEqual(ReviewTabPaths.unsavedPaths(tabs: tabs, space: space, repository: nil, resolve: ReviewTabPaths.standardized), ["x.swift"])
    }

    func testTheFilesAnActionWroteAreReloadedWhereTheirTabsAre() {
        let files = [ReviewChangedFile(path: "app/x.swift", replaced: Data("a".utf8)), ReviewChangedFile(path: "top.txt", replaced: nil)]
        let placed = ReviewTabPaths.placed(files, in: space, repository: inFolder)
        XCTAssertEqual(placed.map(\.file.path), ["x.swift", "top.txt"])
        XCTAssertEqual(placed.map(\.location.root), ["/work/repo/app", "/work/repo"])
        XCTAssertEqual(placed[0].file.replaced, Data("a".utf8))
        let unknown = ReviewTabPaths.placed(files, in: space, repository: nil)
        XCTAssertEqual(unknown.map(\.file.path), ["app/x.swift", "top.txt"], "as named, until the place is known")
    }
}

private extension ReviewRepositoryPaths {
    func with(toplevel: String) -> ReviewRepositoryPaths { ReviewRepositoryPaths(toplevel: toplevel, prefix: prefix) }
}
