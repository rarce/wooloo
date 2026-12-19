import Foundation

/// The ways into Review Changes from where changes are listed (epic #385, issue #415). Foundation-only: whether the
/// buttons apply and why not, which scope holds a file, how a reveal ends and which gesture opens the review are
/// decided here and tested without a Mac.
enum ReviewEntry {
    // MARK: Availability

    enum Availability: Equatable, Sendable {
        case available
        case unavailable(String)

        var isAvailable: Bool { self == .available }
        /// Why the button is off, which is also its help and its accessibility hint; nil when it applies.
        var reason: String? {
            if case .unavailable(let reason) = self { return reason }
            return nil
        }
    }

    static let windowReason = "Review is not available in this window right now"
    static let noRepositoryReason = "Not a Git repository"
    static let noChangesReason = "No changes to review"

    /// What the Review button of the Changes header and of the Git bar do: the first reason that applies wins. "No
    /// changes" is the Changes list being empty; the menu command, which has no such condition, stays for the rest.
    static func availability(hasGit: Bool, changeCount: Int, canOpen: Bool) -> Availability {
        if !canOpen { return .unavailable(windowReason) }
        if !hasGit { return .unavailable(noRepositoryReason) }
        if changeCount <= 0 { return .unavailable(noChangesReason) }
        return .available
    }

    // MARK: A file of the Changes list

    /// The file a person opened from the Changes list, and whether all of its changes are staged (so the review's
    /// default scope, Unstaged, does not list it).
    struct Target: Equatable, Sendable {
        let path: String
        let stagedOnly: Bool
    }

    /// The scope to switch to so the review lists `target`, or nil to keep `current`: a file with only staged changes
    /// is not in Unstaged, and one with unstaged changes (an untracked one too) is not in Staged. All and Branch hold
    /// both and stay as they are.
    static func scope(for target: Target, current: ReviewScope) -> ReviewScope? {
        switch current {
        case .unstaged: target.stagedOnly ? .staged : nil
        case .staged: target.stagedOnly ? nil : .unstaged
        case .all, .branch: nil
        }
    }

    // MARK: Gestures

    /// What opening a file of the Changes list does. A single click and Space ask for a preview and keep the preview
    /// diff tab; a double click and Open (⏎) do not, and open the review at the file.
    enum Opening: Equatable, Sendable { case previewDiff, review }

    static func opening(preview: Bool) -> Opening { preview ? .previewDiff : .review }

    // MARK: A reveal's lifetime

    enum Settlement: Equatable, Sendable { case keep, drop }

    /// A reveal waits for its file only while no complete listing of the scope has been read without it. `listed` is
    /// the paths of the first complete listing of the generation, or nil when none has been read (a path-limited
    /// refresh is not one).
    static func settleReveal(path: String, listed: Set<String>?) -> Settlement {
        guard let listed else { return .keep }
        return listed.contains(path) ? .keep : .drop
    }

    /// What the status line says when a reveal is dropped.
    static func missingMessage(path: String, scope: ReviewScope) -> String {
        "\(path) has no changes in \(scope.title)"
    }
}
