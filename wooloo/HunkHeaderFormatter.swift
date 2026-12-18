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
        let context = hunk.lines.filter { $0.kind == .context }.count
        let removed = hunk.lines.filter { $0.kind == .removed }.count
        let added = hunk.lines.filter { $0.kind == .added }.count
        return context + removed == hunk.oldCount && context + added == hunk.newCount
    }

    private static func describe(_ noun: String, _ start: Int, _ count: Int) -> String {
        count == 1 ? "\(noun) \(start)" : "\(noun)s \(start)–\(start + count - 1)"
    }

    /// What git printed after the closing `@@`, made safe to show in a title: controls, DEL and the line and
    /// paragraph separators become a space, other format characters (bidirectional controls, zero-width
    /// characters) show as `\u{202E}`, whitespace runs become one space, and the text is trimmed and cut to
    /// `contextLimit` Characters with `…`.
    static func cleaned(_ context: String) -> String {
        var text = ""
        for scalar in context.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: text += " "
            case .format: text += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            default: text.unicodeScalars.append(scalar)
            }
        }
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.count > contextLimit ? String(words.prefix(contextLimit)) + "…" : words
    }
}
