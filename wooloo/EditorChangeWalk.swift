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

    // MARK: Stops

    /// `stops` in the order of the walk: by landing line and, where two land on the same one, the one with lines last, so
    /// that it is the current one there. Every stop stays: all of them count in "m".
    static func normalized(_ stops: [EditorChangeStop], lineCount: Int) -> [EditorChangeStop] {
        stops.sorted {
            let (a, b) = ($0.landing(lineCount: lineCount), $1.landing(lineCount: lineCount))
            return a != b ? a < b : ($0.count == 0 && $1.count > 0)
        }
    }

    // MARK: Walking
    //
    // `stops` are in the order `normalized` gives, `line` is the cursor's 0-based line, and `lineCount` the text's. A move
    // goes to the last stop of the ones that land on one line (the one with lines) and the cursor goes to that landing line,
    // so the stop the cursor is on afterwards is the one walked to: a move never stays in place or loops between two.

    /// The stop the cursor's line is on: the last that lands at or before it, if it covers it.
    static func current(line: Int, in stops: [EditorChangeStop], lineCount: Int) -> Int? {
        guard let index = stops.lastIndex(where: { $0.landing(lineCount: lineCount) <= line }),
              line <= stops[index].lastLanding(lineCount: lineCount) else { return nil }
        return index
    }

    /// The stop after the cursor: the first that lands on a later line than the current one (or than the cursor); the
    /// first one past the last.
    static func next(from line: Int, in stops: [EditorChangeStop], lineCount: Int) -> Int? {
        guard !stops.isEmpty else { return nil }
        let from = current(line: line, in: stops, lineCount: lineCount).map { stops[$0].landing(lineCount: lineCount) } ?? line
        let first = stops.firstIndex { $0.landing(lineCount: lineCount) > from } ?? 0
        return groupLast(first, in: stops, lineCount: lineCount)
    }

    /// The stop before the cursor: the last that lands on an earlier line than the current one, even from the middle of the
    /// current one (or than the cursor); the last one before the first.
    static func previous(from line: Int, in stops: [EditorChangeStop], lineCount: Int) -> Int? {
        guard !stops.isEmpty else { return nil }
        let from = current(line: line, in: stops, lineCount: lineCount).map { stops[$0].landing(lineCount: lineCount) } ?? line
        return stops.lastIndex { $0.landing(lineCount: lineCount) < from } ?? stops.count - 1
    }

    private static func groupLast(_ index: Int, in stops: [EditorChangeStop], lineCount: Int) -> Int {
        var last = index
        while last + 1 < stops.count, stops[last + 1].landing(lineCount: lineCount) == stops[index].landing(lineCount: lineCount) { last += 1 }
        return last
    }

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

    /// The status item's short form, for a narrow bar: "2/5", "4 ±"; nil where there is no count to shorten.
    static func shortStatus(line: Int, stops: [EditorChangeStop], lineCount: Int, tracking: EditorGitTracking) -> String? {
        guard tracking == .tracked, !stops.isEmpty else { return status(line: line, stops: stops, lineCount: lineCount, tracking: tracking) }
        if let current = current(line: line, in: stops, lineCount: lineCount) { return "\(current + 1)/\(stops.count)" }
        return "\(stops.count) ±"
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
