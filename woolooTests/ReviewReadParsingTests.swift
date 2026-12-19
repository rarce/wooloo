import XCTest
@testable import wooloo

final class ReviewReadParsingTests: XCTestCase {
    private func data(_ records: [String]) -> Data { Data((records.joined(separator: "\0") + "\0").utf8) }

    private let sha1 = "587be6b4c3f93f93c489c0111bba5596147a26cb"
    private let zero = String(repeating: "0", count: 40)
    private let empty = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"

    func testStatusV2RecordsOfEveryKind() {
        let records = [
            "1 .M N... 100644 100644 100644 \(sha1) \(sha1) dir/with space.txt",
            "1 A. N... 000000 100644 100644 \(zero) \(sha1) new.txt",
            "2 R. N... 100644 100644 100644 \(sha1) \(sha1) R100 renamed.txt", "old.txt",
            "u UU N... 100644 100644 100644 100644 \(sha1) \(sha1) \(sha1) conflicted.txt",
            "1 .M S.M. 160000 160000 160000 \(sha1) \(sha1) vendor/lib",
            "? newdir/f",
            "! ignored.log",
        ]
        let entries = ReviewReadParsing.status(data(records))
        XCTAssertEqual(entries.map(\.path), ["dir/with space.txt", "new.txt", "renamed.txt", "conflicted.txt", "vendor/lib", "newdir/f"])
        XCTAssertEqual(entries[0].index, " ")
        XCTAssertEqual(entries[0].worktree, "M")
        XCTAssertEqual(entries[1].index, "A")
        XCTAssertEqual(entries[2].originalPath, "old.txt")
        XCTAssertTrue(entries[3].isUnmerged)
        XCTAssertTrue(entries[4].isSubmodule)
        XCTAssertTrue(entries[5].isUntracked)
        XCTAssertTrue(entries[0].hasSameModes)
        XCTAssertFalse(entries[1].hasSameModes, "An added file's HEAD mode is 000000")
    }

    /// `status` reports a stat-dirty file (touched, or CRLF under autocrlf) as modified: it has no counts and the
    /// same modes, so it is not a change. A mode change, an empty file added or deleted, and a rename stay.
    func testAStatOnlyEntryIsNotListedButOtherCountlessChangesAre() {
        let status = ReviewReadParsing.status(data([
            "1 .M N... 100644 100644 100644 \(sha1) \(sha1) touched.txt",
            "1 .M N... 100644 100644 100755 \(sha1) \(sha1) mode.sh",
            "1 A. N... 000000 100644 100644 \(zero) \(sha1) empty-new.txt",
            "1 D. N... 100644 000000 000000 \(sha1) \(zero) empty-gone.txt",
            "1 .M N... 100644 100644 100644 \(sha1) \(sha1) real.txt",
        ]))
        let numstat = [ReviewReadParsing.NumstatEntry(path: "real.txt", counts: ReviewLineCounts(additions: 1, deletions: 1))]
        for scope in [ReviewScope.unstaged, .all, .branch] {
            let listed = ReviewReadParsing.assemble(scope: scope, status: status, numstat: numstat, untrackedCounts: [:],
                                                    raws: [], emptyBlob: "e").entries.map(\.path)
            XCTAssertFalse(listed.contains("touched.txt"), "\(scope)")
            XCTAssertTrue(listed.contains("mode.sh"), "A mode-only change stays: \(scope)")
            XCTAssertTrue(listed.contains("real.txt"))
        }
        let all = ReviewReadParsing.assemble(scope: .all, status: status, numstat: numstat, untrackedCounts: [:], raws: [], emptyBlob: "e")
        XCTAssertTrue(all.entries.map(\.path).contains("empty-new.txt"))
        XCTAssertTrue(all.entries.map(\.path).contains("empty-gone.txt"))
    }

    func testRawRecordsIncludingRenames() {
        let records = [
            ":100644 100644 \(sha1) \(zero) M", "a.txt",
            ":100644 100644 \(sha1) \(sha1) R086", "old name.txt", "new name.txt",
            ":000000 100644 \(zero) \(sha1) A", "added.txt",
        ]
        let raws = ReviewReadParsing.raw(data(records))
        XCTAssertEqual(raws.map(\.path), ["a.txt", "new name.txt", "added.txt"])
        XCTAssertEqual(raws[1].originalPath, "old name.txt")
        XCTAssertEqual(raws[1].status, "R")
        XCTAssertTrue(ReviewReadParsing.isZero(raws[2].oldOID))
    }

    func testNumstatRecordsWithRenamesAndBinaryFiles() {
        let records = ["1\t2\ta.txt", "-\t-\tbin.dat", "3\t0\t", "from.txt", "to.txt", "0\t0\trun.sh"]
        let stats = ReviewReadParsing.numstat(data(records))
        XCTAssertEqual(stats.map(\.path), ["a.txt", "bin.dat", "to.txt", "run.sh"])
        XCTAssertEqual(stats[0].counts, ReviewLineCounts(additions: 1, deletions: 2))
        XCTAssertTrue(stats[1].isBinary)
        XCTAssertEqual(stats[2].originalPath, "from.txt")
        XCTAssertEqual(stats[3].counts, ReviewLineCounts(additions: 0, deletions: 0))
    }

