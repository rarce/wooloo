import Foundation

extension ReviewScope: Codable {}

/// A line of a note: what it says and where it was, to be found again in a later diff of the same file.
/// It has the fields of `DiffAnchor` but no file key: a note names its file by `ReviewNote.path`.
struct ReviewNoteAnchor: Codable, Hashable, Sendable {
    enum Side: String, Codable, Sendable { case old, new }

    var side: Side
    var line: Int
    var text: String
    /// The text of up to two lines before it on that side within its hunk, nearest last.
    var before: [String]
}

/// One line of the quotation: its mark (" ", "+" or "-") and its text, as the person saw it.
struct ReviewNoteQuotedLine: Codable, Hashable, Sendable {
    var mark: String
    var text: String
}

/// What a person wrote about some lines of a review (epic #385, issue #393).
struct ReviewNote: Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case line, range, hunk }

    /// What the note's lines are looked for in (editor epic #441, issue #447): a diff of its `scope`, or the file in
    /// the work tree. Only `.workTree` is written to the notes file; a note with no key is a note of a diff.
    enum Anchoring: String, Codable, Sendable { case diff, workTree }

    static let maximumTextBytes = 8 * 1024
    static let maximumQuoteLines = 40
    static let maximumQuoteColumns = 300

    var id: UUID
    var created: Date
    /// What the person wrote.
    var text: String
    /// The file's path in the diff: its new path, or its old path for a deleted file.
    var path: String
    /// The scope it was written in: which two versions its line numbers are about.
    var scope: ReviewScope
    var kind: Kind
    var start: ReviewNoteAnchor
    var end: ReviewNoteAnchor
    /// The lines as the person saw them, never rewritten when the code moves.
    var quote: [ReviewNoteQuotedLine]
    /// Lines of the selection the quotation does not hold (it is cut at `maximumQuoteLines`).
    var omittedQuoteLines: Int
    /// Whether the lines are those of a diff of `scope`, or of the file as it is in the work tree. Every reader of
    /// `scope` looks at this first: a work-tree note's scope is `.all` only so that its wording is "line 42".
    var anchoring: Anchoring = .diff
}

extension ReviewNote: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, created, text, path, scope, kind, start, end, quote, omittedQuoteLines, anchoring
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        created = try values.decode(Date.self, forKey: .created)
        text = try values.decode(String.self, forKey: .text)
        path = try values.decode(String.self, forKey: .path)
        scope = try values.decode(ReviewScope.self, forKey: .scope)
        kind = try values.decode(Kind.self, forKey: .kind)
        start = try values.decode(ReviewNoteAnchor.self, forKey: .start)
        end = try values.decode(ReviewNoteAnchor.self, forKey: .end)
        quote = try values.decode([ReviewNoteQuotedLine].self, forKey: .quote)
        omittedQuoteLines = try values.decode(Int.self, forKey: .omittedQuoteLines)
        anchoring = try values.decodeIfPresent(Anchoring.self, forKey: .anchoring) ?? .diff
    }

    /// The key `anchoring` is written only for a work-tree note, so a file with none is version 1 as before.
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(created, forKey: .created)
        try values.encode(text, forKey: .text)
        try values.encode(path, forKey: .path)
        try values.encode(scope, forKey: .scope)
        try values.encode(kind, forKey: .kind)
        try values.encode(start, forKey: .start)
        try values.encode(end, forKey: .end)
        try values.encode(quote, forKey: .quote)
        try values.encode(omittedQuoteLines, forKey: .omittedQuoteLines)
        if anchoring == .workTree { try values.encode(anchoring, forKey: .anchoring) }
    }
}

/// Where a note's end is in the diff now.
struct ReviewNotePlace: Equatable, Sendable {
    let id: DiffLineID
    let side: ReviewNoteAnchor.Side
    let line: Int
}

/// What a diff says about a note.
enum ReviewNoteResolution: Equatable, Sendable {
    /// Both ends were found, the end not before the start.
    case located(start: ReviewNotePlace, end: ReviewNotePlace)
    /// The note's file is loaded and its lines are not there.
    case outdated
    /// The diff has not loaded the note's file yet.
    case pending
    /// Nothing is claimed: the note's scope could not be read.
    case unchecked
    /// A note on the file: both ends were found in its text, as file line numbers, the end not before the start.
    case inFile(start: Int, end: Int)
}

enum ReviewNoteAnchors {
    /// A line of the file on one side, in patch order.
    struct Candidate {
        let id: DiffLineID
        let order: Int
        let number: Int
        let text: String
        let before: [String]
    }

