import XCTest
@testable import wooloo

final class ReviewScopeTests: XCTestCase {
    func testOnlyAllAndBranchAreReadOnly() {
        XCTAssertEqual(ReviewScope.allCases.filter(\.isReadOnly), [.all, .branch])
        XCTAssertEqual(ReviewScope.allCases.filter { !$0.includesUntracked }, [.staged])
    }

    func testEachScopeReadsThroughPlumbingThatDoesNotWriteTheIndex() {
        XCTAssertEqual(ReviewScope.unstaged.command.name, "diff-files")
        XCTAssertEqual(ReviewScope.staged.command.arguments, ["--cached", "-M"])
        XCTAssertEqual(ReviewScope.all.command.name, "diff-index")
        XCTAssertEqual(ReviewScope.branch.command.name, "diff-index")
        XCTAssertFalse(ReviewScope.unstaged.needsRevision)
        XCTAssertTrue(ReviewScope.branch.needsRevision)
    }

    func testTheOpeningScopeIsTheFirstWithChanges() {
        XCTAssertEqual(ReviewScope.initial(counts: [.unstaged: 2, .staged: 1]), .unstaged)
        XCTAssertEqual(ReviewScope.initial(counts: [.staged: 1, .all: 1]), .staged)
        XCTAssertEqual(ReviewScope.initial(counts: [.branch: 4]), .branch)
        XCTAssertEqual(ReviewScope.initial(counts: [.all: 3, .branch: 4]), .branch, "All is never the opening scope")
        XCTAssertEqual(ReviewScope.initial(counts: [:]), .unstaged, "Nothing to review opens on Unstaged with its empty state")
    }

    func testTheBranchBaseOrder() {
        let all: Set = ["origin/dev", "origin/main", "develop", "main", "master"]
        func resolve(crew: String?, origin: String?, config: String?, have: Set<String> = all) -> ReviewBranchBase {
            ReviewBranchBase.resolve(crewBase: crew, originHead: origin, defaultBranch: config, exists: have.contains)
        }
        XCTAssertEqual(resolve(crew: "origin/dev", origin: "origin/main", config: "develop"), .base("origin/dev"))
        XCTAssertEqual(resolve(crew: "origin/gone", origin: "origin/main", config: "develop"), .base("origin/main"))
        XCTAssertEqual(resolve(crew: nil, origin: nil, config: "develop"), .base("develop"))
        XCTAssertEqual(resolve(crew: nil, origin: nil, config: "nope"), .base("main"))
        XCTAssertEqual(resolve(crew: nil, origin: nil, config: nil, have: ["master"]), .base("master"))
    }

    func testNoBaseSaysWhy() {
        XCTAssertEqual(ReviewBranchBase.resolve(crewBase: nil, originHead: nil, defaultBranch: nil, exists: { _ in false }),
                       .unavailable(ReviewBranchBase.noBase))
        XCTAssertEqual(ReviewBranchBase.resolve(crewBase: "", originHead: "", defaultBranch: nil, exists: { _ in true }), .base("main"))
    }
}
