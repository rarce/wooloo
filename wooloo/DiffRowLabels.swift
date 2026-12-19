import Foundation

/// What VoiceOver reads for a row of the diff table (epic #385, #388). Foundation-only so the strings
/// are tested without a table; the table puts them on its row views.
enum DiffRowLabels {
    /// A line's text is cut here so a minified line does not become a minute of speech.
    static let textLimit = 200

    /// `collapsed` names the files shown by their header alone, so the header says what pressing it does.
    static func label(for item: DiffRowItem, in diff: ParsedDiff, collapsed: Set<DiffFileKey> = []) -> String {
        switch item.row {
        case .file(let file):
            var decoration = DiffFileDecoration()
            if case .file(let value)? = item.decoration { decoration = value }
            return fileLabel(file, collapsed: collapsed.contains(file.key), decoration: decoration)
        case .hunk(let title): return hunkLabel(item, in: diff) ?? "Hunk, \(title)"
        case .gap(_, let count): return gapLabel(count: count)
        case .line(let line, _): return lineLabel(line)
        case .pair(let old, let new, _): return pairLabel(old: old, new: new)
        }
    }

    static func gapLabel(count: Int) -> String {
        "Show \(count) unchanged \(count == 1 ? "line" : "lines")"
    }

    static func fileLabel(_ file: DiffFile, collapsed: Bool = false, decoration: DiffFileDecoration = DiffFileDecoration()) -> String {
        var parts = ["File \(file.path)", collapsed ? "collapsed" : "expanded"]
        if let status = file.status { parts.append(status.lowercasedFirst) } else { parts.append("modified") }
        parts.append("\(file.additions) added")
        parts.append("\(file.deletions) removed")
        if let note = file.note { parts.append(note) }
        if let banner = decoration.banner { parts.append(banner) }
        if decoration.viewed { parts.append("viewed") }
        if decoration.struckOut { parts.append("no changes left") }
        return parts.joined(separator: ", ")
    }

    static func hunkLabel(_ item: DiffRowItem, in diff: ParsedDiff) -> String? {
        guard let id = item.id.hunk, let file = diff.files.first(where: { $0.key == item.id.file }),
              let position = file.hunks.firstIndex(where: { $0.id == id }) else { return nil }
        let hunk = file.hunks[position]
        let added = hunk.lines.filter { $0.kind == .added }.count, removed = hunk.lines.filter { $0.kind == .removed }.count
        return "Hunk \(position + 1) of \(file.hunks.count), \(range("old", start: hunk.oldStart, count: hunk.oldCount)), "
            + "\(range("new", start: hunk.newStart, count: hunk.newCount)), \(added) added, \(removed) removed"
    }

    private static func range(_ side: String, start: Int, count: Int) -> String {
        switch count {
        case 0: "no \(side) lines"
        case 1: "\(side) line \(start)"
        default: "\(side) lines \(start) to \(start + count - 1)"
        }
    }

    /// "Line 4 added: text", "Line 6 removed: text" and, for context, "Line 8: text" with its new number.
    static func lineLabel(_ line: DiffLine) -> String {
        "\(lineHead(line)): \(spoken(line.text))"
    }

    static func pairLabel(old: DiffLine?, new: DiffLine?) -> String {
        if let old, let new, old.kind == .context, new.kind == .context { return lineLabel(new) }
        let first = old.map(lineLabel) ?? "no line"
        let second = new.map { lineLabel($0).lowercasedFirst } ?? "no line"
        return old == nil ? "No line, \(second)" : "\(first), \(second)"
    }

    private static func lineHead(_ line: DiffLine) -> String {
        switch line.kind {
        case .added: "Line \(line.newNumber.map(String.init) ?? "?") added"
        case .removed: "Line \(line.oldNumber.map(String.init) ?? "?") removed"
        case .context: "Line \(line.newNumber.map(String.init) ?? line.oldNumber.map(String.init) ?? "?")"
        }
    }

    /// The line's text with hidden characters as the escapes the table draws (`\u{202E}`), so what is read is
    /// what is seen; cut at `textLimit`.
    private static func spoken(_ text: String) -> String {
        if text.isEmpty { return "empty line" }
        var result = text
        if !DiffCellRule.isPrintableASCII(text) {
            let units = Array(text.utf16)
            result = DiffCellRule.cells(of: text).map { cell in
                cell.kind == .escape || cell.kind == .symbol ? cell.display
                    : String(decoding: units[cell.source], as: UTF16.self)
            }.joined()
        }
        guard result.count > textLimit else { return result }
        return String(result.prefix(textLimit)) + "…"
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
