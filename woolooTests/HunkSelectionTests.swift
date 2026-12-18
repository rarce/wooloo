import XCTest
@testable import wooloo

final class HunkSelectionTests: XCTestCase {
    // MARK: Helpers

    /// The first file of a patch with one `diff --git` header.
    private func hunks(_ body: String) -> [DiffHunk] {
        ParsedDiff("diff --git a/f b/f\n--- a/f\n+++ b/f\n" + body).files[0].hunks
    }

    private func ids(_ hunk: DiffHunk, _ ordinals: [Int]) -> Set<DiffLineID> {
        Set(ordinals.map { .hunkLine(hunk.id, ordinal: $0) })
    }

    private func apply(_ base: String, _ hunks: [DiffHunk], _ chosen: Set<DiffLineID>, _ direction: HunkSelection.Direction) throws -> String {
        String(decoding: try HunkSelection.apply(base: Data(base.utf8), hunks: hunks, chosen: chosen, direction: direction), as: UTF8.self)
    }

    private func all(_ hunks: [DiffHunk]) -> Set<DiffLineID> {
        hunks.reduce(into: Set()) { $0.formUnion(HunkSelection.changedLines(of: $1)) }
    }

    // MARK: Vectors

    func testAnUnchosenAdditionIsLeftOut() throws {
        let h = hunks("@@ -1,2 +1,4 @@\n a\n+x\n+y\n b\n")
        // Ordinals: 0 a, 1 +x, 2 +y, 3 b.
        XCTAssertEqual(try apply("a\nb\n", h, ids(h[0], [1]), .forward), "a\nx\nb\n")
        XCTAssertEqual(try apply("a\nb\n", h, ids(h[0], [2]), .forward), "a\ny\nb\n")
    }

    func testAnUnchosenRemovalStaysAsContext() throws {
        let h = hunks("@@ -1,4 +1,2 @@\n a\n-x\n-y\n b\n")
        XCTAssertEqual(try apply("a\nx\ny\nb\n", h, ids(h[0], [1]), .forward), "a\ny\nb\n")
        XCTAssertEqual(try apply("a\nx\ny\nb\n", h, ids(h[0], [2]), .forward), "a\nx\nb\n")
    }

    func testAChosenPairReplacesTheLine() throws {
        let h = hunks("@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n")
        XCTAssertEqual(try apply("a\nb\nc\n", h, ids(h[0], [1, 2]), .forward), "a\nB\nc\n")
        // Only the removal: the line goes. Only the addition: both stay, in patch order for the new one.
        XCTAssertEqual(try apply("a\nb\nc\n", h, ids(h[0], [1]), .forward), "a\nc\n")
        XCTAssertEqual(try apply("a\nb\nc\n", h, ids(h[0], [2]), .forward), "a\nb\nB\nc\n")
    }

    func testReverseUndoesTheChosenChangesOnTheNewSide() throws {
        let h = hunks("@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n")
        // The new side is a B c. Choosing both brings back the old side; one at a time half of it.
        XCTAssertEqual(try apply("a\nB\nc\n", h, ids(h[0], [1, 2]), .reverse), "a\nb\nc\n")
        XCTAssertEqual(try apply("a\nB\nc\n", h, ids(h[0], [2]), .reverse), "a\nc\n")
        XCTAssertEqual(try apply("a\nB\nc\n", h, ids(h[0], [1]), .reverse), "a\nb\nB\nc\n")
    }

    func testTheWholePatchIsTheNewSideForwardAndTheOldSideReverse() throws {
        let h = hunks("@@ -1,2 +1,3 @@\n a\n-b\n+B\n+c\n@@ -9,2 +10,1 @@\n x\n-y\n")
        let old = "a\nb\n" + String(repeating: "m\n", count: 6) + "x\ny\n"
        let new = "a\nB\nc\n" + String(repeating: "m\n", count: 6) + "x\n"
        XCTAssertEqual(try apply(old, h, all(h), .forward), new)
        XCTAssertEqual(try apply(new, h, all(h), .reverse), old)
    }

