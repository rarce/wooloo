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
    static func modeWarning(_ raw: String?) -> String? {
        switch raw {
        case "acceptEdits": "edits files without asking"
        case "auto": "lets Claude decide which actions need approval"
        default: nil
        }
    }

    /// Where a value comes from, for a role or for the crew's defaults.
    static func origin(own: Bool, inherited: String?) -> String {
        if own { return "set here" }
        return inherited.map { "crew default: \($0)" } ?? "Claude’s configured default"
    }

    static let ignoredByHelper = "herdr-crew ignores .herdr/wooloo-crew.toml: a role started with herdr-crew up gets none of the "
        + "permission, tool, directory or agent options. wooloo applies them when it starts the crew."
    static let confirmation = "Options that relax what Claude may do still ask for confirmation at the next start. Saving never accepts them."
    static let helperEngine = "Options are edited with the built-in Crew engine (Settings → Crew). The helper saves names and instructions only."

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
