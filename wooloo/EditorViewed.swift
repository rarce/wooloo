import Foundation

/// What the editor's viewed item shows and does for the file it has open (#450). Pure: the model that owns the key
/// and the marks asks it.
struct EditorViewedItem: Equatable {
    /// The file is viewed as it is on disk now.
    var isViewed: Bool
    /// The item can be pressed (to mark, or to unmark).
    var isEnabled: Bool
    /// Why it cannot, for the person: "Save first" while the buffer has unsaved changes.
    var disabledReason: String?

    static let saveFirst = "Save first"
    static let checking = "Checking the file against Git…"

    /// Nil when there is no item: the file is in no repository, its key is not known (a path with a newline, a failed
    /// lookup), it is gone, or Review lists it in no scope (its work tree and its index are its HEAD blob), so there
    /// is nothing to have viewed. A file staged and then undone in the work tree is listed, so it has one.
    /// `isCurrent` is false while the key is being computed again after the file changed: the item stays, disabled,
    /// instead of vanishing and coming back.
    static func of(key: ReviewViewedKey?, isListed: Bool, hasWorktree: Bool, isCurrent: Bool, isDirty: Bool,
                   isViewed: Bool) -> EditorViewedItem? {
        guard hasWorktree, let key, isListed, key.contentHash != ReviewViewedKey.deleted else { return nil }
        if !isCurrent { return EditorViewedItem(isViewed: isViewed, isEnabled: false, disabledReason: checking) }
        if isDirty { return EditorViewedItem(isViewed: isViewed, isEnabled: false, disabledReason: saveFirst) }
        return EditorViewedItem(isViewed: isViewed, isEnabled: true, disabledReason: nil)
    }

    var title: String { isViewed ? EditorHelp.Names.viewed : EditorHelp.Names.markViewed }
    var symbol: String { isViewed ? "checkmark.circle.fill" : "circle" }

    var help: String {
        if let disabledReason { return disabledReason }
        return isViewed ? "Viewed. Press to unmark it" : "Mark this file as viewed"
    }

    var accessibilityValue: String { isViewed ? "Viewed" : "Not viewed" }

    /// ⌥⌘V in the editor, as in Review: it marks the file if it is not viewed (never unmarks) and goes on to the next one
    /// (#481 N11). It applies to a file that can be marked or is viewed already, and only while the editor's text view has
    /// the keyboard; whether there is a next file is not known here (the list may be unread), so pressing it with nowhere
    /// to go says so.
    func commandApplies(hasKeyboard: Bool) -> Bool { hasKeyboard && isEnabled }

    static func commandApplies(_ item: EditorViewedItem?, hasKeyboard: Bool) -> Bool {
        item?.commandApplies(hasKeyboard: hasKeyboard) ?? false
    }
}
