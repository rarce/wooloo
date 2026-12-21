import Foundation

/// The in-app help for the editor's rules of "changed on disk", Keep Mine and viewed marks, and the keys that go with
/// them (#482). Pure: the text is data, and a key is never typed in it. A paragraph names a command in braces
/// (`{review_mark_viewed_next}`, the id of a `WoolooCommandItem`) and the sheet fills in the key that command has now,
/// so changing a shortcut changes the help, and a test fails on a key written by hand or a token that names nothing.
enum EditorHelp {
    /// The names the banner, the status items and this text share, so a rename is one change and the test guards both sides.
    enum Names {
        static let changedOnDisk = "Changed on disk"
        static let viewChanges = "View Changes"
        static let keepMine = "Keep Mine"
        static let discardAndReload = "Discard Mine and Reload"
        static let compare = "Compare"
        static let markViewed = "Mark Viewed"
        static let viewed = "Viewed"
        static let reload = "Reload…"
    }

    /// The topic the banner of a file that changed under unsaved edits opens the help at.
    static let bannerTopic = Topic.keepMine

    /// The Help menu's item, the palette's, and the tooltips that point to it.
    static let title = "Editor and Review Help"
    /// The last line of the viewed item's tooltip (the strips above the text have a Help button).
    static let pointer = "Help › \(title) explains this."

    enum Topic: String, CaseIterable, Identifiable, Sendable {
        case changedOnDisk, keepMine, viewedMarks, keys
        var id: String { rawValue }
    }

    struct Section: Identifiable, Equatable, Sendable {
        let topic: Topic
        let title: String
        /// Plain text with `{action}` tokens.
        let paragraphs: [String]
        var id: String { topic.id }
    }

    /// What the rules are, as `docs/editor-disk-changes.md` and `docs/editor-viewed-marks.md` say them.
    static let sections: [Section] = [
        Section(topic: .changedOnDisk, title: Names.changedOnDisk, paragraphs: [
            "An agent, or anything else, rewrote a file you have open and have not edited. The tab reloads it and remembers the text you last saw. The notice says when wooloo noticed, by this Mac's clock; it cannot tell who wrote the file.",
            "\"\(Names.viewChanges)\" shows what moved. Until you put the caret in a change you have not seen, a small ring marks its first line in the gutter; scrolling past it does not count.",
            "The notice goes away when you close it, close \(Names.viewChanges) (unless a newer reload came in meanwhile), mark the file viewed, save, or when the file goes back to the text you saw, or the tab closes."
        ]),
        Section(topic: .keepMine, title: Names.keepMine, paragraphs: [
            "You have unsaved edits and the file changed on disk, so the tab does not reload. \"\(Names.compare)\" shows your text next to the disk's. \"\(Names.discardAndReload)\" takes the disk's and drops your edits. \"\(Names.keepMine)\" keeps your text.",
            "After \(Names.keepMine) the tab says it will overwrite the disk version from that time, and saving asks before it does. The message's \(Names.reload) discards your edits, after asking. If the file changes again, the banner comes back."
        ]),
        Section(topic: .viewedMarks, title: "Viewed marks", paragraphs: [
            "A viewed mark says you have looked at a file as it is now. Review shows the same marks as the editor.",
            "The status item (\"\(Names.markViewed)\", then \"\(Names.viewed)\") toggles: it marks the file viewed, or takes the mark back, and goes nowhere. {review_mark_viewed_next} only marks (it never unmarks) and goes to the next file that is not viewed.",
            "The mark belongs to what the file holds, so any later change clears it, yours once saved as well. Only a saved file can be marked."
        ]),
        Section(topic: .keys, title: "Keys", paragraphs: [
            "While the editor's text has the keyboard: {review_next_change} and {review_previous_change} walk the file's changes. {editor_show_change} shows what the change said before. {editor_revert_change} puts the old lines back; Edit › Undo takes them away again, and nothing is saved.",
            "{review_add_note} writes a note for the agent on the selected lines. With unsaved edits it is \"\(EditorNoteAvailability.saveAndAdd.commandTitle)\", and outside a Git repository it copies the note (\"\(EditorNoteAvailability.copy.commandTitle)\", or \"\(EditorNoteAvailability.saveAndCopy.commandTitle)\" with unsaved edits). {review_mark_viewed_next} marks the file viewed and goes on.",
            "In Review, {review_next_change}, {review_previous_change}, {review_add_note} and {review_mark_viewed_next} work the same while its list of changes has the keyboard."
        ])
    ]

    static func section(_ topic: Topic) -> Section {
        sections.first { $0.topic == topic } ?? sections[0]
    }

    /// The command ids a text names, in order.
    static func tokens(in text: String) -> [String] {
        var found: [String] = []
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            found.append(String(rest[rest.index(after: open)..<close]))
            rest = rest[rest.index(after: close)...]
        }
        return found
    }

    /// `text` with each token replaced by `label(action)`, the key of that command; a command with no key reads as its
    /// own id's words, so a text never shows a brace.
    static func rendered(_ text: String, label: (String) -> String?) -> String {
        var result = text
        for token in Set(tokens(in: text)) {
            result = result.replacingOccurrences(of: "{\(token)}", with: label(token) ?? token.replacingOccurrences(of: "_", with: " "))
        }
        return result
    }
}
