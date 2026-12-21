import Foundation

/// The order of the agent list (#500, `agent-list-order`): the order of the tabs, never the order of the states.
///
/// An agent's place is its Space, its tab within the Space and its pane within the tab. A change of state does not
/// change a place, so it never moves a row. The sort is stable: equal places keep the order they came in, and an agent
/// whose Space or tab is not known goes after those that are. The pane's position is the session's pane order, which
/// does not change with the state, the focus or a zoom; it is not the layout's reading order.
enum AgentOrder {
    /// Where an agent runs, as positions: `nil` when its Space, tab or pane is not in the session.
    struct Place: Equatable, Sendable {
        var space: Int?
        var tab: Int?
        var pane: Int?
    }

    /// The indices of `places` in list order.
    static func order(_ places: [Place]) -> [Int] {
        places.indices.sorted { lhs, rhs in
            let (left, right) = (places[lhs], places[rhs])
            for (a, b) in [(left.space, right.space), (left.tab, right.tab), (left.pane, right.pane)] where a != b {
                switch (a, b) {
                case (nil, _): return false
                case (_, nil): return true
                case (let a?, let b?): return a < b
                }
            }
            // `sorted` is not guaranteed to be stable: the input position decides.
            return lhs < rhs
        }
    }

    /// `items` in list order, by the place `place` gives each.
    static func sorted<Element>(_ items: [Element], place: (Element) -> Place) -> [Element] {
        order(items.map(place)).map { items[$0] }
    }

    /// The agents of a session as the list shows them: pinned agents first, then the order of the tabs, each group in it.
    /// An agent that does not say its Space or tab takes them from its pane, when the session lists the pane.
    static func listed(_ agents: [WoolooAgent], in session: WoolooSession) -> [WoolooAgent] {
        let spaces = index(session.spaces.map(\.id))
        let tabs = index(session.tabs.map(\.id))
        let panes = index(session.panes.map(\.id))
        let placed = Dictionary(session.panes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = sorted(agents) { agent in
            let pane = placed[agent.paneID]
            let space = agent.spaceID ?? pane?.spaceID
            let tab = agent.tabID ?? pane?.tabID
            return Place(space: space.flatMap { spaces[$0] }, tab: tab.flatMap { tabs[$0] }, pane: panes[agent.paneID])
        }
        return ordered.filter(\.pinned) + ordered.filter { !$0.pinned }
    }

    private static func index(_ ids: [String]) -> [String: Int] {
        Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    }
}
