import Foundation

/// How long the notice that Find works in Review stays (#454). Foundation only.
enum EditorFindNotice {
    static let duration: TimeInterval = 5

    static func isVisible(shownAt: Date?, now: Date) -> Bool {
        guard let shownAt else { return false }
        return now.timeIntervalSince(shownAt) < duration
    }

    /// Whether the end of a notice (its time ran out, or Esc) is the end of the one the tab shows now: a newer notice, from
    /// another Find, is not cleared by an older one's end.
    static func ends(_ ended: Date?, current: Date?) -> Bool {
        guard let ended else { return false }
        return ended == current
    }

    static let reviewText = "Find works in Review"
    static let commitText = "A commit’s diff cannot be searched here"
}

/// The notebook edit alert in plain words, never the raw error (#454).
enum EditorNotebookMessage {
    static func text(for error: Error) -> String {
        let reason = (error as? NotebookEditing.Failure)?.errorDescription ?? "It could not be edited."
        return "The notebook was not changed. \(reason)"
    }
}

/// What VoiceOver hears when the number of Find matches changes (#454), from the find bar's own status text.
enum EditorFindAnnouncement {
    static func text(forStatus status: String) -> String? {
        switch status {
        case "", "Invalid": return nil
        case "No results": return "No matches"
        default: return "\(status) matches"
        }
    }
}
