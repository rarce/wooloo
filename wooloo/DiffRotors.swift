import AppKit

// VoiceOver's rotors on the diff table (epic #385, issue #396): Files, Changes and Changed Lines. What each lists, how a
// search steps and what an item reads are decided by `DiffAccessibilityModel` (pure, tested without a table); this
// file turns them into `NSAccessibilityCustomRotor` results and moves the table to what VoiceOver landed on.

/// The search delegate of one rotor. The rotor holds it weakly, so the table keeps them.
@MainActor
final class DiffRotorSearch: NSObject, NSAccessibilityCustomRotorItemSearchDelegate {
    let kind: DiffAccessibilityModel.RotorKind
    private weak var table: DiffTableView?
    /// The row of the last result, and the element given for it: VoiceOver sends the element back as the current item, and
    /// a row view the table has reused since no longer says which row it was (m3 of the review of #396).
    fileprivate(set) var lastRow: Int?
    fileprivate(set) weak var lastElement: AnyObject?

    init(kind: DiffAccessibilityModel.RotorKind, table: DiffTableView) {
        self.kind = kind
        self.table = table
    }

    func rotor(_ rotor: NSAccessibilityCustomRotor,
               resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        table?.rotorResult(for: self, searchParameters)
    }

    fileprivate func remember(row: Int, element: AnyObject) {
        lastRow = row
        lastElement = element
    }
}

extension DiffTableView {
    /// The files the rotors list as one stand-in each, in place of their changes: collapsed (the patch is there but folded)
    /// and not read yet. A file with no text changes (binary, too large, submodule, struck out) is neither.
    func rotorAbsentFiles(in diff: ParsedDiff) -> [DiffFileKey: DiffAbsentFile] {
        var result: [DiffFileKey: DiffAbsentFile] = [:]
        for file in diff.files {
            let key = file.key
            // A collapsed file whose patch is not read is still collapsed: the table shows only its header either way.
            let notLoaded = isNotLoaded(key)
            let collapsed = (content?.collapsedFiles.contains(key) ?? false) && (!file.hunks.isEmpty || notLoaded)
            guard collapsed || notLoaded else { continue }
            var additions: Int?
            var deletions: Int?
            if let counts = fileCounts(key) {
                (additions, deletions) = (counts.additions, counts.deletions)
            } else if !file.hunks.isEmpty {
                (additions, deletions) = (file.additions, file.deletions)
            }
            result[key] = DiffAbsentFile(reason: collapsed ? .collapsed : .notLoaded, path: file.path,
                                         additions: additions, deletions: deletions)
        }
        return result
    }

    /// One search of a rotor: the item after (before) the current one in row order, selected as VoiceOver's own move, scrolled
    /// to and returned as its row with the item's label.
    func rotorResult(for search: DiffRotorSearch,
                     _ parameters: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let diff = content?.diff else { return nil }
        let kind = search.kind
        let all = DiffAccessibilityModel.rotorItems(kind, items: items, diff: diff, absent: rotorAbsentFiles(in: diff))
        let candidates = DiffAccessibilityModel.filter(all, text: parameters.filterString) {
            DiffAccessibilityModel.label(of: $0, kind: kind, items: items, diff: diff)
        }
        var current: Int?
        if let element = parameters.currentItem?.targetElement as? DiffTableRowView {
            current = element === search.lastElement ? search.lastRow : element.rowIdentity.flatMap { rowIndex[$0] }
        }
        guard let item = DiffAccessibilityModel.step(candidates, from: current, forward: parameters.searchDirection == .next) else { return nil }
        // VoiceOver's Rotor menu may search once per item to list them: nothing is done to the diff until the turn ends, and
        // only the last search of a turn lands (design 1). The row's view is made now, so the element returned exists.
        scheduleLanding(on: item)
        guard let view = table.rowView(atRow: item.row, makeIfNecessary: true) else { return nil }
        search.remember(row: item.row, element: view)
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: view)
        result.customLabel = DiffAccessibilityModel.label(of: item, kind: kind, items: items, diff: diff)
        return result
    }

    /// Lands on `item` at the end of the run-loop turn, unless a newer search replaces it first. The scroll is deferred too:
    /// it is what makes the table report its visible files, and so read their patches, which a listing of 50 items must not.
    /// VoiceOver brings the element it was given into view itself.
    private func scheduleLanding(on item: DiffRotorItem) {
        rotorLandingToken &+= 1
        let token = rotorLandingToken
        let id = items[item.row].id
        rotorScheduler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, token == self.rotorLandingToken, self.items.indices.contains(item.row), self.items[item.row].id == id else { return }
                self.land(on: item)
            }
        }
    }

    /// Moves the table to an item, as VoiceOver's own move: a hunk selects its changed lines, a changed line that line, a
    /// file its first change; a stand-in shows the header and clears the selection (the cursor is on a file whose lines
    /// the table does not hold, so a key must not act on the hunk it was on before), and asks for the patch when it is
    /// not read. It never posts a focus notification, so VoiceOver's own move does not echo (design 4).
    private func land(on item: DiffRotorItem) {
        let row = items[item.row]
        if let standIn = item.standIn {
            clearSelection(origin: .assistive)
            scroll(to: row.id, align: .top)
            // A collapsed file is not read (nothing asks for a collapsed file's patch), so only the open one is asked for.
            if standIn.reason == .notLoaded { onNeedsPatch(row.id.file) }
            return
        }
        switch row.id.kind {
        case .hunkHeader:
            if let hunk = row.id.hunk { _ = select(hunk: hunk, origin: .assistive) }
        case .fileHeader:
            let key = row.id.file
            let collapsed = content?.collapsedFiles.contains(key) ?? false
            let hunk = content?.diff.files.first { $0.key == key }?.hunks.first { DiffNavigation.changedRange(of: $0) != nil }
            // A file the table holds no changed lines of (collapsed, not read, or without text changes) leaves nothing to select:
            // the old selection must not stay the target of a key while the cursor is on this file.
            if !collapsed, let hunk { _ = select(hunk: hunk.id, origin: .assistive) } else { clearSelection(origin: .assistive) }
            scroll(to: row.id, align: .top)
            if !collapsed, isNotLoaded(key) { onNeedsPatch(key) }
        default:
            var side = DiffAnchor.Side.new
            if case .pair(let old, let new, _) = row.row {
                side = (new?.kind ?? .context) != .context || old == nil ? .new : .old
            }
            if let line = DiffSelection.line(in: row, side: side) { select(line, origin: .assistive) }
            scroll(to: row.id, align: .nearest)
        }
    }
}