    /// The lines of `file` that exist on `side`, with the up to two lines before each within its hunk.
    static func candidates(in file: DiffFile, side: ReviewNoteAnchor.Side) -> [Candidate] {
        var result: [Candidate] = []
        var order = 0
        for hunk in file.hunks {
            var before: [String] = []
            for (ordinal, line) in hunk.lines.enumerated() {
                defer { order += 1 }
                guard let number = side == .old ? line.oldNumber : line.newNumber else { continue }
                result.append(Candidate(id: .hunkLine(hunk.id, ordinal: ordinal), order: order, number: number,
                                        text: line.text, before: Array(before.suffix(2))))
                before.append(line.text)
            }
        }
        return result
    }

    /// The line `anchor` names in `file`: the same number and text, else, for an anchor that kept two lines before
    /// it, the nearest with the same text and the same lines before it. A line with the same text and nothing else the same is not it: a note on a `}`
    /// whose line is gone must not land on another `}` (`DiffAnchor.resolve` has that third tier, for scrolling).
    static func locate(_ anchor: ReviewNoteAnchor, in file: DiffFile) -> (place: ReviewNotePlace, order: Int)? {
        let all = candidates(in: file, side: anchor.side)
        func place(_ candidate: Candidate) -> (ReviewNotePlace, Int) {
            (ReviewNotePlace(id: candidate.id, side: anchor.side, line: candidate.number), candidate.order)
        }
        if let exact = all.first(where: { $0.number == anchor.line && $0.text == anchor.text }) { return place(exact) }
        // Tier 2 needs the two lines before the line: a note at the start of a hunk has fewer, and every other hunk
        // that starts with the same text would match it. Then only the same number and text find it again.
        guard anchor.before.count == 2 else { return nil }
        let near = all.filter { $0.text == anchor.text && $0.before == anchor.before }
            .min { abs($0.number - anchor.line) < abs($1.number - anchor.line) }
        return near.map(place)
    }

    /// What `diff` says about `note`. `loadedPaths` holds the paths whose patch the diff has read: a file with
    /// no hunks that is not in it is pending, not outdated.
    static func resolve(_ note: ReviewNote, in diff: ParsedDiff, loadedPaths: Set<String>) -> ReviewNoteResolution {
        // A note on the file is not judged by a diff: `ReviewNoteWorkTree.resolve` reads the file.
        guard note.anchoring == .diff else { return .unchecked }
        guard let file = diff.files.first(where: { $0.path == note.path }), !file.hunks.isEmpty else {
            return loadedPaths.contains(note.path) ? .outdated : .pending
        }
        guard let first = locate(note.start, in: file), let last = locate(note.end, in: file), first.order <= last.order else {
            return .outdated
        }
        return .located(start: first.place, end: last.place)
    }

    /// The margin marks of `notes` in `diff` (#417 N4): a located note on its last line; an outdated one whose file
    /// still has hunks, on the line of its side nearest where it was, marked outdated. Other notes have no line.
    ///
    /// A note on the file is marked only where the diff's new side is the work tree (`scope`), on the new-side line
    /// with its number, and never when outdated: it is not tied to a diff line. `notes` holds the notes of `scope`
    /// and the notes on the file; this decides which of them are marked.
    static func markers(_ notes: [ReviewNote], resolutions: [UUID: ReviewNoteResolution], scope: ReviewScope? = nil,
                        in diff: ParsedDiff) -> [DiffLineID: DiffLineDecoration] {
        var marks: [DiffLineID: DiffLineDecoration] = [:]
        for note in notes {
            if note.anchoring == .workTree {
                guard let scope, scope.newSideIsWorkTree, case .inFile(_, let end)? = resolutions[note.id],
                      let file = diff.files.first(where: { $0.path == note.path }),
                      let line = candidates(in: file, side: .new).first(where: { $0.number == end }) else { continue }
                marks[line.id, default: DiffLineDecoration()].noteCount += 1
                continue
            }
            switch resolutions[note.id] {
            case .located(_, let end)?:
                marks[end.id, default: DiffLineDecoration()].noteCount += 1
            case .outdated?:
                guard let file = diff.files.first(where: { $0.path == note.path }),
                      let nearest = candidates(in: file, side: note.end.side)
                        .min(by: { abs($0.number - note.end.line) < abs($1.number - note.end.line) }) else { continue }
                marks[nearest.id, default: DiffLineDecoration()].noteCount += 1
                marks[nearest.id, default: DiffLineDecoration()].outdated = true
            default:
                continue
            }
        }
        return marks
    }

    /// The paths of `paths` whose diff is settled: their patch is read, or the list of the scope is complete and
    /// does not have them (nothing changed there any more), so a note on them is outdated and not pending forever.
    static func settledPaths(_ paths: Set<String>, listIsComplete: Bool, isListed: (String) -> Bool,
                             isLoaded: (String) -> Bool) -> Set<String> {
        paths.filter { isLoaded($0) || (listIsComplete && !isListed($0)) }
    }

    // MARK: Making a note

    private static func anchor(of line: DiffLine, before: [String]) -> ReviewNoteAnchor? {
        let side: ReviewNoteAnchor.Side = line.kind == .removed ? .old : .new
        guard let number = side == .old ? line.oldNumber : line.newNumber else { return nil }
        return ReviewNoteAnchor(side: side, line: number, text: line.text, before: before)
    }

