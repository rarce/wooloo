import Foundation

/// The rules of the editor's ways into Review (#452): where Review opens for a file or for a change, whether each entry
/// applies and why not, and the hint of a Markdown file shown as its preview. Foundation only.
enum EditorReviewEntry {
    /// Where Review opens: a 1-based line of the file and the scope that lists it.
    struct Target: Equatable, Sendable {
        let line: Int
        let scope: ReviewScope
    }

    /// Review File: at the file's first unstaged change in Unstaged, else, when every change is staged, at its first one in
    /// Staged (Review's default scope would not list the file then), and at the first line when there is no change to name.
    static func file(hunks: [EditorHunk]) -> Target {
        if let unstaged = hunks.first(where: { !$0.isStaged }) { return Target(line: unstaged.newLine + 1, scope: .unstaged) }
        if let first = hunks.first { return Target(line: first.newLine + 1, scope: .staged) }
        return Target(line: 1, scope: .unstaged)
    }

    /// Review Change at Cursor: the change the 0-based cursor line is in, else the next, else the first (wrapping); nil
    /// when there are no changes. The scope is that change's.
    static func change(atCursor line: Int, hunks: [EditorHunk]) -> Target? {
        guard let hunk = EditorHunkPeek.hunk(atCursor: line, in: hunks) else { return nil }
        return Target(line: hunk.newLine + 1, scope: hunk.isStaged ? .staged : .unstaged)
    }

    /// Whether an entry applies, and the reason when it does not.
    enum State: Equatable {
        case available
        case unavailable(reason: String?)

        var isAvailable: Bool { self == .available }
        var reason: String? {
            if case .unavailable(let reason) = self { return reason }
            return nil
        }
    }

    static let notInGit = "Not in a Git repository"
    static let noChanges = "No changes"
    static let notTracked = "Not tracked"
    static let saveFirst = "Save first: Review reads the file on disk"

    /// Whether the file's worktree has been looked up, and what was found.
    enum Resolution: Equatable, Sendable {
        case pending, resolved, none
    }

    /// The state of the two entries (`changes` counts the file's changes, however the caller counts them).
    /// - Nothing applies, with no reason, while the lookup of the worktree or of the Git state is pending, or for what is
    ///   not a saved file of a Space; outside Git both say so.
    /// - Review File needs the file to be in some scope: an untracked file, which Review lists as added, is, and a tracked
    ///   file without changes is in none ("No changes").
    /// - Review Change at Cursor needs a source with its cursor, a tracked file with changes, and no unsaved edits (a line of
    ///   the buffer is not one of the file on disk).
    static func availability(isFile: Bool, resolution: Resolution, tracking: EditorGitTracking, changes: Int,
                             isDirty: Bool, showsSource: Bool) -> (file: State, change: State) {
        let waiting = (State.unavailable(reason: nil), State.unavailable(reason: nil))
        guard isFile else { return waiting }
        switch resolution {
        case .pending: return waiting
        case .none: return (.unavailable(reason: notInGit), .unavailable(reason: notInGit))
        case .resolved: break
        }
        guard tracking != .unknown else { return waiting }
        let file: State = tracking == .untracked || changes > 0 ? .available : .unavailable(reason: noChanges)
        let change: State
        if !showsSource { change = .unavailable(reason: nil) }
        else if tracking == .untracked { change = .unavailable(reason: notTracked) }
        else if changes == 0 { change = .unavailable(reason: noChanges) }
        else if isDirty { change = .unavailable(reason: saveFirst) }
        else { change = .available }
        return (file, change)
    }

    /// The status bar's hint for a Markdown file shown as its preview: "4 changes · not visible in the preview"; nil when
    /// there is nothing to say.
    static func previewHint(isMarkdown: Bool, isPreview: Bool, changes: Int) -> String? {
        guard isMarkdown, isPreview, changes > 0 else { return nil }
        return "\(changes) \(changes == 1 ? "change" : "changes") · not visible in the preview"
    }

    /// The hint at a narrow width: "4 ± hidden". The item is one button that switches to Split, so it stays reachable.
    static func previewHintShort(isMarkdown: Bool, isPreview: Bool, changes: Int) -> String? {
        guard previewHint(isMarkdown: isMarkdown, isPreview: isPreview, changes: changes) != nil else { return nil }
        return "\(changes) ± hidden"
    }
}
