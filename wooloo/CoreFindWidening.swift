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
    /// How long the switch waits to keep every place, before it no longer waits for a search or for the same output.
    static let levelLimit: TimeInterval = 2
    /// How long both streams must have been quiet to count as being at the same output, when the bytes cannot say: twice what
    /// Core took to answer the attach, within these limits.
    static let settling: ClosedRange<TimeInterval> = 0.1...1

    enum Drop: Equatable {
        /// Core gave up the history halfway and painted the screen alone: rows are missing in between (#561).
        case cut
        /// The switch would have lost the text that is selected or that a scrolled view shows (#561).
        case place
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

    enum Step: Equatable {
        case wait
        /// `keeping`: the rows of one are found in the other.
        case change(keeping: Bool)
        case drop(Drop)
    }

    /// What becomes of a candidate that holds more, `since` it could first take the pane's place. It does so as soon as both
    /// streams are at the `same` output and everything that has a place keeps it (`keeps`, asked only then). Later it also does
    /// if no text the person chose is lost by it (`holds`: selected text, or a view scrolled by hand); a search then starts
    /// again. If some is, the candidate goes, and the pane stays as it is.
    static func step(same: Bool, keeps: () -> Bool, holds: Bool, now: TimeInterval, since: TimeInterval) -> Step {
        if same, keeps() { return .change(keeping: true) }
        if !holds, now >= since + levelLimit { return .change(keeping: same) }
        return now >= since + hardLimit ? .drop(.place) : .wait
    }

    /// The time the paint may stay quiet until: pushed back while bytes arrive, never past the hard limit.
    static func quietUntil(now: TimeInterval, hadBytes: Bool, current: TimeInterval, started: TimeInterval) -> TimeInterval {
        let pushed = hadBytes ? now + paintQuiet : current
        return min(pushed, started + hardLimit)
    }

    /// When the layout loop must look again: the earliest of the quiet end and the hard limit. With the paint complete, only
    /// output can change the verdict, except at `times`; nil when nothing is left to wait for.
    static func nextCheck(quietUntil: TimeInterval, started: TimeInterval, painted: Bool = false,
                          times: [TimeInterval] = [], now: TimeInterval = 0) -> TimeInterval? {
        guard painted else { return min(quietUntil, started + hardLimit) }
        return (times + [quietUntil]).filter { $0 > now }.min()
    }
}

/// The end of what a stream has brought since a second attach was asked for beside it, or since its picture was drawn
/// (#561). What the second stream brings after its picture is, byte for byte, the end of what the first one brings
/// (measured with herdr-core 0.1.23), so these say whether both are at the same output. The screens don't: output that
/// repeats looks the same a few lines further on, and a query is not seen at all.
struct CoreOutputTail {
    enum Relation: Equatable {
        /// One stream has brought output that the other has not.
        case apart
        /// The same output, but it may repeat, or there is none: only once both are quiet. Until then one can be ahead by whole
        /// repeats, and a query in them would be answered twice, or by nobody.
        case whenQuiet
        /// The second stream has brought nothing after its picture, which may or may not hold what the first one brought.
        case unknown
        case same
    }

    static let kept = 64 * 1024
    /// How much of the end is compared, and how little says something.
    static let compared = 4096, telling = 32

    private(set) var bytes = Data()
    private(set) var total = 0
    /// Core painted the screen again meanwhile, and what counts is what came after that.
    private(set) var isRestarted = false
    private(set) var changedAt: TimeInterval = 0

    mutating func append(_ data: Data, now: TimeInterval) {
        guard !data.isEmpty else { return }
        total += data.count
        bytes.append(data.suffix(Self.kept))
        if bytes.count > 2 * Self.kept { bytes = Data(bytes.suffix(Self.kept)) }
        changedAt = now
    }

    mutating func restart(now: TimeInterval) {
        self = Self(isRestarted: true, changedAt: now)
    }

    init() {}
    private init(isRestarted: Bool, changedAt: TimeInterval) { (self.isRestarted, self.changedAt) = (isRestarted, changedAt) }

    /// How the output of the stream that is `shown` stands to that of the second one.
    static func relation(shown: Self, second: Self) -> Relation {
        if second.total == 0 { return shown.total == 0 && !shown.isRestarted ? .whenQuiet : .unknown }
        if shown.total == 0 { return shown.isRestarted ? .unknown : .apart }
        // The first one had a start.
        guard shown.isRestarted || shown.total >= second.total else { return .apart }
        let count = min(shown.bytes.count, second.bytes.count, compared)
        let end = second.bytes.suffix(count)
        guard shown.bytes.suffix(count) == end else { return .apart }
        let isAlone = [shown, second].allSatisfy { $0.bytes.range(of: end)?.upperBound == $0.bytes.endIndex }
        return count >= telling && isAlone && overlap(of: end) < min(telling, count / 2) ? .same : .whenQuiet
    }

    /// How many bytes `data` ends with that it also starts with: in output that repeats, all but one repeat.
    private static func overlap(of data: Data) -> Int {
        let bytes = [UInt8](data)
        guard bytes.count > 1 else { return 0 }
        var borders = [Int](repeating: 0, count: bytes.count), length = 0
        for index in 1..<bytes.count {
            while length > 0, bytes[index] != bytes[length] { length = borders[length - 1] }
            if bytes[index] == bytes[length] { length += 1 }
            borders[index] = length
        }
        return length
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
    /// The old rows whose text was found at their new place. Of any other row nothing is said: after a resize, or where Core
    /// left out output, the same place holds other text.
    var rows = IndexSet()

    func covers(_ rows: ClosedRange<Int>) -> Bool { self.rows.contains(integersIn: rows) }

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