    func testChoosingOneOfTwoHunksCopiesTheOtherThrough() throws {
        let h = hunks("@@ -1,2 +1,2 @@\n a\n-b\n+B\n@@ -6,2 +6,2 @@\n x\n-y\n+Y\n")
        let old = "a\nb\nc\nd\ne\nx\ny\n"
        XCTAssertEqual(try apply(old, h, HunkSelection.changedLines(of: h[1]), .forward), "a\nb\nc\nd\ne\nx\nY\n")
        XCTAssertEqual(try apply(old, h, HunkSelection.changedLines(of: h[0]), .forward), "a\nB\nc\nd\ne\nx\ny\n")
    }

    func testAnEmptyOldSideIsPlacedAfterItsLine() throws {
        // `-0,0`: a whole new file; `+3,0` style insertions after a line.
        let created = hunks("@@ -0,0 +1,2 @@\n+a\n+b\n")
        XCTAssertEqual(try apply("", created, ids(created[0], [1]), .forward), "b\n")
        XCTAssertEqual(try apply("", created, all(created), .forward), "a\nb\n")
        let inserted = hunks("@@ -2,0 +3,1 @@\n+x\n")
        XCTAssertEqual(try apply("a\nb\nc\n", inserted, all(inserted), .forward), "a\nb\nx\nc\n")
        XCTAssertEqual(try apply("a\nb\nx\nc\n", inserted, all(inserted), .reverse), "a\nb\nc\n")
    }

    func testAWholeFileDeletionLeavesNothing() throws {
        let h = hunks("@@ -1,2 +0,0 @@\n-a\n-b\n")
        XCTAssertEqual(try apply("a\nb\n", h, all(h), .forward), "")
        XCTAssertEqual(try apply("", h, all(h), .reverse), "a\nb\n")
        XCTAssertEqual(try apply("a\nb\n", h, ids(h[0], [0]), .forward), "b\n")
    }

    func testCRLFAndABOMSurvive() throws {
        let bom = "\u{FEFF}"
        let h = hunks("@@ -1,3 +1,3 @@\n \(bom)a\r\n-b\r\n+B\r\n c\r\n")
        let base = "\(bom)a\r\nb\r\nc\r\n"
        XCTAssertEqual(try apply(base, h, all(h), .forward), "\(bom)a\r\nB\r\nc\r\n")
        XCTAssertEqual(try apply(base, h, ids(h[0], [2]), .forward), "\(bom)a\r\nb\r\nB\r\nc\r\n")
        // Bytes outside the hunk are untouched, including a lone CR and a latin-1 byte.
        let raw = Data([0x61, 0x0D, 0x0A, 0xE9, 0x0A])   // a CRLF, é in latin-1, LF
        let h2 = hunks("@@ -1,1 +1,2 @@\n a\r\n+z\n")
        let out = try HunkSelection.apply(base: raw, hunks: h2, chosen: all(h2), direction: .forward)
        XCTAssertEqual(out, Data([0x61, 0x0D, 0x0A, 0x7A, 0x0A, 0xE9, 0x0A]))
    }

    func testTheFinalNewlineStateIsKept() throws {
        // `a b` with no final newline gains a line below, which also gives `b` its newline.
        let h = hunks("@@ -1,2 +1,3 @@\n a\n-b\n\\ No newline at end of file\n+b\n+c\n")
        XCTAssertEqual(try apply("a\nb", h, all(h), .forward), "a\nb\nc\n")
        XCTAssertEqual(try apply("a\nb\nc\n", h, all(h), .reverse), "a\nb")
        // Only the new line, not the change of `b`'s newline: it would glue `b` and `c`.
        XCTAssertThrowsError(try apply("a\nb", h, ids(h[0], [3]), .forward)) {
            XCTAssertEqual($0 as? HunkSelection.Failure, .splitsFinalNewline)
        }
        // A last line that stays as it is, with nothing after it, is fine.
        let tail = hunks("@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n\\ No newline at end of file\n")
        XCTAssertEqual(try apply("a\nb\nc", tail, all(tail), .forward), "a\nB\nc")
        XCTAssertEqual(try apply("a\nb\nc", tail, ids(tail[0], [1]), .forward), "a\nc")
    }

