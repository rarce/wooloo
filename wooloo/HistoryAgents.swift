import Foundation

/// Who works on a branch: the crew role or the agent of a pane in its worktree, and that agent's state.
struct HistoryAgent: Equatable, Sendable {
    let name: String?
    let state: AgentState?
}

/// Matches the panes of a session with the worktrees of the graph, by Review's rules (`ReviewWorktrees`). Foundation only.
enum HistoryAgents {
    /// The panes of every Space, because a branch of the graph may be the work of another one. A herdr-core pane on another
    /// host, whose address has a slash, is left out: its folder is not of this machine.
    static func panes(of session: WoolooSession?) -> [ReviewWorktrees.Pane] {
        guard let session else { return [] }
        let agents = Dictionary(session.agents.map { ($0.paneID, $0) }, uniquingKeysWith: { first, _ in first })
        return session.panes.filter { !$0.id.contains("/") }.map { pane in
            let agent = agents[pane.id], state = agent?.state ?? pane.state
            return ReviewWorktrees.Pane(cwd: pane.cwd, agent: agent?.name, agentStatus: state == .unknown ? nil : state?.rawName)
        }
    }

    /// The agent of each worktree that has one, by the worktree's path.
    /// - Parameters:
    ///   - roles: the crew's, by canonical path.
    ///   - canonical: one spelling for each folder, since `/tmp` and `/private/tmp` are one.
    static func byWorktree(_ reading: HistoryReading, roles: [String: String], panes: [ReviewWorktrees.Pane],
                           canonical: (String) -> String) -> [String: HistoryAgent] {
        var inputs = ReviewWorktrees.Inputs(checkout: canonical(reading.checkout))
        inputs.listed = reading.worktrees.map { tree in
            .init(path: canonical(tree.path), branch: tree.branch.map { String(decoding: $0, as: UTF8.self) })
        }
        inputs.roles = roles.sorted { $0.key < $1.key }.map { (name: $0.value, path: $0.key) }
        // Of several agents in one worktree the header has room for one: the one that most needs the person.
        let urgent = panes.enumerated().sorted { ($0.element.urgency, $0.offset) < ($1.element.urgency, $1.offset) }.map(\.element)
        inputs.panes = urgent.map { .init(cwd: $0.cwd.map(canonical), agent: $0.agent, agentStatus: $0.agentStatus) }
        let entries = Dictionary(ReviewWorktrees.entries(inputs).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: HistoryAgent] = [:]
        for tree in reading.worktrees {
            let path = canonical(tree.path)
            guard let entry = entries[path] else { continue }
            // Without a role and an agent the label is the branch, or the folder, which the header has already.
            let isFallback = tree.branch != nil ? entry.branch == nil : entry.label == (path as NSString).lastPathComponent
            let agent = HistoryAgent(name: isFallback ? nil : entry.label, state: entry.agentStatus.map { AgentState($0) })
            if agent != HistoryAgent(name: nil, state: nil) { result[tree.path] = agent }
        }
        return result
    }
}

private extension AgentState {
    /// What `AgentState(_:)` reads back as this state.
    var rawName: String {
        if case .other(let value) = self { value } else { "\(self)" }
    }
}

private extension ReviewWorktrees.Pane {
    var urgency: Int {
        switch AgentState(agentStatus) {
        case .blocked: 0
        case .error: 1
        case .done: 2
        case .working: 3
        case .other: 4
        case .idle: 5
        case .unknown: 6
        }
    }
}
