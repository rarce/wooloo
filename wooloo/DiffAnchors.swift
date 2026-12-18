import Foundation

/// Which file a diff row is about: its paths' exact bytes (old and new, unquoted), so two files never
/// share a key and a name that is not UTF-8 is kept as it is.
struct DiffFileKey: Hashable, Sendable {
    let old: Data?
    let new: Data?
}

/// A hunk's identity across refreshes. It is made of the file, a hash of the hunk's function context
/// and of its first changed line with its `+` or `-` marker, and an occurrence number among the
/// file's hunks with the same hash, in file order. A hunk added or removed elsewhere in the file does
/// not change it.
struct DiffHunkID: Hashable, Sendable {
    let file: DiffFileKey
    let hash: UInt64
    let occurrence: Int

    /// What a hunk has before its file has been read.
    static let unassigned = DiffHunkID(file: DiffFileKey(old: nil, new: nil), hash: 0, occurrence: 0)
}

/// A line of a diff, the same in every display mode: a hunk's line by its place in the hunk, or a
/// context line revealed from between hunks by its line numbers.
enum DiffLineID: Hashable, Sendable {
    case hunkLine(DiffHunkID, ordinal: Int)
    case revealed(DiffFileKey, old: Int, new: Int)

    var file: DiffFileKey {
        switch self {
        case .hunkLine(let hunk, _): hunk.file
        case .revealed(let file, _, _): file
        }
    }

    var hunk: DiffHunkID? {
        if case .hunkLine(let hunk, _) = self { return hunk }
        return nil
    }
}

/// A row of the built diff. File headers, end-of-file gaps and placeholders have no hunk id.
struct DiffRowID: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case fileHeader
        case hunkHeader
        /// Unchanged lines before the hunk the row names, or, with no hunk, those after the last one.
        case gap
        case placeholder
        /// A line in unified mode.
        case line(DiffLineID)
        /// A split row: the old side's line and the new side's, a context line on both.
        case pair(old: DiffLineID?, new: DiffLineID?)
    }

    let file: DiffFileKey
    let kind: Kind
    let hunk: DiffHunkID?
}

/// A line named by what it says and where it was, to be found again in a later diff of the same file.
struct DiffAnchor: Hashable, Sendable {
    enum Side: Hashable, Sendable { case old, new }

    let file: DiffFileKey
    let side: Side
    let line: Int
    let text: String
    /// The text of up to two lines before it on that side within its hunk, nearest last.
    let before: [String]

    /// The anchor of the hunk line `id` in `diff`, or nil when the diff has no such line.
    init?(_ id: DiffLineID, side: Side, in diff: ParsedDiff) {
        guard let candidate = diff.candidates(file: id.file, side: side).first(where: { $0.id == id }) else { return nil }
        self.init(file: id.file, side: side, line: candidate.number, text: candidate.text, before: candidate.before)
    }

    init(file: DiffFileKey, side: Side, line: Int, text: String, before: [String] = []) {
        self.file = file
        self.side = side
        self.line = line
        self.text = text
        self.before = before
    }

    /// The line this anchor names in `diff` now: the same number and text; else the nearest line with
    /// the same text and the same lines before it; else the nearest with the same text; else nil.
    func resolve(in diff: ParsedDiff) -> DiffLineID? {
        let candidates = diff.candidates(file: file, side: side)
        if let exact = candidates.first(where: { $0.number == line && $0.text == text }) { return exact.id }
        func nearest(_ matches: [ParsedDiff.Candidate]) -> DiffLineID? {
            matches.min { abs($0.number - line) < abs($1.number - line) }?.id
        }
        let sameText = candidates.filter { $0.text == text }
        return nearest(sameText.filter { $0.before == before }) ?? nearest(sameText)
    }
}

extension ParsedDiff {
    struct Candidate {
        let id: DiffLineID
        let number: Int
        let text: String
        let before: [String]
    }

    /// The lines of `file` that exist on `side`, in patch order, with the lines before each.
    fileprivate func candidates(file key: DiffFileKey, side: DiffAnchor.Side) -> [Candidate] {
        guard let file = files.first(where: { $0.key == key }) else { return [] }
        var result: [Candidate] = []
        for hunk in file.hunks {
            var before: [String] = []
            for (ordinal, line) in hunk.lines.enumerated() {
                guard let number = side == .old ? line.oldNumber : line.newNumber else { continue }
                result.append(Candidate(id: .hunkLine(hunk.id, ordinal: ordinal), number: number, text: line.text,
                                        before: Array(before.suffix(2))))
                before.append(line.text)
            }
        }
        return result
    }

    /// The hunk line `id` names, if the diff has it.
    func line(_ id: DiffLineID) -> DiffLine? {
        guard case .hunkLine(let hunkID, let ordinal) = id,
              let file = files.first(where: { $0.key == hunkID.file }),
              let hunk = file.hunks.first(where: { $0.id == hunkID }),
              hunk.lines.indices.contains(ordinal) else { return nil }
        return hunk.lines[ordinal]
    }
}
