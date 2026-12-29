import Foundation

/// What an agent's row says (`agent-rows`): first who it is and its task, then its state and where it runs. Pure.
struct AgentRowText: Equatable, Sendable {
    /// The row's main words: the name someone gave the agent, else its task, else its program.
    let title: String
    /// The task, beside a given name.
    let task: String?
    /// "Working", "Needs you"; the backend's own words when it has them for this state.
    let state: String
    /// The program and the place, after the state.
    let facts: [String]
    /// What it asks, or why it failed.
    let says: String?

    /// - Parameters:
    ///   - space: the Space's name where the list does not already say it.
    ///   - tab: the tab's name, as `AgentLocation.tab` gives it.
    init(_ agent: WoolooAgent, space: String? = nil, tab: String? = nil) {
        let kind = agent.kind.map(AgentProvider.canonicalKind)
        let isNamed = kind != AgentProvider.canonicalKind(agent.name)
        let task = agent.task.flatMap { $0.isEmpty || $0 == agent.name ? nil : $0 }
        if isNamed {
            title = agent.name
            self.task = task
        } else {
            title = task ?? kind ?? agent.name
            self.task = nil
        }
        state = Self.word(agent.state, label: agent.statusLabel)
        // The program is the title of an agent with neither a name nor a task. A tab named for its agent says nothing more.
        let program = isNamed || task != nil ? kind : nil
        let place = tab.flatMap { $0 == agent.name || $0 == task || $0 == kind ? nil : $0 }
        facts = [program, space, place].compactMap { $0 }
        says = agent.says.flatMap { $0.isEmpty || $0 == task ? nil : $0 }
    }

    /// A state in the words the whole app uses. `label` is the backend's: it wins when it is not the plain state.
    static func word(_ state: AgentState, label: String? = nil) -> String {
        let (raw, word) = switch state {
        case .working: ("working", "Working")
        case .blocked: ("blocked", "Needs you")
        case .error: ("error", "Error")
        case .done: ("done", "Done")
        case .idle: ("idle", "Idle")
        case .unknown: ("unknown", "Unknown")
        case .other(let value): (value, value.prefix(1).uppercased() + value.dropFirst())
        }
        guard let label, !label.isEmpty, label != raw else { return word }
        return label
    }

    /// How long a state has lasted: "4m", "2h". Nil in its first minute, and when it isn't known.
    static func time(since: Date?, now: Date) -> String? {
        guard let since, now.timeIntervalSince(since) >= 60 else { return nil }
        return HistoryText.age(of: since, at: now)
    }
}

/// Since when each agent is in its state, as this window saw it: no backend says it. An agent that was already so when the
/// connection opened, or that changed while it was lost, has no time.
struct AgentTimes: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        var state: AgentState
        var progress: UInt64
        var since: Date?
    }

    private var entries: [String: Entry] = [:]
    /// What changed since the last snapshot was not seen as it happened.
    private var isInterrupted = true

    /// The connection was lost: the next snapshot's changes have no known time.
    mutating func interrupt() { isInterrupted = true }

    mutating func observe(_ agents: [(paneID: String, state: AgentState, progress: UInt64)], at now: Date) {
        let changed = isInterrupted ? nil : now
        isInterrupted = false
        var next: [String: Entry] = [:]
        for agent in agents {
            let old = entries[agent.paneID]
            let goesOn = old.map { Self.goesOn(from: $0, to: agent.state, progress: agent.progress) } ?? false
            next[agent.paneID] = Entry(state: agent.state, progress: agent.progress, since: goesOn ? old?.since : changed)
        }
        entries = next
    }

    /// Nil also when `state` is not the one that was seen here.
    func since(_ paneID: String, in state: AgentState) -> Date? {
        guard let entry = entries[paneID], Self.rests(entry.state) && Self.rests(state) || entry.state == state else { return nil }
        return entry.since
    }

    /// A finished agent rests since it finished, also after someone looks at it. A new `progress` is a new turn.
    private static func goesOn(from old: Entry, to state: AgentState, progress: UInt64) -> Bool {
        if old.state == .done, state == .idle { return true }
        return old.progress == progress && (old.state == state || rests(old.state) && rests(state))
    }

    private static func rests(_ state: AgentState) -> Bool { state == .done || state == .idle }
}

/// The agent list in groups: the pinned agents, then a group per Space. The order is the one the list came in, so a group
/// never moves a row.
struct AgentListSection: Equatable, Identifiable, Sendable {
    let id: String
    /// Nil when the list needs no groups.
    let title: String?
    /// Whether the rows name their Space, because no title above does.
    let namesSpace: Bool
    let agents: [WoolooAgent]

    /// - Parameters:
    ///   - isReordered: a Herdr view or the person's `agent_panel_sort` sorts the list, so Spaces are not together.
    ///   - isOneSpace: only the agents of one Space are listed, and a line above says which.
    ///   - space: an agent's Space and its name.
    static func sections(_ agents: [WoolooAgent], isReordered: Bool, isOneSpace: Bool,
                         space: (WoolooAgent) -> (id: String, name: String)) -> [AgentListSection] {
        guard !agents.isEmpty else { return [] }
        if isReordered || isOneSpace {
            return [AgentListSection(id: "all", title: nil, namesSpace: !isOneSpace, agents: agents)]
        }
        let pinned = Array(agents.prefix { $0.pinned })
        var sections = pinned.isEmpty ? [] : [AgentListSection(id: "pinned", title: "Pinned", namesSpace: true, agents: pinned)]
        var rest = agents.dropFirst(pinned.count)
        while let first = rest.first {
            let group = space(first)
            let run = Array(rest.prefix { space($0).id == group.id })
            sections.append(AgentListSection(id: "\(sections.count) \(group.id)", title: group.name, namesSpace: false, agents: run))
            rest = rest.dropFirst(run.count)
        }
        return sections
    }
}