    func testTheLFSPointerIsRecognisedInAPatch() {
        XCTAssertTrue(ReviewReadParsing.isLFSPointer("@@ -1,3 +1,3 @@\n+version https://git-lfs.github.com/spec/v1\n+oid sha256:abc\n"))
        XCTAssertFalse(ReviewReadParsing.isLFSPointer("@@ -1 +1 @@\n+hello\n"))
        // An update of a pointer keeps its version line as context.
        XCTAssertTrue(ReviewReadParsing.isLFSPointer("@@ -1,3 +1,3 @@\n version https://git-lfs.github.com/spec/v1\n-oid sha256:a\n+oid sha256:b\n"))
    }

    // MARK: Assembly

    private func assemble(_ scope: ReviewScope, status: [String] = [], numstat: [String] = [], untracked: [String: ReviewLineCounts] = [:],
                          raws: [String] = []) -> ReviewReadParsing.Assembly {
        ReviewReadParsing.assemble(scope: scope, status: ReviewReadParsing.status(data(status)), numstat: ReviewReadParsing.numstat(data(numstat)),
                                   untrackedCounts: untracked, raws: ReviewReadParsing.raw(data(raws)), emptyBlob: empty)
    }

    func testAModeOnlyChangeAndAnEmptyNewFileStayWithZeroCounts() {
        let result = assemble(.unstaged,
                              status: ["1 .M N... 100755 100755 100644 \(sha1) \(sha1) run.sh", "? empty.txt"],
                              raws: [":100755 100644 \(sha1) \(zero) M", "run.sh"])
        XCTAssertEqual(result.entries.map(\.path), ["run.sh", "empty.txt"])
        XCTAssertEqual(result.entries.map(\.counts), [ReviewLineCounts(additions: 0, deletions: 0), ReviewLineCounts(additions: 0, deletions: 0)])
    }

    func testAStatusEntryOfAnotherScopeIsNotListed() {
        // Each file has line counts in the scopes that list it (a numstat record names it); `status` alone only
        // says which scope's letters apply.
        let status = ["1 M. N... 100644 100644 100644 \(sha1) \(sha1) staged.txt", "1 .M N... 100644 100644 100644 \(sha1) \(sha1) dirty.txt"]
        XCTAssertEqual(assemble(.unstaged, status: status, numstat: ["1\t1\tdirty.txt"]).entries.map(\.path), ["dirty.txt"])
        XCTAssertEqual(assemble(.staged, status: status, numstat: ["1\t1\tstaged.txt"]).entries.map(\.path), ["staged.txt"])
        XCTAssertEqual(Set(assemble(.all, status: status, numstat: ["1\t1\tstaged.txt", "1\t1\tdirty.txt"]).entries.map(\.path)),
                       ["staged.txt", "dirty.txt"])
    }

    func testUntrackedFilesAreAdditionsExceptInStaged() {
        let status = ["? newdir/f"]
        let untracked = ["newdir/f": ReviewLineCounts(additions: 4, deletions: 0)]
        let result = assemble(.unstaged, status: status, untracked: untracked)
        XCTAssertEqual(result.entries[0].counts, ReviewLineCounts(additions: 4, deletions: 0))
        XCTAssertEqual(result.entries[0].headBlob, empty)
        XCTAssertTrue(result.needsHeadBlob.isEmpty)
        XCTAssertTrue(assemble(.staged, status: status).entries.isEmpty)
    }

    func testTheHeadBlobIsTheLeftSideAndAZeroOIDMeansTheEmptyBlob() {
        let result = assemble(.all,
                              numstat: ["1\t1\ta.txt", "2\t0\tadded.txt"],
                              raws: [":100644 100644 \(sha1) \(zero) M", "a.txt", ":000000 100644 \(zero) \(sha1) A", "added.txt"])
        XCTAssertEqual(result.entries.map(\.headBlob), [sha1, empty])
        XCTAssertTrue(result.needsHeadBlob.isEmpty)
    }

    func testABranchPathNoRawRecordCoversNeedsACatFileLookup() {
        let result = assemble(.branch, numstat: ["1\t1\tsome/file.txt"])
        XCTAssertEqual(result.needsHeadBlob, ["some/file.txt"])
        XCTAssertEqual(result.entries[0].headBlob, "")
    }

    func testKindsComeFromTheNumstatAndTheModes() {
        let result = assemble(.all,
                              numstat: ["-\t-\tbin.dat", "1\t1\tlink", "1\t1\tvendor/lib"],
                              raws: [":100644 100644 \(sha1) \(zero) M", "bin.dat", ":120000 120000 \(sha1) \(zero) M", "link",
                                     ":160000 160000 \(sha1) \(zero) M", "vendor/lib"])
        XCTAssertEqual(result.entries.map(\.kind), [.binary, .symlink, .submodule])
    }

    func testARenameKeepsBothPaths() {
        let result = assemble(.staged,
                              status: ["2 R. N... 100644 100644 100644 \(sha1) \(sha1) R100 new.txt", "old.txt"],
                              numstat: ["0\t0\t", "old.txt", "new.txt"],
                              raws: [":100644 100644 \(sha1) \(sha1) R100", "old.txt", "new.txt"])
        XCTAssertEqual(result.entries.map(\.path), ["new.txt"])
        XCTAssertEqual(result.entries[0].originalPath, "old.txt")
        XCTAssertEqual(result.entries[0].headBlob, sha1)
    }
}
