import XCTest
@testable import wooloo

final class DiffModelTests: XCTestCase {
    private func data(_ parts: [UInt8]...) -> Data { Data(parts.flatMap { $0 }) }
    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    private let header = "diff --git a/a.txt b/a.txt\nindex 1..2 100644\n--- a/a.txt\n+++ b/a.txt\n"

    func testHunkKeepsItsBytesWithCRAndNoNewlineMarker() {
        let patch = header + "@@ -1,2 +1,2 @@\n one\r\n-two\r\n+three\r\n\\ No newline at end of file\n"
        let diff = ParsedDiff(Data(patch.utf8))
        let hunk = diff.files[0].hunks[0]
        XCTAssertEqual(String(decoding: hunk.raw, as: UTF8.self), "@@ -1,2 +1,2 @@\n one\r\n-two\r\n+three\r\n\\ No newline at end of file\n")
        XCTAssertEqual(hunk.lines.map(\.text), ["one", "two", "three"].map { $0 })
        XCTAssertTrue(hunk.lines[2].missingNewline)
        for line in hunk.lines {
            XCTAssertTrue(hunk.raw[line.rawRange].starts(with: [line.kind == .added ? 0x2B : line.kind == .removed ? 0x2D : 0x20]))
        }
    }

    func testBOMStaysInTheRawBytes() {
        let patch = data(bytes(header + "@@ -1 +1 @@\n-"), [0xEF, 0xBB, 0xBF], bytes("a\n+b\n"))
        let diff = ParsedDiff(patch)
        XCTAssertTrue(diff.isLossless)
        XCTAssertEqual(diff.files[0].hunks[0].raw, patch.suffix(from: patch.range(of: Data("@@".utf8))!.lowerBound))
    }

    func testHeaderRawAndRoundTrip() {
        let patch = header + "@@ -1 +1 @@\n-a\n+b\n"
        let file = ParsedDiff(Data(patch.utf8)).files[0]
        XCTAssertEqual(String(decoding: file.headerRaw, as: UTF8.self), header)
        XCTAssertEqual(String(decoding: file.headerRaw + file.hunks[0].raw, as: UTF8.self), patch)
    }

    func testEachFileIsJudgedOnItsOwn() {
        let patch = data(bytes(header + "@@ -1 +1 @@\n-a\n+b\n"),
                         bytes("diff --git a/b.txt b/b.txt\n--- a/b.txt\n+++ b/b.txt\n@@ -1 +1 @@\n-x\n+caf"), [0xE9], bytes("\n"))
        let diff = ParsedDiff(patch)
        XCTAssertEqual(diff.files.map(\.isLossless), [true, false])
        XCTAssertFalse(diff.isLossless)
        XCTAssertNil(diff.files[0].note)
        XCTAssertEqual(diff.files[1].note, DiffFile.notUTF8Note)
        XCTAssertEqual(diff.files[1].hunks[0].lines[1].text, "caf\u{FFFD}")
    }

    // MARK: The not-UTF-8 mark

    private var marked: String {
        "diff --git a/a.txt b/a.txt\n\(ParsedDiff.notUTF8Mark)\nindex 1..2 100644\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-a\n+b\n"
    }

    func testMarkInTheExtendedHeaderMarksTheFileAndIsNotExported() {
        let file = ParsedDiff(marked).files[0]
        XCTAssertFalse(file.isLossless)
        XCTAssertFalse(file.notes.contains(ParsedDiff.notUTF8Mark))
        XCTAssertFalse(String(decoding: file.headerRaw, as: UTF8.self).contains(ParsedDiff.notUTF8Mark))
        XCTAssertFalse(String(decoding: file.hunks[0].raw, as: UTF8.self).contains(ParsedDiff.notUTF8Mark))
        XCTAssertEqual(file.hunks[0].lines.count, 2)
    }

    func testMarkAfterTheFirstHunkOrBeforeAnyFileIsOrdinaryText() {
        // Before the first `diff --git`: no file, nothing to mark.
        let before = ParsedDiff("\(ParsedDiff.notUTF8Mark)\n" + header + "@@ -1 +1 @@\n-a\n+b\n")
        XCTAssertTrue(before.isLossless)
        // After `---`: the header is closed, so it is a note like any other text there.
        let afterPaths = ParsedDiff("diff --git a/a b/a\n--- a/a\n\(ParsedDiff.notUTF8Mark)\n+++ b/a\n@@ -1 +1 @@\n-a\n+b\n")
        XCTAssertTrue(afterPaths.isLossless)
        XCTAssertTrue(afterPaths.files[0].notes.contains(ParsedDiff.notUTF8Mark))
    }

    func testContentLineThatLooksLikeTheMarkIsAnOrdinaryLine() {
        let patch = header + "@@ -1 +1,2 @@\n a\n+\(ParsedDiff.notUTF8Mark)\n"
        let file = ParsedDiff(patch).files[0]
        XCTAssertTrue(file.isLossless)
        XCTAssertEqual(file.hunks[0].lines.map(\.text), ["a", ParsedDiff.notUTF8Mark])
        XCTAssertEqual(file.hunks[0].lines[1].kind, .added)
    }

    // MARK: Paths

    func testQuotedPathsUnquoteToTheExactBytes() {
        let patch = "diff --git \"a/caf\\303\\251.txt\" \"b/caf\\303\\251.txt\"\n--- \"a/caf\\303\\251.txt\"\n+++ \"b/caf\\303\\251.txt\"\n@@ -1 +1 @@\n-a\n+b\n"
        let file = ParsedDiff(patch).files[0]
        XCTAssertEqual(file.path, "café.txt")
        XCTAssertEqual(file.newPathBytes, Data("café.txt".utf8))
    }

