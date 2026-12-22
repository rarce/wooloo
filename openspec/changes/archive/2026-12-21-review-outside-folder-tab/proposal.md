## Why

A Space can be a folder of its repository (`<repo>/app`, #458). Review of that Space lists every change of the repository, including `lib/y.swift`, which is outside the folder, and keys it as `(root: <repo>/app, path: lib/y.swift)`: the root is the Space's, the path is from the repository's top level. Open from Review opens such a file in an editor tab at the top level (`ReviewRepositoryPaths.opening`), and `EditorWorktree` resolves a tab by where the file is, so it answers `(root: <repo>, path: lib/y.swift)`. The same file has two keys, one in Review and one in the editor, and three things follow (issue #489, option (a)):

- the viewed mark made in the editor is not the one Review shows, and the reverse (⌥⌘V included, #481);
- a note added in the editor goes to the inbox of `<repo>`, not to the inbox of the Review that listed the file;
- "Open in Review" from the tab opens a second Review tab, for `<repo>`.

Files inside the folder are not affected.

## What Changes

- An editor tab opened from a Review for a file outside that Review's folder remembers the Review's root (`WorkspaceDocument.reviewRoot`). `openReviewFile` sets it; nothing else does.
- `EditorWorktree` takes it into account: for a tab that has one, the worktree is that root, with the path from the repository's top level, **if** the root and the file are in the same repository top level. Otherwise the answer is what it is today. For every other tab nothing changes.
- The root is part of the tab's identity, cannot change while the tab is open, and is saved with the session.
- Saving one of two tabs of the same file brings the clean one along, with no "changed on disk" notice.
- The viewed mark, the notes inbox, "Open in Review" and ⌥⌘V of such a tab are those of the Review that opened it, because they all use `EditorWorktree`'s answer.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `editor-review-entry`: a file outside the Space's folder, opened from that Space's Review, belongs to that Review.

## Impact

- `WorkspaceDocument` (one field, in `id` and in the tab title's disambiguation) and `WorkspaceDocumentSnapshot` (one optional field), `WorkspaceDocumentStore.open` (one parameter) and `save` (a clean tab of the same file takes what was saved), `ContentCommands.openReviewFile`, `ContentView` (the one place that builds `worktreeOfFile`), `EditorWorktree` (a parameter and a pure rule), `ReviewRepositoryPaths` (one function, `reviewRoot(for:in:)`: which root a listed path opens under).
- `WorkspaceDocumentView.swift` holds `struct WorkspaceDocument`; the change there is the field, its use in `id` and in `tabTitle`, and nothing in the view.
- Not changed: `EditorViewedModel`, `EditorNoteModel`, `ReviewSession`, `ReviewViewedKey`, the inboxes: they already take the root they are given.
- Not fixed: a file outside the folder opened by a terminal link (`openTerminalFile`) still opens at its own folder and resolves as today (see design 6).
