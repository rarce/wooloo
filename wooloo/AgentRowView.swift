import SwiftUI

/// "Working 12m", in the weight and color of the state: only the word that asks for the person stands out.
struct AgentStateText: View {
    let word: String
    let state: AgentState?
    var since: Date?
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        // The time moves on by itself; the row's state publishes on its own.
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Self.text(word, state: state, since: since, theme: theme, at: context.date).lineLimit(1)
        }
    }

    static func text(_ word: String, state: AgentState?, since: Date?, theme: WoolooTheme, at now: Date) -> Text {
        let color: Color = switch state {
        case .blocked?, .error?: theme.errorText
        default: .secondary
        }
        let word = Text(word).fontWeight(state?.needsYou == true ? .semibold : .regular).foregroundStyle(color)
        guard let time = AgentRowText.time(since: since, now: now) else { return word }
        return word + Text(" \(time)").monospacedDigit().foregroundStyle(.secondary)
    }
}

/// An agent in the list: its name or task, then its state and where it runs, then what it asks.
struct AgentRowLabel: View {
    let text: AgentRowText
    let state: AgentState
    var since: Date?
    var isPinned = false
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                AgentStatusDot(state: state)
                HStack(spacing: 5) {
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: typography.caption))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Pinned")
                    }
                    title.lineLimit(1)
                }
                .font(.system(size: typography.body))
                // An agent at rest gives way to the ones at work.
                .foregroundStyle(state == .idle ? AnyShapeStyle(theme.subtext) : AnyShapeStyle(.primary))
                Spacer(minLength: 0)
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                facts(at: context.date).lineLimit(1)
            }
            .font(.system(size: typography.secondary))
            .foregroundStyle(.secondary)
            .padding(.leading, 13)
            if let says = text.says { AgentSaysText(says) }
        }
    }

    private var title: Text {
        let title = Text(text.title).fontWeight(.medium)
        return text.task.map { title + Text("  \($0)") } ?? title
    }

    private func facts(at now: Date) -> Text {
        text.facts.reduce(AgentStateText.text(text.state, state: state, since: since, theme: theme, at: now)) {
            $0 + Text(" · \($1)")
        }
    }
}

/// What an agent asks, at full strength: it is what the person has to read.
struct AgentSaysText: View {
    private let says: String
    @Environment(\.woolooTypography) private var typography

    init(_ says: String) { self.says = says }

    var body: some View {
        Text(says)
            .font(.system(size: typography.secondary))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 13)
    }
}

/// The name of a group in the AGENTS section: a Space, "Pinned", "Decisions".
struct AgentGroupTitle: View {
    private let title: String
    private let isFirst: Bool
    @Environment(\.woolooTypography) private var typography

    init(_ title: String, isFirst: Bool = false) {
        self.title = title
        self.isFirst = isFirst
    }

    var body: some View {
        Text(title)
            .font(.system(size: typography.caption, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 8)
            .padding(.top, isFirst ? 3 : 7)
            .accessibilityAddTraits(.isHeader)
    }
}

/// How many agents wait or finished, on the AGENTS header; it opens the next one, as its shortcut does.
struct AgentCounterButton: View {
    let alert: HerdrAlertKind
    let count: Int
    let action: () -> Void
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    private var help: String {
        alert == .request ? "\(count) waiting for you. Open the next one (⌥⌘J)" : "\(count) finished. Open the next one (⇧⌥⌘J)"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: alert.icon)
                    .foregroundStyle(theme.agentStateColor(alert == .request ? .blocked : .done))
                Text(count.formatted()).monospacedDigit()
            }
            .font(.system(size: typography.caption, weight: .semibold))
            .fixedSize()
            .padding(.horizontal, 3)
            .frame(height: typography.metric(20))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(alert == .request ? "Agents that need you, \(count)" : "Finished agents, \(count)")
        .accessibilityHint("Opens the next one")
    }
}
