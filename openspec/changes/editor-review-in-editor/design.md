## Context

The epic made the editor a place to read what an agent changed: git marks in the gutter, a peek, Next Change, a
viewed mark with Review's key, notes in the inbox of the worktree, a baseline and tint for changes that arrive on
disk. Six steps still send the person elsewhere (issue #481). The editor already shares objects with Review: the
worktree's `ReviewSession` (`ReviewSessions.session(for:spaceRoot:)`, one per worktree, created on demand), its note
inbox and its viewed marks. The designs below reuse them instead of copying behavior.

## Decisions

### N11: ⌥⌘V is the same command in both places (recommended over two titles)

In the editor, with its text view having the keyboard, ⌥⌘V (`ReviewCommand.markViewedAndNextFile`, titled "Mark
Viewed and Go to Next File") SHALL mark the open file viewed, if it is not, and open the next file of the worktree
that has changes and is not viewed. It SHALL NOT unmark.

- **The list is Review's.** The editor asks the worktree's `ReviewSession` for it: `state.file(after: path,
  matching: !isViewed)`, the function Review's own command uses (`markViewedAndSelectNextFile`), in the scope the
  session has (Unstaged by default, which is what a Review opened now would show). The scope is never stored, so
  there is no other list to match. No second parser and no second listing code is written; the pure function is
  shared, not copied.
- **A list that is current.** Only a visible Review tab keeps its session current (the poll and the watcher live in
  `ReviewSurfaceView`). So whenever no Review tab of that worktree is on screen, the command refreshes the session
  once, off the main thread, before it chooses; with a tab on screen it uses the list as it is. A refresh that
  fails leaves the old list and says so.
- **Availability while the list is unknown.** The menu and palette validate synchronously and the list may be
  unread or stale. The command is therefore enabled whenever the file can be marked (or is viewed already) and the
  buffer is clean, whatever the list holds, and pressing it when the walk finds nowhere to go says "No more files to
  review". It is off only for what is known: unsaved edits ("Save first"), a file Review does not list, no worktree.
- **Paths.** Review's paths are relative to the repository's top level, and the editor opens files by the path inside
  its Space. #458 (dev-2) adds ONE helper that maps top-level paths to location paths through the Space's prefix and
  fixes `openReviewFile` with it; N11 sends every next path through that helper and writes no mapping of its own.
  A Space inside the worktree (`app/` of a repository) therefore opens `app/x.swift` as `x.swift` of the Space; a
  listed file outside the Space's subfolder (`lib/y.swift` in a Space at `app/`) opens at a worktree-rooted
  location, as Review does after #458 (`ReviewRepositoryPaths.opening`). That file lands under another root in the editor,
  so its viewed mark, notes and "Open in Review" use that root: a stated limit that issue #489 fixes, not solved here.
- **Dependency and order.** The N11 code goes on top of #458 once it merges (main merged into this branch, no
  rebase); N4, N13 and N18 are written first. Nothing here touches `WorkspaceFiles+Review.swift` or
  `ReviewWorkTree*`.
- **Order and skipping.** The next file is the first after the open one, in the listing's order, that is not viewed
  and that the editor can open: a deleted file is skipped. At the last such file the command only marks and says
  "No more files to review". It opens in the same pane at the file's first change, once the gutter has read its
  changes (the move of Next Change from the top).
- **Already viewed.** Review's command on a viewed file goes to the next file; the editor's does too.
- **The session.** `ReviewSessions.session(for:spaceRoot:)` keeps whichever `spaceRoot` came first, so every
  caller goes through one helper that applies the review tab's rule (`ContentView.swift:1171`: the Space's root only
  when the Space is local, otherwise nil).
- **Why not two titles.** One key and one title mean one habit between Review and the editor, and the shared list
  costs one function and one refresh. The alternative (the editor only marks, under a title that says so) leaves the
  key meaning two things.

### N12: sending from the editor is Review's send, not a second one

