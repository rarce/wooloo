import SwiftUI

/// The sheet of the in-app help (#482): the topics of `EditorHelp`, with the keys the commands have now. It opens at a
/// topic and closes with Done or Esc (a sheet does not close on Esc by itself).
struct EditorHelpView: View {
    let topic: EditorHelp.Topic
    /// The key of a command, by its action id.
    let label: (String) -> String?
    @FocusState private var focused: EditorHelp.Topic?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.woolooTypography) private var typography

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            topics
            Divider()
            footer
        }
        .frame(minWidth: 460, idealWidth: 540, minHeight: 360, idealHeight: 520)
        .accessibilityIdentifier("editor-help")
        // The first focus is the topic's own section, so it is not pulled back to the top once the sheet is laid out.
        .defaultFocus($focused, topic)
    }

    /// What a command reads as in the text: its key, or its title when it has none, so a brace or an id never shows.
    static func keyLabel(_ action: String) -> String? {
        WoolooCommandItem.named(action).map { $0.shortcutLabel ?? $0.title }
    }

    private var header: some View {
        Text(EditorHelp.title)
            .font(.system(size: typography.body, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var topics: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(EditorHelp.sections) { section in
                        sectionView(section).id(section.topic)
                    }
                }
                .padding(16)
            }
            // After the first layout: a scroll asked in `onAppear` can run before the sections have a place.
            .task { await Task.yield(); proxy.scrollTo(topic, anchor: .top) }
        }
    }

    private func sectionView(_ section: EditorHelp.Section) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(section.title)
                .font(.system(size: typography.body, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(section.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(verbatim: EditorHelp.rendered(paragraph, label: label))
                    .font(.system(size: typography.body))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusable()
        .focused($focused, equals: section.topic)
        .accessibilityElement(children: .contain)
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}
