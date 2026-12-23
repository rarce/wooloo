import Foundation

/// What a screen shows of Claude Code's prompt box: the last box on the screen, drawn between two rules, whose first line
/// starts with the prompt mark. Nothing but the placeholder in it is `empty`; anything else is `text`; a screen with no such
/// box is `unknown`, which refuses a restart: it never guesses.
enum PromptDraft {
    enum Reading: Equatable, Sendable { case empty, text, unknown }

    /// What Claude writes in front of the prompt, and of a submitted message in the transcript.
    static let marks: Set<Character> = [">", "❯", "›"]
    private static let sides: Set<Character> = ["│", "┃", "|"]
    private static let ruleCharacters: Set<Character> = ["─", "━", "═", "╌", "┄", "╭", "╮", "╰", "╯", "┌", "┐", "└", "┘"]

    /// The prompt box of a screen.
    struct Box: Equatable, Sendable {
        /// Its lines on the screen, both edges included.
        let lines: Range<Int>
        /// The lines between the edges without side borders or the spaces around them: the first starts with the prompt mark.
        let contents: [String]
    }

    /// A cell of a painted screen, with the styles that tell Claude's suggestion from typed text.
    struct Cell: Equatable, Sendable {
        var text: String
        var faint: Bool
    }

    /// Whether the prompt box of a painted screen holds nothing but Claude's suggestion for the next prompt, which it draws
    /// faint in an empty prompt with the cursor at its start (2.1.356). Typed text is never faint, and typing moves the
    /// cursor off the start: both must agree, so that no draft is ever taken for a suggestion. Claude shows the terminal's
    /// own cursor there and draws none in a cell (2.1.351 to 2.1.357, focused or not), so every cell of the text is faint.
    /// Anything else is not a suggestion, a box with side borders included.
    static func holdsOnlySuggestion(_ rows: [[Cell]], cursorColumn: Int, cursorRow: Int) -> Bool {
        guard let box = box(in: rows.map { $0.map { $0.text.isEmpty ? " " : $0.text }.joined() }) else { return false }
        let first = box.lines.lowerBound + 1
        // The mark, a space, and the cursor: where the text of an empty prompt starts.
        let start = 2
        guard cursorRow == first, cursorColumn == start, let mark = rows[first].first?.text.first, marks.contains(mark) else { return false }
        var suggested = false
        for row in first..<(box.lines.upperBound - 1) {
            for (column, cell) in rows[row].enumerated() where !(row == first && column == 0) {
                if cell.text.allSatisfy(\.isWhitespace) { continue }
                guard cell.faint else { return false }
                suggested = true
            }
        }
        return suggested
    }

    static func read(_ screen: String) -> Reading {
        guard let box = box(in: lines(of: screen)), let first = box.contents.first else { return .unknown }
        let typed = ([String(first.dropFirst())] + box.contents.dropFirst()).map { $0.trimmingCharacters(in: .whitespaces) }
        let text = typed.filter { !$0.isEmpty }
        if text.isEmpty || (text.count == 1 && isPlaceholder(text[0])) { return .empty }
        return .text
    }

    static func lines(of screen: String) -> [String] {
        screen.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
    }

    /// The one rule of where the box is, for a restart (`read`) and for the delivery of a message (`CrewRemoteDelivery`): nil for a
    /// screen that shows none, or one that cannot be told.
    static func box(in lines: [String]) -> Box? {
        let rules = lines.indices.filter { isRule(lines[$0]) }
        guard rules.count >= 2, let bottom = rules.last, let top = rules.dropLast().last, bottom - top >= 2 else { return nil }
        // Claude Code draws both edges of the box the full width, so a ruled line typed in a draft almost never matches the
        // other edge: a box whose edges differ in width is not read (it could be a draft that holds a rule).
        guard width(lines[top]) == width(lines[bottom]) else { return nil }
        let inside = contents(lines[(top + 1)..<bottom])
        guard let mark = inside.first?.first, marks.contains(mark) else { return nil }
        return Box(lines: top..<(bottom + 1), contents: inside)
    }

    private static func width(_ line: String) -> Int { line.trimmingCharacters(in: .whitespaces).count }

    /// A box's edge: a line of nothing but rule characters, at least 8 wide, or one that carries a label, as Claude Code
    /// started with `-n <name>` draws it (`──── mc-dev ─`): rule characters, a space, the name, a space, rule characters
    /// (spaces on both sides of the name).
    /// A line that merely contains rule characters (a prompt, a message) is not an edge.
    private static func isRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.count >= 8, trimmed.allSatisfy({ ruleCharacters.contains($0) }) { return true }
        let leading = trimmed.prefix(while: { ruleCharacters.contains($0) })
        let trailing = trimmed.reversed().prefix(while: { ruleCharacters.contains($0) })
        guard leading.count >= 3, !trailing.isEmpty, leading.count + trailing.count < trimmed.count else { return false }
        let label = trimmed.dropFirst(leading.count).dropLast(trailing.count)
        guard label.first == " ", label.last == " " else { return false }
        let name = label.trimmingCharacters(in: .whitespaces)
        return !name.isEmpty && name.count <= 64 && !name.contains(where: { ruleCharacters.contains($0) })
    }

    /// The lines of a box without its side borders, which it has only when every line starts and ends with the same one.
    /// The prompt line of a box without sides starts with the mark, so a `|` or `│` in it, or on a line under it, was typed.
    private static func contents(_ lines: ArraySlice<String>) -> [String] {
        let trimmed = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        let hasSides = trimmed.allSatisfy { line in
            line.count >= 2 && line.first == line.last && line.first.map { sides.contains($0) } == true
        }
        return hasSides ? trimmed.map { $0.dropFirst().dropLast().trimmingCharacters(in: .whitespaces) } : trimmed
    }

    /// The first suggestion Claude shows in an empty prompt: `Try "…"`. The text of a screen has no colors, so a draft typed
    /// as exactly `Try "…"` cannot be told from it and reads as empty: a known limit. Any other suggestion reads as text
    /// here, and takes a painted screen to tell (`holdsOnlySuggestion`).
    private static func isPlaceholder(_ text: String) -> Bool {
        text.hasPrefix("Try \"") && text.hasSuffix("\"")
    }
}