The notes already wait in the worktree's inbox, which the `ReviewSession` owns. The editor sends through that
session: `ReviewSession.sendNotes()` (look again at the target, refuse and say so when it changed, resolve every
note against its own scope or the file as it is now, build the message, `ReviewNoteDelivery.deliver`: pasted into a
live agent's input, never submitted, the clipboard only as a fallback).

- **The context is the review's, not the Space's.** The editor gives the session a `ReviewNoteSendContext` built
  as the review tab builds it: `reviewNoteContext(for: document.location)` where the location is the review
  document's worktree location (`reviewLocation(root:in:)`, `ContentView.swift:1174`), NOT the editor's Space
  location. In a listed worktree the Space's location would pick the Space's agent and the tab's
  `.onChange(of: noteContext?.identity)` would not notice. The same helper that creates the session builds it.
- **Where.** The status bar's notes item ("3 notes") opens a popover: the count, "Send to <agent>", "Copy" and "Open
  in Review" (what pressing the item did before, now the default button, so a paste into an agent is never one
  Return away), and the status line of the last send. "Send Notes to Agent…" (`ReviewCommand.sendNotes`, no new
  key) is served by the editor and opens the same popover.
- **The session lives until the window closes.** A session that only the popover created (no review tab was ever
  opened) is not closed with anything: it stays in the window's `ReviewSessions` until the window closes. It holds a
  worktree's note inbox reference and a send context, nothing running, so this is accepted.
- **Live target.** The popover renders `session.noteTarget` live, never a copy taken when it opened. Opening it runs
  a full `refreshNoteTarget()`; while it is open it subscribes to `noteChanges` (the debounced store changes) and
  refreshes as the tray does. A copy taken at open could say "Send to A" while the session holds B, and the guard of
  `sendNotes` (ReviewNoteTray.swift:239-251: it compares the target at the press with the one shown) would let it
  through. With the live target, the button and the guard read the same value.
- **The rule that stays.** The notes leave the inbox only when pasted; a changed target sends nothing and says who it
  is now; delivery stays pasted and never typed.
- **Unsaved edits.** A send resolves the notes against the file on disk now, so a dirty buffer does not block it; the
  popover says "Sent notes refer to the file on disk; this tab has unsaved edits".
- **No agent.** "Send" is disabled with the tray's reason; Copy works.

### N10: a quiet ring until the change is seen

While a tab has a baseline (a change on disk not seen yet), each unseen hunk gets a small accent ring in the gutter on
its first line, the shape the tab row already uses for "Changed on disk".

- **What "seen" means.** A hunk's ring goes when a selection change after the ring appeared puts the caret in the
  hunk (a click, the keyboard, Next Change, Go to Line). A caret that was already inside the hunk at the reload, or a
  selection restored when the tab is shown, does not count: only a change after the ring is drawn. The baseline going
  by any of its existing ways clears every ring (closing the notice, View Changes closed, marking viewed, saving, the
  file returning to the baseline, closing the tab). The viewport passing over a hunk does **not** count: scrolling
  past is not reading, and #444 already decided that showing the tab is not seeing the change. A ring going does not
  touch the baseline, so "View Changes" still shows everything.
- **Which hunks.** A hunk is identified by the hash of its new-side text and the count of identical hunks before it,
  not by its line number. A **pure deletion** has no new-side text: its identity is the hash of its old side, and
  its ring goes on the line after the deletion wedge. A hunk that a later reload changes is new again.
