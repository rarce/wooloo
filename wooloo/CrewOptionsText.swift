import Foundation

/// Words and conversions of the options editor, apart from its views so they can be tested.
enum CrewOptionsText {
    /// A list as the editor shows it: one entry a line.
    static func lines(_ list: [String]?) -> String { (list ?? []).joined(separator: "\n") }

    /// The entries of what was typed: one a line, surrounding blanks and empty lines dropped.
    static func list(from text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func modeTitle(_ raw: String) -> String {
        switch raw {
        case "default": "Default"
        case "manual": "Manual (same as Default)"
        case "acceptEdits": "Accept edits"
        case "auto": "Auto"
        case "plan": "Plan"
        case "dontAsk": "Don’t ask"
        default: raw
        }
    }

    /// Why a mode needs confirming before a start, in the words of the plan; nil when it does not.
    /// `defaulted` is for the mode wooloo applies when nothing sets one.
    static func modeWarning(_ raw: String?, defaulted: Bool = false) -> String? {
        switch raw {
        case "acceptEdits": "edits files without asking"
        case "auto": CrewClaudeOptions.autoReason(defaulted: defaulted)
        default: nil
        }
    }

    /// What Accept edits adds to the confirmation: the first `wooloo-crew` a role runs is asked about.
    static func modeNote(_ raw: String?) -> String? {
        raw == "acceptEdits"
            ? "In this mode Claude also asks the first time the role runs wooloo-crew to message the crew; answer it in the role’s terminal. Auto does not ask."
            : nil
    }

    /// The tools a role messages its crew with; without them it can only run `wooloo-crew send` through Bash.
    static let crewTools = ["SendMessage", "ListAgents"]

    /// What is missing from the crew's tools for a role whose effective lists are these (the level's own over the
    /// level above, the caller merged them); nil when the role has them. Advisory: a start is not refused.
    static func crewToolsWarning(tools: [String]?, disallowed: [String]?) -> String? {
        var missing: [String] = []
        // `--tools ""` is none; "default" is every built-in tool, these included.
        if let tools = tools.map(names), !tools.contains("default") { missing += crewTools.filter { !tools.contains($0) } }
        let blocked = disallowed.map(names) ?? []
        missing += crewTools.filter { blocked.contains($0) && !missing.contains($0) }
        guard !missing.isEmpty else { return nil }
        let names = crewTools.filter(missing.contains).joined(separator: " and ")
        return "\(names) \(missing.count == 1 ? "is" : "are") not available with these options, which cuts a role off "
            + "from the crew’s messaging. It can still run wooloo-crew send, only if Bash is allowed."
    }

    /// The tool names of a list: Claude takes several, comma or space separated, in one argument.
    private static func names(_ list: [String]) -> [String] {
        list.flatMap { $0.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init) }
    }

    /// The same for a role of the plan, from the options it is to start with.
    static func crewToolsWarning(_ role: CrewClaudeSummary.Role) -> String? {
        func list(_ key: String) -> [String]? { role.options.first { $0.key == key }?.values }
        return crewToolsWarning(tools: list("tools"), disallowed: list("disallowed_tools"))
    }

    /// The first thing wrong with the options file or with the change to it, from the preview that was
    /// made (or why it could not be).
    /// `shown` is what the page already says (the options file's own problem), not said twice.
    static func previewProblem(preview: CrewOptionsPreview?, problem: String?, shown: String? = nil) -> String? {
        let found = problem ?? preview?.problem
        return found == shown ? nil : found
    }

    /// Where a value comes from, for a role or for the crew's defaults.
    static func origin(own: Bool, inherited: String?) -> String {
        if own { return "set here" }
        return inherited.map { "crew default: \($0)" } ?? "Claude’s configured default"
    }

    /// What the mode picker's "not set" row says: the crew's mode when this level inherits one, else wooloo's own.
    static func modeOrigin(inherited: String?) -> String {
        if let inherited { return "crew default: \(inherited)" }
        return "wooloo default (\(modeTitle(CrewClaudeOptions.woolooDefaultMode.rawValue)))"
    }

    /// The mode a level starts with when its own is not set: the crew's, else wooloo's default.
    static func effectiveMode(own: String?, inherited: String?) -> String {
        own ?? inherited ?? CrewClaudeOptions.woolooDefaultMode.rawValue
    }

    static let ignoredByHelper = "herdr-crew ignores .herdr/wooloo-crew.toml: a role started with herdr-crew up gets none of the "
        + "permission, tool, directory or agent options. wooloo applies them when it starts the crew."
    static let confirmation = "Options that relax what Claude may do still ask for confirmation at the next start. Saving never accepts them."

    /// Whether any Claude option of the file (not `crew.toml`) is set in `draft`.
    static func setsSiblingOptions(_ draft: CrewDraft) -> Bool {
        !draft.defaults.siblingValues.isEmpty || draft.roles.contains { !$0.claude.siblingValues.isEmpty }
    }

    /// How a role's first message is shown: what was picked, not only what the text is, so that clearing
    /// a custom message while it is being edited does not turn it into "None".
    enum StartMode: Hashable, Sendable { case inherit, noMessage, custom }

    /// `custom` is whether the person chose Custom for this role (or it already has a message).
    static func startMode(_ message: String?, custom: Bool) -> StartMode {
        guard let message else { return .inherit }
        return message.isEmpty && !custom ? .noMessage : .custom
    }

    /// Whether to start with Custom chosen: the role has a message of its own.
    static func startsCustom(_ message: String?) -> Bool { message.map { !$0.isEmpty } ?? false }

    static let previewCaption = "A new conversation is named after the role (the helper’s name, "
        + "<role>-<id>, in a crew it started); resuming one types --resume <id> and no start message. "
        + "The conversation id is chosen at the start."
}
