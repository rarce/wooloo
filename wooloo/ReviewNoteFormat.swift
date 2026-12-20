import Foundation

/// The text a set of review notes becomes for an agent (epic #385, issue #393, design 4). It says only what
/// the notes' resolutions in their own scope say, and adds no instruction. The sanitiser runs afterwards, in
/// delivery and in Copy.
enum ReviewNoteFormat {
    /// Quoted lines in one note of a message; the rest is counted.
    static let maximumQuotedLines = 20
    static let outdatedSuffix = "(these lines are not in the diff any more; quoted as they were)"
    /// What an outdated note on the file says: its text is not in the file as it is on disk.
    static let outdatedInFileSuffix = "(these lines are not in the file any more; quoted as they were)"

    /// What each side of a diff is in `scope` (design 1).
    static func versionName(_ side: ReviewNoteAnchor.Side, in scope: ReviewScope) -> String {
        switch (scope, side) {
        case (.unstaged, .old): "the index"
        case (.unstaged, .new): "the work tree"
        case (.staged, .old): "HEAD"
        case (.staged, .new): "the staged version"
        case (.all, .old): "HEAD"
        case (.all, .new): "the work tree"
        case (.branch, .old): "the branch point"
        case (.branch, .new): "the work tree"
        }
    }

    /// The suffix of a line number that says which version it is about: nothing for the work tree.
    private static func suffix(_ side: ReviewNoteAnchor.Side, in scope: ReviewScope) -> String {
        let name = versionName(side, in: scope)
        return name == "the work tree" ? "" : " of \(name)"
    }

    private static func range(_ first: Int, _ last: Int) -> String { first == last ? "line \(first)" : "lines \(first)-\(last)" }

    /// Where a note is, in words, from the numbers of `start` and `end` (the located ones, or the note's own).
    static func place(of note: ReviewNote, start: (side: ReviewNoteAnchor.Side, line: Int),
                      end: (side: ReviewNoteAnchor.Side, line: Int)) -> String {
        // A note on the file has no scope to name: its line numbers are the file's.
        if note.anchoring == .workTree { return range(start.line, end.line) }
        let lead = note.kind == .hunk ? "hunk, " : ""
        if start.side == end.side {
            return lead + range(start.line, end.line) + suffix(start.side, in: note.scope)
        }
        let old = versionName(.old, in: note.scope), new = versionName(.new, in: note.scope)
        let from = "\(start.side.rawValue) \(start.line)", to = "\(end.side.rawValue) \(end.line)"
        return lead + "lines \(start.line)-\(end.line) (from \(from) to \(to); old is \(old), new is \(new))"
    }

    /// The place line of `note` given what its scope's diff says about it.
    static func place(of note: ReviewNote, resolution: ReviewNoteResolution) -> String {
        switch resolution {
        case .located(let start, let end):
            return place(of: note, start: (start.side, start.line), end: (end.side, end.line))
        case .inFile(let start, let end):
            return place(of: note, start: (.new, start), end: (.new, end))
        case .outdated:
            return place(of: note, start: (note.start.side, note.start.line), end: (note.end.side, note.end.line)) + " "
                + (note.anchoring == .workTree ? outdatedInFileSuffix : outdatedSuffix)
        case .pending, .unchecked:
            return place(of: note, start: (note.start.side, note.start.line), end: (note.end.side, note.end.line))
        }
    }

    /// The lines of the quotation to show, in order: all of them up to the cap, else the changed lines first and
    /// then context, in patch order; and how many were left out.
    static func quoted(_ note: ReviewNote) -> (lines: [ReviewNoteQuotedLine], omitted: Int) {
        let all = note.quote
        guard all.count > maximumQuotedLines else { return (all, note.omittedQuoteLines) }
        var chosen: Set<Int> = []
        for (index, line) in all.enumerated() where line.mark != " " && chosen.count < maximumQuotedLines { chosen.insert(index) }
        for index in all.indices where chosen.count < maximumQuotedLines { chosen.insert(index) }
        let lines = all.indices.filter(chosen.contains).map { all[$0] }
        return (lines, all.count - lines.count + note.omittedQuoteLines)
    }

    /// `notes` as one message. `resolutions` is what each note's own scope says now; a note without one is
    /// written as unchecked.
    static func message(for notes: [ReviewNote], worktree label: String, resolutions: [UUID: ReviewNoteResolution]) -> String {
        var out = "Review notes on \(label), \(notes.count) note\(notes.count == 1 ? "" : "s"):\n"
        for (index, note) in notes.enumerated() {
            out += "\n\(index + 1). \(note.path), \(place(of: note, resolution: resolutions[note.id] ?? .unchecked))\n"
            let shown = quoted(note)
            for line in shown.lines { out += "> \(line.mark)\(line.text)\n" }
            if shown.omitted > 0 { out += "> … \(shown.omitted) more line\(shown.omitted == 1 ? "" : "s")\n" }
            out += note.text
            if !note.text.hasSuffix("\n") { out += "\n" }
        }
        return out
    }
}
