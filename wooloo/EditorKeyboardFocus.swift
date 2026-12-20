import AppKit
import CodeEditSourceEditor
import CodeEditTextView

/// Whether this editor's text view has the keyboard: it is the window's first responder and the window is key (the
/// text view becomes and resigns first responder with its window, so the answer is one flag).
///
/// A key shortcut that is the editor's (⌥⌘N Add Note…, ⌃⌘↓ Next Change) applies only then. The panel the person
/// clicked last (`isFocused`) is not enough: the keyboard may be in the explorer's tree or a sidebar field, which
/// have their own commands on the same keys, and two commands on one key must never both apply. Review's
/// `tableHasKeyboard` is the same signal for the diff table.
///
/// It is a text-view coordinator, so the editor joins it to its others; `onChange` runs on each change, and a user
/// of it tells the window to recompute what applies (`PaletteCommandTarget.invalidate()`).
final class EditorKeyboardFocus: NSObject, TextViewCoordinator {
    private(set) var hasKeyboard = false
    /// Runs when `hasKeyboard` changed, with its new value.
    var onChange: ((Bool) -> Void)?

    func prepareCoordinator(controller: TextViewController) {
        controller.textView.onFirstResponderChange = { [weak self] has in self?.report(has) }
    }

    func destroy() { report(false) }

    /// Records the answer and says so only when it changed.
    func report(_ has: Bool) {
        guard has != hasKeyboard else { return }
        hasKeyboard = has
        onChange?(has)
    }
}
