import Foundation

/// Every hunk line of a diff in patch order, which a selection ranges over. In split mode a range is
/// still the lines between two ends in this order, so it covers both sides of the rows between them.
struct DiffLineIndex {
    struct Entry {
        let id: DiffLineID
        let kind: DiffLine.Kind
        let file: DiffFileKey
        let hunk: DiffHunkID
    }

    let entries: [Entry]
    private let positions: [DiffLineID: Int]

    init(_ diff: ParsedDiff) {
        var entries: [Entry] = []
        for file in diff.files {
            for hunk in file.hunks {
                for (ordinal, line) in hunk.lines.enumerated() {
                    entries.append(Entry(id: .hunkLine(hunk.id, ordinal: ordinal), kind: line.kind, file: file.key, hunk: hunk.id))
                }
            }
        }
        self.entries = entries
        positions = Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func position(of id: DiffLineID) -> Int? { positions[id] }
}

/// The lines selected in a diff: an anchor and a head, both lines of one file. A click sets both, a
/// shift-click, a drag or an arrow key with shift moves the head. It holds line ids, which survive a
/// refresh, and `remapped` follows them into a new diff.
struct DiffSelection: Equatable, Sendable {
    private(set) var anchor: DiffLineID?
    private(set) var head: DiffLineID?

    var isEmpty: Bool { anchor == nil }

    /// Selects one line. Context revealed from a gap can't be selected.
    mutating func click(_ id: DiffLineID) {
        guard id.hunk != nil else { return }
        anchor = id
        head = id
    }

    /// Moves the head to `id`; nothing happens for a line of another file than the anchor's.
    @discardableResult
    mutating func extend(to id: DiffLineID) -> Bool {
        guard let anchor, id.hunk != nil, id.file == anchor.file else { return false }
        head = id
        return true
    }

    /// Moves by `offset` lines in patch order: the head when `extending` (stopping at the file's
    /// end), both ends otherwise. With nothing selected it selects the first line, or the last for a
    /// negative offset.
    @discardableResult
    mutating func move(by offset: Int, extending: Bool, in index: DiffLineIndex) -> Bool {
        guard !index.entries.isEmpty else { return false }
        guard let head, let position = index.position(of: head) else {
            click(index.entries[offset >= 0 ? 0 : index.entries.count - 1].id)
            return true
        }
        let target = min(max(position + offset, 0), index.entries.count - 1)
        let entry = index.entries[target]
        if extending { return extend(to: entry.id) }
        click(entry.id)
        return target != position
    }

    mutating func clear() {
        anchor = nil
        head = nil
    }

    /// The selected lines in patch order, ends included. Lines the index doesn't have are not there.
    func selectedLines(in index: DiffLineIndex) -> [DiffLineID] {
        guard let first = anchor.flatMap(index.position(of:)), let second = head.flatMap(index.position(of:)) else { return [] }
        let file = index.entries[first].file
        return index.entries[min(first, second)...max(first, second)].filter { $0.file == file }.map(\.id)
    }

    /// The hunks the selected lines are in, in patch order.
    func touchedHunks(in index: DiffLineIndex) -> [DiffHunkID] {
        var seen: Set<DiffHunkID> = []
        var result: [DiffHunkID] = []
        for id in selectedLines(in: index) {
            if let hunk = id.hunk, seen.insert(hunk).inserted { result.append(hunk) }
        }
        return result
    }

    /// The selection in a refreshed diff: an end that is still there stays; one that is gone goes to the
    /// line its anchor now names, or is dropped, and the other end stands in for it.
    func remapped(from old: ParsedDiff, to new: ParsedDiff) -> DiffSelection {
        let index = DiffLineIndex(new)
        func follow(_ id: DiffLineID?) -> DiffLineID? {
            guard let id else { return nil }
            if index.position(of: id) != nil { return id }
            guard let line = old.line(id) else { return nil }
            let side: DiffAnchor.Side = line.kind == .removed ? .old : .new
            return DiffAnchor(id, side: side, in: old)?.resolve(in: new)
        }
        var result = DiffSelection()
        let (first, second) = (follow(anchor), follow(head))
        guard let start = first ?? second else { return result }
        result.anchor = start
        result.head = second ?? start
        return result
    }

    /// The line a click on a side of a row picks: a split row's left side is its old line, its right side
    /// its new line, and a side with no line picks the other; a context line is both.
    static func line(in row: DiffRowItem, side: DiffAnchor.Side) -> DiffLineID? {
        switch row.id.kind {
        case .line(let id): return id
        case .pair(let old, let new): return side == .old ? old ?? new : new ?? old
        default: return nil
        }
    }
}
