import XCTest
@testable import wooloo

/// What the diff table copies (#388). Foundation-only, so these also run on Linux.
final class DiffCopyTests: XCTestCase {
    private let patch = """
    diff --git a/a.txt b/a.txt
    index 1..2 100644
    --- a/a.txt
    +++ b/a.txt
    @@ -1,3 +1,3 @@
     one
    -two
    +three
     four
    @@ -10,2 +10,2 @@
    -ten
    +eleven
     twelve

    """

    private func diff(_ text: String? = nil) -> ParsedDiff { ParsedDiff(text ?? patch) }

    private func all(_ diff: ParsedDiff) -> [DiffLineID] { DiffLineIndex(diff).entries.map(\.id) }

    private func select(_ diff: ParsedDiff, _ range: ClosedRange<Int>) -> [DiffLineID] {
        let ids = all(diff)
        return Array(ids[range])
    }

    func testLinesAreTheTextInPatchOrderJoinedWithLF() {
        let diff = diff()
        XCTAssertEqual(DiffCopy.text(.lines, selection: select(diff, 0...3), in: diff), "one\ntwo\nthree\nfour")
        XCTAssertEqual(DiffCopy.text(.lines, selection: select(diff, 1...1), in: diff), "two")
    }

    func testOldAndNewSidesTakeTheirOwnLinesAndContext() {
        let diff = diff()
        let selection = select(diff, 0...3)
        XCTAssertEqual(DiffCopy.text(.oldSide, selection: selection, in: diff), "one\ntwo\nfour")
        XCTAssertEqual(DiffCopy.text(.newSide, selection: selection, in: diff), "one\nthree\nfour")
    }

    func testASideWithNoLinesIsUnavailableWithAReason() {
        let diff = diff()
        let added = select(diff, 2...2)
        XCTAssertEqual(DiffCopy.availability(.oldSide, selection: added, in: diff), .unavailable(reason: "The selection has no old lines"))
        XCTAssertNil(DiffCopy.text(.oldSide, selection: added, in: diff))
        XCTAssertTrue(DiffCopy.availability(.newSide, selection: added, in: diff).isAvailable)
        let removed = select(diff, 1...1)
        XCTAssertFalse(DiffCopy.availability(.newSide, selection: removed, in: diff).isAvailable)
    }

    func testNothingSelectedCopiesNothing() {
        let diff = diff()
        for kind in DiffCopyKind.allCases {
            XCTAssertEqual(DiffCopy.availability(kind, selection: [], in: diff), .unavailable(reason: DiffCopy.nothingSelectedReason))
            XCTAssertNil(DiffCopy.text(kind, selection: [], in: diff))
        }
    }

    func testThePatchIsTheHeaderAndTheTouchedHunksVerbatim() throws {
        let diff = diff()
        let first = try XCTUnwrap(DiffCopy.text(.patch, selection: select(diff, 1...1), in: diff))
        XCTAssertTrue(first.hasPrefix("diff --git a/a.txt b/a.txt\nindex 1..2 100644\n--- a/a.txt\n+++ b/a.txt\n@@ -1,3 +1,3 @@\n"))
        XCTAssertFalse(first.contains("@@ -10,2"), "Only the touched hunk")
        let whole = try XCTUnwrap(DiffCopy.text(.patch, selection: all(diff), in: diff))
        XCTAssertEqual(whole, patch, "Selecting everything gives the patch back")
        let second = try XCTUnwrap(DiffCopy.text(.patch, selection: select(diff, 4...5), in: diff))
        XCTAssertTrue(second.contains("@@ -10,2 +10,2 @@") && !second.contains("@@ -1,4"))
    }

    func testPartOfAHunkCopiesTheWholeHunkAndSaysSo() throws {
        let diff = diff()
        let part = select(diff, 1...2)
        XCTAssertEqual(DiffCopy.patchTitle(selection: part, in: diff), "Copy Hunk Patch")
        let patch = try XCTUnwrap(DiffCopy.text(.patch, selection: part, in: diff))
        XCTAssertTrue(patch.contains(" one\n") && patch.contains(" four\n"), "The unselected context is still there")
        XCTAssertEqual(DiffCopy.patchTitle(selection: select(diff, 0...3), in: diff), "Copy Patch")
    }

