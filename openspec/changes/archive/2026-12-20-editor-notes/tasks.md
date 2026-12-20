## 1. Pure rules (Foundation only, also tested on Linux)

- [x] 1.1 `EditorNoteSelection.lines(in:range:)`: the first and last line (1-based, as `ReviewNoteWorkTree.lines` counts them) of a UTF-16 range, the caret's line for an empty range, not the line a selection ends at the start of, cut to the text; nil for an empty file.
- [x] 1.2 `EditorNoteAvailability.of(_:worktree:)`: the table of design 3, with the reason text.
- [x] 1.3 `EditorNoteCopy.text(for:label:)`: a note's message as a send would paste it, sanitised.

## 2. The model and the interface

- [x] 2.1 `EditorNoteModel` (main actor): the cached worktree, `begin(_:)` (resolve, make, present), `add(text:)` into the inbox, copy outside Git, `cancel()`, the announcements; the resolver, the inboxes and the pasteboard are injected.
- [x] 2.2 `EditorHostActions`: `worktreeOfFile` (`(String) async -> EditorWorktree.Resolved?`) and `onOpenNotes`; `ContentView` fills them (the former with `EditorWorktree.worktree(ofFile:at:)` as it is, the latter through `openReview(root:showingNotes:)`).
- [x] 2.3 `WorkspaceDocumentView`: the model, the registration of `.addNote` on the review target with its availability and `invalidate()` calls, the sheet with `ReviewNoteComposer`.
- [x] 2.4 `EditorStatusBar`: `notesItem` in the leading list, `EditorChromeContext` carries the inbox and the opener; `EditorNotesItem` observes the inbox.
- [x] 2.5 `ReviewSession.showsNotesOnAppear` and the surface that honours it; `ContentCommands.openReview(root:showingNotes:)`.
- [x] 2.6 `ReviewNoteComposer.addTitle`.
- [x] 2.7 `TextView.additionalMenuItems`, the caret move on a right click outside the selection, control-click and the Copy/Paste fix in the vendored menu, `PATCHES.md` and `README.md`, and `EditorNotesMenuCoordinator`.
- [x] 2.9 `EditorKeyboardFocus`: whether the editor's text view has the keyboard (a vendor hook on first-responder changes); a key applies only then, and the registration invalidates the menu when it changes. #445 reuses it.
- [x] 2.8 The file changed on disk: the command compares the document's version with the disk's (`EditorHostActions.diskVersion`) and refuses.

## 3. Tests (CI, macOS; the pure ones also on Linux)

- [x] 3.1 Selection lines: a caret, a range inside a line, a whole-line selection (ends at the next line's start), several lines, the last line with and without a final newline, an empty file, a range past the end, emoji (UTF-16).
- [x] 3.2 Availability: clean in a worktree and not yet resolved → inbox; outside Git → copy; dirty → unavailable with the reason; untitled; empty file; the source not shown.
- [x] 3.3 Copy text: the header, the numbered place "path, line N", the quotation, the text, no scope named; sanitised.
- [x] 3.4 Model: a confirmed note is in the inbox that a `ReviewSession` of the same worktree observes (`===`), including when the editor's root is spelled with a trailing slash; a refused add keeps the composer with its message; outside Git the clipboard gets the text and the inbox nothing; a nil resolution is "outside Git"; a too-long line says so; cancel adds nothing.
- [x] 3.5 The registration on the review target, the sheet and `showsNotesOnAppear` live in views: a Mac check (5.1, 5.3), not a unit test.
- [x] 3.6 A file changed on disk, or gone, makes no note and says "Reload first"; one that is the same, or cannot be read, is noted.
- [x] 3.7 The status item: hidden with no notes, "1 note" and "3 notes", follows the inbox.

## 4. Docs

- [x] 4.1 `docs/review-notes.md`: writing a note from the editor, Copy as Note, the count.
- [x] 4.2 Archive the change; its delta is merged into `review-notes`, `editor-chrome` and `change-review` (the key's requirement).

## 5. Checks on a Mac (collected in #455)

- [ ] 5.1 ⌥⌘N in the editor opens the composer and types nothing; in Review it still adds a note; the Review menu item is enabled with an editor focused.
- [ ] 5.2 The right-click menu has the item, disabled with a dirty buffer and the reason as its tooltip, and "Copy as Note…" outside Git. Right-clicking a line away from the caret notes that line; a click inside the selection keeps it; Control-click opens the menu; the note is on the line clicked even when the editor's own cursor binding has not caught up yet; right-click Copy copies and Paste pastes (and neither undoes).
- [ ] 5.6 The explorer tree has the keyboard while the editor is the panel last clicked: ⌥⌘N creates a folder and Add Note… is not offered; clicking into the text makes it the editor's again.
- [ ] 5.4 A file edited by something else after the editor read it: Add Note… says "Reload first: the file changed on disk" and adds nothing.
- [ ] 5.5 A Space whose root is a subfolder of its worktree: a note from the editor is in the Review tab's tray with its path relative to the worktree.
- [ ] 5.3 "3 notes" opens the Review tab of that worktree, not a second one, with the tray visible; a note written in the editor is in it and is sent to the agent of that worktree, locally and over SSH.
