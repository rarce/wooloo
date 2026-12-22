## Context

`load(_:)` reads the file and, for a tab whose buffer did not change during the read (`documents[i].text == document.text`; a tab that is dirty is not reloaded by the disk check, `compareWithDisk`, and a restored tab resuming its first load is skipped through `resuming`) and whose text differs from the new contents, sets `text` and `diskReload` (`WorkspaceDocumentStore.swift`, the `.text` case). `savedText` and `version` are then set. The same path serves the first load, a clean reload found by the disk check (`compareWithDisk`, also over SSH with the 3 s poll), "Discard Mine and Reload" and "Try Again" (`revert`). That one place is where the previous `savedText` is still known.

## Decisions

### 1. The baseline is taken in the store, at that chokepoint

A baseline starts when a load **replaces the buffer's text** (the branch that sets `text` and `diskReload`) and all of these hold: it is a file tab (`kind == .file`, not untitled), it is not the first read (`document.version != nil` where `document` is the tab as the load started), there is no baseline yet, and both texts are within `WorkspaceFiles.maximumFileBytes` UTF-8 bytes and the path is not a notebook (`.ipynb`). The baseline is the `savedText` before the assignment. A reload that finds the file already pending keeps the **first** baseline and only recomputes the hunks. Discard and Try Again go through the same branch, so they start a baseline too. A load that finds nothing to replace (the file changed only in its modification time) starts nothing.

`WorkspaceDocument` gets `unseen: UnseenChange?` (not persisted, not encoded by the session backup, dropped with the document when the tab closes or a preview tab is replaced):

```
struct UnseenChange { baseline: String; hunks: [GutterView.LineChange]; changedAt: Date; generation: UUID; tint: UUID? }
```

`changedAt` is the time on this Mac when wooloo detected the change, set at each clean reload, not the file's modification time (over SSH that is another machine's clock). #451 (Keep Mine) shows the same time for a file changed while edited and reads this field; it adds the dirty case, not another field.

### 2. `unseenHunks` is computed off the main thread

The hunks are `EditorLineChanges.hunks(from: baseline, to: savedText)`, run on the line-change coordinator's queue (`EditorLineChangeCoordinator.queue`, now `internal`: the only change to that file) through a static `EditorLineChanges.unseenHunks(from:to:) async`. The result is applied only if the tab still has the same `generation` and its `savedText` is the text the diff was made for; a newer reload bumps `generation`. Lines are 0-based and split at LF only (`EditorLineChanges.lines(of:)`), as the gutter's are. When the result is empty the file went back to the text you saw, and the baseline is dropped.

### 3. When the baseline goes

It is dropped, and only then, when: the notice is closed; "View Changes" is closed (only if the tab's `savedText` is still the text the comparison showed, so a reload that happened meanwhile stays unseen); Mark Viewed (#450) says so (`WorkspaceDocumentStore.clearUnseen(_:)` is its entry point, and the notice's close, the comparison's close and a save call it too); a save writes; the hunks come out empty; the tab closes. Showing the tab does not drop it, and neither does typing. Undoing the reload with ⌘Z leaves the buffer different from `savedText`, which changes nothing here: the baseline is about the disk, so the change stays unseen.

### 4. The notice is a leading item, ahead of the notes

"Changed on disk · 12:03" with a "View Changes" button and a close button, one item that is updated in place (the time and the count follow the latest reload). It is a warning, so it comes right after the save progress and before the waiting-notes item: leading items truncate, they are never hidden, and the one that tells you the text moved must not be the first to be cut. "Changing…" replaces the time while the last reload was within 5 s (a `.task(id: changedAt)` that waits out the rest); each reload moves `changedAt`, so an agent that keeps writing keeps it. The notice has `layoutPriority(2)`, above the counts' 1, and a short form, "Changed · 12:03", with the whole text in its help and its accessibility label: the document status truncates first, then the counts take their short forms, then the notice does. #451's overwrite message, the most serious, will have a higher priority still and sit ahead of the notice. It is read as one VoiceOver element, "Changed on disk at 12:03, 3 changes", with the buttons as actions.

### 5. The tint follows `unseenHunks`, not `diskReload`

`diskReload` also changes for `replaceText` (undo of a change made outside the editor), so it cannot say "a reload happened". The store sets `unseen.tint` (a new UUID) when the hunks of a **reload** are applied; the shown editor consumes it (sets it to nil) when it draws. A tab that is not shown keeps it, so showing the tab draws the tint once. A tint is a layer per hunk (a line range, or a 2 pt rule for a deletion) in the accent colour at low alpha, added to the text view above the text with `hitTest` returning nil, fading to 0 over about 2 s and then removed. With Reduce Motion it stays until the cursor moves from the selection recorded when the tint was drawn (`textViewDidChangeSelection` compares with it; the selection a reload resets does not count, because it is made before the tint is drawn). Only the editor of the focused tab tints: when the same tab is shown in two panes the other pane draws nothing (decided). It is not drawn for a dirty buffer: the hunks are lines of `savedText`, and with edits they are not the lines on screen.

### 6. "View Changes" compares the baseline with the disk, not the buffer

`WorkspaceDiskComparison` gets a mode: the existing one (disk → buffer, "Compare with Disk") and `.sinceLastSeen`, whose sides are the baseline and `savedText`, with `comparisonPatch` computed on a blocking thread. Its heading is "Changes since you last looked", its sides are labelled "Before" and "Now", it has no Refresh (it is a snapshot), and closing it drops the baseline as in 3. Your unsaved edits are never in it.

### 7. VoiceOver

At most one announcement every 10 s ("Changed on disk, 3 changes"), only for the focused tab of the key window, and nothing for a tab in the background or while the app is inactive. The pacing is a pure value (`EditorChangeAnnouncer`) that takes the time and whether the tab is focused. Reloads in a row inside the window make one announcement; the notice itself updates silently.

### 8. A tab that is not shown

Its row carries a small ring in the accent colour (the unsaved dot is a filled warning dot) and "Changed on disk" in its VoiceOver label and its menu title, while a baseline is pending and it is not the active tab.

## Risks and limits

- A baseline holds up to 1 MB per tab in memory; one baseline per tab, not a history.
- "Changed on disk" cannot say who wrote the file, only when wooloo saw it.
- Over SSH the change is seen at the poll's pace (3 s), so "Changing…" may lag by that much.
- The tint is a Mac check: its layers sit over the vendored text view, whose layout this repo does not control.
