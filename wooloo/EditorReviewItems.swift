import SwiftUI

// The editor's ways into Review and the Markdown preview's hint (#452): items of the "…" menu and of the status bar.

extension EditorDocumentMenu {
    /// Review File and Review Change at Cursor, after a divider; disabled, with the reason as help, when they do not
    /// apply, and absent where no review can open from this window.
    @ViewBuilder
    var reviewItems: some View {
        if let review = context.review {
            Divider()
            Button("Review File") { context.reviewFile() }
                .disabled(!review.file.isAvailable)
                .help(review.file.reason ?? "Open Review at this file")
            Button("Review Change at Cursor") { context.reviewChange() }
                .disabled(!review.change.isAvailable)
                .help(review.change.reason ?? "Open Review at the change the cursor is in")
        }
    }
}

extension EditorStatusBar {
    /// A Markdown file shown as its preview, with changes the preview does not show: "4 changes · not visible in the
    /// preview · Split", one button that switches to Split. It is the changes count of the Preview mode (where the
    /// changes item does not appear), so it has the same layout priority and a short form, "4 ± hidden", instead of
    /// going away: the document status truncates before it does. The mode never changes but by that button.
    var markdownHintItem: some View {
        // The priority is on the outermost view, which is what the bar's `HStack` sees; inside a `Button` it would not be.
        Group { markdownHintContent }.layoutPriority(EditorStatusPriority.counts)
    }

    @ViewBuilder
    private var markdownHintContent: some View {
        let isMarkdown = document.kind == .file && MarkdownDisplayMode.supports(document.path)
        let isPreview = document.markdownMode == .preview
        let count = context.markdownPreviewChanges
        if let text = EditorReviewEntry.previewHint(isMarkdown: isMarkdown, isPreview: isPreview, changes: count) {
            let short = EditorReviewEntry.previewHintShort(isMarkdown: isMarkdown, isPreview: isPreview, changes: count) ?? text
            Button { context.showMarkdownSplit() } label: {
                ViewThatFits(in: .horizontal) {
                    Text("\(text) · Split").lineLimit(1).fixedSize()
                    Text(short).lineLimit(1).fixedSize()
                }
            }
            .accessibilityLabel("\(text). Split")
            .accessibilityHint("Shows the source beside the preview")
            .help("\(text). Switch to Split to see them")
            .accessibilityIdentifier("editor-markdown-changes-hint")
        }
    }
}
