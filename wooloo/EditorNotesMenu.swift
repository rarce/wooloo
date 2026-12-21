import AppKit
import CodeEditSourceEditor
import CodeEditTextView

/// One more item of the editor's right-click menu (#452): a title, whether it applies (with the reason as tooltip) and what it does.
struct EditorMenuEntry {
    var title: String
    var state: EditorReviewEntry.State
    var perform: () -> Void
}

/// Adds "Add Note…" (or "Copy as Note…" outside Git) to the editor's right-click menu, after Cut, Copy and Paste
/// (`TextView.additionalMenuItems`, a wooloo patch). The item runs the same command as ⌥⌘N and the palette, on the
/// selection the menu was opened on; when the command is unavailable the item is disabled and its tooltip says why.
final class EditorNotesMenuCoordinator: NSObject, TextViewCoordinator, NSMenuItemValidation {
    /// What the command offers now, read when the menu opens.
    var availability: () -> EditorNoteAvailability = { .unavailable(reason: nil) }
    /// Runs the command on the selection the menu was opened on, read from the text view when the item fires (the
    /// SwiftUI copy of the cursors may not have caught up with the click that moved the caret).
    var perform: (NSRange?) -> Void = { _ in }
    /// Further items after the note's, read when the menu opens: Review File and Review Change at Cursor (#452).
    var entries: () -> [EditorMenuEntry] = { [] }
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
        return [item] + entries().map { entry in
            let extra = NSMenuItem(title: entry.title, action: #selector(runEntry(_:)), keyEquivalent: "")
            extra.target = self
            extra.representedObject = EntryAction(entry.perform)
            extra.isEnabled = entry.state.isAvailable
            extra.toolTip = entry.state.reason
            return extra
        }
    }

    /// Carries an entry's closure on its menu item.
    private final class EntryAction {
        let perform: () -> Void
        init(_ perform: @escaping () -> Void) { self.perform = perform }
    }

    /// A menu enables the items whose target answers the action (`autoenablesItems`), so `isEnabled` alone would
    /// leave this one always active: the command says whether it applies.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // An entry decided when the menu was built; only the note's item reads the command's state.
        item.representedObject is EntryAction ? item.isEnabled : availability().isAvailable
    }

    @objc private func runEntry(_ item: NSMenuItem) {
        (item.representedObject as? EntryAction)?.perform()
    }

    @objc private func run(_ item: NSMenuItem) {
        perform(controller?.textView.selectionManager.textSelections.first?.range)
    }
}
