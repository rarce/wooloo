import Foundation

/// A hunk's header as text to read: "Lines 4–10 · func greet", with git's own `@@` line as the tooltip.
///
/// The title is for reading and for the accessibility label. The hunk keeps its header and its bytes
/// (`DiffHunk.header`, `raw`), which the staging core reads, so nothing here changes what an action does.
struct HunkHeaderFormatter: DiffHunkHeaderFormatting {
    /// The function context is cut to this many Characters.
    static let contextLimit = 60

    func title(for hunk: DiffHunk, in file: DiffFile) -> String {
        guard let range = Self.range(of: hunk) else { return hunk.header }
        let context = Self.cleaned(hunk.functionContext)
        return context.isEmpty ? range : range + " · " + context
    }

    /// Git's header exactly as it printed it.
    func tooltip(for hunk: DiffHunk) -> String { hunk.header }

    /// "Lines 4–10" on the new side, "Line 4" for one line, "Deleted lines 4–6" on the old side when the new side
    /// is empty; nil when the hunk has no lines or its numbers cannot be right.
    static func range(of hunk: DiffHunk) -> String? {
        guard isPlausible(hunk) else { return nil }
        if hunk.newCount > 0 { return describe("Line", hunk.newStart, hunk.newCount) }
        return describe("Deleted line", hunk.oldStart, hunk.oldCount)
    }

    /// Counts that cannot be right: a side with lines that starts at line 0, a negative number, both sides
    /// empty, or parsed lines that do not add up to the counts (a truncated or hand-made patch).
    static func isPlausible(_ hunk: DiffHunk) -> Bool {
        guard hunk.oldStart >= 0, hunk.newStart >= 0, hunk.oldCount >= 0, hunk.newCount >= 0,
              hunk.oldCount > 0 || hunk.newCount > 0,
              hunk.oldCount == 0 || hunk.oldStart > 0, hunk.newCount == 0 || hunk.newStart > 0 else { return false }
        var context = 0, removed = 0, added = 0
        for line in hunk.lines {
            switch line.kind {
            case .context: context += 1
            case .removed: removed += 1
            case .added: added += 1
            }
        }
        return context + removed == hunk.oldCount && context + added == hunk.newCount
    }

    private static func describe(_ noun: String, _ start: Int, _ count: Int) -> String {
        count == 1 ? "\(noun) \(start)" : "\(noun)s \(start)–\(start + count - 1)"
    }

    /// What git printed after the closing `@@`, made safe to show in a title: controls, DEL and the line and
    /// paragraph separators become a space, other format characters (bidirectional controls, zero-width
    /// characters) show as `\u{202E}`, whitespace runs become one space, and the text is trimmed and cut to
    /// `contextLimit` units with `…`. A unit is a Character, or a whole `\u{…}` escape: a cut never falls
    /// inside one, and the text is trimmed again before the `…`. A zero-width joiner stays when it joins two
    /// pictographs, so an emoji sequence reads as it does in the diff's rows.
    static func cleaned(_ context: String) -> String {
        struct Unit { var text: String; var isSpace: Bool }
        let scalars = Array(context.unicodeScalars)
        var units: [Unit] = []
        var plain = ""
        func flush() {
            for character in plain { units.append(Unit(text: String(character), isSpace: character.isWhitespace)) }
            plain = ""
        }
        for (index, scalar) in scalars.enumerated() {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: plain += " "
            case .format where scalar.value == 0x200D && keepsJoiner(scalars, at: index): plain.unicodeScalars.append(scalar)
            case .format:
                flush()
                units.append(Unit(text: "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}", isSpace: false))
            default: plain.unicodeScalars.append(scalar)
            }
        }
        flush()
        var collapsed: [Unit] = []
        for unit in units {
            if unit.isSpace {
                if let last = collapsed.last, !last.isSpace { collapsed.append(Unit(text: " ", isSpace: true)) }
            } else {
                collapsed.append(unit)
            }
        }
        func trimmed(_ list: [Unit]) -> [Unit] {
            var result = list
            while result.last?.isSpace == true { result.removeLast() }
            return result
        }
        let all = trimmed(collapsed)
        guard all.count > contextLimit else { return all.map(\.text).joined() }
        return trimmed(Array(all.prefix(contextLimit))).map(\.text).joined() + "…"
    }

    private static func isPictographic(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value > 0x7F && scalar.properties.isEmoji
    }

    /// The rule of `DiffCellRule` for a zero-width joiner: it stays between two pictographs, with a skin tone or
    /// U+FE0F allowed before it.
    private static func keepsJoiner(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
        guard index > 0, index + 1 < scalars.count else { return false }
        var before = index - 1
        while before >= 0, scalars[before].value == 0xFE0F || (0x1F3FB...0x1F3FF).contains(scalars[before].value) {
            before -= 1
        }
        return before >= 0 && isPictographic(scalars[before]) && isPictographic(scalars[index + 1])
    }
}
