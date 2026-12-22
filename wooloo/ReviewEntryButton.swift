import SwiftUI

/// The "Review" button of the Changes header and of the Git bar (epic #385, issue #415): both read the one
/// `ReviewEntry.availability`, so they cannot disagree, and a disabled one says why in its help and its hint. Where
/// there is little room it falls back to its symbol, with the label as its accessibility label.
struct ReviewEntryButton: View {
    @Environment(\.woolooTypography) private var typography
    @Environment(\.woolooTheme) private var theme
    let availability: ReviewEntry.Availability
    /// False where the row has already decided there is no room for the label (the Git bar); the button still falls
    /// back to its symbol by itself where it is given too little.
    var showsLabel = true
    let action: () -> Void

    static let title = "Review"
    static let symbol = "doc.text.magnifyingglass"

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                if showsLabel {
                    HStack(spacing: 3) {
                        Image(systemName: Self.symbol)
                        Text(Self.title).lineLimit(1).fixedSize()
                    }
                }
                Image(systemName: Self.symbol)
            }
            .font(.system(size: typography.secondary))
            .foregroundStyle(availability.isAvailable ? theme.accent : Color.secondary)
            .frame(minWidth: 22, minHeight: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!availability.isAvailable)
        .help(availability.reason ?? "Review all changes of this worktree (⇧⌘R)")
        .accessibilityLabel("Review Changes")
        .accessibilityHint(availability.reason ?? "")
    }
}
