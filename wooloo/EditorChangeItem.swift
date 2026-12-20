import SwiftUI

extension EditorStatusBar {
    /// Where the cursor is among the uncommitted changes (#445): "Change 2 of 5" on one, "4 uncommitted changes"
    /// between them, "No changes", "Not tracked". Clicking it goes to the next change. It reads the coordinator
    /// the bar observes, so it redraws when the changes are recomputed, and shows nothing while the bases are unknown.
    /// It is a leading item, so it never goes away for lack of room: at a narrow width it takes a short form ("2/5"),
    /// and the document status, which has a lower layout priority, truncates before it does.
    var changesItem: some View {
        // The priority is on the outermost view, which is what the bar's `HStack` sees; inside a `Button` it would not be.
        Group { changesContent }.layoutPriority(EditorStatusPriority.counts)
    }

    @ViewBuilder
    private var changesContent: some View {
        if context.showsSource {
            let lineCount = document.metadata.lineStarts.count
            let stops = EditorChangeStop.stops(from: context.lineChanges.changes, lineCount: lineCount)
            let line = document.metadata.position(at: context.cursorPositions.first?.range.location ?? 0).line - 1
            let tracking = context.lineChanges.tracking
            if let text = EditorChangeWalk.status(line: line, stops: stops, lineCount: lineCount, tracking: tracking) {
                let short = EditorChangeWalk.shortStatus(line: line, stops: stops, lineCount: lineCount, tracking: tracking) ?? text
                let label = ViewThatFits(in: .horizontal) {
                    Text(text).lineLimit(1).fixedSize()
                    Text(short).lineLimit(1).fixedSize()
                }
                if stops.isEmpty {
                    label.accessibilityLabel(text).accessibilityIdentifier("editor-change-position")
                } else {
                    Button { context.walkChanges(true) } label: { label }
                        .accessibilityLabel(text)
                        .help("\(text). Go to Next Change (⌃⌘↓)")
                        .accessibilityHint("Goes to the next uncommitted change")
                        .accessibilityIdentifier("editor-change-position")
                }
            }
        }
    }
}
