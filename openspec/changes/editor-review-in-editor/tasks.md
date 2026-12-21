## 1. N4: status bar controls that look pressable

- [ ] 1.1 `EditorStatusButtonStyle` (hover fill, pressed fill, none when disabled, pointing-hand cursor pushed on
  enter and popped on leave and on disappear) replacing `.buttonStyle(.plain)` on the bar, and a modifier with the
  same fill and cursor for the bar's `Menu`s. Pure parts (fill alpha by state) in a Foundation-only type.
- [ ] 1.2 Tests: the state table (hover, pressed, disabled), and that the cursor push/pop is balanced when the control
  disappears while hovered (fake cursor).

## 2. N13: Save and Add Note…

- [ ] 2.1 `EditorNoteAvailability`: a dirty file on disk is `.saveAndAdd`, an untitled one stays
  `.unavailable("Save first…")`; titles "Save and Add Note…" for the menu, palette, context menu and key.
- [ ] 2.2 The command saves through the editor's own save, then opens the composer only if the save succeeded and
  the saved text is the buffer's; otherwise it says why and keeps the edits. Tests: dirty, untitled, refused save,
  failed save, a save that changes the text.

## 3. N11: ⌥⌘V goes to the next file

- [ ] 3.1 Share `ReviewState.file(after:matching:)` as the one function (no copy in the editor).
- [ ] 3.2 `EditorViewedModel`/`EditorReviewCommands`: ⌥⌘V marks (if not viewed) and asks the worktree's
  `ReviewSession` (`ReviewSessions.session(for:spaceRoot:)`) for the next file that is not viewed and openable;
  asks it for one read first when it has none; opens the file at its first change in the same pane; skips deleted
  files; at the last file only marks and says so. Does not touch `WorkspaceFiles+Review.swift` or `ReviewWorkTree*`.
- [ ] 3.3 Availability: off while dirty ("Save first") and when there is nothing to mark and nowhere to go; an
  already viewed file still goes to the next one.
- [ ] 3.4 Tests with a fake session list: the same next file as Review's command for the same list and viewed set
  (including a viewed file between, a deleted next file, the last file, an already viewed file, a session that has
  read nothing), and the key is served by the focused editor only.
- [ ] 3.5 Update `ReviewCommand.shortcut`'s comment, `EditorReviewCommands`' header and the "(in the editor it only
  marks the file: #450)" lines of `docs/review-shortcuts.md`.

## 4. N12: send the notes from the editor

- [ ] 4.1 `ContentCommands.reviewNoteContext(for:)` is what the editor gives the worktree's `ReviewSession` as
  `noteContext` (the tab keeps setting its own); the editor chrome context carries a `sendNotes` entry that calls
  `ReviewSession.sendNotes`, `copyNotes` and the target refresh, never a second path.
- [ ] 4.2 The notes item opens a popover (count, "Send to <agent>", "Copy", "Open in Review" as the default button,
  the last send's status line, the unsaved-edits remark) and the "Send Notes to Agent…" command opens it; the item
  stays out of the status bar when there are no notes. Accessibility labels and the announcement of the result as
  in the tray.
- [ ] 4.3 Tests: the pasted message equals the tray's for the same notes; a changed target sends nothing; no agent
  disables Send and keeps Copy; notes leave the inbox only when pasted; a never-shown Review; a dirty buffer allows a
  send. Use the fakes of `ReviewNoteDelivery`'s tests.

## 5. N18: keys for Show Change and Revert Change

- [ ] 5.1 `EditorCommand.revertChange` (the peek's revert on the caret's change; unstaged hunk of an editable source;
  buffer only, undoable), `showChange` ⌃⌘P and `revertChange` ⌃⌘⌫, in `editorDecides` and `needsSource`, in the
  editor's menu and palette.
- [ ] 5.2 A test over `EditorCommand` and `ReviewCommand` shortcuts: no duplicates, none in the list of macOS keys
  the design names, none in `HerdrKeyChord.editorOwned`; and the menu test that every command is listed once.
- [ ] 5.3 Document both keys in `docs/review-shortcuts.md` and `docs/editor.md` ("Where a key applies" included).

## 6. N10: the unseen-change ring in the gutter

- [ ] 6.1 Pure: `EditorUnseenMarks` (hunk identity by new-side text hash and occurrence index; which hunks are seen
  given the caret; the line each ring takes given note-mark lines; hidden while dirty). Foundation only.
- [ ] 6.2 The ring view in the gutter's margin beside the note marks (x 10-16, clear of the bars), refreshed with the
  unseen hunks and the selection; accessibility element, no click.
- [ ] 6.3 Tests: seen by caret, not by scrolling, identity across text moving above, a reload that changes the hunk,
  note-mark precedence, no free line, dirty hides and undo restores, baseline dropped clears all.

## 7. Wiring and docs

- [ ] 7.1 Every new modifier of `WorkspaceDocumentView` goes in one `reviewInEditorHooks` group with named bindings;
  no inline `Binding(get:set:)`, no `+ (cond ? …)` chains, labelled defaults, qualified statics, `import SwiftUI`
  where SwiftUI types are read, no main-actor initializer in a default parameter.
- [ ] 7.2 Update `docs/editor.md` and `docs/review-shortcuts.md`; the Spanish/English strings follow the app's.

## 8. Validation, then archive

- [ ] 8.1 macOS CI green (the checks only it catches); the Python tooling tests that run here.
- [ ] 8.2 Mac checks listed for the user: the ⌥⌘V walk across a worktree, a send from the popover into a live agent,
  a ring after a rewrite while looking at another tab, ⌃⌘P and ⌃⌘⌫ clash-free in a terminal Space, hover and cursor
  on every bar control.
- [ ] 8.3 **Last commit:** archive this change (`openspec/changes/archive/<date>-editor-review-in-editor`) and fold
  its deltas into `openspec/specs`.
