import Foundation

/// What the arrow keys do in the graph of Explorer > History. Foundation only.
enum HistoryNavigation {
    enum Step: Equatable {
        case fold(HistoryRow)
        case select(HistoryRowID)
    }

    /// The row `offset` places away from the selected one, without leaving the list; without a selection, its first or last.
    static func row(from selection: HistoryRowID?, by offset: Int, in rows: [HistoryRow]) -> HistoryRowID? {
        guard !rows.isEmpty else { return nil }
        guard let index = rows.firstIndex(where: { $0.id == selection }) else {
            return offset > 0 ? rows.first?.id : rows.last?.id
        }
        return rows[min(max(index + offset, 0), rows.count - 1)].id
    }

    /// Left on a commit goes to the header of its group, as in the file tree; left and right on a header fold and open it.
    static func fold(_ isFolded: Bool, at selection: HistoryRowID?, in rows: [HistoryRow]) -> Step? {
        guard let row = rows.first(where: { $0.id == selection }) else { return nil }
        if let current = row.isFolded { return current == isFolded ? nil : .fold(row) }
        guard isFolded else { return nil }
        switch row.content {
        case .commit(_, let group?), .cut(let group): return .select(.group(group.id))
        default: return nil
        }
    }
}

extension HistoryRow {
    /// Nil for a row that has nothing to fold.
    var isFolded: Bool? {
        switch content {
        case .group(let group, let isFolded): group.commits.isEmpty ? nil : isFolded
        case .run(_, let isOpen): !isOpen
        default: nil
        }
    }
}

extension HistoryFolds {
    mutating func set(_ row: HistoryRow, folded: Bool) {
        switch (row.content, row.id) {
        case (.group(let group, _), _): groups[group.id] = folded
        case (.run, .run(let id)): if folded { runs.remove(id) } else { runs.insert(id) }
        default: break
        }
    }
}
