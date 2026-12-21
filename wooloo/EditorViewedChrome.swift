import SwiftUI

// The status bar's viewed item (#450): "Mark Viewed" or "Viewed" for a file Review lists, a leading item after the
// counts, so it never hides; at a narrow width it is its icon.

extension EditorStatusBar {
    @ViewBuilder
    var viewedItem: some View {
        if let model = context.viewed {
            EditorViewedStatusItem(model: model)
        }
    }
}

/// Observes the model itself, since the status bar's items are methods of a struct that owns no state.
struct EditorViewedStatusItem: View {
    @ObservedObject var model: EditorViewedModel
    @Environment(\.woolooTheme) private var theme
    @Environment(\.editorStatusShortForms) private var shortForms

    var body: some View {
        if let item = model.item {
            Button(action: model.toggle) {
                ViewThatFits(in: .horizontal) {
                    if !shortForms { Label(item.title, systemImage: item.symbol).lineLimit(1) }
                    Image(systemName: item.symbol)
                }
                .foregroundStyle(item.isViewed ? theme.accent : .secondary)
            }
            .disabled(!item.isEnabled)
            .layoutPriority(EditorStatusPriority.counts)
            .help(item.help + "\n" + EditorHelp.pointer)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Viewed state")
            .accessibilityValue(item.accessibilityValue)
            .accessibilityHint(item.disabledReason ?? (item.isViewed ? "Unmarks the file" : "Marks the file as viewed"))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("editor-viewed")
        }
    }
}
