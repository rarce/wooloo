## Why

Review's viewed marks answer "have I read this file as it is now?". They only exist inside Review, and they are not even shared between two Review windows: each `ReviewSession` loads its own copy of `review-viewed.json` and the last one to save wins. An agent that rewrites a file, a person who reads it in the editor, and a Review tab that still shows it unread do not agree. Epic #441, issue #450, decision D6.

## What Changes

- The viewed marks of a worktree become one shared object per worktree and process (as `ReviewNoteInboxes` does for notes). Every Review tab and every editor of that worktree reads and writes it, so a mark made in one shows in the others at once and survives their saves.
- The editor can mark the file it shows: ⌥⌘V (Review's "Mark Viewed and Go to Next File", served by the editor while its text view has the keyboard) and an item in the status bar that marks and unmarks.
- The editor's key is Review's key: `ReviewViewedKey(root, path, headBlob, contentHash)`, with `headBlob` read from HEAD (`headBlobSection`) and `contentHash` from `hashScript`, the same as the listing, never from `document.version`: a symlink is hashed by its link text, while the editor opens its target.
- A buffer with unsaved changes cannot be marked, and says "Save first".
- Marking advances #444's baseline: the change on disk has been seen.

## Capabilities

### New Capabilities
- `editor-viewed-marks`: the editor's viewed state of its file, its command and its status bar item.

### Modified Capabilities
- `change-review`: viewed marks are shared by the reviews and editors of a worktree in the process.
- `editor-chrome`: the status bar's leading items gain the viewed item.

## Impact

- `ReviewSession` (its `viewed` store becomes the shared object; its open, prune, mark, toggle and save go through it), a new `ReviewViewedMarks`/`ReviewViewedBoard`, `WorkspaceFiles+Review` (one function to compute a file's key), `EditorViewed*` files (rule, model, item), `WorkspaceDocumentView` (the one registration on the review target gains a row), `EditorChromeContext`.
- #458 (`hashScript` takes root-relative paths) is not fixed here.
