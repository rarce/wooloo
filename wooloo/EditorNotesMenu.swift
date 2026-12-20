import AppKit
import CodeEditSourceEditor
import CodeEditTextView

/// Adds "Add Note…" (or "Copy as Note…" outside Git) to the editor's right-click menu, after Cut, Copy and Paste
/// (`TextView.additionalMenuItems`, a wooloo patch). The item runs the same command as ⌥⌘N and the palette, on the
/// selection the menu was opened on; when the command is unavailable the item is disabled and its tooltip says why.
final class EditorNotesMenuCoordinator: NSObject, TextViewCoordinator, NSMenuItemValidation {
    /// What the command offers now, read when the menu opens.
    var availability: () -> EditorNoteAvailability = { .unavailable(reason: nil) }
    /// Runs the command on the selection the menu was opened on, read from the text view when the item fires (the
    /// SwiftUI copy of the cursors may not have caught up with the click that moved the caret).
    var perform: (NSRange?) -> Void = { _ in }
    private weak var controller: TextViewController?

    func prepareCoordinator(controller: TextViewController) {
        self.controller = controller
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

    /// A menu enables the items whose target answers the action (`autoenablesItems`), so `isEnabled` alone would
    /// leave this one always active: the command says whether it applies.
    func validateMenuItem(_ item: NSMenuItem) -> Bool { availability().isAvailable }

    @objc private func run(_ item: NSMenuItem) {
        perform(controller?.textView.selectionManager.textSelections.first?.range)
    }
}
