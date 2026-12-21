import SwiftUI

// The strip above the text that says the file changed on disk (#444, #479): when, with the way to see what changed
// and to dismiss it. It was a status bar item, cut at the editor's narrowest width ("View…", no dismiss button).

/// The clock time of this Mac, in the person's format, for the strips' text.
enum EditorDiskClock {
    static func time(_ date: Date) -> String { clockFormat?(date) ?? date.formatted(date: .omitted, time: .shortened) }

    /// Replaces that format, for the snapshots: their images must not depend on the zone or the 12/24-hour setting of
    /// the Mac that records them.
    nonisolated(unsafe) static var clockFormat: ((Date) -> String)?
}

/// "Changed on disk · 12:03 · View Changes · ✕" while the tab has a baseline.
struct EditorChangedOnDiskStrip: View {
    let unseen: UnseenChange
    let viewChanges: () -> Void
    let dismiss: () -> Void
    /// Opens the in-app help at "Changed on disk" (#482); the strip's Help button.
    var help: (() -> Void)?
    /// Read by the 5 s "Changing…" window; moved when it ends.
    @State private var now = Date()

    var body: some View {
        DocumentBanner(message: EditorDiskChangeNotice.text(changedAt: unseen.changedAt, now: now, time: EditorDiskClock.time),
                       onClose: dismiss, onHelp: help, symbol: "arrow.triangle.2.circlepath", closeHelp: "Dismiss", closeLabel: "Dismiss",
                       announces: false) {
            Button(EditorHelp.Names.viewChanges, action: viewChanges)
                .help("See what changed since you last looked")
                .accessibilityIdentifier("editor-view-changes")
        }
        // The window of "Changing…" ends 5 s after the latest reload, which moves `changedAt` again.
        .task(id: unseen.changedAt) {
            now = Date()
            guard let remaining = EditorDiskChangeNotice.changingRemaining(changedAt: unseen.changedAt, now: now) else { return }
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000) + 50_000_000)
            now = Date()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: EditorHelp.Names.viewChanges, viewChanges)
        .accessibilityAction(named: "Dismiss", dismiss)
        .accessibilityIdentifier("editor-changed-on-disk")
    }
}
