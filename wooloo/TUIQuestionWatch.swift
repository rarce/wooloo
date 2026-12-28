import Foundation

/// Corrects Herdr's snapshots for the questions of Claude Code that Herdr does not notice (#497).
///
/// Herdr 0.9.5 says `idle` or `done` while some forms of AskUserQuestion wait for the person. When it says that of a Claude
/// agent, wooloo reads that pane's screen once and looks for the form itself (`ClaudeQuestionScreen`). A pane is read:
/// - when its agent stops, which is a new `state_change_seq`, and once more a moment later;
/// - while its question is open, each `openInterval`, since closing a form with Esc changes nothing Herdr reports.
///
/// Nothing is read of an agent that works or that Herdr calls blocked, so a Herdr that notices the question by itself leaves
/// nothing to do here. Herdr's configuration and detection rules are not touched.
///
/// One per connection. The event stream and the snapshots read after a command share it, so they agree on what is asked.
final class TUIQuestionWatch: @unchecked Sendable {
    /// The text at the end of a pane's screen.
    typealias Reader = (_ paneID: String) throws -> String

    static let openInterval: TimeInterval = 1
    /// How soon a form that is no longer seen is looked for again before it counts as closed: between an answer and the
    /// `working` that follows, Herdr still says what it said before.
    static let closeInterval: TimeInterval = 0.5
    static let retryInterval: TimeInterval = 5
    /// The most time the reads of one snapshot may take; the panes left are read right after it.
    static let budget: TimeInterval = 1.5

    private struct Look {
        let seq: UInt64
        var question: AgentQuestion?
        var missed = false
        var next: Date?
    }

    private let lock = NSLock()
    private let now: () -> Date
    private var looks: [String: Look] = [:]
    private var path = ""

    init(now: @escaping () -> Date = { Date() }) { self.now = now }

    /// When a pane must be looked at again without any event; nil when none must.
    var nextLook: Date? { lock.withLock { looks.values.compactMap(\.next).min() } }

    /// Forgets what was read, when the connection is lost: a server that starts again counts from the beginning.
    func reset() { lock.withLock { looks = [:] } }

    /// `snapshot`, with the agents whose question Herdr missed shown as blocked. Blocks while it reads screens.
    /// `path` is the server's socket: another one is another session, whose panes can have the same IDs.
    func resolve(_ snapshot: HerdrSnapshot, path: String, read: Reader) -> HerdrSnapshot {
        lock.withLock {
            if self.path != path { looks = [:]; self.path = path }
            let start = now()
            var kept: [String: Look] = [:]
            var stopped = false
            for agent in snapshot.agents where Self.mayHideAQuestion(agent) {
                let last = looks[agent.paneID].flatMap { $0.seq == agent.stateChangeSeq ? $0 : nil }
                if let last, last.next.map({ $0 > now() }) ?? true { kept[agent.paneID] = last; continue }
                if stopped || now().timeIntervalSince(start) > Self.budget {
                    var look = last ?? Look(seq: agent.stateChangeSeq)
                    look.next = now().addingTimeInterval(stopped ? Self.retryInterval : 0)
                    kept[agent.paneID] = look
                    continue
                }
                do {
                    let question = ClaudeQuestionScreen.question(on: try read(agent.paneID))
                    kept[agent.paneID] = look(agent.stateChangeSeq, after: last, sees: question)
                } catch {
                    // What a screen that cannot be read says is unknown: an open question stays, and the server is left alone.
                    stopped = true
                    var look = last ?? Look(seq: agent.stateChangeSeq)
                    look.next = now().addingTimeInterval(Self.retryInterval)
                    kept[agent.paneID] = look
                }
            }
            looks = kept
            return snapshot.asking(kept.compactMapValues(\.question))
        }
    }

    private func look(_ seq: UInt64, after last: Look?, sees question: AgentQuestion?) -> Look {
        if let question {
            return Look(seq: seq, question: question.filled(from: last?.question), next: now().addingTimeInterval(Self.openInterval))
        }
        guard let last else { return Look(seq: seq, next: now().addingTimeInterval(Self.openInterval)) }
        if last.question != nil, !last.missed {
            return Look(seq: seq, question: last.question, missed: true, next: now().addingTimeInterval(Self.closeInterval))
        }
        return Look(seq: seq)
    }

    private static func mayHideAQuestion(_ agent: HerdrAgent) -> Bool {
        agent.agent == "claude" && (agent.agentStatus == "idle" || agent.agentStatus == "done")
    }
}

extension HerdrSnapshot {
    /// This snapshot with the agents of `questions` (by pane) blocked, and with them their pane, tab and Space, whose status
    /// Herdr takes from the most urgent agent in them.
    func asking(_ questions: [String: AgentQuestion]) -> HerdrSnapshot {
        guard !questions.isEmpty else { return self }
        var next = self
        for index in next.agents.indices {
            guard let question = questions[next.agents[index].paneID] else { continue }
            next.agents[index].agentStatus = "blocked"
            next.agents[index].question = question
        }
        for index in next.panes.indices where questions[next.panes[index].paneID] != nil {
            next.panes[index].agentStatus = "blocked"
        }
        let asking = next.panes.filter { questions[$0.paneID] != nil }
        let tabIDs = Set(asking.map(\.tabID)), spaceIDs = Set(asking.map(\.workspaceID))
        for index in next.tabs.indices where tabIDs.contains(next.tabs[index].tabID) { next.tabs[index].agentStatus = "blocked" }
        for index in next.workspaces.indices where spaceIDs.contains(next.workspaces[index].workspaceID) {
            next.workspaces[index].agentStatus = "blocked"
        }
        return next
    }
}
