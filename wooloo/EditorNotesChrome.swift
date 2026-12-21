import CodeEditSourceEditor
import SwiftUI

// What the editor shows of its notes (#448): the count of the notes waiting in the file's worktree, in the
// status bar's leading items.

extension EditorStatusBar {
    /// "3 notes", which opens Review on the file's worktree with its tray. Nothing without notes.
    @ViewBuilder
    var notesItem: some View {
        if let inbox = context.notes, let open = context.openNotes {
            EditorNotesItem(inbox: inbox, hint: context.notesHint, open: open, session: context.noteSession,
                            isPresented: context.showsNotesPopover,
                            hasUnsavedEdits: context.document.wrappedValue.isDirty)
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
    /// Review's session of the worktree; with it the item opens the popover that sends, without it (no review can open here
    /// to send through) it opens Review as it always did.
    var session: (() -> ReviewSession?)?
    @Binding var isPresented: Bool
    var hasUnsavedEdits = false

    static let unsavedHint = "Save to see the notes on their lines"

    static func title(count: Int) -> String { "\(count) note\(count == 1 ? "" : "s")" }

    var body: some View {
        let count = inbox.notes.count
        if count > 0 {
            Button(action: press) {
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
            .popover(isPresented: $isPresented, arrowEdge: .top) { popover }
        }
    }

    /// With a session the item opens the popover; the popover's default button is what the item used to do.
    private func press() {
        guard session?() != nil else { return open() }
        isPresented = true
    }

    @ViewBuilder private var popover: some View {
        if let session = session?() {
            EditorNotesPopover(session: session, notes: inbox, hasUnsavedEdits: hasUnsavedEdits, openInReview: {
                isPresented = false
                open()
            })
        }
    }
}
