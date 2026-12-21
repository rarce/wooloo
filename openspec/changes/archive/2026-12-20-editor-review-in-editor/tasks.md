## 1. N4: status bar controls that look pressable

- [x] 1.1 `EditorStatusButtonStyle` (hover fill, pressed fill, none when disabled, pointing-hand cursor pushed on
  enter and popped on leave and on disappear) replacing `.buttonStyle(.plain)` on the bar, and a modifier with the
  same fill and cursor for the bar's `Menu`s. Pure parts (fill alpha by state) in a Foundation-only type.
- [x] 1.2 Tests: the state table (hover, pressed, disabled), and that the cursor push/pop is balanced when the control
  disappears while hovered (fake cursor).

## 2. N13: Save and Add Note…

- [x] 2.1 `EditorNoteAvailability`: a dirty file on disk is `.saveAndAdd`, an untitled one stays
  `.unavailable("Save first…")`; titles "Save and Add Note…" for the menu, palette, context menu and key.
- [x] 2.2 The command saves through the editor's own save, announces "Saved" (VoiceOver and the status line), then
  opens the composer only if the save succeeded and the saved text is the buffer's; otherwise it says why and keeps
  the edits. Tests: dirty, untitled and the save-then-note rule (`EditorNoteSave`); the refused and failed saves are
  the store's own paths (`onSaved` runs only on success), left to the Mac check.

## 3. N11: ⌥⌘V goes to the next file (after #458 merges; main merged into the branch, no rebase)

- [x] 3.0 One helper in `ContentCommands`/`ContentView` that returns the worktree's `ReviewSession` with the review
  tab's `spaceRoot` rule (the Space's root only when the Space is local, else nil) and its `ReviewNoteSendContext`
  for the review document's worktree location (`reviewLocation(root:in:)`); the review tab and the editor both use it.
- [x] 3.1 Share `ReviewState.file(after:matching:)` as the one function (no copy in the editor).
- [x] 3.2 `EditorViewedModel`/`EditorReviewCommands`: ⌥⌘V marks (if not viewed) and chooses the next file that is not
  viewed and openable from the worktree's session; when no Review tab of that worktree is on screen it refreshes the
  session once first, off the main thread; maps the path with #458's helper (no mapping of its own); opens it at its
  first change in the same pane; skips deleted files; at the last file only marks. Does not touch
  `WorkspaceFiles+Review.swift` or `ReviewWorkTree*`.
- [x] 3.3 Availability is synchronous and does not wait for the list: on whenever the file can be marked or is viewed
  and the buffer is clean, off for "Save first", no worktree or a file Review does not list. A press that finds nowhere
  to go says "No more files to review".
- [x] 3.4 Tests with a fake session list: the same next file as Review's command for the same list and viewed set
  (a viewed file between, a deleted next file, the last file, an already viewed file, a session that has read
  nothing, a stale list refreshed when no tab is on screen and used as is when one is), a Space inside the worktree
  (`app/`), a listed file outside the Space (`lib/y.swift`), one session for the editor and the tab whoever asked
  first, and the key served by the focused editor only.
- [x] 3.5 Everything that says "it only marks" (R4): the comments of `ReviewCommand.shortcut` and
  `EditorReviewCommands`; `openspec/specs/change-review/spec.md:306` (the delta of this change);
  `docs/editor-viewed-marks.md:8`; `docs/editor.md:96`; `docs/review-shortcuts.md:15` (the table row) and `:27`
  (the list of what the editor serves). `CLAUDE.md:70` says it too (and the Editor shortcuts line): not edited by this commit: the wording ("⌥⌘V marks the file viewed and goes to the next file that is not viewed, as in Review") waits for the user to confirm it to the editor session itself;
  the proposed text goes in the PR for the user to confirm.

## 4. N12: send the notes from the editor

- [x] 4.1 The editor chrome context carries a `sendNotes` entry that calls the session's `sendNotes`, `copyNotes` and
  `refreshNoteTarget`, never a second path; the session's `noteContext` is the one of task 3.0 (the review
  document's worktree location, not the Space's).
