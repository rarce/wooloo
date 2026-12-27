import Foundation

/// Find in Terminal's own search (#484). libghostty has one, but a feed of it reads the terminal, so it has to run
/// under the lock that keeps output and typing out, and it checks every match found so far each time: tens of
/// milliseconds with a frequent query over a full history, in one call that cannot be cut. Here the text of the rows is copied in bounded
/// steps and searched, and only the places of the matches are kept, so each hold of the lock is short.
///
/// The rules are libghostty's: bytes match exactly except ASCII letters, a line that wraps is searched as one line,
/// spaces that end a line are not there, and matches may overlap. Nothing here reads the terminal: `VTTerminal` gives the
/// rows and has the lock.

/// Where a match starts: an absolute row (as in `TerminalScrollbackState`) and a byte of that row's text.
struct VTSearchPlace: Comparable {
    var row: Int
    var offset: Int

    static func < (a: Self, b: Self) -> Bool { (a.row, a.offset) < (b.row, b.offset) }
}

/// The text of consecutive rows, ready to be searched: ASCII letters in lower case, the rows of a wrapped line together
/// and a line feed after each line.
struct VTSearchText {
    struct Row {
        let row: Int
        /// Where the row's text starts in `bytes`.
        var start: Int
        /// Whether every byte is one cell, so that an offset is a column.
        let isASCII: Bool
    }

    private(set) var bytes: [UInt8] = []
    private(set) var rows: [Row] = []

    /// `text` has the rows one per line, without the blank cells at the end of each and the blank rows at its end.
    /// `blanksBeforeWrap` says how many blank cells end a row that goes on in the next one; nil when its line ends there.
    init(_ text: UnsafeRawBufferPointer, rows range: Range<Int>, blanksBeforeWrap: (Int) -> Int?) {
        bytes.reserveCapacity(text.count + range.count)
        rows.reserveCapacity(range.count)
        var next = 0
        for row in range {
            let start = bytes.count
            var length = 0
            var bits: UInt8 = 0
            if next < text.count {
                let line = UnsafeRawBufferPointer(rebasing: text[next...])
                length = memchr(line.baseAddress!, 0x0a, line.count).map { line.baseAddress!.distance(to: UnsafeRawPointer($0)) } ?? line.count
                bytes.append(contentsOf: line[..<length])
                bytes.withUnsafeMutableBufferPointer { buffer in
                    for index in start..<buffer.count {
                        let byte = buffer[index]
                        bits |= byte
                        if byte &- 0x41 < 26 { buffer[index] = byte | 0x20 }
                    }
                }
                next += length + 1
            }
            rows.append(Row(row: row, start: start, isASCII: bits < 0x80))
            if let blanks = blanksBeforeWrap(row) {
                bytes.append(contentsOf: repeatElement(0x20, count: blanks))
                continue
            }
            dropBlanksAtTheEnd()
            bytes.append(0x0a)
        }
    }

    /// Whether the text stops in the blanks of a line that goes on: they are there only if more text follows them.
    var endsInBlanks: Bool { bytes.last == 0x20 }

    /// Whether the line these rows go on with has text in them; nil when they are blank and it goes on after them.
    var goesOnWithText: Bool? { bytes.first { $0 != 0x20 }.map { $0 != 0x0a } }

    mutating func dropBlanksAtTheEnd() {
        while bytes.last == 0x20 { bytes.removeLast() }
        var index = rows.count - 1
        while index >= 0, rows[index].start > bytes.count { rows[index].start = bytes.count; index -= 1 }
    }

    /// The matches that start in `range`, in reading order: where each starts and where its last byte is.
    func matches(of needle: [UInt8], startingIn range: Range<Int>, _ body: (_ start: VTSearchPlace, _ end: VTSearchPlace) -> Void) {
        guard !needle.isEmpty, !rows.isEmpty else { return }
        bytes.withUnsafeBytes { text in
            rows.withUnsafeBufferPointer { rows in
                needle.withUnsafeBytes { needle in
                    guard let base = text.baseAddress, let wanted = needle.baseAddress else { return }
                    func place(_ at: Int, from index: inout Int) -> VTSearchPlace {
                        while index + 1 < rows.count, rows[index + 1].start <= at { index += 1 }
                        return VTSearchPlace(row: rows[index].row, offset: at - rows[index].start)
                    }
                    var at = 0, row = 0
                    while text.count - at >= needle.count {
                        let found = needle.count == 1 ? memchr(base + at, Int32(needle[0]), text.count - at)
                            : memmem(base + at, text.count - at, wanted, needle.count)
                        guard let found else { return }
                        at = base.distance(to: UnsafeRawPointer(found))
                        let start = place(at, from: &row)
                        guard start.row < range.upperBound else { return }
                        if start.row >= range.lowerBound {
                            var last = row
                            body(start, place(at + needle.count - 1, from: &last))
                        }
                        at += 1
                    }
                }
            }
        }
    }

