import CodeEditSourceEditor
import SwiftUI

// What the editor shows of its notes (#448): the count of the notes waiting in the file's worktree, in the
// status bar's leading items.

extension EditorStatusBar {
    /// "3 notes", which opens Review on the file's worktree with its tray. Nothing without notes.
    @ViewBuilder
    var notesItem: some View {
        if let inbox = context.notes, let open = context.openNotes {
            EditorNotesItem(inbox: inbox, open: open)
        }
    }
}

/// Observes the inbox itself, since the status bar's items are methods of a struct that owns no state.
struct EditorNotesItem: View {
    @ObservedObject var inbox: ReviewNoteInbox
    let open: () -> Void

    static func title(count: Int) -> String { "\(count) note\(count == 1 ? "" : "s")" }

    var body: some View {
        let count = inbox.notes.count
        if count > 0 {
            Button(action: open) {
                Label(Self.title(count: count), systemImage: "note.text").lineLimit(1)
            }
            .help("Open the notes waiting for the agent in Review")
            .accessibilityLabel("\(Self.title(count: count)) waiting for the agent")
            .accessibilityIdentifier("editor-notes-count")
        }
    }
}
