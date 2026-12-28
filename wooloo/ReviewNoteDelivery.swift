import Foundation

/// What `ReviewNoteDelivery` needs of the window: the live snapshot, a way to show a pane, and a
/// paste that is written at once or not at all. `HerdrStore` is the one that matters; tests use
/// fakes so every rule and the order of the steps run without a Mac.
@MainActor
protocol ReviewNoteDestination: AnyObject {
    var snapshot: HerdrSnapshot? { get }
    /// Whether the backend tells whether the pane's program asked for a bracketed paste (core),
    /// or only Herdr's reported agent can stand for it (classic).
    var knowsBracketedMode: Bool { get }
    /// Keys the person typed are still waiting to be sent, which a note must not overtake.
    var hasTypedInputWaiting: Bool { get }
    /// Selects the pane's Space, tab and pane.
    func show(workspaceID: String, tabID: String, paneID: String)
    /// A live surface of the pane's tab shows the pane.
    func surfaceShows(paneID: String) -> Bool
    func pasteNow(_ text: String, to paneID: String, bracketedOnly: Bool) -> TerminalPasteOutcome
}

/// Puts a review note into an agent's input box, as a paste and never submitted, or says why it
/// did not and leaves the text for the clipboard. See openspec change `review-note-delivery`.
enum ReviewNoteDelivery {
    /// A sanitised note longer than this, in UTF-8 bytes, is not pasted: far below classic Herdr's
    /// 1 MiB limit, which it enforces without telling wooloo.
    static let maximumBytes = 64 * 1024
    /// How long to wait for the pane to be shown and able to take the paste.
    static let attempts = 60
    static let step: Duration = .milliseconds(50)
    /// The agents Herdr reports for panes known to enable bracketed paste, which stand in for the
    /// flag classic's endpoint does not give wooloo. Names are matched after `canonicalKind`.
    static let bracketedAgents: Set<String> = ["claude", "codex", "pi"]

    enum Reason: Error, Equatable {
        case emptyNote, noTarget, notAnAgent, agentBlocked, agentReplaced, paneGone, tooLong
        case multilineNeedsBracketedPaste, surfaceUnavailable, notReady

        /// What to tell the person when the note went to the clipboard instead.
        var message: String {
            switch self {
            case .emptyNote: "The note is empty."
            case .noTarget: "There is no agent to send it to. Copied to the clipboard."
            case .notAnAgent: "That pane is not an agent. Copied to the clipboard."
            case .agentBlocked: "The agent is waiting for an answer. Copied to the clipboard."
            case .agentReplaced: "Another agent runs in that pane now. Copied to the clipboard."
            case .paneGone: "The agent's pane is gone. Copied to the clipboard."
            case .tooLong: "The note is too long to paste. Copied to the clipboard."
            case .multilineNeedsBracketedPaste: "Multi-line notes need bracketed paste. Copied to the clipboard."
            case .surfaceUnavailable: "The agent's terminal did not come up. Copied to the clipboard."
            case .notReady: "The terminal was not ready to take it. Copied to the clipboard."
            }
        }
    }

    enum Outcome: Equatable {
        /// Handed to the agent's terminal as one paste, with no Enter. Whether the program drew it
        /// is not known, which the wording reflects.
        case pasted(agent: String)
        case clipboard(Reason)

        var message: String {
            switch self {
            case .pasted(let agent): "Pasted into \(agent)'s input; check it before sending"
            case .clipboard(let reason): reason.message
            }
        }
    }

    /// A pane that is a live agent: in the snapshot, with an agent entry, not waiting for an answer.
    struct Target: Equatable {
        let pane: HerdrPane
        let agent: HerdrAgent
    }

    static func liveAgent(_ paneID: String?, in snapshot: HerdrSnapshot?) -> Result<Target, Reason> {
        guard let paneID else { return .failure(.noTarget) }
        guard let snapshot, let pane = snapshot.panes.first(where: { $0.paneID == paneID }),
              snapshot.tabs.contains(where: { $0.tabID == pane.tabID }) else { return .failure(.paneGone) }
        guard let agent = snapshot.agents.first(where: { $0.paneID == paneID }) else { return .failure(.notAnAgent) }
        guard agent.agentStatus != "blocked" else { return .failure(.agentBlocked) }
        return .success(Target(pane: pane, agent: agent))
    }

