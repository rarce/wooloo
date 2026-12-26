import Foundation

/// The rules of the deeper attach a new find in a herdr-core pane tries (#483, `openspec/changes/archive/2026-12-22-terminal-find-v2`, D7).
/// Foundation only: the attach itself is in `CoreTerminalPresentation`.
enum CoreFindWidening {
    /// The lines the candidate asks Core for: more than the emulator can hold (10 MB: about 16,000 rows of 80 columns),
    /// so Core's own `history_mb` and the emulator's cap are the limits.
    static let history = 50_000
    /// The candidate's paint is late when no byte of it arrived for this long. A candidate costs memory while it waits and
    /// nothing else (the displayed pane keeps working), and one dropped spends the try, so the wait is generous: a 5 MB
    /// replay over a slow link can stall for a moment between chunks.
    static let paintQuiet: TimeInterval = 1
    /// The longest a candidate lives, whatever arrives.
    static let hardLimit: TimeInterval = 10
    /// How long the switch waits for both streams to have brought the same output before it stops being particular.
    static let levelLimit: TimeInterval = 2

    enum Drop: Equatable {
        /// Core gave up the history halfway and painted the screen alone: rows are missing in between (#561).
        case cut
        /// Not more history than the pane already shows (or not enough more to be more than live output racing).
        case notMore
        /// The rows are of another width: they are not comparable.
        case otherColumns
        /// The paint ended no more, or took longer than the limit.
        case late
    }

    enum Verdict: Equatable {
        case wait
        case switchToCandidate
        case drop(Drop)
    }

    /// What to do with a candidate now. `margin` is the displayed pane's viewport rows: the live output of the two
    /// streams can differ by a few lines at the moment they are compared, and that is not more history. On the alternate
    /// screen neither shows its history, so the verdict waits until the program leaves it, however long that is.
    static func verdict(paintCut: Bool = false, alternateScreen: Bool = false, paintComplete: Bool, candidateRows: () -> Int, candidateColumns: Int, displayedRows: () -> Int,
                        displayedColumns: Int, margin: Int, now: TimeInterval, started: TimeInterval,
                        quietUntil: TimeInterval) -> Verdict {
        if paintCut { return .drop(.cut) }
        if paintComplete {
            if alternateScreen { return .wait }
            guard candidateColumns == displayedColumns else { return .drop(.otherColumns) }
            return candidateRows() > displayedRows() + max(margin, 0) ? .switchToCandidate : .drop(.notMore)
        }
        if now >= started + hardLimit || now >= quietUntil { return .drop(.late) }
        return .wait
    }

    /// Whether a candidate that holds more takes the pane's place now. `level`: both have brought the same output, so every
    /// row has its place in the other and nobody sees the switch. `losesPlace`: a scrolled view, a selection or a search
    /// would be lost without that.
    static func switches(level: Bool, losesPlace: Bool, now: TimeInterval, paintedAt: TimeInterval) -> Bool {
        level || (!losesPlace && now >= paintedAt + levelLimit)
    }

    /// The time the paint may stay quiet until: pushed back while bytes arrive, never past the hard limit.
    static func quietUntil(now: TimeInterval, hadBytes: Bool, current: TimeInterval, started: TimeInterval) -> TimeInterval {
        let pushed = hadBytes ? now + paintQuiet : current
        return min(pushed, started + hardLimit)
    }

    /// When the layout loop must look again: the earliest of the quiet end and the hard limit. With the paint complete, only
    /// output can change the verdict, except when the wait for the same output ends; nil when nothing is left to wait for.
    static func nextCheck(quietUntil: TimeInterval, started: TimeInterval, paintedAt: TimeInterval? = nil,
                          now: TimeInterval = 0) -> TimeInterval? {
        guard let paintedAt else { return min(quietUntil, started + hardLimit) }
        return [quietUntil, paintedAt + levelLimit].filter { $0 > now }.min()
    }
}

/// Where the rows of an attachment are in the one that took its place, when both had brought the same output (#561). Rows
/// count as in `HerdrPaneScrollback`. Each may have one blank row, which herdr-core leaves between the history and the
/// screen of its first picture, and which the other has elsewhere or not at all.
struct HerdrHistoryMove: Equatable, Sendable {
    /// The scrollback generation whose rows these were.
    let from: UInt64
    /// How far the end of the rows moved.
    let shift: Int
    let oldBlankRow: Int?
    let newBlankRow: Int?

    func row(_ row: Int) -> Int { point(row: row, column: 0).row }

    func point(row: Int, column: Int) -> (row: Int, column: Int) {
        // As if neither had a blank row above this one.
        var moved = row + shift
        var column = column
        if let oldBlankRow, row <= oldBlankRow {
            moved += 1
            // The blank row is not there: its place is the start of the next.
            if row == oldBlankRow { column = 0 }
        }
        if let newBlankRow, moved <= newBlankRow { moved -= 1 }
        return (moved, column)
    }
}
