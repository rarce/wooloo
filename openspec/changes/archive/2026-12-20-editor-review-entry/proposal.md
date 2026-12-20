## Why

Issue #452 (E8) of the editor epic (#441), decision D8 (F4, F6). Going from the editor to Review is, today, an ⌥-click on a 10 pt strip of the changes ruler, and only for a file on this Mac (`ContentView` gives `onReviewChange` only when `document.location.isLocal`), although Review itself works over SSH. And in the rendered Markdown preview the changes of the file cannot be seen at all, with nothing saying so.

## What Changes

- **Two entries to Review, in the "…" menu, the command palette and the editor's context menu:** **Review File** (opens Review on the file's worktree at the file) and **Review Change at Cursor** (at the change the cursor is in, else the next, wrapping). Each says why it is disabled when it is: no Git repository, no change, an untracked file (for the change entry), unsaved edits (Review reads the disk, so a line of the buffer is not a line of the file).
- **Also over SSH.** `onReviewChange` is no longer nil for a file on another machine. The editor gives Review the worktree's **root and the file's path from `EditorWorktree` (#443)**, not `document.location.root` and `document.path`, so a Space whose checkout is a subfolder, or a file of another worktree, opens the right review at the right file. `onOpenInReview` of change tabs already works over SSH and keeps working.
- **One Review tab per worktree.** The entries open the same tab the Changes tab and the Git bar open (`openReview(root:)` keys it by the worktree's root as the Space spells it), never a second one.
- **A hint for a Markdown file shown as its preview:** when the file has uncommitted changes and the mode is Preview, the leading side of the status bar says "4 changes · not visible in the preview" with a **Split** button that switches the document to Split. The mode never changes by itself.

## Capabilities

### New Capabilities

- `editor-review-entry`: the entries from the editor to Review (local and SSH, one tab per worktree) and the Markdown preview's hint.

### Modified Capabilities

- `editor-chrome`: the hint is the last leading item of the status bar (short form, the counts' priority), and the "…" menu has the two entries to Review. The requirement is written on the block of #444 (status, progress, changed-on-disk notice, notes, changes): whoever of #444 and #452 is archived later merges the two blocks.

(`editor-hunk-peek`'s "Open in Review" and the ruler's ⌥-click use the same host action, so they work over SSH too without a change to their requirements.)

## Impact

`EditorHostActions.onReviewChange` takes the worktree root and path; `ContentView`, `ContentCommands` (`openReview(from:)`), `EditorCommand` (two cases, listed in the palette, available only when the editor says so), `EditorDocumentMenu`, `EditorNotesMenuCoordinator` (the context menu), `EditorChromeContext`, `EditorStatusBar` (the hint, a leading item) and `WorkspaceDocumentView` (the preview's changes, counted without the source editor). A new Foundation-only `EditorReviewEntry` holds the rules. No change to `Vendor/`.
