import Foundation

// The backend-neutral session model: what the UI shows of one connected session, whichever
// server it comes from (docs/proposals/herdr-core-backend.md, "Backend-neutral session model").
// The Herdr TUI fills it from its snapshot (`HerdrSnapshot.session(backend:)`); herdr-core will
// fill it from its terminals and wooloo's structure document. Ids inside one session are the
// backend's raw ids; `BackendID` scopes them, since a Core terminal id is unique only per core.

enum BackendKind: String, Codable, Hashable, Sendable {
    case tui
    case core
}

/// Which backend connection a session belongs to.
struct BackendID: Codable, Hashable, Sendable {
    let kind: BackendKind
    /// For the TUI, today's context ID (the session name, or the SSH context with its target
    /// hash). For Core, the core's identity and session.
    let context: String

    static func tui(contextID: String) -> BackendID { BackendID(kind: .tui, context: contextID) }
    static func core(coreID: String, session: String) -> BackendID {
        BackendID(kind: .core, context: "\(coreID)|\(session)")
    }

    /// The prefix of every persisted key that belongs to this backend. TUI keys keep exactly
    /// the format they had before the backend split (pinned by PersistedKeyGoldenTests).
    var persistentKey: String {
        switch kind {
        case .tui: return context
        case .core: return "core:\(context)"
        }
    }
}

/// An agent's or terminal's state, in the vocabulary both backends map to.
enum AgentState: Hashable, Sendable {
    case working
    case blocked
    case error
    case done
    case idle
    case unknown
    /// A state this build does not know, kept so it can still be shown.
    case other(String)

    init(_ raw: String?) {
        switch raw {
        case "working": self = .working
        case "blocked": self = .blocked
        case "error": self = .error
        case "done": self = .done
        case "idle": self = .idle
        case nil, "unknown": self = .unknown
        case let value?: self = .other(value)
        }
    }

    /// Whether a person is needed: the states that raise an attention alert.
    var needsAttention: Bool { self == .blocked || self == .error }

    /// Whether the agent is asking the person something: the one rule behind the Space's bell, the sidebar's "Needs you" group
    /// and the next-waiting key (#497). An error is urgent (it has its own dot) but is not a question, so it is not counted.
    var needsYou: Bool { self == .blocked }

    /// The state in words, for VoiceOver where only its mark is drawn.
    var spokenName: String {
        switch self {
        case .working: return "working"
        case .blocked: return "needs you"
        case .error: return "error"
        case .done: return "done"
        case .idle: return "idle"
        case .unknown: return "unknown"
        case .other(let value): return value
        }
    }

    /// The state a group of agents shows, such as a Space: one that needs a person, then one
    /// at work, then one finished and unseen, then one idle. Nil for no known state.
    static func mostUrgent<States: Sequence>(_ states: States) -> AgentState? where States.Element == AgentState {
        func rank(_ state: AgentState) -> Int {
            switch state {
            case .blocked, .error: return 4
            case .working: return 3
            case .done: return 2
            case .idle: return 1
            case .unknown, .other: return 0
            }
        }
        return states.filter { rank($0) > 0 }.max { rank($0) < rank($1) }
    }
}

/// What a backend supports, read by command availability instead of hard-coded TUI rules.
struct BackendCapabilities: Hashable, Sendable {
    /// A zoomed tab refuses panes moved into it.
    var zoomedTabsRefuseMoves: Bool
    /// Only a tab with a single pane can move to another tab or Space.
    var onlySinglePaneTabsMove: Bool
    /// Tabs can move between Spaces.
    var movesTabsBetweenSpaces: Bool
    /// The backend opens Git worktrees as Spaces itself.
    var opensWorktrees: Bool
    /// The backend shows agent views and popups drawn by the server.
    var serverAgentViews: Bool
    /// The backend reloads its configuration on request.
    var reloadsConfig: Bool
    /// Terminal history lives in the server, which scrolls it on wheel events.
    var serverScrollback: Bool

