import SwiftUI

/// What the peek shows and does for one hunk (#446). The view only draws it; the editor builds it, with the actions bound
/// to the hunk it was opened on.
struct EditorHunkPeekContent {
    var title: String
    /// "Modified", "Added", "Removed", with ", staged" for a hunk that is only staged.
    var kind: String
    /// "Index" or "HEAD": where the old lines are from.
    var baseName: String
    /// The old lines with their whitespace visible.
    var oldLines: [String]
    var isWhitespaceOnly: Bool
    /// Revert applies: an unstaged hunk of an editable source.
    var canRevert: Bool
    /// Add Note… is offered (an unstaged hunk); `noteTitle` is its text, `noteReason` why it is disabled, if it is.
    var offersNote: Bool
    var noteTitle: String
    var noteEnabled: Bool
    var noteReason: String?
    var canReview: Bool
    var revert: () -> Void
    var addNote: () -> Void
    var openInReview: () -> Void
    /// Closes the peek and gives the keyboard back to the editor.
    var close: () -> Void
}

/// The peek's popover: the old lines of a change and what can be done with it. A group whose actions are buttons; none is the
/// default action, so Return does not revert.
struct EditorHunkPeekView: View {
    let content: EditorHunkPeekContent
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                // The type scale, never above semibold (the system's .headline is bold on macOS).
                Text(content.title).font(.system(size: typography.emphasis, weight: .semibold))
                Text(content.kind).font(.system(size: typography.caption)).foregroundStyle(theme.muted)
                Spacer(minLength: 12)
            }
            Text(content.oldLines.isEmpty ? "These lines were added." : "Before, in \(content.baseName):")
                .font(.system(size: typography.caption)).foregroundStyle(theme.muted)
            if content.isWhitespaceOnly {
                Text("Whitespace only").font(.system(size: typography.caption, weight: .semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
            if !content.oldLines.isEmpty {
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(content.oldLines.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line.isEmpty ? " " : line)
                                .font(typography.swiftUICodeFont)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 220)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
            }
            HStack {
                if content.canRevert {
                    // ⌃⌘⌫ is Revert Change, which the editor answers only while its text has the keyboard; the peek keeps the
                    // keyboard (VoiceOver needs it), so the same key reverts here, through the same closure (#481).
                    Button("Revert") { content.revert() }
                        .keyboardShortcut(EditorCommand.revertChange.shortcut)
                        .help("Put the old lines back in the editor. Undo with ⌘Z; nothing is saved (⌃⌘⌫)")
                }
                if content.offersNote {
                    Button(content.noteTitle) { content.addNote() }
                        .disabled(!content.noteEnabled)
                        .help(content.noteReason ?? "Write a note about these lines for the agent")
                }
                if content.canReview {
                    Button("Open in Review") { content.openInReview() }
                }
            }
        }
        .font(.system(size: typography.body))
        .padding(12)
        .frame(minWidth: 260, maxWidth: 520, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(content.title), \(content.kind)")
        .onExitCommand { content.close() }
    }
}
