import AppKit
import CodeEditSourceEditor
import CodeEditTextView

/// Adds "Add Note…" (or "Copy as Note…" outside Git) to the editor's right-click menu, after Cut, Copy and Paste
/// (`TextView.additionalMenuItems`, a wooloo patch). The item runs the same command as ⌥⌘N and the palette, on the
/// selection the menu was opened on; when the command is unavailable the item is disabled and its tooltip says why.
final class EditorNotesMenuCoordinator: NSObject, TextViewCoordinator {
    /// What the command offers now, read when the menu opens.
    var availability: () -> EditorNoteAvailability = { .unavailable(reason: nil) }
    var perform: () -> Void = {}

    func prepareCoordinator(controller: TextViewController) {
        controller.textView.additionalMenuItems = { [weak self] _ in self?.items() ?? [] }
    }

    func destroy() {}

    /// The menu's items for the command as it is now.
    func items() -> [NSMenuItem] {
        let state = availability()
        let item = NSMenuItem(title: state.commandTitle, action: #selector(run(_:)), keyEquivalent: "n")
        item.keyEquivalentModifierMask = [.command, .option]
        item.target = self
        item.isEnabled = state.isAvailable
        item.toolTip = state.reason
        return [item]
    }

    @objc private func run(_ item: NSMenuItem) { perform() }
}
