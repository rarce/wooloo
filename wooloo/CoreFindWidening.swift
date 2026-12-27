import Foundation

/// The rules of the second attach that brings a herdr-core pane more history: for a new find (#483,
/// `openspec/changes/archive/2026-12-22-terminal-find-v2`, D7), and for a pane whose screen came first (#561, `CoreHistoryTurn`).
/// Foundation only: the attach itself is in `CoreTerminalPresentation`.
enum CoreFindWidening {
    /// The lines the candidate asks Core for: more than the emulator can hold (10 MB: about 16,000 rows of 80 columns),
    /// so Core's own `history_mb` and the emulator's cap are the limits.
    static let history = 50_000
    /// How long a candidate's paint may take.
    struct Limits: Equatable {
        /// It is late when no byte of it arrived for this long.
        let quiet: TimeInterval
        /// The longest it lives, whatever arrives.
        let whole: TimeInterval

        /// A find on a local core, where a candidate costs memory while it waits and nothing else.
        static let find = Limits(quiet: 1, whole: hardLimit)
        /// Over a slow line a history takes long, and what came of it was paid for (#561).
        static let history = Limits(quiet: 10, whole: .infinity)

        /// The time the paint may stay quiet until: pushed back while bytes arrive, never past the whole.
        func quietUntil(now: TimeInterval, hadBytes: Bool, current: TimeInterval, started: TimeInterval) -> TimeInterval {
            min(hadBytes ? now + quiet : current, started + whole)
        }
    }
    /// The longest a switch waits for text that must keep its place.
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
                        quietUntil: TimeInterval, limits: Limits = .find) -> Verdict {
        if paintCut { return .drop(.cut) }
        if paintComplete {
            if alternateScreen { return .wait }
            guard candidateColumns == displayedColumns else { return .drop(.otherColumns) }
            return candidateRows() > displayedRows() + max(margin, 0) ? .switchToCandidate : .drop(.notMore)
        }
        if now >= started + limits.whole || now >= quietUntil { return .drop(.late) }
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
    /// if no text the person chose is lost by it (`holds`: selected text, or a view scrolled by hand, but not by the scroll that
    /// asked for these lines); a search then starts again. If some is, the candidate goes, and the pane stays as it is.
    static func step(same: Bool, keeps: () -> Bool, holds: Bool, now: TimeInterval, since: TimeInterval) -> Step {
        if same, keeps() { return .change(keeping: true) }
        if !holds, now >= since + levelLimit { return .change(keeping: same) }
        return now >= since + hardLimit ? .drop(.place) : .wait
    }

    /// When the layout loop must look again: the earliest of the quiet end and the hard limit. With the paint complete, only
    /// output can change the verdict, except at `times`; nil when nothing is left to wait for.
    static func nextCheck(quietUntil: TimeInterval, started: TimeInterval, painted: Bool = false,
                          times: [TimeInterval] = [], now: TimeInterval = 0, limits: Limits = .find) -> TimeInterval? {
        guard painted else { return min(quietUntil, started + limits.whole) }
        return (times + [quietUntil]).filter { $0 > now }.min()
    }
}

/// The history that a pane is owed whose attach brought its screen alone (#561): when it may be asked for on a second stream,
/// after what went wrong and what someone asked. Every time is an argument.
struct CoreHistoryDebt: Equatable {
    /// How often it is tried without anybody asking.
    static let tries = 3
    /// The wait after a stream that core refused or cut, and until a pane is quiet or its size still.
    static let retry: TimeInterval = 5, settles: TimeInterval = 0.5

    /// Someone scrolled past the top or selected everything.
    private var scrolled = false
    /// A new find, which wants all that core keeps.
    private var searched = false
    private var failures = 0
    private var notBefore: TimeInterval = 0

    /// Someone waits for it, so the pane says that it is on its way.
    var isAsked: Bool { scrolled || searched }
    /// Who scrolled up for it wants it more than the exact place: some lines may wrap elsewhere in it.
    var isScrolledFor: Bool { scrolled }
    var isDeep: Bool { searched }

    /// The lines to ask for, where the pane has `held` rows above its screen: core counts them from the end, and what the pane
    /// printed since its attach is not what it is owed. Never as many as a find's, which are told apart by their number.
    func lines(held: Int) -> Int {
        searched ? CoreFindWidening.history : min(CoreHistoryTurn.lines + max(held, 0), CoreFindWidening.history - 1)
    }

