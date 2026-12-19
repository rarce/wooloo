import Foundation

/// Moving through the changes of a diff by hunk and by file, for the keyboard (#394). A "change" is a hunk with at
/// least one added or removed line; moving to one selects its changed lines, so the next action has a target.
/// Pure: the table asks, and applies the answer to its own selection and scroll position.
enum DiffNavigation {
    /// The hunks that have changed lines, in patch order.
    static func changes(in diff: ParsedDiff) -> [DiffHunkID] {
        diff.files.flatMap { file in file.hunks.filter { changedRange(of: $0) != nil }.map(\.id) }
    }

    /// The first and last changed line of a hunk, or nil for a hunk of context only.
    static func changedRange(of hunk: DiffHunk) -> (first: DiffLineID, last: DiffLineID)? {
        let changed = hunk.lines.indices.filter { hunk.lines[$0].kind != .context }
        guard let first = changed.first, let last = changed.last else { return nil }
        return (.hunkLine(hunk.id, ordinal: first), .hunkLine(hunk.id, ordinal: last))
    }

    /// The hunk after (`forward`) or before `origin`, crossing files. With no origin, the first or the last; at an
    /// end, nil.
    static func change(from origin: DiffHunkID?, forward: Bool, in diff: ParsedDiff) -> DiffHunkID? {
        let all = changes(in: diff)
        guard let origin, let position = all.firstIndex(of: origin) else { return forward ? all.first : all.last }
        let target = forward ? position + 1 : position - 1
        return all.indices.contains(target) ? all[target] : nil
    }

    /// The first changed line of the file after or before `origin`'s, or nil at an end or for a file with none.
    /// Going back from inside a file, at a change that is not its first, goes to that file's first change before it
    /// goes to the previous file (`selected` is the hunk the selection is in), as editors do for the start of a file.
    static func file(from origin: DiffFileKey?, forward: Bool, in diff: ParsedDiff, selected: DiffHunkID? = nil) -> DiffHunkID? {
        let files = diff.files.filter { file in file.hunks.contains { changedRange(of: $0) != nil } }
        guard let origin, let position = files.firstIndex(where: { $0.key == origin }) else {
            return (forward ? files.first : files.last).flatMap(firstChange)
        }
        if !forward, let selected, selected.file == origin, let first = firstChange(of: files[position]), first != selected {
            return first
        }
        let target = forward ? position + 1 : position - 1
        return files.indices.contains(target) ? firstChange(of: files[target]) : nil
    }

    private static func firstChange(of file: DiffFile) -> DiffHunkID? {
        file.hunks.first { changedRange(of: $0) != nil }?.id
    }

    /// The selection that makes a hunk the target: from its first changed line to its last.
    static func selection(of hunk: DiffHunkID, in diff: ParsedDiff) -> (anchor: DiffLineID, head: DiffLineID)? {
        guard let found = diff.files.first(where: { $0.key == hunk.file })?.hunks.first(where: { $0.id == hunk }),
              let range = changedRange(of: found) else { return nil }
        return (range.first, range.last)
    }
}
