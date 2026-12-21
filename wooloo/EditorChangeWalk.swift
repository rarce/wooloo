import Foundation

/// One change of the editor's gutter, as the keyboard walks it (#445). Lines are 0-based, as the gutter's.
struct EditorChangeStop: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case added, modified, deleted }

    /// The first changed line. For a deletion, the line after the removed ones (`lineCount` when they were the last).
    var line: Int
    /// Changed lines in the text; 0 for a deletion.
    var count: Int
    var kind: Kind

    /// The line the cursor goes to: the first changed line; for a deletion, the line after the removed ones, or the last line
    /// of the text when they were its last.
    func landing(lineCount: Int) -> Int { min(line, max(lineCount - 1, 0)) }

    /// The last line the stop covers: a deletion covers its landing line only.
    func lastLanding(lineCount: Int) -> Int { landing(lineCount: lineCount) + max(count, 1) - 1 }
}

/// Whether Git has a version of the file in its index, so a file with no changes can be told from one that is not in
/// Git. Unknown until the bases are read.
enum EditorGitTracking: Equatable, Sendable {
    case unknown, untracked, tracked
}

/// Walking the uncommitted changes of a file by keyboard, and what is said about it (#445). Pure: no UI framework.
enum EditorChangeWalk {
    /// The ruler lists up to this many changes in its value; beyond it, it says how many and where the first is.
    static let rulerListLimit = 10

    // MARK: Places

    /// The places the keyboard goes to, in line order: one for each landing line. Where two changes land on the same line
    /// (a deletion at the end of the file and the change on the last line, or a deletion and the change that starts where it
    /// is) they are one place, represented by the one with lines, so a place that nobody can reach is never counted. "m" in
    /// "Change n of m", the announcement and the ruler all count these.
    static func normalized(_ stops: [EditorChangeStop], lineCount: Int) -> [EditorChangeStop] {
        var result: [EditorChangeStop] = []
        for stop in stops.sorted(by: { $0.landing(lineCount: lineCount) < $1.landing(lineCount: lineCount) }) {
            if let last = result.last, last.landing(lineCount: lineCount) == stop.landing(lineCount: lineCount) {
                if last.count < stop.count { result[result.count - 1] = stop }
            } else {
                result.append(stop)
            }
        }
        return result
    }

    // MARK: Walking
    //
    // `stops` are the places `normalized` gives, `line` is the cursor's 0-based line, and `lineCount` the text's. A move puts
    // the cursor on the place's landing line, which is the place the cursor is then on: a move never stays in place or loops
    // between two.

    /// The place the cursor's line is on: the last that lands at or before it, if it covers it.
    static func current(line: Int, in stops: [EditorChangeStop], lineCount: Int) -> Int? {
        guard let index = stops.lastIndex(where: { $0.landing(lineCount: lineCount) <= line }),
              line <= stops[index].lastLanding(lineCount: lineCount) else { return nil }
        return index
    }

    /// The place after the cursor: after the current one, or the first that lands after the cursor's line; the first one
    /// past the last.
    static func next(from line: Int, in stops: [EditorChangeStop], lineCount: Int) -> Int? {
        guard !stops.isEmpty else { return nil }
        if let current = current(line: line, in: stops, lineCount: lineCount) { return (current + 1) % stops.count }
        return stops.firstIndex { $0.landing(lineCount: lineCount) > line } ?? 0
    }

    /// The place before the cursor: before the current one even from its middle, or the last that lands before the line; the
    /// last one before the first.
    static func previous(from line: Int, in stops: [EditorChangeStop], lineCount: Int) -> Int? {
        guard !stops.isEmpty else { return nil }
        if let current = current(line: line, in: stops, lineCount: lineCount) { return (current + stops.count - 1) % stops.count }
        return stops.lastIndex { $0.landing(lineCount: lineCount) < line } ?? stops.count - 1
    }

    // MARK: Keys

    /// Whether Next and Previous Change apply: the editor's text has the keyboard (not merely the panel the window shows,
    /// so the explorer's or a field's keys are left to them) and the file has changes to walk.
    static func appliesToKeys(hasKeyboard: Bool, changes: Int) -> Bool { hasKeyboard && changes > 0 }

    // MARK: Texts

    /// The status bar's item; nil while it is not known whether the file is in Git.
    static func status(line: Int, stops: [EditorChangeStop], lineCount: Int, tracking: EditorGitTracking) -> String? {
        switch tracking {
        case .unknown: return nil
        case .untracked: return "Not tracked"
        case .tracked:
            if stops.isEmpty { return "No changes" }
            if let current = current(line: line, in: stops, lineCount: lineCount) { return "Change \(current + 1) of \(stops.count)" }
            return stops.count == 1 ? "1 uncommitted change" : "\(stops.count) uncommitted changes"
        }
    }

    /// The status item's short form, for a narrow bar: "2/5", "4 changes"; nil where there is no count to shorten.
    static func shortStatus(line: Int, stops: [EditorChangeStop], lineCount: Int, tracking: EditorGitTracking) -> String? {
        guard tracking == .tracked, !stops.isEmpty else { return status(line: line, stops: stops, lineCount: lineCount, tracking: tracking) }
        if let current = current(line: line, in: stops, lineCount: lineCount) { return "\(current + 1)/\(stops.count)" }
        return stops.count == 1 ? "1 change" : "\(stops.count) changes"
    }

    /// "Change 2 of 5, lines 12–18, modified": what a move or a ruler marker says.
    static func announcement(index: Int, of count: Int, stop: EditorChangeStop, lineCount: Int) -> String {
        "Change \(index + 1) of \(count), \(description(of: stop, lineCount: lineCount))"
    }

    /// "lines 12–18, modified", "line 30, added", "lines removed above line 40" (a deletion says it already): 1-based lines.
    static func description(of stop: EditorChangeStop, lineCount: Int) -> String {
        stop.kind == .deleted ? place(of: stop, lineCount: lineCount) : "\(place(of: stop, lineCount: lineCount)), \(kindWord(stop))"
    }

    /// The ruler's accessibility value, capped: every change listed up to `rulerListLimit`, else how many and the first line.
    static func rulerValue(stops: [EditorChangeStop], lineCount: Int) -> String {
        guard let first = stops.first else { return "No changes" }
        let noun = stops.count == 1 ? "change" : "changes"
        guard stops.count <= rulerListLimit else { return "\(stops.count) \(noun); the first at line \(first.line + 1)" }
        let list = stops.map { entry($0, lineCount: lineCount) }.joined(separator: ", ")
        return "\(stops.count) \(noun): \(list)"
    }

    /// "lines 12–18 modified", "line 30 added", "lines removed above line 40": one change in the ruler's list.
    private static func entry(_ stop: EditorChangeStop, lineCount: Int) -> String {
        stop.kind == .deleted ? place(of: stop, lineCount: lineCount) : "\(place(of: stop, lineCount: lineCount)) \(kindWord(stop))"
    }

    private static func place(of stop: EditorChangeStop, lineCount: Int) -> String {
        switch stop.kind {
        // A text that ends with a newline has an empty last line, which is where a deletion at the end lands.
        case .deleted: return stop.line >= lineCount - 1 ? "lines removed at the end of the file" : "lines removed above line \(stop.line + 1)"
        default: return stop.count > 1 ? "lines \(stop.line + 1)–\(stop.line + stop.count)" : "line \(stop.line + 1)"
        }
    }

    private static func kindWord(_ stop: EditorChangeStop) -> String {
        switch stop.kind {
        case .added: return "added"
        case .modified: return "modified"
        case .deleted: return "deleted"
        }
    }
}