    func testAStaleBaseIsRefusedAndNothingIsReturned() {
        let h = hunks("@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n")
        for stale in ["a\nX\nc\n", "a\nb\nd\n", "a\nb\n", "", "a\r\nb\r\nc\r\n"] {
            XCTAssertThrowsError(try apply(stale, h, all(h), .forward), stale) {
                guard case HunkSelection.Failure.baseDiffers = $0 else { return XCTFail("\($0)") }
            }
        }
        XCTAssertThrowsError(try apply("a\nb\nc\n", h, all(h), .reverse))   // the old side is not the new side
    }

    func testNothingSelectedAndForeignIDsAreRefused() {
        let h = hunks("@@ -1,2 +1,2 @@\n a\n-b\n+B\n")
        let other = hunks("@@ -1,2 +1,2 @@\n z\n-q\n+Q\n")
        for chosen in [Set<DiffLineID>(), ids(h[0], [0]), ids(other[0], [1, 2]), [.revealed(h[0].id.file, old: 1, new: 1)]] {
            XCTAssertThrowsError(try apply("a\nb\n", h, chosen, .forward)) {
                XCTAssertEqual($0 as? HunkSelection.Failure, .nothingSelected)
            }
        }
    }

    func testHunksOutOfOrderAreMalformed() {
        let h = hunks("@@ -1,2 +1,2 @@\n a\n-b\n+B\n@@ -4,2 +4,2 @@\n x\n-y\n+Y\n")
        XCTAssertThrowsError(try apply("a\nb\nc\nx\ny\n", [h[1], h[0]], all(h), .forward)) {
            XCTAssertEqual($0 as? HunkSelection.Failure, .malformedHunk)
        }
    }

    func testAnEmptyContextLineWithoutAPrefixIsContext() throws {
        let h = hunks("@@ -1,3 +1,3 @@\n a\n\n-b\n+B\n")
        XCTAssertEqual(try apply("a\n\nb\n", h, all(h), .forward), "a\n\nB\n")
    }

    // MARK: The index line

    func testTheIndexLineIsReadFromTheHeader() {
        let sha = String(repeating: "a", count: 40), zero = String(repeating: "0", count: 40)
        func header(_ line: String) -> Data { Data("diff --git a/f b/f\n\(line)\n--- a/f\n+++ b/f\n".utf8) }
        XCTAssertEqual(HunkSelection.indexLine(of: header("index \(sha)..\(zero) 100644"))?.old, sha)
        XCTAssertEqual(HunkSelection.indexLine(of: header("index \(sha)..\(zero) 100644"))?.new, zero)
        XCTAssertEqual(HunkSelection.indexLine(of: header("index \(zero)..\(sha)"))?.old, zero)
        XCTAssertNil(HunkSelection.indexLine(of: header("index \(sha)")))
        XCTAssertNil(HunkSelection.indexLine(of: header("index xyz..\(sha)")))
        XCTAssertNil(HunkSelection.indexLine(of: Data("diff --git a/f b/f\nold mode 100644\nnew mode 100755\n".utf8)))
    }

    // MARK: Random patches

    /// Small line-based diff with context, enough to produce realistic hunks to select from.
    private struct Patch {
        let old: [String]
        let new: [String]
        let text: String