    static let herdrTUI = BackendCapabilities(
        zoomedTabsRefuseMoves: true, onlySinglePaneTabsMove: true, movesTabsBetweenSpaces: true,
        opensWorktrees: true, serverAgentViews: true, reloadsConfig: true, serverScrollback: true)
}

struct WoolooRect: Hashable, Sendable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

struct WoolooSpace: Hashable, Identifiable, Sendable {
    let id: String
    let label: String
    let state: AgentState?
    let activeTabID: String?
    /// The Git checkout the Space was opened on, when it is a worktree Space.
    let worktreePath: String?
    /// The label is not a stored name (herdr-core).
    var automaticName = false
}

struct WoolooTab: Hashable, Identifiable, Sendable {
    let id: String
    let spaceID: String
    let label: String
    let state: AgentState?
    var automaticName = false
    /// Why the tab cannot go to Unfiled, when the backend knows: a role in it keeps its Space.
    var unfileRefusal: String?
}

struct WoolooPane: Hashable, Identifiable, Sendable {
    let id: String
    let spaceID: String
    let tabID: String
    let cwd: String?
    let state: AgentState?
}

struct WoolooAgent: Hashable, Identifiable, Sendable {
    let paneID: String
    let spaceID: String?
    let tabID: String?
    /// The agent program, such as `claude` or `codex`, when the backend knows it.
    let kind: String?
    let name: String
    let detail: String?
    /// What it works on, when that is known apart from what it asks.
    var task: String? = nil
    /// What it asks while it waits for the person, or why it failed.
    var says: String? = nil
    let state: AgentState
    /// The state as the backend labels it for display.
    let statusLabel: String
    /// Increases each time the agent's state changes (TUI `state_change_seq`, Core `turn`).
    let progress: UInt64
    /// Pinned by a person in any client (herdr-core's `herdr.pinned`); pinned agents list first.
    var pinned = false
    /// What a blocked agent asks, when it is known: tells its next question from this one.
    var question: AgentQuestion?

    var id: String { paneID }
}

/// The agents list as the sidebar shows it (#500): one list, in the order it was given (pins first, then the order of the
/// tabs, or the Herdr view's own sort); filters have already applied. An agent's state never moves its row, so there are
/// no sections: `needsYou` and `readyToReview` are the blocked and the finished agents of that one list, in its order,
/// for the counters and the keys.
struct AgentListGroups: Equatable {
    let all: [WoolooAgent]
    let needsYou: [WoolooAgent]
    let readyToReview: [WoolooAgent]

    init(_ agents: [WoolooAgent]) {
        all = agents
        needsYou = agents.filter { $0.state.needsYou }
        readyToReview = agents.filter { $0.state == .done }
    }

    var isEmpty: Bool { all.isEmpty }

    /// The waiting agent after the pane `current` in list order, wrapping around; the first one when `current` is not
    /// waiting. Nil when no agent waits.
    func nextWaiting(after current: String?) -> WoolooAgent? { Self.next(in: needsYou, after: current) }

    /// The same for finished agents.
    func nextFinished(after current: String?) -> WoolooAgent? { Self.next(in: readyToReview, after: current) }

    private static func next(in agents: [WoolooAgent], after current: String?) -> WoolooAgent? {
        guard !agents.isEmpty else { return nil }
        guard let index = agents.firstIndex(where: { $0.paneID == current }) else { return agents.first }
        return agents[(index + 1) % agents.count]
    }
}

/// Where an agent runs, as its sidebar row names it.
enum AgentLocation {
    /// The Space alone when it has one tab; otherwise the tab too, with Herdr's numbered tab
    /// names read as "tab 2" rather than a bare "2".
    static func text(space: String, tab: String?, tabsInSpace: Int) -> String {
        self.tab(tab, tabsInSpace: tabsInSpace).map { "\(space) · \($0)" } ?? space
    }

    /// The tab alone; nil when the Space has only that one.
    static func tab(_ tab: String?, tabsInSpace: Int) -> String? {
        guard let tab, !tab.isEmpty, tabsInSpace > 1 else { return nil }
        return tab.allSatisfy(\.isNumber) ? "tab \(tab)" : tab
    }
}

