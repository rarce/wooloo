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
}
