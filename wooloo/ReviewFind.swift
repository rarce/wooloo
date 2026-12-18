import Foundation

/// Find in Review (#394): a plain string over the lines of the patches that are loaded. Pure; the session decides
/// which files to load and the table selects the line.
struct ReviewFindResult: Equatable, Sendable {
    /// The matching lines in patch order.
    var matches: [DiffLineID] = []
    /// A file is folded, and the search does not look in folded files (counting their matches would mean reading them).
    var skipsCollapsed = false
}

enum ReviewFind {
    static func search(_ query: String, in diff: ParsedDiff, collapsed: Set<DiffFileKey>, caseSensitive: Bool) -> ReviewFindResult {
        guard !query.isEmpty else { return ReviewFindResult() }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var result = ReviewFindResult()
        for file in diff.files {
            if collapsed.contains(file.key) {
                result.skipsCollapsed = true
                continue
            }
            for hunk in file.hunks {
                for (ordinal, line) in hunk.lines.enumerated() where line.text.range(of: query, options: options) != nil {
                    result.matches.append(.hunkLine(hunk.id, ordinal: ordinal))
                }
            }
        }
        return result
    }

    /// The match after (`delta` 1) or before (-1) `current`, wrapping around; the first or last with none current.
    static func step(from current: Int?, delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return delta >= 0 ? 0 : count - 1 }
        return ((current + delta) % count + count) % count
    }
}

/// The find bar's state (#394). Pure so its words and its movement are tested without a Mac.
struct ReviewFindState: Equatable, Sendable {
    var isOpen = false
    var query = ""
    var caseSensitive = false
    var result = ReviewFindResult()
    /// The match the selection is on.
    var current: Int?
    /// Files of the scope are still being read, so more matches may come.
    var isLoading = false

    /// What the bar says next to the field.
    var status: String {
        guard !query.isEmpty else { return "" }
        let count = result.matches.count
        var parts: [String] = []
        if count == 0 {
            parts.append(isLoading ? "Searching…" : "No results")
        } else if let current {
            parts.append("\(current + 1) of \(count)\(isLoading ? "+" : "")")
        } else {
            parts.append("\(count) \(count == 1 ? "result" : "results")\(isLoading ? "+" : "")")
        }
        if result.skipsCollapsed { parts.append("Collapsed files are not searched") }
        return parts.joined(separator: ", ")
    }

    /// The match to keep after the matches changed: the same line while it is still one.
    static func keeping(_ current: Int?, from old: [DiffLineID], in new: [DiffLineID]) -> Int? {
        guard let current, old.indices.contains(current) else { return nil }
        return new.firstIndex(of: old[current])
    }
}