    func testNonUTF8NameKeepsItsBytesAndDoesNotMakeTheFileLossy() {
        let patch = "diff --git \"a/caf\\351.txt\" \"b/caf\\351.txt\"\n--- \"a/caf\\351.txt\"\n+++ \"b/caf\\351.txt\"\n@@ -1 +1 @@\n-a\n+b\n"
        let file = ParsedDiff(patch).files[0]
        XCTAssertTrue(file.isLossless)
        XCTAssertEqual(file.newPathBytes, Data([0x63, 0x61, 0x66, 0xE9, 0x2E, 0x74, 0x78, 0x74]))
        XCTAssertEqual(file.key.new, file.newPathBytes)
    }

    func testTabAndQuoteEscapes() {
        XCTAssertEqual(ParsedDiff.unquote(Array("\"a\\tb\\\"c\\\\d\"".utf8)[...]), Array("a\tb\"c\\d".utf8))
    }

    func testBinaryFileGetsItsPathFromTheDiffLine() {
        let file = ParsedDiff("diff --git a/img.png b/img.png\nindex 1..2 100644\nBinary files a/img.png and b/img.png differ\n").files[0]
        XCTAssertEqual(file.path, "img.png")
        XCTAssertTrue(file.hunks.isEmpty)
    }

    func testRenameKeepsBothPaths() {
        let file = ParsedDiff("diff --git a/old.txt b/new.txt\nsimilarity index 100%\nrename from old.txt\nrename to new.txt\n").files[0]
        XCTAssertEqual(file.oldPath, "old.txt")
        XCTAssertEqual(file.newPath, "new.txt")
        XCTAssertEqual(file.status, "Renamed from old.txt")
    }

    // MARK: Identity

    func testIdenticalHunksGetDistinctIdsAndKeepThemWhenAnotherHunkMovesThem() {
        let hunk = "@@ -%d +%d @@\n-x\n+y\n"
        let two = header + String(format: hunk, 1, 1) + String(format: hunk, 10, 10)
        let ids = ParsedDiff(two).files[0].hunks.map(\.id)
        XCTAssertEqual(ids[0].hash, ids[1].hash)
        XCTAssertEqual([ids[0].occurrence, ids[1].occurrence], [0, 1])
        XCTAssertNotEqual(ids[0], ids[1])
        // The same hunks at other line numbers keep their ids.
        let shifted = header + String(format: hunk, 4, 4) + String(format: hunk, 20, 20)
        XCTAssertEqual(ParsedDiff(shifted).files[0].hunks.map(\.id), ids)
    }

    func testHunkIdsAreStableAcrossRuns() {
        XCTAssertEqual(ParsedDiff.fnv1a("hello"), 0xa430d84680aabd0b)
    }

    // MARK: The mark of a patch made with -w

    private let whitespaceMark = ParsedDiff.ignoresWhitespaceMark

    func testTheWhitespaceMarkIsReadOnlyInAnOpenExtendedHeader() {
        let marked = ParsedDiff("diff --git a/a b/a\n\(whitespaceMark)\nindex 1..2 100644\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\n")
        XCTAssertTrue(marked.files[0].ignoresWhitespace)
        XCTAssertTrue(marked.files[0].notes.contains { $0.hasPrefix("index") })
        XCTAssertFalse(marked.files[0].notes.contains(whitespaceMark))
        XCTAssertFalse(String(decoding: marked.files[0].headerRaw, as: UTF8.self).contains(whitespaceMark))
        XCTAssertEqual(marked.files[0].hunks.count, 1)

        let elsewhere = [
            "after the old path": "diff --git a/a b/a\n--- a/a\n\(whitespaceMark)\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\n",
            "after the new path": "diff --git a/a b/a\n--- a/a\n+++ b/a\n\(whitespaceMark)\n@@ -1 +1 @@\n-x\n+y\n",
            "before the first file": "\(whitespaceMark)\ndiff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\n",
            "no diff --git line": "\(whitespaceMark)\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\n",
            "after a Binary files line": "diff --git a/a b/a\nBinary files a/a and b/a differ\n\(whitespaceMark)\n",
        ]
        for (name, patch) in elsewhere {
            XCTAssertFalse(ParsedDiff(patch).files.contains(where: \.ignoresWhitespace), name)
        }
    }

    func testAContentLineThatLooksLikeTheWhitespaceMarkIsAnAddedLine() {
        let file = ParsedDiff("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1,2 @@\n x\n+\(whitespaceMark)\n").files[0]
        XCTAssertFalse(file.ignoresWhitespace)
        XCTAssertEqual(file.hunks[0].lines.map(\.text), ["x", whitespaceMark])
        XCTAssertEqual(file.hunks[0].lines[1].kind, .added)
    }

    func testEachFileHasItsOwnWhitespaceMarkAndBothMarksCanBeTogether() {
        let patch = "diff --git a/a b/a\n\(whitespaceMark)\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-x\n+y\n"
            + "diff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +1 @@\n-x\n+y\n"
            + "diff --git a/c b/c\n\(ParsedDiff.notUTF8Mark)\n\(whitespaceMark)\n--- a/c\n+++ b/c\n@@ -1 +1 @@\n-x\n+y\n"
            + "diff --git a/d b/d\n\(whitespaceMark)\n\(ParsedDiff.notUTF8Mark)\n--- a/d\n+++ b/d\n@@ -1 +1 @@\n-x\n+y\n"
        let files = ParsedDiff(patch).files
        XCTAssertEqual(files.map(\.ignoresWhitespace), [true, false, true, true])
        XCTAssertEqual(files.map(\.isLossless), [true, true, false, false])
        for file in files {
            let header = String(decoding: file.headerRaw, as: UTF8.self)
            XCTAssertFalse(header.contains("wooloo-note"), header)
        }
    }
}
