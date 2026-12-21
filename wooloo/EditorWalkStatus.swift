import Combine
import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

/// What ⌥⌘V's walk says in the editor, for a few seconds (#481 N11): the status line over the text, and VoiceOver. Not the
/// notes' model, whose problem is a modal alert for a note that could not be made.
@MainActor
final class EditorWalkStatus: ObservableObject {
    static let duration: Duration = .seconds(6)

    /// One per window (`ContentWindowModel.walkStatus`): the walk says something as it leaves one tab for another, and the
    /// editor that has the focus draws it.
    static func shows(_ text: String?, isFocused: Bool) -> Bool { isFocused && text != nil }

    @Published private(set) var text: String?
    private var token = 0

    func show(_ message: String) {
        token += 1
        text = message
        EditorAnnouncement.post(message)
        let mine = token
        Task { [weak self] in
            try? await Task.sleep(for: Self.duration)
            guard let self, token == mine else { return }
            text = nil
        }
    }

    func dismiss() {
        token += 1
        text = nil
    }
}

#if canImport(SwiftUI)
/// The status line over the text. The editor that draws it decides whether it has the focus (`EditorWalkStatus.shows`).
struct EditorWalkStatusBar<Background: ShapeStyle>: View {
    @ObservedObject var status: EditorWalkStatus
    let isFocused: Bool
    let size: CGFloat
    let background: Background

    var body: some View {
        if EditorWalkStatus.shows(status.text, isFocused: isFocused), let text = status.text {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(text).font(.system(size: size))
                    Spacer(minLength: 0)
                    Button { status.dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(background)
                Divider()
            }
        }
    }
}
#endif