- **Where it sits and what it yields to.** The gutter's first 20 pt are taken: git's bars at x 0-3, the deletion
  wedge to 6, note marks at 7-19, the numbers from 20. The ring is 6 pt at x 10-16 on the hunk's first line, clear of
  the bars. A note mark on the line wins: the ring moves to the hunk's next line without one, and with none there is
  no ring (the notice and the tab's ring still say it).
- **Clean buffer only.** Like the tint, the rings show while the buffer is clean; typing hides them and undoing back
  to clean restores them; saving drops the baseline.
- **Not a control, and not a note mark.** The ring's view returns nil from `hitTest` and is not an
  `EditorNoteMarkView`, so a click on it falls to the margin as before; a test shows that #446's peek coordinator
  (the click on the gutter's change strip) is unaffected. It is an accessibility element ("Changed on disk, not seen
  yet, line N").
- **Cost.** Drawn from the unseen hunks the tint already computes; no new read.

### N18: keys for Show Change and Revert Change

`EditorCommand.showChange` and a new `EditorCommand.revertChange` (the peek's Revert, on the change at the caret, an
unstaged hunk of an editable source) get default keys: **⌥⌘P** ("peek") and **⌃⌘⌫**, so the cycle is ⌃⌘↓ (next
change), ⌥⌘P (read it), ⌃⌘⌫ (revert).

- **Why not ⌃⌘P.** The text view's own handler takes ⌃⌘P as an Emacs alias of Add Cursor Above (⌥⌘↑) and ⌃⌘N as
  Add Cursor Below (`EditorMultiCursor.swift:513-515`), and those aliases live only in that handler, so a test over
  the command tables would not have seen them. The only "p" chords are ⌘P, ⇧⌘P and that alias; ⌥⌘P is free. ⌃⌘⌫ is
  checked free.
- **The peek keeps the keyboard.** Show Change opens the peek with the keyboard, so ⌃⌘⌫ would be off right after
  ⌥⌘P; the peek's Revert button takes the command's key (`EditorCommand.revertChange.shortcut`) and runs the same
  closure, so the cycle finishes where it is. ⌃⌘N stops being an alias of Add Cursor Below, since the handler took it
  before the menu's New Untitled File; ⌃⌘P stays, it clashes with nothing.
- **The aliases become a table.** `EditorKeyTable.aliases` (in `EditorMultiCursor.swift`; a top-level table, not a member of the main-actor coordinator, so tests read it) (key, modifiers, the command it stands for) is read
  by the handler and by the clash test, so an alias cannot be added without the test seeing it. The test lists every
  `EditorCommand`, `ReviewCommand` and alias key and fails on a duplicate, on a key of `HerdrKeyChord.editorOwned`
  and on a short list of macOS keys (⌃⌘Q, ⌃⌘F, ⌃⌘D, ⌃⌘Space, ⌘Space, ⌥⌘D, ⌘H, ⌘M), because
  `change-review` requires that no two commands available together share a key.
- **Revert is an edit, so a key is safe.** It changes the buffer, not the file, and ⌘Z undoes it (the peek's own rule,
  "Unsaved: ⌘S writes the file"). It applies only to an unstaged hunk of an editable source; otherwise the item is off.
- **Menus and docs.** Both in the editor's menu and the palette and in `docs/review-shortcuts.md` and
  `docs/editor.md`.

### N13: Save and Add Note…

A file with unsaved edits (not an untitled one) offers "Save and Add Note…" where it now says "Save first": the
command saves the tab through the editor's own save (its conflict checks included), announces "Saved" (VoiceOver and
the status line) and only if that succeeded and the saved text is the buffer's opens the composer on the same lines.
If the save is refused or fails, no composer opens and the editor says why. An untitled document keeps "Save first".
Outside a repository the item stays "Copy as Note…". The key (⌥⌘N) does the same.

### N4: status bar controls that look pressable

One `ButtonStyle` for the bar (replacing `.buttonStyle(.plain)`) gives an enabled button a rounded fill on hover (a
low-contrast tint of the foreground, a little more while pressed), no fill when disabled, and the pointing-hand cursor
(`NSCursor.pointingHand`, pushed on entering and popped on leaving and on disappearing, so it cannot stick). The bar's
`Menu`s take the same fill and cursor through a view modifier. Layout does not change.

### Documents that say "it only marks"

The change is made everywhere the old behavior is stated: `openspec/specs/change-review/spec.md` (the requirement
"Review commands have keys that fall through elsewhere", with a delta here), `docs/editor-viewed-marks.md`,
`docs/editor.md`, `docs/review-shortcuts.md` (the table row and the "Where a key applies" list) and the comments of
`ReviewCommand` and `EditorReviewCommands`. `CLAUDE.md` also says ⌥⌘V "only marks there" (the Diff engine and review
paragraph and the Editor shortcuts line). It is not edited by this work; the proposed text goes in the PR for the user
to confirm: "⌥⌘V marks the file viewed and goes to the next file that is not viewed, as in Review" for both places.

## Risks and trade-offs

- **N11 refreshes the session when no Review is on screen.** That costs one listing, off the main thread; on a large
  repository the command waits and says "Finding the next file…".
- **N12 changes what pressing "3 notes" does** (a popover, then Open in Review). It is one click more for the person
  who only wanted the tray, and the price of a send that names its target.
- **N10 ring and notes share 13 pt.** The precedence rule drops a ring rather than crowd a mark.
- **N11 waits for #458.** Its path helper is a dependency; until it merges only N4, N13 and N18 are written.
- **N18 keys are recommended, not discoverable by luck**: they appear in menus, the palette and the docs.
- **The editor's `WorkspaceDocumentView` body is near the type-checker's limit**: every new modifier goes in an
  `xHooks` group with named bindings, not inline.
