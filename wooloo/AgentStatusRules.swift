import Foundation

/// What makes an agent "need you", from the OSC 7501 records of a herdr-core terminal (#497, `agent-attention`).
/// Foundation-only.
///
/// Core keeps a root record and child records by id, and its own word is the root's (a blocked child counts only with no
/// root, in releases after 0.1.23). wooloo reads them all: the person must see the question wherever the program put it,
/// a subagent's included. That differs from core's rule on purpose.
enum AgentStatusRules {
    /// The state wooloo shows, and the record whose words say why.
    struct Effective: Equatable, Sendable {
        let state: String
        let app: String?
        let msg: String?
        let title: String?
        let kind: String?
    }

    /// - `root` error or blocked → that;
    /// - otherwise, when there is no root or it is `working`, a blocked record → blocked, with that record's message and kind
    ///   (the first by id, so the answer is stable). A subagent's question happens inside the main turn; a root that is back
    ///   at `idle` or `done` and a record still blocked is the typical leftover, which must not hold "needs you" (the cost:
    ///   a background record that blocks while the root waits at its prompt is missed);
    /// - otherwise the root's word: `working` as it is, `idle` and `done` through `seen` and `turn` (`done` while the turn is
    ///   not seen, else `idle`; the report stands without the label), any other word as it came;
    /// - no root and no blocked record → nil: there is no agent to show.
    static func effective(root: CoreStatus?, records: [String: CoreStatus], turn: UInt64?, seen: UInt64?) -> Effective? {
        if let root, root.state == "error" || root.state == "blocked" {
            return Effective(state: root.state, app: root.app, msg: root.msg, title: root.title, kind: root.kind)
        }
        if countsBlockedChild(root: root), let id = records.keys.sorted().first(where: { records[$0]?.state == "blocked" }),
           let child = records[id] {
            // The words are the child's: the root's message ("Editing Foo.swift") says what it was doing, not what is asked.
            return Effective(state: "blocked", app: nonEmpty(root?.app) ?? child.app, msg: nonEmpty(child.msg),
                             title: root?.title ?? child.title, kind: child.kind)
        }
        guard let root else { return nil }
        let state: String
        switch root.state {
        case "idle", "done":
            if let seen { state = (turn ?? 0) > seen ? "done" : "idle" } else { state = root.state }
        default:
            state = root.state
        }
        return Effective(state: state, app: root.app, msg: root.msg, title: root.title, kind: root.kind)
    }

    /// Whether the person is being asked, by the root or by a child record: the one rule that the sidebar, the crew's sends
    /// and its launch share. Core's own `terminal.send` refuses only a blocked root.
    static func needsYou(root: CoreStatus?, records: [String: CoreStatus]) -> Bool {
        if root?.state == "blocked" { return true }
        return countsBlockedChild(root: root) && records.values.contains { $0.state == "blocked" }
    }

    /// A blocked child counts while there is no root or it works; with the root back at `idle` or `done` it is a leftover.
    private static func countsBlockedChild(root: CoreStatus?) -> Bool {
        root == nil || root?.state == "working"
    }

    /// What a blocked agent waits for, in words, when its program did not say more.
    static func blockedDetail(kind: String?) -> String? {
        switch kind {
        case "question": return "Waiting for your answer"
        case "permission": return "Waiting for permission"
        case "auth": return "Waiting for you to sign in"
        default: return nil
        }
    }

    /// The detail of an agent's row: the program's message, else (for a blocked agent) what it waits for, else the
    /// terminal's title.
    static func detail(of effective: Effective, terminalTitle: String?) -> String? {
        if let msg = nonEmpty(effective.msg) { return msg }
        if effective.state == "blocked", let waiting = blockedDetail(kind: effective.kind) { return waiting }
        return terminalTitle
    }

    private static func nonEmpty(_ text: String?) -> String? {
        text.flatMap { $0.isEmpty ? nil : $0 }
    }
}