    mutating func ask(deep: Bool) {
        if deep { searched = true } else { scrolled = true }
    }

    /// The find ended.
    mutating func withdrawDeep() { searched = false }

    /// The second stream did not bring it. `drop` is nil when core refused or ended it.
    mutating func failed(_ drop: CoreFindWidening.Drop?, now: TimeInterval) {
        failures += 1
        switch drop {
        case .cut, .place, .otherColumns:
            notBefore = max(notBefore, now + Self.settles)
            // Everything that core keeps was more than it could send: the usual history instead.
            if drop == .cut, searched { (scrolled, searched) = (true, false) }
        case .late, .notMore, nil:
            notBefore = max(notBefore, now + Self.retry)
        }
        if failures >= Self.tries { (scrolled, searched) = (false, false) }
    }

    mutating func resized(now: TimeInterval) { notBefore = max(notBefore, now + Self.settles) }

    func isDue(now: TimeInterval) -> Bool { now >= notBefore && (isAsked || failures < Self.tries) }
}

/// Whose turn it is to be given its history.
enum CoreHistoryTurn {
    /// The lines that an attach to a local core brings with the screen, and a history beyond what the pane has.
    static let lines = 2000
    /// How long no key was typed, and what the shown panes may bring in that time.
    static let quiet: TimeInterval = 0.5, quietBytes = 64 * 1024

    struct Pane {
        let id: String
        let hasPicture: Bool
        let isOnAlternateScreen: Bool
        /// Its history is on its way.
        let isLoading: Bool
        /// It is all here, and waits only to take the pane's place, such as for a full-screen program to end: it does not hold up
        /// the other panes.
        var isReceived = false
        /// The rows that the pane has above its screen.
        var held = 0
        /// Nil when it has its history.
        let debt: CoreHistoryDebt?
    }

    /// The histories to ask for now, of the panes that are shown, the focused one first. What someone asked for waits for nothing
    /// but the pane's own picture. Otherwise it is one at a time, once every pane has its picture, nobody types and little comes; on
    /// a slow line, never. Nobody can scroll on the alternate screen: that waits until the program leaves it.
    static func next(_ panes: [Pane], lastKey: TimeInterval, received: Int, lineIsSlow: Bool, now: TimeInterval) -> [(id: String, lines: Int)] {
        let due = panes.compactMap { pane -> (id: String, lines: Int, isAsked: Bool)? in
            guard let debt = pane.debt, pane.hasPicture, !pane.isLoading, !pane.isOnAlternateScreen, debt.isDue(now: now) else { return nil }
            return (pane.id, debt.lines(held: pane.held), debt.isAsked)
        }
        let asked = due.filter(\.isAsked)
        guard asked.isEmpty else { return asked.map { ($0.id, $0.lines) } }
        guard !lineIsSlow, now >= lastKey + quiet, received < quietBytes,
              panes.allSatisfy({ $0.hasPicture && (!$0.isLoading || $0.isReceived) }) else { return [] }
        return due.prefix(1).map { ($0.id, $0.lines) }
    }
}

/// Whether the line to a core is so slow that a history holds up typing for over a second: then it comes only when someone
/// asks (decided by the user, #561). The first window of a history says it, which core sends without waiting for credit.
///
/// Its average does not: TCP starts slowly, so on a fast line to a distant machine most of a history's time goes in waiting for
/// answers. Those waits last a round trip, there are few of them, and what comes in between comes at the line's speed. Where
/// taking them out leaves too little to tell, the history is only suspected, and the second in a row decides. The rules and
/// numbers were chosen with a model of TCP, whose cases are in `CoreFindWideningTests`.
struct CoreLineSpeed {
    /// Fewer bytes say nothing: they may have come at once. Core sends a history in frames of this size.
    static let telling = 16 * 1024
    /// Pieces closer than this came together.
    static let together: TimeInterval = 0.002
    /// How many waits for an answer TCP's start may take, and how long one is at most, in round trips. The round trip is what core
    /// took to answer the attach, which can be far more than the line's: so a shorter gap can be one too.
    static let waits = 5, wait = 1.5

    private enum Verdict { case fast, suspected, slow }

