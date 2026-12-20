# A file that changed on disk

When an agent (or anything else) rewrites a file that is open in an editor tab with no edits of yours, the tab reloads it. wooloo remembers the text you last saw, the **baseline**, so it can tell you what moved. It cannot tell you who wrote the file, only when it saw the change.

- **The notice.** The status bar shows "Changed on disk · 12:03", with **View Changes** and a close button. The time is this Mac's clock when wooloo detected the change, also over SSH. For 5 s after each reload it says "Changing…", so a file that is still being written reads as such. At a narrow width it becomes "Changed · 12:03" after the counts have shrunk, and is never hidden.
- **The tint.** The lines that changed are tinted for about 2 s, in the editor of the focused tab; a tab in the background is tinted once when it is shown. With Reduce Motion the tint stays until the cursor moves.
- **View Changes.** The baseline ("Before") against the file as read from disk ("Now"). Your unsaved edits are never in it.
- **The tab.** A tab that is not shown carries a ring in its row, distinct from the dot of unsaved changes.
- **VoiceOver** hears "Changed on disk, 3 changes" at most once in 10 s, only for the focused tab.

## When the baseline starts and goes

It starts when a read replaces the text of a tab (not the first read of a tab), also after **Discard Mine and Reload** and **Try Again**. Reloads in a row keep the first baseline. It is kept in memory only, and not for a file over 1 MB or a notebook.

It goes when you close the notice, close View Changes (unless a newer reload came meanwhile), mark the file viewed in Review, save, the file returns to the text you saw, or the tab closes. Showing the tab, typing and undoing the reload with ⌘Z do not end it: the change on disk is still unseen.

The rules are `EditorDiskChange.swift` (Foundation only), the store's part is `EditorUnseenChanges.swift`, and the design is `openspec/changes/editor-changed-on-disk`.
