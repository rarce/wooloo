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
            EditorKeptEditsItem(changedAt: kept.changedAt, compare: context.compareWithDisk)
        }
    }
}

struct EditorKeptEditsItem: View {
    let changedAt: Date
    let compare: () -> Void
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme.warning)
            // The full text, and a short form when there is no room: the counts have taken theirs by then.
            ViewThatFits(in: .horizontal) {
                Text(EditorKeepMine.text(changedAt: changedAt, time: EditorChangedOnDiskItem.time)).lineLimit(1)
                Text(EditorKeepMine.shortText(changedAt: changedAt, time: EditorChangedOnDiskItem.time)).lineLimit(1)
            }
            Button("Compare", action: compare)
                .fixedSize()
                .help("Compare a snapshot of your buffer with the file on disk")
                .accessibilityIdentifier("editor-kept-compare")
        }
        .help(EditorKeepMine.text(changedAt: changedAt, time: EditorChangedOnDiskItem.time))
        // Above the changed-on-disk notice (2), the counts and the viewed item (1).
        .layoutPriority(3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(EditorKeepMine.accessibilityLabel(changedAt: changedAt, time: EditorChangedOnDiskItem.time))
        .accessibilityAction(named: "Compare", compare)
        .accessibilityIdentifier("editor-kept-edits")
    }
}
