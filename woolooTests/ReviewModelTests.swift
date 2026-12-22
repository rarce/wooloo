import XCTest
@testable import wooloo

final class ReviewModelTests: XCTestCase {
    private func file(_ path: String, add: Int = 1, del: Int = 0, head: String = "h", content: String = "c",
                      kind: ReviewFileKind = .text) -> ReviewFileEntry {
        ReviewFileEntry(path: path, indexStatus: " ", worktreeStatus: "M", counts: .init(additions: add, deletions: del),
                        kind: kind, headBlob: head, contentHash: content)
    }

    func testFilesAreInGitsPathOrder() {
        var state = ReviewState()
        state.apply([file("b/z"), file("B"), file("a.txt"), file("a/x"), file("é")], manual: false)
        XCTAssertEqual(state.files.map(\.path), ["B", "a.txt", "a/x", "b/z", "é"], "Byte order: '.' (0x2E) before '/' (0x2F)")
    }

    func testAnUnchangedFileKeepsItsLoadedPatchAndAChangedOneLosesIt() {
        var state = ReviewState()
        state.apply([file("a"), file("b")], manual: false)
        state.begin(["a", "b"]); state.finish("a", error: nil); state.finish("b", error: nil)
        let refresh = state.apply([file("a"), file("b", add: 2)], manual: false)
        XCTAssertEqual(refresh.invalidated, ["b"])
        XCTAssertEqual(state.load("a"), .loaded)
        XCTAssertEqual(state.load("b"), .notLoaded)
    }

    func testABatchThatWasNotReadGoesBackToBeingWanted() {
        var state = ReviewState()
        state.apply([file("a"), file("b"), file("c")], manual: false)
        XCTAssertFalse(state.isReading)
        state.begin(["a", "b"])
        state.finish("a", error: nil)
        XCTAssertTrue(state.isReading, "b is still being read")
        XCTAssertEqual(state.needingPatch(visible: ["a", "b", "c"]), ["c"])
        state.cancel(["a", "b"])
        XCTAssertEqual(state.load("a"), .loaded, "a finished: cancelling does not unread it")
        XCTAssertEqual(state.load("b"), .notLoaded)
        XCTAssertFalse(state.isReading)
        XCTAssertEqual(state.needingPatch(visible: ["a", "b", "c"]), ["b", "c"])
    }

    func testTheNextFileCanSkipTheOnesThatAreViewed() {
        var state = ReviewState()
        state.apply([file("a"), file("b"), file("c"), file("d")], manual: false)
        let viewed: Set<String> = ["b", "c"]
        XCTAssertEqual(state.file(after: "a", matching: { !viewed.contains($0) }), "d")
        XCTAssertNil(state.file(after: "d", matching: { !viewed.contains($0) }), "at the last file there is nothing to go to")
        XCTAssertEqual(state.file(after: nil, matching: { !viewed.contains($0) }), "a")
        XCTAssertNil(state.file(after: "a", matching: { _ in false }))
    }

    func testAnEditThatKeepsTheCountsStillInvalidatesThePatch() {
        var state = ReviewState()
        state.apply([file("a", content: "c1")], manual: false)
        state.begin(["a"]); state.finish("a", error: nil)
        XCTAssertEqual(state.apply([file("a", content: "c2")], manual: false).invalidated, ["a"])
    }

    func testANewFileIsAddedWithoutReorderingTheOthers() {
        var state = ReviewState()
        state.apply([file("b"), file("d")], manual: false)
        let refresh = state.apply([file("a"), file("b"), file("c"), file("d")], manual: false)
        XCTAssertEqual(refresh.added, ["a", "c"])
        XCTAssertEqual(state.files.map(\.path), ["a", "b", "c", "d"])
    }

    func testAFileWithNoChangesLeftIsStruckOutUntilAManualRefresh() {
        var state = ReviewState()
        state.apply([file("a"), file("b")], manual: false)
        var refresh = state.apply([file("b")], manual: false)
        XCTAssertEqual(refresh.gone, ["a"])
        XCTAssertEqual(state.files.map(\.path), ["a", "b"])
        XCTAssertEqual(state.struckOut, ["a"])
        XCTAssertEqual(state.activeFiles.map(\.path), ["b"])
        refresh = state.apply([file("b")], manual: false)
        XCTAssertTrue(refresh.isEmpty, "A second read does not report it again")
        state.apply([file("b")], manual: true)
        XCTAssertEqual(state.files.map(\.path), ["b"])
        XCTAssertTrue(state.struckOut.isEmpty)
    }

