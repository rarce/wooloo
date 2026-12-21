import Foundation

// The pure rules of "Changed on disk" (#444): when a reload starts a baseline, what the notice says, how long
// "Changing…" lasts and how often VoiceOver is told. Foundation only, so they are tested without a Mac.

/// What a read of a file does to the tab's baseline: the text the person last saw.
enum EditorUnseenBaseline {
    /// What a load that replaced the buffer's text means for the baseline.
    enum Decision: Equatable {
        /// There is no baseline to start or keep.
        case none
        /// Start one from the text that was replaced.
        case start
        /// One is pending: keep it, and find the changes from it again.
        case keep
    }

    /// Where the baseline stops being kept, in bytes (`WorkspaceFiles.maximumFileBytes`).
    static let maximumBytes = 1_000_000

    /// The decision for a read that has just replaced the buffer's text.
    /// - Parameters:
    ///   - isFile: a file tab that is not untitled.
    ///   - isFirstRead: the tab had never read its file (no version).
    ///   - hasBaseline: one is pending.
    ///   - previous: the saved text the read replaced.
    ///   - next: the text read.
    static func decision(isFile: Bool, isFirstRead: Bool, hasBaseline: Bool, previous: String, next: String,
                         path: String, limit: Int = maximumBytes) -> Decision {
        guard isFile, !isFirstRead, previous != next, !isNotebook(path),
              previous.utf8.count <= limit, next.utf8.count <= limit else { return .none }
        return hasBaseline ? .keep : .start
    }

    static func isNotebook(_ path: String) -> Bool { (path as NSString).pathExtension.lowercased() == "ipynb" }
}

/// What the status bar and the tab's row say of a file that changed on disk.
enum EditorDiskChangeNotice {
    /// "Changing…" shows for this long after a reload, so an agent that is still writing reads as such.
    static let changingWindow: TimeInterval = 5

    /// Whether the last reload is recent enough for "Changing…".
    static func isChanging(changedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(changedAt)
        return age >= 0 && age < changingWindow
    }

    /// How long until "Changing…" ends, nil when it already has.
    static func changingRemaining(changedAt: Date, now: Date) -> TimeInterval? {
        isChanging(changedAt: changedAt, now: now) ? changingWindow - now.timeIntervalSince(changedAt) : nil
    }

    /// "Changed on disk · 12:03", or "Changing…" while the agent is still writing. `time` formats the clock time of
    /// this Mac when wooloo detected the change.
    static func text(changedAt: Date, now: Date, time: (Date) -> String) -> String {
        isChanging(changedAt: changedAt, now: now) ? "Changing…" : "\(EditorHelp.Names.changedOnDisk) · \(time(changedAt))"
    }

    /// The short form for a narrow bar: "Changed · 12:03", or "Changing…".
    static func shortText(changedAt: Date, now: Date, time: (Date) -> String) -> String {
        isChanging(changedAt: changedAt, now: now) ? "Changing…" : "Changed · \(time(changedAt))"
    }

    /// What VoiceOver reads for the item: the time and how many changes, not the 5 s state.
    static func accessibilityLabel(changedAt: Date, changes: Int, time: (Date) -> String) -> String {
        changes > 0 ? "\(EditorHelp.Names.changedOnDisk) at \(time(changedAt)), \(changes) \(changes == 1 ? "change" : "changes")"
            : "\(EditorHelp.Names.changedOnDisk) at \(time(changedAt))"
    }

    /// What VoiceOver is told when the focused tab's file changed.
    static func announcement(changes: Int) -> String {
        "\(EditorHelp.Names.changedOnDisk), \(changes) \(changes == 1 ? "change" : "changes")"
    }

    /// The suffix of a tab's accessibility label and menu title.
    static let tabLabel = EditorHelp.Names.changedOnDisk
}

/// At most one announcement in a window, and only for the focused tab.
struct EditorChangeAnnouncer {
    static let interval: TimeInterval = 10
    private var last: Date?

    /// Whether the tab is one the person is working in: the focused tab of the window that has the keyboard, in the
    /// active app. Another window of the app that is key does not make this editor's tab one.
    static func hears(tabIsFocused: Bool, appIsActive: Bool, windowIsKey: Bool) -> Bool {
        tabIsFocused && appIsActive && windowIsKey
    }

    /// Whether to announce now. A tab that is not focused announces nothing and does not use up the window.
    mutating func shouldAnnounce(at now: Date, isFocused: Bool) -> Bool {
        guard isFocused else { return false }
        if let last, now.timeIntervalSince(last) < Self.interval, now >= last { return false }
        last = now
        return true
    }
}