- [x] 4.2 The notes item opens a popover (count, "Send to <agent>" rendered from `session.noteTarget` live, "Copy",
  "Open in Review" as the default button, the last send's status line, the unsaved-edits remark); it runs a full
  `refreshNoteTarget()` when it opens and subscribes to `noteChanges` while open; "Send Notes to Agent…" opens it.
  The item stays out of the status bar when there are no notes. Accessibility labels and the announcement of the
  result as in the tray.
- [x] 4.3 (the text, target-line and item rules, and the helper in `ContentCommandsTests`; the send, copy and refresh paths are the session's own, covered by the tray's tests; the popover is left to the Mac check) Tests: the pasted message equals the tray's for the same notes; a changed target sends nothing; the button
  follows a target that changes while the popover is open; a listed worktree picks its own agent and the Space's is
  not used; no agent disables Send and keeps Copy; notes leave the inbox only when pasted; a never-shown Review; a
  dirty buffer allows a send. Use the fakes of `ReviewNoteDelivery`'s tests.

## 5. N18: keys for Show Change and Revert Change

- [x] 5.1 `EditorCommand.revertChange` (the peek's revert on the caret's change; unstaged hunk of an editable source;
  buffer only, undoable), `showChange` ⌥⌘P and `revertChange` ⌃⌘⌫, in `editorDecides` and `needsSource`, in the
  editor's menu and palette.
- [x] 5.2 `EditorKeyTable.aliases` (in `EditorMultiCursor.swift`; a top-level table, not a member of the main-actor coordinator, so tests read it): the Emacs aliases (⌃⌘P above, ~~⌃⌘N below~~ (dropped: it is New Untitled File), ⌃⌘G and ⌃⌘D previous occurrence)
  as one table that the handler (`EditorMultiCursor.swift:505-520`) and the test read. The clash test lists every
  `EditorCommand`, `ReviewCommand` and alias key and fails on a duplicate, on a key of `HerdrKeyChord.editorOwned`
  and on the macOS keys the design names; and the menu test that every command is listed once.
- [x] 5.3 Document both keys in `docs/review-shortcuts.md` and `docs/editor.md` ("Where a key applies" included).

## 6. N10: the unseen-change ring in the gutter

- [x] 6.1 Pure: `EditorUnseenMarks` (hunk identity by new-side text hash and occurrence index, by the old side's hash
  for a pure deletion; seen only by a selection change after the ring appeared; the line each ring takes given
  note-mark lines, and the line after the wedge for a deletion; hidden while dirty). Foundation only.
- [x] 6.2 The ring view in the gutter's margin beside the note marks (x 10-16, clear of the bars), refreshed with the
  unseen hunks and the selection; `hitTest` returns nil, it is not an `EditorNoteMarkView`; accessibility element.
- [~] 6.3 (the pure rules and the ring view are tested; the editor-hosted cases, scrolling, a restored selection and the peek's click on a line with a ring are left to the Mac check) Tests: seen by a later caret move, not by scrolling, not by a caret already inside at the reload or a
  restored selection, identity across text moving above, a deletion hunk, a reload that changes the hunk, note-mark
  precedence, no free line, dirty hides and undo restores, baseline dropped clears all, and #446's peek coordinator
  still takes a click on the change strip of a line with a ring.

## 7. Wiring and docs

- [ ] 7.1 Every new modifier of `WorkspaceDocumentView` goes in one `reviewInEditorHooks` group with named bindings;
  no inline `Binding(get:set:)`, no `+ (cond ? …)` chains, labelled defaults, qualified statics, `import SwiftUI`
  where SwiftUI types are read, no main-actor initializer in a default parameter.
- [ ] 7.2 Update `docs/editor.md`, `docs/editor-viewed-marks.md` and `docs/review-shortcuts.md` as 3.5 and 5.3 list; the strings follow the app's.

## 8. Validation, then archive

- [ ] 8.1 macOS CI green (the checks only it catches); the Python tooling tests that run here.
- [ ] 8.2 Mac checks listed for the user (also: send the last note, add a new one, and check that the popover does not
  open by itself; "Send Notes to Agent…" from the palette, while it is being dismissed; the popover over an SSH file;
  the ring's position next to git's bar and a note mark; VoiceOver reading a ring; a peek opened without focus (`takesFocus` false), where ⌃⌘⌫ reverts the change under the caret, which may not be the one in the peek: check that this reads correctly; re-recorded editor-* and main-window-editor snapshots: the rings at x 10–16 next to git's bar, and the disabled items dimmed but readable): the ⌥⌘V walk across a worktree, a send from the popover into a live agent,
  a ring after a rewrite while looking at another tab, ⌥⌘P and ⌃⌘⌫ clash-free in a terminal Space, hover and cursor
  on every bar control.
- [x] 8.3 **Last commit:** archive this change (`openspec/changes/archive/<date>-editor-review-in-editor`) and fold
  its deltas into `openspec/specs`.