    func testAStruckFileThatComesBackIsActiveAgain() {
        var state = ReviewState()
        state.apply([file("a")], manual: false)
        state.apply([], manual: false)
        XCTAssertEqual(state.struckOut, ["a"])
        state.apply([file("a", add: 3)], manual: false)
        XCTAssertTrue(state.struckOut.isEmpty)
    }

    func testAStruckFileThatComesBackUnchangedIsReadAgain() {
        var state = ReviewState()
        state.apply([file("a")], manual: false)
        state.begin(["a"]); state.finish("a", error: nil)
        state.apply([], manual: false)
        let refresh = state.apply([file("a")], manual: false)
        XCTAssertEqual(refresh.invalidated, ["a"], "its patch was dropped when it left")
        XCTAssertEqual(state.needingPatch(visible: ["a"]), ["a"])
        state.begin(["a"]); state.finish("a", error: nil)
        XCTAssertEqual(state.apply([file("a")], manual: false).invalidated, [], "once read, the same entry is not invalidated again")
        XCTAssertTrue(state.needingPatch(visible: ["a"]).isEmpty)
    }

    func testFoldsSurviveARefresh() {
        var state = ReviewState()
        state.apply([file("a")], manual: false)
        state.collapsed = ["a"]
        state.apply([file("a", add: 5)], manual: false)
        XCTAssertEqual(state.collapsed, ["a"])
    }

    func testOnlyShownUnfoldedTextFilesNeedAPatch() {
        var state = ReviewState()
        state.apply([file("a"), file("b"), file("bin", kind: .binary), file("c"), file("d")], manual: false)
        state.collapsed = ["b"]
        state.begin(["c"])
        XCTAssertEqual(state.needingPatch(visible: ["a", "b", "bin", "c"]), ["a"])
        state.finish("c", error: "boom")
        XCTAssertEqual(state.load("c"), .failed("boom"))
        XCTAssertEqual(state.needingPatch(visible: ["c"]), [], "A failed file is retried by a refresh, not in a loop")
    }

    func testWhatAPatchShowedAboutAFileSurvivesARefreshUntilTheFileChanges() {
        var state = ReviewState()
        state.apply([file("a")], manual: false)
        state.markKind(.lfsPointer, of: "a")
        XCTAssertEqual(state.entry("a")?.kind, .lfsPointer)
        XCTAssertTrue(state.apply([file("a")], manual: false).isEmpty, "The read says text again; the known kind is kept, nothing is invalidated")
        XCTAssertEqual(state.entry("a")?.kind, .lfsPointer)
        state.apply([file("a", content: "other")], manual: false)
        XCTAssertEqual(state.entry("a")?.kind, .text)
    }

    func testAModeOnlyChangeAndAnEmptyNewFileStayWithZeroCounts() {
        var state = ReviewState()
        state.apply([file("run.sh", add: 0, del: 0), file("empty", add: 0, del: 0)], manual: false)
        XCTAssertEqual(state.activeFiles.count, 2)
    }

    func testNextAndPreviousFileSkipStruckOutFiles() {
        var state = ReviewState()
        state.apply([file("a"), file("b"), file("c")], manual: false)
        state.apply([file("a"), file("c")], manual: false)
        XCTAssertEqual(state.file(after: nil), "a")
        XCTAssertEqual(state.file(after: "a"), "c")
        XCTAssertNil(state.file(after: "c"))
        XCTAssertEqual(state.file(after: "c", forward: false), "a")
        XCTAssertEqual(state.file(after: nil, forward: false), "c")
    }

    func testTheViewedSummaryCountsActiveFilesOnly() {
        var state = ReviewState()
        state.apply([file("a"), file("b"), file("c")], manual: false)
        var store = ReviewViewedStore()
        store.mark(state.entry("a")!.viewedKey(root: "/w")!)
        store.mark(state.entry("b")!.viewedKey(root: "/w")!)
        state.apply([file("a"), file("c")], manual: false)
        let summary = state.viewedSummary(store, root: "/w")
        XCTAssertEqual(summary.viewed, 1)
        XCTAssertEqual(summary.total, 2)
    }