    func testCRLFABOMAndTheNoNewlineMarkerAreKept() throws {
        let text = "diff --git a/c.txt b/c.txt\n--- a/c.txt\n+++ b/c.txt\n@@ -1,2 +1,2 @@\n one\r\n-two\r\n+three\r\n\\ No newline at end of file\n"
        let diff = diff(text)
        let copied = try XCTUnwrap(DiffCopy.text(.patch, selection: all(diff), in: diff))
        XCTAssertEqual(copied, text)
        XCTAssertEqual(DiffCopy.text(.lines, selection: all(diff), in: diff), "one\ntwo\nthree", "Lines drop the CR the patch kept")
    }

    func testARenamedFileCopiesItsOwnHeaderAndBothSides() throws {
        let text = "diff --git a/old.txt b/new.txt\nsimilarity index 80%\nrename from old.txt\nrename to new.txt\n--- a/old.txt\n+++ b/new.txt\n@@ -1 +1 @@\n-before\n+after\n"
        let diff = diff(text)
        let selection = all(diff)
        XCTAssertEqual(DiffCopy.text(.oldSide, selection: selection, in: diff), "before")
        XCTAssertEqual(DiffCopy.text(.newSide, selection: selection, in: diff), "after")
        XCTAssertEqual(DiffCopy.text(.patch, selection: selection, in: diff), text)
    }

    func testAFileThatIsNotUTF8CannotBeCopiedAsAPatchButItsTextCan() {
        let bytes = Data("diff --git a/b.txt b/b.txt\n--- a/b.txt\n+++ b/b.txt\n@@ -1 +1 @@\n-x\n+caf".utf8) + Data([0xE9]) + Data("\n".utf8)
        let diff = ParsedDiff(bytes)
        XCTAssertFalse(diff.files[0].isLossless)
        let selection = all(diff)
        XCTAssertEqual(DiffCopy.availability(.patch, selection: selection, in: diff), .unavailable(reason: DiffCopy.notUTF8Reason))
        XCTAssertEqual(DiffCopy.notUTF8Reason, "Not UTF-8: the patch can't be copied exactly")
        XCTAssertNil(DiffCopy.text(.patch, selection: selection, in: diff))
        XCTAssertNil(DiffCopy.patch(selection: selection, in: diff))
        XCTAssertEqual(DiffCopy.text(.lines, selection: selection, in: diff), "x\ncaf\u{FFFD}")
        XCTAssertEqual(DiffCopy.text(.oldSide, selection: selection, in: diff), "x")
        XCTAssertEqual(DiffCopy.text(.newSide, selection: selection, in: diff), "caf\u{FFFD}")
    }

    func testAFileMarkedNotUTF8ByTheHostsStringIsTreatedTheSame() {
        let text = "diff --git a/a.txt b/a.txt\n\(ParsedDiff.notUTF8Mark)\nindex 1..2 100644\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-a\n+b\n"
        let diff = diff(text)
        XCTAssertFalse(DiffCopy.availability(.patch, selection: all(diff), in: diff).isAvailable)
        XCTAssertTrue(DiffCopy.availability(.lines, selection: all(diff), in: diff).isAvailable)
    }

    func testAnotherFilesLossyStateDoesNotBlockThisFilesPatch() {
        let first = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-a\n+b\n"
        let second = "diff --git a/z b/z\n\(ParsedDiff.notUTF8Mark)\n--- a/z\n+++ b/z\n@@ -1 +1 @@\n-a\n+b\n"
        let diff = diff(first + second)
        let ids = all(diff)
        XCTAssertTrue(DiffCopy.availability(.patch, selection: [ids[0]], in: diff).isAvailable)
        XCTAssertFalse(DiffCopy.availability(.patch, selection: [ids[2]], in: diff).isAvailable)
    }
}