        init(old: [String], new: [String], context: Int) {
            self.old = old; self.new = new
            // LCS table.
            let n = old.count, m = new.count
            var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i][j] = old[i] == new[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                }
            }
            enum Op { case keep(String), del(String), add(String) }
            var ops: [Op] = []
            var i = 0, j = 0
            while i < n || j < m {
                if i < n, j < m, old[i] == new[j] { ops.append(.keep(old[i])); i += 1; j += 1 }
                else if j < m, i == n || table[i][j + 1] >= table[i + 1][j] { ops.append(.add(new[j])); j += 1 }
                else { ops.append(.del(old[i])); i += 1 }
            }
            // Group changes with `context` lines around them; merge groups whose contexts touch.
            let changed = ops.indices.filter { if case .keep = ops[$0] { return false } else { return true } }
            var groups: [ClosedRange<Int>] = []
            for index in changed {
                let low = max(0, index - context), high = min(ops.count - 1, index + context)
                if let last = groups.last, low <= last.upperBound + 1 { groups[groups.count - 1] = last.lowerBound...high }
                else { groups.append(low...high) }
            }
            var out = "diff --git a/f b/f\n--- a/f\n+++ b/f\n"
            for group in groups {
                var oldStart = 1, newStart = 1
                for op in ops[..<group.lowerBound] {
                    switch op { case .keep: oldStart += 1; newStart += 1; case .del: oldStart += 1; case .add: newStart += 1 }
                }
                var body = "", oldCount = 0, newCount = 0
                for op in ops[group] {
                    switch op {
                    case .keep(let l): body += " " + l; oldCount += 1; newCount += 1
                    case .del(let l): body += "-" + l; oldCount += 1
                    case .add(let l): body += "+" + l; newCount += 1
                    }
                }
                let start = oldCount == 0 ? oldStart - 1 : oldStart, nStart = newCount == 0 ? newStart - 1 : newStart
                out += "@@ -\(start),\(oldCount) +\(nStart),\(newCount) @@\n" + body
            }
            text = out
        }
    }

    func testRandomPatchesAgreeWithTheirSides() throws {
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
        let alphabet = ["a\n", "b\n", "c\n", "d\r\n", "e\n", "\n", "f\r\n"]
        for round in 0..<300 {
            let old = (0..<next(14)).map { _ in alphabet[next(alphabet.count)] }
            var new = old
            for _ in 0..<next(5) {
                switch next(3) {
                case 0 where !new.isEmpty: new.remove(at: next(new.count))
                case 1: new.insert(alphabet[next(alphabet.count)], at: next(new.count + 1))
                case 2 where !new.isEmpty: new[next(new.count)] = alphabet[next(alphabet.count)]
                default: break
                }
            }
            let patch = Patch(old: old, new: new, context: 1 + next(3))
            let h = ParsedDiff(patch.text).files.first?.hunks ?? []
            let oldBytes = Data(old.joined().utf8), newBytes = Data(new.joined().utf8)
            guard !h.isEmpty else { XCTAssertEqual(old, new, "round \(round)"); continue }
            XCTAssertEqual(try HunkSelection.apply(base: oldBytes, hunks: h, chosen: all(h), direction: .forward), newBytes, "round \(round)\n\(patch.text)")
            XCTAssertEqual(try HunkSelection.apply(base: newBytes, hunks: h, chosen: all(h), direction: .reverse), oldBytes, "round \(round)\n\(patch.text)")
            // Undoing a set of changes from the new side is making the others from the old side.
            let every = Array(all(h))
            let picked = Set(every.filter { _ in next(2) == 0 })
            guard !picked.isEmpty, picked.count < every.count else { continue }
            let rest = Set(every).subtracting(picked)
            XCTAssertEqual(
                try HunkSelection.apply(base: newBytes, hunks: h, chosen: picked, direction: .reverse),
                try HunkSelection.apply(base: oldBytes, hunks: h, chosen: rest, direction: .forward),
                "round \(round)\n\(patch.text)")
        }
    }
}