    /// The bytes that are not blank from `place` on, whatever row each is in.
    func inked(from place: VTSearchPlace) -> [UInt8] {
        guard let row = rows.first(where: { $0.row == place.row }) else { return [] }
        return bytes[min(row.start + place.offset, bytes.count)...].filter { $0 != 0x20 && $0 != 0x0a }
    }

    /// Where the last bytes that are not blank start, if they are `ink`; `isShort` when there are fewer here.
    func place(ofLast ink: [UInt8]) -> (place: VTSearchPlace?, isShort: Bool) {
        var at = bytes.count, left = ink.count
        while left > 0 {
            guard at > 0 else { return (nil, true) }
            at -= 1
            if bytes[at] == 0x20 || bytes[at] == 0x0a { continue }
            left -= 1
            guard bytes[at] == ink[left] else { return (nil, false) }
        }
        guard !ink.isEmpty, let row = rows.last(where: { $0.start <= at }) else { return (nil, false) }
        return (VTSearchPlace(row: row.row, offset: at - row.start), false)
    }

    static func folded(_ text: String) -> [UInt8] { text.utf8.map { $0 &- 0x41 < 26 ? $0 | 0x20 : $0 } }
}

/// The places of a query's matches in one terminal, from the newest line to the oldest it holds.
///
/// The rows above the screen do not change, so each is searched once: first from the screen back into the history, a
/// step at a time, and then each row as it leaves the screen. The screen's rows are searched again on every step.
struct VTSearchIndex {
    /// The terminal's rows now. Rows count from the first line the terminal ever had, and `generation` changes when they
    /// can no longer be compared: a resize, a clear, the other screen.
    struct Screen: Equatable {
        var generation: UInt64
        var firstRow: Int
        var activeRow: Int
        var endRow: Int
        var cols: Int
    }

    typealias Read = (Range<Int>) -> VTSearchText

    let needle: [UInt8]
    /// Whether everything the terminal holds has been searched.
    private(set) var isComplete = false
    private(set) var selected: VTSearchPlace?

    private var generation: UInt64?
    /// The rows above the screen that were searched. Its matches are `older`, newest first, and `newer`, oldest first,
    /// so that both ends grow, and the oldest leave, without moving the rest.
    private var searched = 0..<0
    private var older: [VTSearchPlace] = []
    private var newer: [VTSearchPlace] = []
    private var newerStart = 0
    /// The matches from `searched`'s end on, oldest first.
    private var active: [VTSearchPlace] = []

    init(needle: String) { self.needle = VTSearchText.folded(needle) }

    /// A search for the same text in another terminal, which starts again.
    init(like other: Self) { needle = other.needle }

    var total: Int { older.count + newer.count - newerStart + active.count }

    /// How many rows below the one it starts in a match can reach: a cell is one byte at least.
    func reach(cols: Int) -> Int { needle.count / max(cols, 1) + 1 }

    /// How many cells of blanks a query that ends in a space reads past the rows it needs, to know whether they end their
    /// line. Longer ones count as its end.
    private static let blankCells = 20_000

    /// The text of `rows`, to look for matches in.
    func text(_ rows: Range<Int>, endRow: Int, cols: Int, read: Read) -> VTSearchText {
        var text = read(rows)
        guard needle.last == 0x20, text.endsInBlanks else { return text }
        let limit = min(endRow, rows.upperBound + Self.blankCells / max(cols, 1))
        var next = rows.upperBound, count = 1
        while next < limit {
            let more = read(next..<min(limit, next + count))
            if let goesOn = more.goesOnWithText {
                if goesOn { return text }
                break
            }
            next += count
            count *= 4
        }
        text.dropBlanksAtTheEnd()
        return text
    }