    private(set) var isSlow = false
    private var isSuspected = false
    /// The history that is being measured. What another one brings meanwhile is on the same line, so it counts.
    private var measured: UInt64?
    private var roundTrip: TimeInterval = 0
    private var pieces: [(at: TimeInterval, bytes: Int)] = []
    private var total = 0

    /// Core answered the attach of the history `id` after `roundTrip`; its picture comes now.
    mutating func began(_ id: UInt64, roundTrip: TimeInterval) {
        (measured, self.roundTrip, pieces, total) = (id, roundTrip, [], 0)
    }

    /// `count` bytes of a history's picture came.
    mutating func received(_ count: Int, now: TimeInterval) {
        guard let measured, count > 0 else { return }
        pieces.append((now, count))
        total += count
        if total >= CoreConnection.streamWindow { ended(measured) }
    }

    /// The picture of the history `id` is complete, or no more of it comes.
    mutating func ended(_ id: UInt64) {
        guard measured == id else { return }
        measured = nil
        switch verdict() {
        case .fast: (isSlow, isSuspected) = (false, false)
        case .slow: isSlow = true
        case .suspected: (isSlow, isSuspected) = (isSlow || isSuspected, true)
        case nil: break
        }
        pieces = []
    }

    private static func isSlow(_ bytes: Int, in time: TimeInterval) -> Bool {
        Double(CoreConnection.streamWindow) * time > Double(bytes)
    }

    private func verdict() -> Verdict? {
        // What came first took the way there too: it only says when the rest began.
        guard !pieces.isEmpty else { return nil }
        let first = pieces.indices.dropFirst().first { pieces[$0].at - pieces[$0 - 1].at >= Self.together } ?? pieces.endIndex
        let bytes = pieces[first...].reduce(0) { $0 + $1.bytes }
        guard bytes >= Self.telling else { return total - bytes >= 4 * Self.telling ? .fast : nil }
        // A slow line has no fast stretch.
        let stretch = max(Self.telling, bytes / 4)
        var start = first - 1, sum = 0
        for end in first..<pieces.endIndex {
            sum += pieces[end].bytes
            while sum - pieces[start + 1].bytes >= stretch {
                start += 1
                sum -= pieces[start].bytes
            }
            if sum >= stretch, !Self.isSlow(sum, in: pieces[end].at - pieces[start].at) { return .fast }
        }
        // What came together, and how long after the rest.
        var groups: [(after: TimeInterval, bytes: Int)] = []
        for index in first..<pieces.endIndex {
            let after = pieces[index].at - pieces[index - 1].at
            if after >= Self.together {
                groups.append((after, pieces[index].bytes))
            } else {
                groups[groups.count - 1].after += after
                groups[groups.count - 1].bytes += pieces[index].bytes
            }
        }
        // Without the longest gap, which may be a pause, and without the waits.
        var waits = 0, left = (bytes: 0, time: 0.0)
        for group in groups.sorted(by: { $0.after > $1.after }).dropFirst() {
            if waits < Self.waits, group.after <= Self.wait * roundTrip, Self.isSlow(group.bytes, in: group.after) {
                waits += 1
                continue
            }
            left = (left.bytes + group.bytes, left.time + group.after)
        }
        guard left.bytes >= Self.telling else { return .suspected }
        return Self.isSlow(left.bytes, in: left.time) ? .slow : .fast
    }
}

/// What the shown panes brought in the last half second.
struct CoreRecentBytes {
    private var pieces: [(at: TimeInterval, bytes: Int)] = []

    mutating func add(_ bytes: Int, now: TimeInterval) {
        pieces.removeAll { now >= $0.at + CoreHistoryTurn.quiet }
        // Heavy output comes in thousands of pieces.
        if let last = pieces.last, now - last.at < 0.02 { pieces[pieces.count - 1].bytes += bytes } else { pieces.append((now, bytes)) }
    }

    func total(now: TimeInterval) -> Int {
        pieces.reduce(0) { now >= $1.at + CoreHistoryTurn.quiet ? $0 : $0 + $1.bytes }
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

    /// What Select All selected up to `end`, in the `new` rows: from their first one, and to their last where the end was not found.
    func everything(to end: (row: Int, column: Int), in new: HerdrPaneScrollback) -> (start: (row: Int, column: Int), end: (row: Int, column: Int)) {
        ((new.minRow, 0), rows.contains(end.row) ? point(row: end.row, column: end.column) : (new.minRow + new.totalRows - 1, end.column))
    }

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
