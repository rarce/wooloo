import SwiftUI

// The strip above the text that says the next save will overwrite a newer version on disk (#451, #479): the
// highest-priority warning of the editor. It was a status bar item, cut at the editor's narrowest width; a strip
// carries its full text and its actions at any width, as the conflict banner does (the same `DocumentBanner`).

/// "Your edits will overwrite the version on disk from 12:03 · Compare · Reload…" while the tab keeps its edits over a
/// newer file.
struct EditorKeptEditsStrip: View {
    let title: String
    let changedAt: Date
    let compare: () -> Void
    let reload: () -> Void
    @Binding var confirmsDiscard: Bool
    /// Opens the in-app help at "Keep Mine" (#482); the strip's Help button.
    var help: (() -> Void)?

    var body: some View {
        DocumentBanner(message: EditorKeepMine.text(changedAt: changedAt, time: EditorDiskClock.time),
                       onHelp: help) {
            Button(EditorHelp.Names.compare, action: compare)
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
                .help("Compare a snapshot of your buffer with the file on disk")
                .accessibilityIdentifier("editor-kept-compare")
            // The comparison only reads: the way back to the file on disk is here, after a question.
            Button(EditorHelp.Names.reload) { confirmsDiscard = true }
                .help("Read the file again, discarding your unsaved edits")
                .accessibilityIdentifier("editor-kept-reload")
        }
        .confirmationDialog("Discard your edits to \(title)?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button(EditorHelp.Names.discardAndReload, role: .destructive, action: reload)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The file is read again from disk, replacing your unsaved edits.")
        }
        .accessibilityAction(named: EditorHelp.Names.compare, compare)
        .accessibilityAction(named: EditorHelp.Names.discardAndReload) { confirmsDiscard = true }
        .accessibilityIdentifier("editor-kept-edits")
    }
}
