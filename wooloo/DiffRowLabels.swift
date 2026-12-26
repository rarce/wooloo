import Foundation

/// What VoiceOver reads for a row of the diff table (epic #385, #388). Foundation-only so the strings
/// are tested without a table; the table puts them on its row views.
enum DiffRowLabels {
    /// What a file's header shows of `path` in `width`, so that two files of a review read the same only when they have
    /// the same name (#583): the folder gives way first, then the name is cut where no other name reads alike. `names`
    /// are the names of the review's files; `measure` is the drawn width of a string.
    static func headerPath(_ path: String, names: Set<String>, width: Double, measure: (String) -> Double) -> String {
        headerCut(path, names: names, width: width, measure: measure).text
    }

    /// `headerPath`, saying whether what it shows reads like no other file's name.
    static func headerCut(_ path: String, names: Set<String>, width: Double,
                          measure: (String) -> Double) -> (text: String, distinct: Bool) {
        if measure(path) <= width { return (path, true) }
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last else { return (path, true) }
        if parts.count > 2, measure("…/\(parts[parts.count - 2])/\(name)") <= width {
            return ("…/\(parts[parts.count - 2])/\(name)", true)
        }
        if measure(name) <= width { return (name, true) }
        let letters = Array(name)
        var alike = NameLikeness(letters, among: names.lazy.filter { $0 != name })
        // The most letters kept, split between both ends, the end first as it tells more (the extension, "Tests").
        func cut(_ head: Int, _ tail: Int) -> String { String(letters.prefix(head)) + "…" + String(letters.suffix(tail)) }
        // How many letters fit cut in the middle, found by halves: a header is drawn again and again while it scrolls,
        // so not every length and split is measured. Lengths far under it tell no more names apart than these.
        var low = 1, high = letters.count - 1
        while low < high {
            let kept = (low + high + 1) / 2
            if measure(cut(kept / 2, kept - kept / 2)) <= width { low = kept } else { high = kept - 1 }
        }
        for kept in stride(from: min(low + 2, letters.count - 1), to: max(low - 4, 1), by: -1) {
            let half = kept / 2
            for offset in 0..<kept {
                let head = half + (offset.isMultiple(of: 2) ? offset / 2 : -(offset + 1) / 2)
                guard head >= 1, head < kept, !alike.readsAlike(head: head, tail: kept - head) else { continue }
                let text = cut(head, kept - head)
                if measure(text) <= width { return (text, true) }
            }
        }
        // They differ only far from both ends: show the start, the part that differs and the extension.
        let dot = letters.lastIndex(of: ".") ?? letters.endIndex
        let tail = letters.count - dot
        for length in 1..<max(min(letters.count - tail, low), 2) {
            for start in 1..<max(letters.count - tail - length, 1) {
                guard !alike.readsAlike(middle: start..<start + length, tail: tail) else { continue }
                let text = String(letters.prefix(1)) + "…" + String(letters[start..<start + length]) + "…" + String(letters.suffix(tail))
                if measure(text) <= width { return (text, true) }
            }
        }
        // No room to tell them apart: both ends of the name.
        return (cut(low / 2, low - low / 2), false)
    }

    /// Whether other names, cut like this one, would read as it does. The names are compared once, not for every cut:
    /// a review can have hundreds of files with nearly the same name.
    private struct NameLikeness {
        private let name: [UInt8]
        private let others: [[UInt8]]
        /// Where each letter of the name starts in its bytes, and its end.
        private let offsets: [Int]
        /// For each number of letters kept at the start, the longest end (in bytes) that another name has too.
        private var sharedTail: [Int]
        /// For each byte of the name, the longest run from there that another name has between its first letter and `tail`.
        private var sharedRun: (tail: Int, lengths: [Int])?

        init(_ letters: [Character], among names: some Sequence<String>) {
            name = letters.flatMap { Array($0.utf8) }
            others = names.map { Array($0.utf8) }
            offsets = letters.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.utf8.count) }
            sharedTail = [Int](repeating: -1, count: offsets.count)
            for other in others {
                let limit = min(name.count, other.count)
                var head = 0, tail = 0
                while head < limit, name[head] == other[head] { head += 1 }
                while tail < limit, name[name.count - 1 - tail] == other[other.count - 1 - tail] { tail += 1 }
                for (kept, offset) in offsets.enumerated() {
                    guard offset <= head else { break }
                    sharedTail[kept] = max(sharedTail[kept], min(tail, other.count - offset))
                }
            }
        }

        private func bytes(ofTail tail: Int) -> Int { name.count - offsets[offsets.count - 1 - tail] }

        /// Cut to its first `head` and last `tail` letters.
        func readsAlike(head: Int, tail: Int) -> Bool { bytes(ofTail: tail) <= sharedTail[head] }

        /// Cut to its first letter, the letters of `middle` and its last `tail`.
        mutating func readsAlike(middle: Range<Int>, tail: Int) -> Bool {
            if sharedRun?.tail != tail { sharedRun = (tail, sharedRuns(tail: bytes(ofTail: tail))) }
            return offsets[middle.upperBound] - offsets[middle.lowerBound] <= sharedRun!.lengths[offsets[middle.lowerBound]]
        }

        private func sharedRuns(tail: Int) -> [Int] {
            var longest = [Int](repeating: 0, count: name.count + 1)
            let first = offsets[1], end = name.count - tail
            for other in others where other.count >= first + tail && other.prefix(first) == name.prefix(first)
                && other.suffix(tail) == name.suffix(tail) {
                let otherEnd = other.count - tail
                // The run from each pair of bytes, from the run of the pair after it.
                var runs = [Int](repeating: 0, count: other.count + 1)
                for index in stride(from: end - 1, through: first, by: -1) {
                    for place in first..<max(otherEnd, first) {
                        runs[place] = name[index] == other[place] ? (place + 1 < otherEnd ? runs[place + 1] : 0) + 1 : 0
                        longest[index] = max(longest[index], runs[place])
                    }
                }
            }
            return longest
        }
    }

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
