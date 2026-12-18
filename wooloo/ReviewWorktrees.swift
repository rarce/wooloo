import Foundation

/// A worktree the review picker offers (epic #385, D5).
struct ReviewWorktreeEntry: Equatable, Identifiable, Sendable {
    /// The worktree root, without a trailing slash.
    let path: String
    /// The crew role, else the agent of a pane in it, else its branch, else its folder name.
    let label: String
    /// The branch when the label is not already it.
    let branch: String?
    /// A pane's agent status, when a pane of the Space sits in this worktree.
    let agentStatus: String?
    let isCheckout: Bool

    var id: String { path }
}

/// Which worktrees belong to a Space: its own checkout, the listed worktrees that are a crew role's, and
/// the listed worktrees a pane of the Space is in. No other worktree of the repository is offered.
enum ReviewWorktrees {
    struct Listed: Equatable, Sendable {
        let path: String
        let branch: String?
        var isBare = false
        var isPrunable = false
    }

    struct Pane: Equatable, Sendable {
        let cwd: String?
        let agent: String?
        let agentStatus: String?
    }

    struct Inputs: Sendable {
        /// The Space's own checkout.
        var checkout: String
        /// `git worktree list`.
        var listed: [Listed] = []
        /// The crew's roles that have a worktree, with its path.
        var roles: [(name: String, path: String)] = []
        var panes: [Pane] = []
    }

    static func normalized(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    /// Whether `path` is `root` or inside it.
    static func contains(_ root: String, _ path: String) -> Bool {
        root == "/" || path == root || path.hasPrefix(root + "/")
    }

    static func entries(_ inputs: Inputs) -> [ReviewWorktreeEntry] {
        let checkout = normalized(inputs.checkout)
        let usable = inputs.listed.filter { !$0.isBare && !$0.isPrunable }
        let listed = Dictionary(usable.map { (normalized($0.path), $0) }, uniquingKeysWith: { first, _ in first })
        let roles = Dictionary(inputs.roles.map { (normalized($0.path), $0.name) }, uniquingKeysWith: { first, _ in first })
        // Each pane belongs to the innermost listed worktree that holds its cwd.
        var panesByRoot: [String: [Pane]] = [:]
        for pane in inputs.panes {
            guard let cwd = pane.cwd.map(normalized),
                  let root = listed.keys.filter({ contains($0, cwd) }).max(by: { $0.count < $1.count }) else { continue }
            panesByRoot[root, default: []].append(pane)
        }
        func entry(_ path: String, isCheckout: Bool) -> ReviewWorktreeEntry {
            let branch = listed[path]?.branch
            let pane = panesByRoot[path]?.first { $0.agent != nil } ?? panesByRoot[path]?.first
            let label = roles[path] ?? pane?.agent ?? branch ?? (path as NSString).lastPathComponent
            return ReviewWorktreeEntry(path: path, label: label, branch: label == branch ? nil : branch,
                                       agentStatus: pane?.agentStatus, isCheckout: isCheckout)
        }
        var result = [entry(checkout, isCheckout: true)]
        let others = listed.keys.filter { $0 != checkout && (roles[$0] != nil || panesByRoot[$0] != nil) }
        // Roles in the crew's order, then the rest by path, so the picker does not reshuffle.
        let roleOrder = inputs.roles.map { normalized($0.path) }
        let ordered = others.sorted {
            let (left, right) = (roleOrder.firstIndex(of: $0), roleOrder.firstIndex(of: $1))
            switch (left, right) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0 < $1
            }
        }
        result += ordered.map { entry($0, isCheckout: false) }
        return result
    }
}
