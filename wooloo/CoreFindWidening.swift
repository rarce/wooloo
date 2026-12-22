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

    enum Drop: Equatable {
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
    /// streams can differ by a few lines at the moment they are compared, and that is not more history.
    static func verdict(paintComplete: Bool, candidateRows: () -> Int, candidateColumns: Int, displayedRows: () -> Int,
                        displayedColumns: Int, margin: Int, now: TimeInterval, started: TimeInterval,
                        quietUntil: TimeInterval) -> Verdict {
        if paintComplete {
            guard candidateColumns == displayedColumns else { return .drop(.otherColumns) }
            return candidateRows() > displayedRows() + max(margin, 0) ? .switchToCandidate : .drop(.notMore)
        }
        if now >= started + hardLimit || now >= quietUntil { return .drop(.late) }
        return .wait
    }

    /// The time the paint may stay quiet until: pushed back while bytes arrive, never past the hard limit.
    static func quietUntil(now: TimeInterval, hadBytes: Bool, current: TimeInterval, started: TimeInterval) -> TimeInterval {
        let pushed = hadBytes ? now + paintQuiet : current
        return min(pushed, started + hardLimit)
    }

    /// When the layout loop must look again: the earliest of the quiet end and the hard limit.
    static func nextCheck(quietUntil: TimeInterval, started: TimeInterval) -> TimeInterval {
        min(quietUntil, started + hardLimit)
    }
}