    /// The up to two lines before `ordinal` on `side` within the hunk.
    private static func before(_ ordinal: Int, side: ReviewNoteAnchor.Side, in hunk: DiffHunk) -> [String] {
        var result: [String] = []
        for line in hunk.lines[..<ordinal] where (side == .old ? line.oldNumber : line.newNumber) != nil {
            result.append(line.text)
        }
        return Array(result.suffix(2))
    }

    private static func mark(_ kind: DiffLine.Kind) -> String {
        switch kind {
        case .context: " "
        case .added: "+"
        case .removed: "-"
        }
    }

    /// A note on the hunk lines `ids` (patch order, one file), as the diff shows them now. Nil when there is
    /// nothing to note: no lines, lines of two files, or a line the diff does not have.
    static func make(lines ids: [DiffLineID], text: String, scope: ReviewScope, in diff: ParsedDiff,
                     id: UUID = UUID(), created: Date = Date()) -> ReviewNote? {
        guard let first = ids.first, let last = ids.last, case .hunkLine(let firstHunk, let firstOrdinal) = first,
              case .hunkLine(let lastHunk, let lastOrdinal) = last, firstHunk.file == lastHunk.file,
              let file = diff.files.first(where: { $0.key == firstHunk.file }),
              let firstIndex = file.hunks.firstIndex(where: { $0.id == firstHunk }),
              let lastIndex = file.hunks.firstIndex(where: { $0.id == lastHunk }),
              file.hunks[firstIndex].lines.indices.contains(firstOrdinal),
              file.hunks[lastIndex].lines.indices.contains(lastOrdinal) else { return nil }
        let startLine = file.hunks[firstIndex].lines[firstOrdinal]
        let endLine = file.hunks[lastIndex].lines[lastOrdinal]
        let startSide: ReviewNoteAnchor.Side = startLine.kind == .removed ? .old : .new
        let endSide: ReviewNoteAnchor.Side = endLine.kind == .removed ? .old : .new
        guard let start = anchor(of: startLine, before: before(firstOrdinal, side: startSide, in: file.hunks[firstIndex])),
              let end = anchor(of: endLine, before: before(lastOrdinal, side: endSide, in: file.hunks[lastIndex])) else { return nil }
        var quoted: [ReviewNoteQuotedLine] = []
        for lineID in ids {
            guard let line = diff.line(lineID) else { return nil }
            quoted.append(ReviewNoteQuotedLine(mark: mark(line.kind), text: cut(line.text)))
        }
        return note(id: id, created: created, text: text, path: file.path, scope: scope,
                    kind: ids.count == 1 ? .line : .range, start: start, end: end, quoted: quoted)
    }

    /// A note on a hunk: its first to its last changed line, quoting the whole hunk with its context.
    static func make(hunk hunkID: DiffHunkID, text: String, scope: ReviewScope, in diff: ParsedDiff,
                     id: UUID = UUID(), created: Date = Date()) -> ReviewNote? {
        guard let file = diff.files.first(where: { $0.key == hunkID.file }),
              let hunk = file.hunks.first(where: { $0.id == hunkID }),
              let firstChanged = hunk.lines.firstIndex(where: { $0.kind != .context }),
              let lastChanged = hunk.lines.lastIndex(where: { $0.kind != .context }),
              let start = anchor(of: hunk.lines[firstChanged], before: before(firstChanged, side: hunk.lines[firstChanged].kind == .removed ? .old : .new, in: hunk)),
              let end = anchor(of: hunk.lines[lastChanged], before: before(lastChanged, side: hunk.lines[lastChanged].kind == .removed ? .old : .new, in: hunk))
        else { return nil }
        let quoted = hunk.lines.map { ReviewNoteQuotedLine(mark: mark($0.kind), text: cut($0.text)) }
        return note(id: id, created: created, text: text, path: file.path, scope: scope,
                    kind: .hunk, start: start, end: end, quoted: quoted)
    }

    private static func note(id: UUID, created: Date, text: String, path: String, scope: ReviewScope, kind: ReviewNote.Kind,
                             start: ReviewNoteAnchor, end: ReviewNoteAnchor, quoted: [ReviewNoteQuotedLine]) -> ReviewNote {
        let kept = Array(quoted.prefix(ReviewNote.maximumQuoteLines))
        return ReviewNote(id: id, created: created, text: text, path: path, scope: scope, kind: kind, start: start, end: end,
                          quote: kept, omittedQuoteLines: quoted.count - kept.count)
    }

    /// A line cut at `maximumQuoteColumns` characters, with `…` where it was.
    static func cut(_ text: String) -> String {
        text.count > ReviewNote.maximumQuoteColumns ? String(text.prefix(ReviewNote.maximumQuoteColumns)) + "…" : text
    }
}
