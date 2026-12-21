## Why

Reviewing what an agent changed from the editor still forces a trip to Review or the mouse at key steps (final
critique of epic #441, issue #481): notes written in the editor can only be sent from Review's tray (N12);
⌥⌘V marks and moves on in Review but only marks in the editor, under one title for both (N11); the tint over a
change that arrived on disk fades in about 2 s and leaves nothing in its place (N10); showing a change and
reverting it have no key, so "change → read → revert" needs the mouse in the middle (N18); Add Note is disabled
with "Save first" instead of offering to save (N13); and the status bar's buttons look like fixed text (N4).
Every decision here is judged as an ADE's: the person reviews and steers what an agent changed.

## What Changes

- **N12** The editor sends the notes waiting in the file's worktree to the agent through the one path Review's tray
  uses (`ReviewSession.sendNotes`, `ReviewNoteDelivery`): a pasted, never submitted message, with the target named
  on the button. Nothing is duplicated.
- **N11** ⌥⌘V does the same in the editor as in Review: marks the file viewed and opens the next file with changes
  that is not viewed, from the same list and order Review uses (the worktree's one `ReviewSession`).
- **N10** An unseen change on disk keeps a quiet ring in the gutter on its first line until the person has seen it
  (the caret reaches it) or the baseline goes; it yields to note marks and does not touch git's change bars.
- **N18** Show Change and Revert Change get default keys (⌃⌘P, ⌃⌘⌫), tested against every key the app, Herdr
  and macOS use, and written in `docs/review-shortcuts.md`.
- **N13** Add Note offers "Save and Add Note…" for a file with unsaved edits.
- **N4** The status bar's buttons and menus fill on hover and show the pointing-hand cursor.

## Capabilities

### Modified Capabilities

- `editor-viewed-marks`: Mark Viewed in the editor goes to the next file.
- `review-notes`: Save and Add Note; the editor sends notes; the notes item opens a send popover.
- `editor-disk-changes`: the unseen-change mark in the gutter.
- `editor-hunk-peek`: keys for Show Change and Revert Change.
- `editor-polish`: pressable-looking status bar controls.

## Impact

Touches `EditorViewed*`, `EditorReviewCommands`, `EditorNotes*`, `EditorUnseen*`, `EditorLineChanges`,
`EditorStatusBar` and its items, `CommandPalette` (`EditorCommand`), `ReviewCommand` titles and comments,
`WorkspaceDocumentView` (modifier groups), `ContentCommands` (the note context for an editor) and the docs. It
does not touch `WorkspaceFiles+Review.swift` or `ReviewWorkTree*` (dev-2's #458); anything that would is a
question to the lead first. #482 (in-app help for Keep Mine and changes on disk) follows and edits the same status
bar.
