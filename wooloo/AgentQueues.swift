import Foundation

/// What the sidebar offers of the agents that wait for the person and of those that finished, now that the list has no
/// sections (#500, `agent-list-order`). Pure: the view tells which rows are not fully in view, this says what to show and
/// where each button goes.
///
/// - A counter ("Needs you · N", "Ready · N") shows when the list is hidden (Crew or Board) or when any of its rows is not
///   fully in view; it goes to the first of those rows, or to the first one when the list is hidden. N is the number of
///   rows in the list, after the filters.
/// - A line says how many waiting and finished agents the Space filter or the Herdr view hides (the keys reach them).
struct AgentQueues: Equatable, Sendable {
    struct Counter: Equatable, Sendable {
        let count: Int
        /// The pane the button goes to.
        let target: String
    }

    let needsYou: Counter?
    let ready: Counter?
    /// "2 waiting hidden", "1 ready hidden", or both; nil when nothing is hidden.
    let hiddenLine: String?

    /// - Parameters:
    ///   - listed: the agents of the list, in list order.
    ///   - listShown: false while Crew or Board takes the place of the list.
    ///   - notFullyInView: the panes of the rows the view reports as not fully in view (others are ignored).
    ///   - hiddenWaiting: waiting agents of the connection that the filters leave out of `listed`.
    ///   - hiddenFinished: the same for finished agents.
    init(listed: [WoolooAgent], listShown: Bool, notFullyInView: Set<String>, hiddenWaiting: Int, hiddenFinished: Int) {
        func counter(_ rows: [WoolooAgent]) -> Counter? {
            guard let first = rows.first else { return nil }
            guard listShown else { return Counter(count: rows.count, target: first.paneID) }
            guard let outOfView = rows.first(where: { notFullyInView.contains($0.paneID) }) else { return nil }
            return Counter(count: rows.count, target: outOfView.paneID)
        }
        // One source for who waits and who finished: the list's own groups (`AgentListGroups`).
        let groups = AgentListGroups(listed)
        needsYou = counter(groups.needsYou)
        ready = counter(groups.readyToReview)
        let parts = [hiddenWaiting > 0 ? "\(hiddenWaiting) waiting hidden" : nil,
                     hiddenFinished > 0 ? "\(hiddenFinished) ready hidden" : nil].compactMap { $0 }
        hiddenLine = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
