# A file that changed on disk

When an agent (or anything else) rewrites a file that is open in an editor tab with no edits of yours, the tab reloads it. wooloo remembers the text you last saw, the **baseline**, so it can tell you what moved. It cannot tell you who wrote the file, only when it saw the change.

- **The notice.** A strip above the text says "Changed on disk · 12:03", with **View Changes** and a close button (#479: it was a status bar item, cut at 360 pt; the strip is the conflict banner's component and keeps its text and buttons whole at any width). The time is this Mac's clock when wooloo detected the change, also over SSH. For 5 s after each reload it says "Changing…", so a file that is still being written reads as such. It is never hidden while the baseline stands.
- **The ring (#481).** While the baseline stands and the buffer is clean, each hunk not seen yet has a small accent ring in the gutter on its first line (6 pt at x 10–16: clear of git's bars and of the line numbers; `EditorUnseenMarks`, `EditorUnseenRings`), the shape the tab row uses for "Changed on disk". It outlasts the 2 s tint, so a change that came in while the person looked elsewhere is still marked. It goes when a selection change puts the caret in the hunk (a click, the keys, Next Change, Go to Line); a caret that was already there at the reload, or a selection restored when the tab is shown, does not count (told by events, not by a clock from when the rings were drawn: the hunks must be those of the latest reload, the selection that comes with a text replacement or a new reload gets 0.3 s to arrive, and a selection equal to the one the tab was restored with is skipped), and scrolling past is not seeing. A hunk is told by its new text (a pure deletion by its old text), not by its line, so moving it keeps it seen and a reload that changes it makes it unseen again. A note mark on the line wins: the ring moves to the next line of the hunk without one, and with none there is no ring. A ring takes no click and is no note mark (the peek of the gutter's change strip is as before); VoiceOver reads "Changed on disk, not seen yet, line N". Unsaved edits hide the rings and undo brings them back; the baseline ending clears them all; one going never touches the baseline or what View Changes shows.
- **The tint.** The lines that changed are tinted for about 2 s, in the editor of the focused tab; a tab in the background is tinted once when it is shown. With Reduce Motion the tint stays until the cursor moves.
- **View Changes.** The baseline ("Before") against the file as read from disk ("Now"). Your unsaved edits are never in it.
- **The tab.** A tab that is not shown carries a ring in its row, distinct from the dot of unsaved changes.
- **VoiceOver** hears "Changed on disk, 3 changes" at most once in 10 s, only for the focused tab.

## When the baseline starts and goes

It starts when a read replaces the text of a tab (not the first read of a tab), also after **Discard Mine and Reload** and **Try Again**. Reloads in a row keep the first baseline. It is kept in memory only, and not for a file over 1 MB or a notebook.

It goes when you close the notice, close View Changes (unless a newer reload came meanwhile), mark the file viewed (in Review, in the editor with ⌥⌘V or its status item, or in another tab of the same worktree), save, the file returns to the text you saw, or the tab closes. Showing the tab, typing and undoing the reload with ⌘Z do not end it: the change on disk is still unseen.

The rules are `EditorDiskChange.swift` (Foundation only), the store's part is `EditorUnseenChanges.swift`, and the design is `openspec/changes/archive/2026-12-20-editor-changed-on-disk/design.md`.

## A tab with edits: Keep Mine

A tab with unsaved edits is not reloaded when its file changes: the banner says so, with Compare, Discard Mine and Reload, and Keep Mine. **Keep Mine** hides the banner but does not make the tab believe the disk is what it read: the tab stays marked as changed, remembers the disk version it kept over (`keptOverVersion`), when (`keptAt`) and when that version was detected (`changedAt`), and a strip above the text says "Saving will overwrite the version on disk from 12:03", with Compare. It is the first of the warning strips and is never hidden.

- The strip has **Compare** and **Reload…** (the banner's buttons are hidden; the comparison only reads and has no way back). Reload… asks "Discard your edits to <file>?" and, on **Discard Mine and Reload**, reads the file again; VoiceOver has both as actions of the one element.
- ⌘S goes through the overwrite question that exists, and Overwrite writes only the version it asked about. A save that finds another version asks again.
- If the file changes again, the banner returns and the message goes: the kept version is not the disk's any more (`WorkspaceDocument.diskState`'s `didSet` forgets it, as a reload or a save does).
- Undoing every edit reloads the file, as for any clean tab.

The rules are `EditorKeepMine.swift`; the design is `openspec/changes/archive/2026-12-20-editor-keep-mine/design.md`.
