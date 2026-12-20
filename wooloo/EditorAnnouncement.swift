import AppKit

/// Tells assistive technology what the editor just did, as the review does for its own actions: VoiceOver otherwise
/// hears nothing from a key. A test replaces `post` to hear what is said.
enum EditorAnnouncement {
    @MainActor static var post: (String) -> Void = { text in
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
