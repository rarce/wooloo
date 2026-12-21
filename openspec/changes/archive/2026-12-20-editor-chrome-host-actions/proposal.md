## Why

Issue #442 (E0a) of the editor epic (#441), decision D0. `WorkspaceDocumentView.swift` is 1703 lines, and the next thirteen issues of the epic each add something to the same two places: the status bar (`statusContents`, drawn three times in a `ViewThatFits`) and the "…" menu of the header (`documentMenu`). They also add closures to the call site in `ContentView.editorView(at:focused:)`, which already passes nine closures. If each issue edits those places in the one file, the issues conflict on every merge, between the two developers working in parallel and with the reviewer's reading of each diff.

This change moves them apart first, without changing anything a person sees, so the later issues add their item in their own file.

## What Changes

- **The status bar** moves to `EditorStatusBar.swift`. It is composed from items, each a small method on `EditorStatusBar` in its own extension, in two lists that fix their order: the **leading items** on the left, outside `ViewThatFits` (the document's status and the save progress), where later features put their messages, and the **trailing items** on the right, which `ViewThatFits` compacts (cursor position, file facts, syntax, indentation and wrapping, the compact options menu).
- **The "…" menu** moves to `EditorDocumentMenu.swift`, composed the same way (location, path actions, commit, inline blame, symbols).
- **`EditorChromeContext`** is the value both read: the document binding, the cursor, what applies (`showsSource`, `showsTextControls`), the settings as bindings, the few actions they call, and the models the editor owns (`structure`, `lineChanges`) rather than copies of their values. It lets the new files reach what is private to `WorkspaceDocumentView` without making it internal.
- **`EditorHostActions`** replaces the closures `ContentView` passes to the editor (`onSave`, `onReload`, `onKeepEdits`, `onCompareDisk`, `onOpenFile`, `onOpenInDefaultApp`, `defaultAppName`, `onScroll`, `onReplaceText`, `onReviewChange`, `onOpenInReview`). A later issue that adds an action adds one field.
- No visible or behavioural change: the same items in the same order, the same `ViewThatFits` compaction, the same accessibility labels, identifiers and help texts, the same shortcuts.

## Capabilities

### New Capabilities

- `editor-chrome`: how the editor's status bar, document menu and host actions are composed, so that an item or an action is added in one place of its own. The requirement is about the structure that the rest of the epic relies on; the behaviour of each item stays that of the requirements that introduce it.

## Impact

- Code: `WorkspaceDocumentView.swift` (the two views and their items leave it; it builds the context), `ContentView.swift` (the editor call site only), three new files, `project.pbxproj`, and the tests that construct `WorkspaceDocumentView` with `onSave:`.
- No change to `Vendor/`, to the document store or to `Review*`.