struct WoolooTabLayout: Hashable, Sendable {
    struct Pane: Hashable, Sendable {
        let paneID: String
        let rect: WoolooRect
    }

    let tabID: String
    let area: WoolooRect
    let panes: [Pane]
    let zoomed: Bool
}

struct WoolooSession: Hashable, Sendable {
    let backend: BackendID
    let capabilities: BackendCapabilities
    let spaces: [WoolooSpace]
    let tabs: [WoolooTab]
    let panes: [WoolooPane]
    let agents: [WoolooAgent]
    let layouts: [WoolooTabLayout]
    let focusedSpaceID: String?
    let focusedTabID: String?
    let focusedPaneID: String?

    func tabs(in spaceID: String) -> [WoolooTab] { tabs.filter { $0.spaceID == spaceID } }
    func panes(in tabID: String) -> [WoolooPane] { panes.filter { $0.tabID == tabID } }
    func layout(of tabID: String) -> WoolooTabLayout? { layouts.first { $0.tabID == tabID } }

    /// The key a Space's documents, panel layouts and window membership are saved under.
    func spaceKey(_ spaceID: String) -> String { "\(backend.persistentKey)|\(spaceID)" }
}

extension WoolooSession {
    private func refusesMovesInto(_ tabID: String) -> Bool {
        capabilities.zoomedTabsRefuseMoves && layout(of: tabID)?.zoomed == true
    }

    /// The pane a terminal tab dropped on `targetTabID`'s panes moves there; nil when the
    /// backend would refuse the move (see `HerdrSnapshot.paneToSplit`).
    func paneToSplit(fromTab tabID: String, into targetTabID: String?) -> String? {
        guard let targetTabID, tabID != targetTabID,
              tabs.contains(where: { $0.id == tabID }), tabs.contains(where: { $0.id == targetTabID }),
              !refusesMovesInto(targetTabID) else { return nil }
        let moving = panes(in: tabID)
        if capabilities.onlySinglePaneTabsMove { return moving.count == 1 ? moving[0].id : nil }
        return moving.first?.id
    }

    /// The gap to pass when moving a Space beside another; nil when it would stay in place.
    func spaceMoveIndex(_ spaceID: String, beside anchorID: String, after: Bool) -> Int? {
        guard let from = spaces.firstIndex(where: { $0.id == spaceID }),
              let anchor = spaces.firstIndex(where: { $0.id == anchorID }) else { return nil }
        let gap = anchor + (after ? 1 : 0)
        return gap == from || gap == from + 1 ? nil : gap
    }

    /// The Space to move `spaceID` beside to shift it one place: up goes before the previous Space,
    /// down after the next. Nil at either end, or for an unknown Space; `offset` only gives the sign.
    func spaceReorderAnchor(_ spaceID: String, offset: Int) -> (anchor: String, after: Bool)? {
        guard offset != 0, let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return nil }
        let neighbour = index + (offset < 0 ? -1 : 1)
        guard spaces.indices.contains(neighbour) else { return nil }
        return (spaces[neighbour].id, offset > 0)
    }

    /// Why a tab cannot move to `spaceID` (or to a new Space when nil); nil when it can.
    func tabSpaceMoveRefusal(_ tabID: String, to spaceID: String?) -> String? {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return "The source tab disappeared." }
        guard capabilities.movesTabsBetweenSpaces else { return "This server cannot move tabs between Spaces." }
        if capabilities.onlySinglePaneTabsMove, panes(in: tabID).count != 1 {
            return "Only terminal tabs with one pane can move between Spaces."
        }
        if refusesMovesInto(tabID) { return "Unzoom the terminal tab before moving it." }
        if let spaceID {
            guard spaceID != tab.spaceID else { return "Drop on a different Space." }
            guard spaces.contains(where: { $0.id == spaceID }) else { return "The destination Space disappeared." }
        }
        return nil
    }
}
