import Combine
import Foundation

/// What ⌥⌘V's walk says in the editor, for a few seconds (#481 N11): the status line over the text, and VoiceOver. Not the
/// notes' model, whose problem is a modal alert for a note that could not be made.
@MainActor
final class EditorWalkStatus: ObservableObject {
    static let duration: Duration = .seconds(6)

    /// One for the window's editors: the walk says something as it leaves one tab for another.
    static let shared = EditorWalkStatus()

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
