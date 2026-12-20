import Foundation

/// The rules of the editor's ways into Review (#452): where Review opens for a file or for a change, whether each entry
/// applies and why not, and the hint of a Markdown file shown as its preview. Foundation only.
enum EditorReviewEntry {
    /// Where Review opens: a 1-based line of the file and the scope that lists it.
    struct Target: Equatable, Sendable {
        let line: Int
        let scope: ReviewScope
    }

    /// Review File: at the file's first change, else its first line. The scope is Staged only when every change is
    /// staged, since Review's default scope, Unstaged, would not list the file then.
    static func file(hunks: [EditorHunk]) -> Target {
        guard let first = hunks.first else { return Target(line: 1, scope: .unstaged) }
        return Target(line: first.newLine + 1, scope: hunks.allSatisfy(\.isStaged) ? .staged : .unstaged)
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
    static let saveFirst = "Save first: Review reads the file on disk"

    /// The state of the two entries. `inWorktree` is nil while the file's worktree is being looked up (the entries wait,
    /// with no reason); `isFile` is false for anything but a saved file of a Space.
    static func availability(isFile: Bool, inWorktree: Bool?, changes: Int, isDirty: Bool, showsSource: Bool)
        -> (file: State, change: State) {
        guard isFile else { return (.unavailable(reason: nil), .unavailable(reason: nil)) }
        guard let inWorktree else { return (.unavailable(reason: nil), .unavailable(reason: nil)) }
        guard inWorktree else { return (.unavailable(reason: notInGit), .unavailable(reason: notInGit)) }
        let change: State
        if !showsSource { change = .unavailable(reason: nil) }
        else if changes == 0 { change = .unavailable(reason: noChanges) }
        else if isDirty { change = .unavailable(reason: saveFirst) }
        else { change = .available }
        return (.available, change)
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
