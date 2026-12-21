import Foundation

// Notes on the file in the work tree (editor epic #441, issue #447): how their lines are found again in the file
// as it is on disk, the cache of the files that were read, and how the editor makes one. Foundation-only, so it is
// tested without a Mac; the reading of the files and what the review does with the result are in
// `ReviewSession+WorkTreeNotes.swift`.

/// What the file of a note on the file says now.
enum ReviewWorkTreeFile: Equatable, Sendable {
    /// The file's text, split into lines (`ReviewNoteWorkTree.lines(of:)`).
    case lines([String])
    /// The file is not there any more.
    case missing
    /// Not text, over the size limit, or not readable: nothing can be claimed about the note's lines.
    case unreadable
}

/// The files that have notes, by path, each with the content hash it was read at: a file is read again only when
/// its hash is another one.
struct ReviewWorkTreeFiles: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        var hash: String
        var file: ReviewWorkTreeFile
    }

    private var entries: [String: Entry] = [:]

    func file(for path: String) -> ReviewWorkTreeFile? { entries[path]?.file }

    /// Whether `path` must be read: it was never, or at another hash, or the hash is not known.
    func needsRead(_ path: String, hash: String?) -> Bool {
        guard let hash, !hash.isEmpty else { return true }
        return entries[path]?.hash != hash
    }

    mutating func store(_ file: ReviewWorkTreeFile, hash: String, for path: String) {
        entries[path] = Entry(hash: hash, file: file)
    }

    /// Forgets the files no note is on.
    mutating func keep(only paths: Set<String>) {
        entries = entries.filter { paths.contains($0.key) }
    }
}

enum ReviewNoteWorkTree {
    /// The longest line a note keeps whole (its anchors hold the text of a line and of the two before it).
    static let maximumAnchorBytes = 4_096

    /// The lines of a file: its text split at `"\n"` only (a `"\r"` stays in its line, so CRLF files are split as
    /// the editor's change model splits them), without the empty piece a final `"\n"` leaves.
    static func lines(of text: String) -> [String] {
        var pieces = text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if pieces.last == "" { pieces.removeLast() }
        return pieces
    }

    /// The 1-based number of the line `anchor` names in `lines`: the same number and text, else, for an anchor that
    /// kept two lines before it, the nearest line with the same text and the same two lines before it. An anchor on
    /// the first lines of a file has fewer than two, so only its own number and text find it: a note on a `}` near
    /// the start must not land on another `}`.
    static func locate(_ anchor: ReviewNoteAnchor, in lines: [String]) -> Int? {
        if anchor.line >= 1, anchor.line <= lines.count, lines[anchor.line - 1] == anchor.text { return anchor.line }
        guard anchor.before.count == 2, lines.count > 2 else { return nil }
        var best: Int?
        for index in 2..<lines.count where lines[index] == anchor.text && lines[index - 2] == anchor.before[0]
            && lines[index - 1] == anchor.before[1] {
            if best == nil || abs(index + 1 - anchor.line) < abs(best! - anchor.line) { best = index + 1 }
        }
        return best
    }

    /// What the file says about a note on it. Not being in a diff is never a reason to be outdated.
    static func resolve(_ note: ReviewNote, file: ReviewWorkTreeFile?) -> ReviewNoteResolution {
        switch file {
        case nil: return .pending
        case .unreadable?: return .unchecked
        case .missing?: return .outdated
        case .lines(let lines)?:
            guard let first = locate(note.start, in: lines), let last = locate(note.end, in: lines), first <= last else {
                return .outdated
            }
            return .inFile(start: first, end: last)
        }
    }

    /// The paths of the notes on the file, sorted, once each.
    static func paths(of notes: [ReviewNote]) -> [String] {
        Array(Set(notes.filter { $0.anchoring == .workTree }.map(\.path))).sorted()
    }

    // MARK: Making a note

    /// A note on lines `firstLine` to `lastLine` (1-based, both included) of a file whose text is `fileText`, with
    /// `text` as what the person wrote (the inbox checks it). Nil when the range is not in the file,
    /// or the first or last line is over `maximumAnchorBytes`. A line before an end that is too long is not stored, nor the
    /// ones before it: that end keeps fewer than two lines before it, so text alone never moves it. The path is
    /// relative to the worktree.
    static func make(path: String, firstLine: Int, lastLine: Int, in fileText: String, text: String = "",
                     id: UUID = UUID(), created: Date = Date()) -> ReviewNote? {
        let all = lines(of: fileText)
        guard firstLine >= 1, lastLine >= firstLine, lastLine <= all.count else { return nil }
        func anchor(_ number: Int) -> ReviewNoteAnchor? {
            guard all[number - 1].utf8.count <= maximumAnchorBytes else { return nil }
            // Nearest last; a line too long ends the run, so a minified neighbour never blocks a note.
            var before: [String] = []
            for line in all[max(number - 3, 0)..<(number - 1)].reversed() {
                guard line.utf8.count <= maximumAnchorBytes else { break }
                before.insert(line, at: 0)
            }
            return ReviewNoteAnchor(side: .new, line: number, text: all[number - 1], before: before)
        }
        guard let start = anchor(firstLine), let end = anchor(lastLine) else { return nil }
        let quoted = all[(firstLine - 1)..<lastLine].map { ReviewNoteQuotedLine(mark: " ", text: ReviewNoteAnchors.cut($0)) }
        let kept = Array(quoted.prefix(ReviewNote.maximumQuoteLines))
        return ReviewNote(id: id, created: created, text: text, path: path, scope: .all,
                          kind: firstLine == lastLine ? .line : .range, start: start, end: end, quote: kept,
                          omittedQuoteLines: quoted.count - kept.count, anchoring: .workTree)
    }
}
