import SwiftUI

// What the status bar's notes item opens (#481 N12): the notes waiting in the file's worktree, who a send names, and the
// send itself, which is Review's (`ReviewSession.sendNotes`, `copyNotes`): the same look at the target, the same message,
// pasted into the agent's input and never submitted, the clipboard only as a fallback.

/// The popover: the count, "Send to <agent>" read live from the session, "Copy" and "Open in Review", which is what
/// pressing the item did before and stays the default button, so a paste into an agent is never one Return away.
struct EditorNotesPopover: View {
    @ObservedObject var session: ReviewSession
    @ObservedObject var notes: ReviewNoteInbox
    var hasUnsavedEdits: Bool
    var openInReview: () -> Void
    @Environment(\.woolooTypography) private var typography

    private var busy: Bool { notes.isSending }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(EditorNotesPopoverText.heading(count: notes.notes.count)).font(.system(size: typography.emphasis, weight: .semibold))
            Text(ReviewNoteTargets.line(for: session.noteTarget)).foregroundStyle(.secondary).help(session.noteTarget?.name ?? "")
                .accessibilityIdentifier("editor-notes-target")
            if hasUnsavedEdits {
                Text(EditorNotesPopoverText.unsavedRemark).font(.system(size: typography.secondary)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let status = session.noteStatus {
                Text(status).font(.system(size: typography.secondary)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("editor-notes-status")
            }
            if let problem = notes.savingProblem {
                Text(problem).font(.system(size: typography.secondary)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
        .font(.system(size: typography.body))
        .padding(12)
        .frame(width: 360)
        // A full look when it opens (the window's worktrees, the crew, its terminals), and cheap ones while it is open, as
        // the tray does: the button and the send's own check read the same target.
        .task {
            notes.retryLoad()
            await session.refreshNoteTarget()
        }
        .onChange(of: notes.notes.count) { _, _ in Task { await session.refreshNoteTarget(full: false) } }
        .onReceive(session.noteChanges) { Task { await session.refreshNoteTarget(full: false) } }
    }

    private var buttons: some View {
        HStack {
            Button(EditorNotesPopoverText.sendTitle(targetName: session.noteTarget?.shortName)) {
                Task { await session.sendNotes() }
            }
            .disabled(notes.notes.isEmpty || busy || session.noteTarget == nil)
            .accessibilityIdentifier("editor-notes-send")
            Button("Copy") { Task { await session.copyNotes() } }
                .disabled(notes.notes.isEmpty || busy)
                .accessibilityIdentifier("editor-notes-copy")
            Spacer()
            Button("Open in Review", action: openInReview)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("editor-notes-open")
        }
    }
}