    /// Catches up with `now` by at most `rows` rows of history, besides the screen's own.
    mutating func advance(to now: Screen, rows: Int, isWrapped: (Int) -> Bool, read: Read) {
        let reach = reach(cols: now.cols)
        // Matches that start above this row are over before the screen, whose rows can still change.
        func settled(from row: Int) -> Int {
            guard now.activeRow > now.firstRow, isWrapped(now.activeRow - 1) else { return now.activeRow }
            var first = now.activeRow
            if needle.last == 0x20 {
                // Blank rows before the screen are there or not by what the screen has after them.
                let limit = max(row, first - Self.blankCells / max(now.cols, 1))
                while first > limit, isWrapped(first - 1), read(first - 1..<first).goesOnWithText == nil { first -= 1 }
            }
            // A query that ends in a space can end in the blanks of the row above those too.
            return max(row, first - reach - (needle.last == 0x20 ? 1 : 0))
        }
        if generation != now.generation || searched.upperBound < now.firstRow || searched.upperBound > now.activeRow {
            older = []
            newer = []
            newerStart = 0
            selected = nil
            let start = settled(from: now.firstRow)
            searched = start..<start
        }
        generation = now.generation
        dropRows(before: now.firstRow)

        var left = rows
        let end = settled(from: searched.upperBound)
        if searched.upperBound < end {
            let new = searched.upperBound..<min(end, searched.upperBound + left)
            text(new.lowerBound..<min(new.upperBound + reach, now.endRow), endRow: now.endRow, cols: now.cols, read: read)
                .matches(of: needle, startingIn: new) { start, _ in newer.append(start) }
            searched = searched.lowerBound..<new.upperBound
            left -= new.count
        }
        if left > 0, searched.lowerBound > now.firstRow {
            let old = max(now.firstRow, searched.lowerBound - left)..<searched.lowerBound
            let count = older.count
            text(old.lowerBound..<min(old.upperBound + reach, now.endRow), endRow: now.endRow, cols: now.cols, read: read)
                .matches(of: needle, startingIn: old) { start, _ in older.append(start) }
            older[count...].reverse()
            searched = old.lowerBound..<searched.upperBound
        }
        isComplete = searched.lowerBound <= now.firstRow && searched.upperBound >= end

        // With rows still missing before the screen its matches would be counted without theirs, but the ones in it are right.
        let shown = max(searched.upperBound, end)..<now.endRow
        active.removeAll(keepingCapacity: true)
        text(shown, endRow: now.endRow, cols: now.cols, read: read).matches(of: needle, startingIn: shown) { start, _ in active.append(start) }
        settleSelection(shown: shown, now)
    }

    private mutating func dropRows(before row: Int) {
        while let last = older.last, last.row < row { older.removeLast() }
        if older.isEmpty {
            while newerStart < newer.count, newer[newerStart].row < row { newerStart += 1 }
            if newerStart > 4096, newerStart > newer.count / 2 {
                newer.removeFirst(newerStart)
                newerStart = 0
            }
        }
        searched = max(searched.lowerBound, row)..<max(searched.upperBound, row)
    }

    /// As libghostty: when the selected match is gone, the oldest one takes its place if it left the history, and the
    /// newest if the screen changed under it, also when that row has left the screen since.
    private mutating func settleSelection(shown: Range<Int>, _ now: Screen) {
        if let place = selected {
            if place.row < now.firstRow {
                selected = match(total)
            } else if isComplete || place.row >= shown.lowerBound, ordinal(of: place) == nil {
                selected = match(1)
            }
        }
    }

    /// The selected match is on `row` now: text that scrolls up in a region or on the alternate screen changes its row.
    mutating func moveSelection(toRow row: Int) { selected?.row = row }

    /// Selects the match at `place`, if there is one.
    mutating func select(at place: VTSearchPlace) {
        if ordinal(of: place) != nil { selected = place }
    }

    /// The selected match is the one at `place`, which may not have been searched yet: once it has, `advance` selects another if
    /// there is none there.
    mutating func expectSelection(at place: VTSearchPlace) { selected = place }

    /// Selects the next older or newer match, wrapping around; the newest, or the oldest, when none is selected.
    mutating func select(older: Bool) -> VTSearchPlace? {
        let total = total
        let index = selected.flatMap(ordinal(of:))
        if older {
            selected = match(index.map { $0 < total ? $0 + 1 : 1 } ?? 1)
        } else {
            selected = match(index.map { $0 > 1 ? $0 - 1 : total } ?? total)
        }
        return selected
    }

    /// The match numbered `number` from the newest, which is 1.
    func match(_ number: Int) -> VTSearchPlace? {
        guard number >= 1 else { return nil }
        var index = number - 1
        if index < active.count { return active[active.count - 1 - index] }
        index -= active.count
        if index < newer.count - newerStart { return newer[newer.count - 1 - index] }
        index -= newer.count - newerStart
        return index < older.count ? older[index] : nil
    }

    /// The number of the match at `place`, from the newest; nil when there is none there.
    func ordinal(of place: VTSearchPlace) -> Int? {
        // Matches are numbered from the newest, so this looks for the first one that is not newer than `place`.
        var low = 1, high = total + 1
        while low < high {
            let middle = (low + high) / 2
            if let found = match(middle), found > place { low = middle + 1 } else { high = middle }
        }
        return match(low) == place ? low : nil
    }
}