    func testAFileWithoutAHeadBlobOrAHashHasNoKeyAndIsNeverViewed() {
        var entry = file("a")
        XCTAssertNotNil(entry.viewedKey(root: "/w"))
        entry.contentHash = ""
        XCTAssertNil(entry.viewedKey(root: "/w"), "A path with a newline gets no hash")
        entry = file("a", head: "")
        XCTAssertNil(entry.viewedKey(root: "/w"), "A failed HEAD lookup gets no blob")
        var state = ReviewState()
        state.apply([entry], manual: false)
        let summary = state.viewedSummary(ReviewViewedStore(), root: "/w")
        XCTAssertEqual(summary.viewed, 0)
        XCTAssertEqual(summary.total, 1)
    }

    func testBannersForFilesWithoutHunks() {
        XCTAssertNil(ReviewFileKind.text.banner())
        XCTAssertEqual(ReviewFileKind.binary.banner(), "Binary file")
        XCTAssertEqual(ReviewFileKind.lfsPointer.banner(), "Git LFS pointer")
        XCTAssertEqual(ReviewFileKind.submodule.banner(detail: "abc1234 → def5678"), "Submodule changed (abc1234 → def5678)")
        XCTAssertEqual(ReviewFileKind.tooLarge.banner(detail: "12 MB"), "Too large to show (12 MB)")
        XCTAssertFalse(ReviewFileKind.binary.hasHunks)
    }

    // MARK: Staged hunks in All

    private func parse(_ text: String) -> DiffFile { ParsedDiff(text).files[0] }

    private let all = """
        diff --git a/f b/f
        --- a/f
        +++ b/f
        @@ -1,3 +1,4 @@
         one
        -two
        +TWO
        +three
         four
        """ + "\n"

    func testAHunkWhoseChangesAreAllInTheIndexIsFull() {
        let staged = parse(all)
        XCTAssertEqual(ReviewStagedMatch.state(of: parse(all).hunks[0], in: staged), .full)
    }

    func testAHunkWithSomeOfItsChangesInTheIndexIsPartial() {
        let staged = parse("""
            diff --git a/f b/f
            --- a/f
            +++ b/f
            @@ -1,3 +1,3 @@
             one
            -two
            +TWO
             four
            """ + "\n")
        XCTAssertEqual(ReviewStagedMatch.state(of: parse(all).hunks[0], in: staged), .partial)
    }

    func testNoStagedFileOrOverlapMeansNone() {
        XCTAssertEqual(ReviewStagedMatch.state(of: parse(all).hunks[0], in: nil), .none)
        let far = parse("""
            diff --git a/f b/f
            --- a/f
            +++ b/f
            @@ -50,3 +50,3 @@
             x
            -two
            +TWO
             y
            """ + "\n")
        XCTAssertEqual(ReviewStagedMatch.state(of: parse(all).hunks[0], in: far), .none)
    }

    // MARK: #417 N5, N9

    func testThePositionCountsListedFilesAndTheFilesHunks() throws {
        let diff = ParsedDiff("""
        diff --git a/a.txt b/a.txt
        --- a/a.txt
        +++ b/a.txt
        @@ -1 +1 @@
        -x
        +y
        @@ -9 +9 @@
        -p
        +q
        diff --git a/c.bin b/c.bin
        Binary files a/c.bin and b/c.bin differ

        """)
        let a = diff.files[0], c = diff.files[1]
        let second = ReviewPosition(file: a.key, hunk: a.hunks[1].id, in: diff, listed: ["a.txt", "b.txt", "c.bin"])
        XCTAssertEqual(second?.text, "File 1 of 3 · Change 2 of 2")
        XCTAssertEqual(ReviewPosition(file: a.key, hunk: nil, in: diff, listed: ["a.txt"])?.text, "File 1 of 1")
        XCTAssertEqual(ReviewPosition(file: c.key, hunk: nil, in: diff, listed: ["a.txt", "b.txt", "c.bin"])?.text, "File 3 of 3",
                       "a file with no hunks has no changes to count")
        XCTAssertNil(ReviewPosition(file: c.key, hunk: nil, in: diff, listed: ["a.txt"]), "a file not listed has no place")
    }

    func testTheListWidthStaysBetweenItsLimits() {
        XCTAssertEqual(ReviewFileListLayout.clamped(40), ReviewFileListLayout.minimumWidth)
        XCTAssertEqual(ReviewFileListLayout.clamped(300), 300)
        XCTAssertEqual(ReviewFileListLayout.clamped(5000), ReviewFileListLayout.maximumWidth)
    }
}
