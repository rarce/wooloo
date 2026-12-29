import Foundation

/// What a blocked agent asks, as far as it is known: enough to tell one question from the next (#497).
struct AgentQuestion: Hashable, Sendable {
    /// `question`, `permission` or `auth` (herdr-core), when the program says it.
    var kind: String?
    /// The question in the program's words.
    var text: String?

    /// Whether this is certainly another question than `other`. What either of them does not say proves nothing, so a
    /// repeated snapshot or a report with less detail is never another question.
    func isKnownToDiffer(from other: AgentQuestion?) -> Bool {
        guard let other else { return false }
        if let kind, let theirs = other.kind, kind != theirs { return true }
        if let text, let theirs = other.text, Self.unspaced(text) != Self.unspaced(theirs) { return true }
        return false
    }

    /// The words without their spaces: a screen breaks a long path, or Japanese, inside a word, so where its lines join says
    /// nothing about the question.
    private static func unspaced(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    /// This question, with what only an earlier report of it said.
    func filled(from earlier: AgentQuestion?) -> AgentQuestion {
        guard let earlier, !isKnownToDiffer(from: earlier) else { return self }
        return AgentQuestion(kind: kind ?? earlier.kind, text: text ?? earlier.text)
    }
}

/// Recognises Claude Code's question form (AskUserQuestion) on the text of a pane's screen (#497). Foundation-only.
///
/// Herdr 0.9.5 finds Claude's state on the screen too, with rules that miss the multiple-choice form ("space to toggle")
/// and every form of a session with a name, whose divider is under the keys. This asks for the whole form, not for its keys
/// alone: a menu the person opened (`/theme`) ends with the same keys, and a reply can quote them.
/// - The last line of the screen is the form's keys, which end in "esc to cancel" (wrapped in a narrow pane). Under them
///   only the divider with the session's name may come, with the task list below it.
/// - Above them there is a numbered option, and above it the form's own header, "Ask", right under a rule. In a pane too
///   short for the header there is no rule at all.
enum ClaudeQuestionScreen {
    static func question(on screen: String) -> AgentQuestion? {
        var lines = screen.split(separator: "\n", omittingEmptySubsequences: false).map { trimmingEnd(String($0)) }
        dropBlankEnd(&lines)
        dropSessionDivider(&lines)
        guard let keys = keysStart(lines) else { return nil }
        let form = lines[..<keys]
        guard let header = form.indices.last(where: { isHeader(form[$0]) && isUnderRule($0, in: form) }) else {
            guard !form.contains(where: isRule), form.contains(where: isOption) else { return nil }
            return AgentQuestion(kind: "question", text: nil)
        }
        let body = form[(header + 1)...]
        guard let option = body.firstIndex(where: isOption) else { return nil }
        return AgentQuestion(kind: "question", text: words(header: form[header], asked: body[..<option]))
    }

    /// The question in one line, whatever the width it was wrapped at. Nil when the screen does not say it whole, and for a
    /// form of several questions, which shows another one as the person moves through it.
    private static func words(header: String, asked: ArraySlice<String>) -> String? {
        let title = header.trimmingCharacters(in: .whitespaces).dropFirst("Ask".count).trimmingCharacters(in: .whitespaces)
        guard title.hasPrefix("·"), !asked.contains(where: { $0.contains("↑") || $0.contains("↓") || $0.contains("…") }) else { return nil }
        let text = asked.map { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            return line.hasPrefix("│") ? line.dropFirst().trimmingCharacters(in: .whitespaces) : line
        }
        let whole = ([title.dropFirst().trimmingCharacters(in: .whitespaces)] + text).filter { !$0.isEmpty }.joined(separator: " ")
        return whole.isEmpty ? nil : whole
    }

    // MARK: The parts of the form

    private static let actions = ["enter to select", "space to toggle", "enter to submit", "enter to confirm"]
    /// The keys take one line, or a few in a narrow pane.
    private static let mostKeyLines = 5

    /// Where the form's keys start: "↑/↓ to navigate · enter to select · esc to cancel" at the end of the screen.
    private static func keysStart(_ lines: [String]) -> Int? {
        var joined = ""
        for index in lines.indices.reversed().prefix(mostKeyLines) {
            let line = lines[index].trimmingCharacters(in: .whitespaces).lowercased()
            guard !line.isEmpty else { return nil }
            joined = joined.isEmpty ? line : line + " " + joined
            guard joined.hasSuffix("esc to cancel") else { continue }
            let keys = joined.components(separatedBy: " · ")
            if keys.allSatisfy({ $0.contains(" to ") }), actions.contains(where: keys.contains) { return index }
        }
        return nil
    }

    /// "  Ask · Color", or "  Ask  Size ✔  Color  Submit" for several questions.
    private static func isHeader(_ line: String) -> Bool {
        matches(line, #"^ {1,4}Ask(?: · \S| {2,}\S)"#)
    }

    /// The header is the first line under the form's rule; in plan mode the plan's path comes between them.
    private static func isUnderRule(_ header: Int, in form: ArraySlice<String>) -> Bool {
        let above = form[..<header].reversed().filter { !$0.isEmpty }.prefix(5)
        guard let rule = above.firstIndex(where: isRule) else { return false }
        return rule == 0 || above[rule - 1].trimmingCharacters(in: .whitespaces).hasPrefix("Planning:")
    }

    private static func isOption(_ line: String) -> Bool { matches(line, #"^\s*(?:❯\s*)?\d+\. "#) }

    private static func isRule(_ line: String) -> Bool { matches(line, #"^\s*(?:─{10,}|▔{10,})$"#) }

    /// Drops the divider that carries the session's name and the task list under it, as Herdr's own rule allows them.
    private static func dropSessionDivider(_ lines: inout [String]) {
        var end = lines.endIndex
        while end > 0, lines[end - 1].isEmpty || isTask(lines[end - 1]) { end -= 1 }
        guard end > 0, matches(lines[end - 1], #"^\s*─{3,}.*─$"#) else { return }
        lines.removeSubrange((end - 1)...)
        dropBlankEnd(&lines)
    }

    private static func isTask(_ line: String) -> Bool {
        matches(line, #"^\s+(?:\d+ tasks? \(\d+ done, .*\d+ open\)|[◻◼✔]\s+\S.*|…\s+\+\d+\s+pending)$"#)
    }

    private static func dropBlankEnd(_ lines: inout [String]) {
        while lines.last?.isEmpty == true { lines.removeLast() }
    }

    private static func trimmingEnd(_ line: String) -> String {
        var line = Substring(line)
        while let last = line.last, last.isWhitespace { line.removeLast() }
        return String(line)
    }

    private static func matches(_ line: String, _ pattern: String) -> Bool {
        line.range(of: pattern, options: .regularExpression) != nil
    }
}
