import Foundation

// Which files of a diff have loaded their whole-file sides (epic #385, #388). Foundation-only. A file
// loads when its rows first become visible and it is not collapsed, so a file out of view or collapsed
// costs no git process and no syntax parse.
struct DiffFileSections {
    enum Sides: Equatable, Sendable { case loading, loaded }

    private(set) var sides: [DiffFileKey: Sides] = [:]

    /// The visible, expanded files that have not started loading, now marked as loading.
    mutating func needing(visible: Set<DiffFileKey>, collapsed: Set<DiffFileKey>) -> [DiffFileKey] {
        var result: [DiffFileKey] = []
        for key in visible where !collapsed.contains(key) && sides[key] == nil {
            sides[key] = .loading
            result.append(key)
        }
        return result
    }

    /// A file's load ended, with sides or without: it is not asked for again.
    mutating func finish(_ key: DiffFileKey) { sides[key] = .loaded }

    mutating func reset() { sides = [:] }

    /// Forgets every file but `keys`: those that changed load their sides again.
    mutating func retain(_ keys: Set<DiffFileKey>) { sides = sides.filter { keys.contains($0.key) } }
}

/// What a diff keeps when its owner hands it a newer version of the same diff, as the review does on every
/// refresh and every lazy load (epic #385, #390): the files whose bytes did not change keep their loaded sides
/// and their place in `sections`, and the revealed gaps stay where their file and hunk still exist.
enum DiffRefresh {
    static func merge(current: ParsedDiff, incoming: ParsedDiff, expansion: DiffExpansion, sections: DiffFileSections)
        -> (diff: ParsedDiff, expansion: DiffExpansion, sections: DiffFileSections) {
        let old = Dictionary(current.files.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var merged = incoming
        var unchanged: Set<DiffFileKey> = []
        for (index, file) in incoming.files.enumerated() {
            guard let before = old[file.key], before.headerRaw == file.headerRaw, before.hunks.map(\.raw) == file.hunks.map(\.raw)
            else { continue }
            merged.files[index] = before
            unchanged.insert(file.key)
        }
        var kept = sections
        kept.retain(unchanged)
        return (merged, expansion.pruned(from: current, to: merged), kept)
    }

    enum SidesOutcome {
        /// The file with its sides, to put at its index.
        case apply(DiffFile)
        /// The file changed while its sides were merged: the merge is of the old file and is dropped.
        case stale
        /// The file is not where it was, or its sides never matched its patch: it stays as it is.
        case keep
    }

    /// What a finished side load does to `now`, the diff shown when it finished. `merged` is `readFrom`, the diff
    /// shown when the merge started, with the sides of file `index`. A lazy load or a refresh that replaced the
    /// file meanwhile (a placeholder that got its patch, say) makes the merge stale: applying it would put the old
    /// file back.
    static func sides(of key: DiffFileKey, at index: Int, merged: ParsedDiff, readFrom: ParsedDiff, now: ParsedDiff) -> SidesOutcome {
        guard now.files.indices.contains(index), now.files[index].key == key, readFrom.files.indices.contains(index)
        else { return .keep }
        let before = readFrom.files[index], current = now.files[index]
        guard before.key == key, before.headerRaw == current.headerRaw, before.hunks.map(\.raw) == current.hunks.map(\.raw) else { return .stale }
        guard merged.files.indices.contains(index), merged.files[index].key == key else { return .keep }
        return .apply(merged.files[index])
    }
}
