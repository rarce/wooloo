## 1. Pure rules (Foundation only, also tested on Linux)

- [x] 1.1 `EditorNoteMarks.compute(notes:path:savedLines:)`: the table of design 1, one mark per line with its note ids, sorted.
- [x] 1.2 `EditorNoteMarks.compute(…through:)`: marks through a saved-to-buffer line map, with the count of notes that had no place.
- [x] 1.3 `ReviewNoteDisplay.fileLine` for a note on a file.

## 2. The projection (macOS: it uses the change bars' diff)

- [x] 2.1 `EditorNoteProjection.map(saved:buffer:)`: for each saved line its buffer line or nil, from `EditorLineChanges.lineEdits`; nothing matched in a middle the diff gave up on.

## 3. The model and the views

- [x] 3.1 `EditorNoteModel`: `marks` and `hiddenForEdits`, applied at once for the inbox, the saved text, the path and the worktree, with a 250 ms debounce for the buffer, off the main thread, newest result wins, published only when changed.
- [x] 3.2 `EditorNoteMarkView`, `EditorNoteMarksCoordinator`: the views in the gutter's 20 pt, laid out on scroll, resize and text changes; `isMark(at:in:)`; the popover with "Open in Tray".
- [x] 3.3 `WorkspaceDocumentView`: the coordinator joins the editor's, the model is told the buffer, saved text and path.
- [x] 3.4 `EditorChromeContext.notesHint` and the icon of the notes item (no new item). Whichever of #445 and #449 is archived second merges its delta into the editor-chrome block already in `openspec/specs`, keeping the other's items.
- [x] 3.7 `EditorLineChangeCoordinator.onText`: the text it diffs, which the model uses instead of a second copy of the buffer; no projection while the inbox has no notes for the path.
- [x] 3.5 The tray's Go to Line button, `ReviewSession.goToLine(_:)`.
- [x] 3.6 `docs/review-notes.md`.
- [ ] 3.8 Archive the change, merging its deltas, once #448's is archived: this one MODIFIES the editor-chrome block #448 changes, so it goes second.

## 4. Tests (CI, macOS; the pure ones also on Linux)

- [x] 4.1 `compute`: a work-tree note, a diff note of Unstaged, All and Branch with a `.new` end, none for Staged, none for an `.old` end, none for an outdated note or another path, one mark with a count for two notes on a line, a note found by text at another number, an anchor with fewer than two `before` lines not moved.
- [x] 4.2 The projection: an edit above (marks move down), on the noted line (hidden), below (unchanged), a line inserted and one removed above, a middle the diff budget gives up on (hidden, prefix and suffix kept), identical texts (identity).
- [x] 4.3 The model: `hiddenForEdits` while a note is hidden by an edit and not otherwise; nothing is published for an edit that changes nothing; a slow older result does not overwrite a newer one.
- [x] 4.4 Go to line: the display's `fileLine` of a note that moved, none for an outdated, unread or diff note; `goToLine` calls `openFileAtLine` with the path and the line.
- [x] 4.5 The gutter's recogniser: with a mark under the point it does not begin, beside it does; a click on a mark presses it and shows the popover's notes.
- [x] 4.6 The mark fits the gutter's inset: x = 7, width 12, ends before 20.
- [x] 4.7 Go to Line on an open tab with unsaved edits lands on the projected line.

## 5. Checks on a Mac (collected in #455)

- [ ] 5.1 The marks follow scrolling, wrapping, typing above, on and below a noted line, undo and save.
- [ ] 5.5 Return above a mark: the mark is back on its line after the recompute (about a quarter of a second after typing stops).
- [ ] 5.2 VoiceOver reads "Note on line 42" and presses the mark; the popover and its button are reachable by keyboard.
- [ ] 5.3 A click on a mark opens the notes and never the change peek (#446); a click on the change bar next to it still opens the peek.
- [ ] 5.4 "Go to Line" in the tray opens the editor at the line of a note on a file, also after the file changed.