    /// Whether the note has a line break, once sanitised.
    static func isMultiline(_ sanitised: String) -> Bool { sanitised.contains("\n") }

    /// Whether Herdr's reported agent is one known to enable bracketed paste: `claude-code` and
    /// `codex-cli` count as `claude` and `codex`.
    static func isBracketedAgent(_ name: String?) -> Bool {
        guard let name else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return bracketedAgents.contains(AgentProvider.canonicalKind(trimmed))
    }

    /// `copy` is called, once, with the sanitised note, only when the note is not pasted (and it
    /// is not empty): a pasted note leaves the person's clipboard alone. `sleep` is what waits
    /// between attempts. `expected` is the agent the person was shown: another one in its pane gets nothing. Without it, the
    /// agent found first is the one that counts.
    @MainActor
    static func deliver(_ note: String, to paneID: String?, expecting expected: HerdrAgent.Identity? = nil,
                        in destination: any ReviewNoteDestination,
                        copy: (String) -> Void,
                        sleep: (Duration) async -> Void = { try? await Task.sleep(for: $0) }) async -> Outcome {
        let text = ReviewNoteSanitizer.sanitize(note)
        func fallback(_ reason: Reason) -> Outcome {
            copy(text)
            return .clipboard(reason)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .clipboard(.emptyNote) }
        guard text.utf8.count <= maximumBytes else { return fallback(.tooLong) }
        let multiline = isMultiline(text)
        let target: Target
        switch liveAgent(paneID, in: destination.snapshot) {
        case .failure(let reason): return fallback(reason)
        case .success(let found): target = found
        }
        let agent = expected ?? target.agent.identity
        guard allowsMultiline(multiline, target.agent, destination) else { return fallback(.multilineNeedsBracketedPaste) }
        guard target.agent.identity.isSame(as: agent) else { return fallback(.agentReplaced) }
        destination.show(workspaceID: target.pane.workspaceID, tabID: target.pane.tabID, paneID: target.pane.paneID)
        var shown = false
        for attempt in 0..<attempts {
            if attempt > 0 { await sleep(step) }
            // Again at every step, against the newest snapshot: the agent may have asked a question,
            // exited or been replaced while the pane was coming up.
            let current: Target
            switch liveAgent(target.pane.paneID, in: destination.snapshot) {
            case .failure(let reason): return fallback(reason)
            case .success(let found): current = found
            }
            guard allowsMultiline(multiline, current.agent, destination) else { return fallback(.multilineNeedsBracketedPaste) }
            guard current.agent.identity.isSame(as: agent) else { return fallback(.agentReplaced) }
            guard destination.surfaceShows(paneID: current.pane.paneID) else { continue }
            shown = true
            // Keys the person typed go first: wait for them within the same time rather than
            // pasting over them or giving up at once.
            guard !destination.hasTypedInputWaiting else { continue }
            let knowsMode = destination.knowsBracketedMode
            switch destination.pasteNow(text, to: current.pane.paneID, bracketedOnly: multiline && knowsMode) {
            case .sent: return .pasted(agent: current.agent.displayName)
            case .notBracketed: return fallback(.multilineNeedsBracketedPaste)
            case .notReady: continue
            }
        }
        return fallback(shown ? .notReady : .surfaceUnavailable)
    }

    /// A line break is allowed only when the paste will be bracketed: on core `pasteNow` checks the
    /// pane's own mode; on classic only a known agent stands for it.
    @MainActor
    private static func allowsMultiline(_ multiline: Bool, _ agent: HerdrAgent, _ destination: any ReviewNoteDestination) -> Bool {
        if !multiline { return true }
        let knowsMode = destination.knowsBracketedMode
        return knowsMode || isBracketedAgent(agent.agent)
    }
}
