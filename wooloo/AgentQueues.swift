import Foundation

/// How many agents wait for the person and how many finished, for the counters of the AGENTS header (`agent-list-order`).
/// Pure. They count every agent of the connection, as the keys behind them reach (⌥⌘J and ⇧⌥⌘J), whatever the list shows.
struct AgentQueues: Equatable, Sendable {
    let needsYou: Int
    let ready: Int
    /// "2 waiting hidden", "1 done hidden", or both; nil when the list hides none of them.
    let hiddenLine: String?

    /// - Parameters:
    ///   - all: the agents of the connection.
    ///   - listed: those of the list, after the Space filter and the Herdr view.
    init(all: AgentListGroups, listed: [WoolooAgent]) {
        needsYou = all.needsYou.count
        ready = all.readyToReview.count
        let panes = Set(listed.map(\.paneID))
        func hidden(_ agents: [WoolooAgent]) -> Int { agents.filter { !panes.contains($0.paneID) }.count }
        let (waiting, finished) = (hidden(all.needsYou), hidden(all.readyToReview))
        let parts = [waiting > 0 ? "\(waiting) waiting hidden" : nil, finished > 0 ? "\(finished) done hidden" : nil].compactMap { $0 }
        hiddenLine = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
