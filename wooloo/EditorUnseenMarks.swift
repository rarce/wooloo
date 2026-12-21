import Foundation

// The quiet ring in the gutter for a change on disk that has not been seen (#481 N10): which hunks are unseen, which line
// each ring takes and what makes a hunk seen. The baseline and the notice are #444's (`EditorUnseenChanges.swift`); these
// are the rules of the rings only. Foundation only, so they are tested without a Mac.

/// One hunk of the baseline against the saved text, with the identity that tells it from the others across reloads.
struct EditorUnseenHunk: Equatable, Sendable {
    /// 0-based first line in the saved text, and how many lines it covers there (0 for a pure deletion, which sits
    /// before `line`).
    var line: Int
    var count: Int
    /// What the hunk is, not where: the hash of its new-side text and the number of identical hunks before it (a pure
    /// deletion: the hash of its old side), so a hunk that moves keeps it and one that a reload changes gets another.
    var identity: String

    var isDeletion: Bool { count == 0 }
}

/// A hunk as the diff reports it, with both sides' extents.
struct EditorUnseenSpan: Equatable, Sendable {
    var newLine: Int
    var newCount: Int
    var oldLine: Int
    var oldCount: Int
}

/// A ring to draw: its 1-based line in the buffer, the hunk it stands for, and what VoiceOver says.
struct EditorUnseenRing: Equatable, Sendable {
    var line: Int
    var identity: String

    var label: String { "Changed on disk, not seen yet, line \(line)" }
}

enum EditorUnseenMarks {
    /// The hunks with their identities. `old` and `new` are the baseline's and the saved text's lines (split at LF only).
    static func hunks(of spans: [EditorUnseenSpan], old: [String], new: [String]) -> [EditorUnseenHunk] {
        var before: [String: Int] = [:]
        return spans.map { span in
            let isDeletion = span.newCount == 0
            let side = isDeletion ? slice(old, span.oldLine, span.oldCount) : slice(new, span.newLine, span.newCount)
            let key = (isDeletion ? "d:" : "n:") + hash(side)
            let occurrence = before[key, default: 0]
            before[key] = occurrence + 1
            return EditorUnseenHunk(line: span.newLine, count: span.newCount, identity: "\(key)#\(occurrence)")
        }
    }

    private static func slice(_ lines: [String], _ start: Int, _ count: Int) -> [String] {
        guard start >= 0, count > 0, start < lines.count else { return [] }
        return Array(lines[start..<min(start + count, lines.count)])
    }

    /// FNV-1a over the lines and their separators: stable across runs, and equal texts give equal hashes.
    static func hash(_ lines: [String]) -> String {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for line in lines {
            for byte in line.utf8 { value = (value ^ UInt64(byte)) &* 0x100_0000_01b3 }
            value = (value ^ 10) &* 0x100_0000_01b3
        }
        return String(value, radix: 16)
    }

    /// The identities of the hunks a caret on any of `caretLines` (0-based) is in: a deletion is on the line it precedes,
    /// as in the peek (`EditorHunkPeek.hunk(atCursor:)`).
    static func hunks(at caretLines: [Int], in hunks: [EditorUnseenHunk]) -> Set<String> {
        var found: Set<String> = []
        for hunk in hunks {
            let last = hunk.line + max(hunk.count, 1) - 1
            if caretLines.contains(where: { $0 >= hunk.line && $0 <= last }) { found.insert(hunk.identity) }
        }
        return found
    }

    /// The rings to draw. A hunk with its identity in `seen` has none. A ring takes the hunk's first line; a line that
    /// carries a note mark (`noteLines`, 1-based) keeps it and the ring moves to the next line of the hunk without one, and
    /// a hunk with no such line has no ring. A line the text does not have (a deletion after the last line) has none. The
    /// buffer with unsaved edits has no rings: the hunks are lines of the saved text.
    static func rings(for hunks: [EditorUnseenHunk], seen: Set<String>, noteLines: Set<Int>, lineCount: Int,
                      isDirty: Bool) -> [EditorUnseenRing] {
        guard !isDirty else { return [] }
        return hunks.compactMap { hunk -> EditorUnseenRing? in
            guard !seen.contains(hunk.identity) else { return nil }
            let last = hunk.line + max(hunk.count, 1) - 1
            for zeroBased in hunk.line...max(last, hunk.line) where zeroBased < lineCount && !noteLines.contains(zeroBased + 1) {
                return EditorUnseenRing(line: zeroBased + 1, identity: hunk.identity)
            }
            return nil
        }
    }
}

/// When a selection change may make a hunk seen: not while the reload that drew the rings is still settling its own
/// selection (a reload resets it), only afterwards (#481 N10: "a selection change after the ring appeared").
struct EditorUnseenSeenGate: Equatable {
    /// How long after a ring is drawn the selection changes are the reload's own.
    static let settling: TimeInterval = 0.5

    private var armedAt: Date?

    /// The rings changed (new hunks, or the first draw): selection changes are the reload's until `settling` has passed.
    mutating func armed(at now: Date) { armedAt = now }

    func accepts(at now: Date) -> Bool {
        guard let armedAt else { return true }
        return now.timeIntervalSince(armedAt) >= Self.settling
    }
}
