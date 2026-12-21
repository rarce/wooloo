import CodeEditSourceEditor
import SwiftUI

// The status bar's notice that the file changed on disk (#444): when, with the way to see what changed and to
// dismiss it. A leading item after the save progress and before the counts, so it truncates and never hides.

extension EditorStatusBar {
    /// "Changed on disk · 12:03 · View Changes" while the tab has a baseline.
    @ViewBuilder
    var changedOnDiskItem: some View {
        if let unseen = context.document.wrappedValue.unseen {
            EditorChangedOnDiskItem(unseen: unseen, viewChanges: context.viewChanges, dismiss: context.dismissChange)
        }
    }
}

struct EditorChangedOnDiskItem: View {
    let unseen: UnseenChange
    let viewChanges: () -> Void
    let dismiss: () -> Void
    /// Read by the 5 s "Changing…" window; moved when it ends.
    @State private var now = Date()
    @Environment(\.woolooTheme) private var theme
    @Environment(\.editorStatusShortForms) private var shortForms

    /// The clock time of this Mac, in the person's format.
    static func time(_ date: Date) -> String { clockFormat?(date) ?? date.formatted(date: .omitted, time: .shortened) }

    /// Replaces that format, for the snapshots: their images must not depend on the zone or the 12/24-hour setting of
    /// the Mac that records them. The Keep Mine text formats its clock time through `time` as well.
    nonisolated(unsafe) static var clockFormat: ((Date) -> String)?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(theme.warning)
            // The full text, and a short form when there is no room: the counts have taken theirs by then.
            if shortForms {
                Text(EditorDiskChangeNotice.shortText(changedAt: unseen.changedAt, now: now, time: Self.time)).lineLimit(1)
            } else {
                ViewThatFits(in: .horizontal) {
                    Text(EditorDiskChangeNotice.text(changedAt: unseen.changedAt, now: now, time: Self.time)).lineLimit(1)
                    Text(EditorDiskChangeNotice.shortText(changedAt: unseen.changedAt, now: now, time: Self.time)).lineLimit(1)
                }
            }
            Button(EditorHelp.Names.viewChanges, action: viewChanges)
                .fixedSize()
                .help("See what changed since you last looked")
                .accessibilityIdentifier("editor-view-changes")
            Button(action: dismiss) { Image(systemName: "xmark") }
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("editor-dismiss-change")
        }
        // The window of "Changing…" ends 5 s after the latest reload, which moves `changedAt` again.
        .task(id: unseen.changedAt) {
            now = Date()
            guard let remaining = EditorDiskChangeNotice.changingRemaining(changedAt: unseen.changedAt, now: now) else { return }
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000) + 50_000_000)
            now = Date()
        }
        .help(EditorDiskChangeNotice.text(changedAt: unseen.changedAt, now: now, time: Self.time) + "\n" + EditorHelp.pointer)
        .layoutPriority(EditorStatusPriority.changedOnDisk)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(EditorDiskChangeNotice.accessibilityLabel(changedAt: unseen.changedAt, changes: unseen.hunks.count,
                                                                       time: Self.time))
        .accessibilityAction(named: EditorHelp.Names.viewChanges, viewChanges)
        .accessibilityAction(named: "Dismiss", dismiss)
        .accessibilityIdentifier("editor-changed-on-disk")
    }
}
