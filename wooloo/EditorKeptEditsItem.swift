import SwiftUI

// The status bar's message that the next save will overwrite a newer version on disk (#451): the highest-priority
// warning of the leading items, so it never hides and goes before the changed-on-disk notice.

extension EditorStatusBar {
    /// "Unsaved · will overwrite the disk version from 12:03 · Compare" while the tab keeps its edits over a newer
    /// file.
    @ViewBuilder
    var keptEditsItem: some View {
        let document = context.document.wrappedValue
        if EditorKeepMine.shows(kept: document.kept, isDirty: document.isDirty), let kept = document.kept {
            EditorKeptEditsItem(title: document.title, changedAt: kept.changedAt, compare: context.compareWithDisk,
                                reload: context.reloadFromDisk, confirmsDiscard: context.asksToDiscardKeptEdits)
        }
    }
}

struct EditorKeptEditsItem: View {
    let title: String
    let changedAt: Date
    let compare: () -> Void
    let reload: () -> Void
    @Binding var confirmsDiscard: Bool
    @Environment(\.woolooTheme) private var theme
    @Environment(\.editorStatusShortForms) private var shortForms

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warning)
            // The full text, and a short form when there is no room: the counts have taken theirs by then.
            if shortForms {
                Text(EditorKeepMine.shortText(changedAt: changedAt, time: EditorChangedOnDiskItem.time)).lineLimit(1)
            } else {
                ViewThatFits(in: .horizontal) {
                    Text(EditorKeepMine.text(changedAt: changedAt, time: EditorChangedOnDiskItem.time)).lineLimit(1)
                    Text(EditorKeepMine.shortText(changedAt: changedAt, time: EditorChangedOnDiskItem.time)).lineLimit(1)
                }
            }
            Button(EditorHelp.Names.compare, action: compare)
                .fixedSize()
                .help("Compare a snapshot of your buffer with the file on disk")
                .accessibilityIdentifier("editor-kept-compare")
            // The comparison only reads: the way back to the file on disk is here, after a question.
            Button(EditorHelp.Names.reload) { confirmsDiscard = true }
                .fixedSize()
                .help("Read the file again, discarding your unsaved edits")
                .accessibilityIdentifier("editor-kept-reload")
        }
        .confirmationDialog("Discard your edits to \(title)?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button(EditorHelp.Names.discardAndReload, role: .destructive, action: reload)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The file is read again from disk, replacing your unsaved edits.")
        }
        .help(EditorKeepMine.text(changedAt: changedAt, time: EditorChangedOnDiskItem.time) + "\n" + EditorHelp.pointer)
        // Above the changed-on-disk notice (2), the counts and the viewed item (1).
        .layoutPriority(EditorStatusPriority.keptEdits)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(EditorKeepMine.accessibilityLabel(changedAt: changedAt, time: EditorChangedOnDiskItem.time))
        .accessibilityAction(named: EditorHelp.Names.compare, compare)
        .accessibilityAction(named: EditorHelp.Names.discardAndReload) { confirmsDiscard = true }
        .accessibilityIdentifier("editor-kept-edits")
    }
}
