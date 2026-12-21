import Foundation

/// ⌥⌘V in the editor goes on to the next file of the worktree's review (#481 N11): the file after the open one, in
/// the listing's order, that is not viewed and that the editor can open. Pure rules; the model of the walk is in
/// the editor's view, the list is the worktree's one `ReviewSession`.
enum EditorNextFile {
    static let noMoreFiles = "No more files to review"
    static let waiting = "Finding the next file…"
    static let couldNotRead = "Review could not read the changes, so the list may be out of date"

    /// The listing's path of the next file after `path`, chosen by the function Review's own command uses
    /// (`ReviewState.file(after:matching:)`), so the list and the order are Review's. A file the editor cannot open (a
    /// deleted one, a submodule) is skipped.
    static func next(after path: String, in state: ReviewState, isViewed: (String) -> Bool) -> String? {
        state.file(after: path, matching: { candidate in
            guard let entry = state.entry(candidate), canOpen(entry) else { return false }
            return !isViewed(candidate)
        })
    }

    static func canOpen(_ entry: ReviewFileEntry) -> Bool {
        entry.contentHash != ReviewViewedKey.deleted && entry.kind != .submodule
    }
}

/// What ⌥⌘V is waiting for, so a second press and a stale answer do nothing (#481 N11). One per editor view. The wait
/// is for a read of the list that may take a while (an SSH worktree, a large repository); meanwhile the person may
/// press again, move the caret, change tab or file. The epoch is bumped by every event that makes the answer out of
/// date; a walk that ends under another epoch opens nothing. Events, not clocks.
final class EditorNextFileWait {
    private(set) var epoch = 0
    private(set) var isWaiting = false

    /// Starts a wait; nil while one is under way, which is the second press being ignored.
    func begin() -> Int? {
        guard !isWaiting else { return nil }
        isWaiting = true
        return epoch
    }

    /// Something the answer depends on changed (the selection, the file, the tab, the text): the wait that is under way
    /// is dropped, and a new press starts a new one.
    func invalidate() {
        epoch += 1
        isWaiting = false
    }

    /// The walk that began at `epoch` ended: whether its answer still holds.
    func finish(_ epoch: Int) -> Bool {
        guard epoch == self.epoch else { return false }
        isWaiting = false
        return true
    }
}

/// A file opened by ⌥⌘V lands on its first change once the gutter has read the changes (#481 N11). The tab carries a
/// deadline; the editor checks it whenever the changes or the deadline change.
enum EditorFirstChange {
    /// How long a tab opened by the walk waits for its changes to be read before it stays where it is.
    static let window: TimeInterval = 10

    enum Decision: Equatable { case none, wait, go, drop }

    static func decide(until deadline: Date?, now: Date, hasChanges: Bool) -> Decision {
        guard let deadline else { return .none }
        if now > deadline { return .drop }
        return hasChanges ? .go : .wait
    }
}
