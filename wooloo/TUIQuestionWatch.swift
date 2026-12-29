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
/// One per connection. Only its event stream looks (`look`): it has the timer, and it publishes what it finds. A snapshot read
/// after a command, in any window, just applies what is known (`apply`), without reading a screen.
final class TUIQuestionWatch: @unchecked Sendable {
    /// The text at the end of a pane's screen, asked for at most this long. Nil when the server refuses that pane; it throws
    /// when the server does not answer.
    typealias Reader = (_ paneID: String, _ timeout: TimeInterval) throws -> String?

    static let openInterval: TimeInterval = 1
    /// How soon a form that is no longer seen is looked for again before it counts as closed: between an answer and the
    /// `working` that follows, Herdr still says what it said before.
    static let closeInterval: TimeInterval = 0.5
    static let retryInterval: TimeInterval = 5
    /// The most time that the reads for one snapshot may hold it; the panes left are read right after it.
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

    init(now: @escaping () -> Date = { Date() }) { self.now = now }

    /// When a pane must be looked at again without any event; nil when none must.
    var nextLook: Date? { lock.withLock { looks.values.compactMap(\.next).min() } }

    /// Forgets what was read, when the connection is lost: a server that starts again counts from the beginning.
    func reset() { lock.withLock { looks = [:] } }

    /// `snapshot`, with the agents whose question is known shown as blocked. Reads nothing and does not wait for a read.
    func apply(to snapshot: HerdrSnapshot) -> HerdrSnapshot { snapshot.asking(known(in: snapshot)) }

    private func known(in snapshot: HerdrSnapshot) -> [String: AgentQuestion] {
        let looks = lock.withLock { self.looks }
        return Dictionary(snapshot.agents.compactMap { agent in
            guard Self.mayHideAQuestion(agent), let look = looks[agent.paneID], look.seq == agent.stateChangeSeq,
                  let question = look.question else { return nil }
            return (agent.paneID, question)
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Reads the screens that are due among the agents of `snapshot`, until `deadline`. Whether that changed what is known of
    /// them: a snapshot read by then may have been completed with what was known before, so the caller then publishes a newer
    /// one. Blocks while it reads. Only one thread at a time may call it.
    func look(at snapshot: HerdrSnapshot, until deadline: Date, read: Reader) -> Bool {
        let before = known(in: snapshot)
        let last = lock.withLock { looks }
        var kept: [String: Look] = [:]
        var due: [(agent: HerdrAgent, last: Look?)] = []
        for agent in snapshot.agents where Self.mayHideAQuestion(agent) {
            let look = last[agent.paneID].flatMap { $0.seq == agent.stateChangeSeq ? $0 : nil }
            if let look, look.next.map({ $0 > now() }) ?? true { kept[agent.paneID] = look } else { due.append((agent, look)) }
        }
        // First the panes with no read yet since their agent stopped, then the one that has waited longest. A pane that did not
        // get its read this time keeps its place, so on a slow line, where a round has time for one, each gets its turn.
        due = due.enumerated().sorted {
            let (left, right) = ($0.element.last?.next ?? .distantPast, $1.element.last?.next ?? .distantPast)
            return left == right ? $0.offset < $1.offset : left < right
        }.map(\.element)
        var stopped = false
        for (agent, last) in due {
            // What a screen that was not read says is unknown: an open question stays.
            var unread = last ?? Look(seq: agent.stateChangeSeq, next: .distantPast)
            let left = deadline.timeIntervalSince(now())
            guard !stopped, left > 0 else {
                if stopped { unread.next = now().addingTimeInterval(Self.retryInterval) }
                kept[agent.paneID] = unread
                continue
            }
            do {
                if let text = try read(agent.paneID, left) {
                    kept[agent.paneID] = look(agent.stateChangeSeq, after: last, sees: ClaudeQuestionScreen.question(on: text))
                } else {
                    unread.next = now().addingTimeInterval(Self.retryInterval)
                    kept[agent.paneID] = unread
                }
            } catch {
                // One cut short because little time was left is no failure. A timeout can end a hair before its time.
                if left >= Self.budget / 2 || deadline.timeIntervalSince(now()) >= 0.05 {
                    // The server is left alone for a while, and then this pane comes after the others.
                    stopped = true
                    unread.next = now().addingTimeInterval(Self.retryInterval + 0.01)
                }
                kept[agent.paneID] = unread
            }
        }
        lock.withLock { looks = kept }
        return known(in: snapshot) != before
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
