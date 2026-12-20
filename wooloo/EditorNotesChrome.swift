import CodeEditSourceEditor
import SwiftUI

// What the editor shows of its notes (#448): the count of the notes waiting in the file's worktree, in the
// status bar's leading items.

extension EditorStatusBar {
    /// "3 notes", which opens Review on the file's worktree with its tray. Nothing without notes.
    @ViewBuilder
    var notesItem: some View {
        if let inbox = context.notes, let open = context.openNotes {
            EditorNotesItem(inbox: inbox, hint: context.notesHint, open: open)
        }
    }
}

/// Observes the inbox itself, since the status bar's items are methods of a struct that owns no state.
struct EditorNotesItem: View {
    @ObservedObject var inbox: ReviewNoteInbox
    /// "Save to see the notes on their lines" while unsaved edits hide notes in the margin: the item's short form
    /// is an icon, so it does not grow and push the trailing items out.
    var hint: String?
    let open: () -> Void

    static let unsavedHint = "Save to see the notes on their lines"

    static func title(count: Int) -> String { "\(count) note\(count == 1 ? "" : "s")" }

    var body: some View {
        let count = inbox.notes.count
        if count > 0 {
            Button(action: open) {
                HStack(spacing: 4) {
                    Label(Self.title(count: count), systemImage: "note.text").lineLimit(1)
                    if let hint {
                        Image(systemName: "exclamationmark.circle").help(hint).accessibilityLabel(hint)
                    }
                }
            }
            .help(hint.map { "\($0). Open the notes waiting for the agent in Review" } ?? "Open the notes waiting for the agent in Review")
            .accessibilityLabel("\(Self.title(count: count)) waiting for the agent\(hint.map { ". \($0)" } ?? "")")
            .accessibilityIdentifier("editor-notes-count")
        }
    }
}
