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
  there is no other list to match. If the session has not read its list yet (a Review that was never shown), the
  command asks it for one refresh first and waits for that read, off the main thread; no second parser and no second
  listing code is written. The same pure function is shared, not copied.
- **Order and skipping.** The next file is the first after the open one, in the listing's order, that is not viewed
  and that the editor can open: a deleted file has nothing to open and is skipped. At the last such file the command
  only marks, as in Review, and says so ("No more files to review").
- **Where it lands.** The next file opens in the editor in the same pane and Space, at its first change once the
  gutter has read its changes (the same move as Next Change from the top). Nothing is opened for a file in another
  worktree: the command stays in the worktree of the file.
- **Already viewed.** Review's command on a viewed file goes to the next file; the editor's does too (it no longer
  "does nothing"). The menu item is disabled only when there is nothing to mark and nowhere to go, or the buffer has
  unsaved edits ("Save first": the mark is of the content on disk).
- **Why not two titles.** One key and one title mean one habit for a person who steps between Review and the editor,
  and the shared list costs one function and one read. The alternative (the editor's command only marks, with a
  title that says so) was weighed and rejected: it leaves the key meaning two things.

### N12: sending from the editor is Review's send, not a second one

The notes already wait in the worktree's inbox, which the `ReviewSession` owns. The editor sends through that
session: `ReviewSession.sendNotes()` (look again at the target, refuse and say so when it changed, resolve every
note against its own scope or the file as it is now, build the message, `ReviewNoteDelivery.deliver`: pasted into a
live agent's input, never submitted, the clipboard only as a fallback). The editor gives the session what the review
tab gives it, a `ReviewNoteSendContext` built by `ContentCommands.reviewNoteContext(for:)` for the file's location;
the tab keeps setting its own when it is on screen.

- **Where.** The status bar's notes item ("3 notes") opens a small popover instead of going straight to Review:
  the count, "Send to <agent>" (named, as the tray names it), "Copy" and "Open in Review" (what pressing the item did
  before), and the status line of the last send. The command "Send Notes to Agent…" (`ReviewCommand.sendNotes`, in
  the Review menu and the palette, no new key) is served by the editor and opens the same popover, so a keyboard user
  has no extra step. "Send" never uses a key: the popover's default button is "Open in Review", because a paste into
  an agent is not to be one Return away from a glance at the target.
- **The rule that stays.** The notes leave the inbox only when pasted; the target is looked up when the popover opens
  and again on Send; a changed target sends nothing.
- **Unsaved edits.** The notes were written against the file on disk and a send resolves them against the file as it
  is on disk now (the message says what is true), so a dirty buffer does not block a send. The popover says so ("Sent
  notes refer to the file on disk; this tab has unsaved edits").
- **No agent.** "Send" is disabled with the tray's reason ("There is no agent here: use Copy"); Copy works.

### N10: a quiet ring until the change is seen

While a tab has a baseline (a change on disk not seen yet), each unseen hunk gets a small accent ring in the gutter on
its first line. It is the shape the tab row already uses for "Changed on disk" (a ring), so it reads as the same
thing.

- **What "seen" means.** A hunk's ring goes when the caret is placed in the hunk (a click, the keyboard, Next Change,
  Go to Line, the peek's jump) or when the baseline goes by any of its existing ways (closing the notice, View Changes
  closed, marking the file viewed, saving, the file returning to the baseline, closing the tab). The viewport passing
  over a hunk does **not** count: scrolling past is not reading, and #444 already decided that showing the tab is not
  seeing the change. The baseline itself is untouched by a ring going: "View Changes" still shows everything unseen
  until the baseline goes.
- **Which hunks.** A hunk is identified by the hash of its new-side text and the count of identical ones before it, not
  by its line number, so a ring that went stays gone while text above moves it, and a hunk that a later reload
  changes is new again.
- **Where it sits and what it yields to.** The gutter's first 20 pt are taken: git's change bars at x 0-3, the
  deletion wedge to 6, note marks at 7-19, the numbers from 20. The ring is 6 pt at x 10-16, vertically on the
  hunk's first line. It never touches the bars. A note mark on the line wins: the ring moves to the hunk's next line
  that has no note mark, and when every line has one there is no ring (the notice and the tab's ring still say it).
- **Clean buffer only.** Like the tint, the rings show while the buffer is clean; typing hides them (the hunks are
  lines of the saved text) and they come back when the buffer is clean again. Saving drops the baseline anyway.
- **Not a control.** The ring takes no click. It is an accessibility element ("Changed on disk, not seen yet, line
  N"); Next Change and View Changes are the ways in.
- **Cost.** Drawn from the unseen hunks the tint already computes; no new read.

### N18: keys for Show Change and Revert Change

`EditorCommand.showChange` and a new `EditorCommand.revertChange` (the peek's Revert, on the change at the caret, an
unstaged hunk of an editable source) get default keys. Recommended: **⌃⌘P** ("peek") and **⌃⌘⌫**, the pair beside
Review's ⌃⌘↓/↑ (move) and ⌘⌫ (discard), so the cycle is ⌃⌘↓ (next change), ⌃⌘P (read it), ⌃⌘⌫ (revert).

- **No clash.** Neither is in `ReviewCommand.shortcut`, `HerdrKeyChord.editorOwned` (those are ⌃ chords without ⌘),
  the other `EditorCommand` keys, the app's menus (⌃⌘N and ⌃⌘G are taken; ⌃⌘P and ⌃⌘⌫ are not), the system's (⌃⌘Q, ⌃⌘F,
  ⌃⌘D, ⌃⌘Space, ⌘Space, ⌥⌘D, ⌘H, ⌘M) or CodeEdit's text view. A test lists every shortcut of `EditorCommand` and
  `ReviewCommand` and fails on a duplicate, and on a chord of a short list of macOS ones. ⌃⌘P and ⌃⌘⌫ are in the
  editor's rows only while its text has the keyboard, like the other keyed review commands.
- **Revert is an edit, so a key is safe.** It changes the buffer, not the file, and ⌘Z undoes it (the peek's own
  rule, "Unsaved: ⌘S writes the file"). It applies only to an unstaged hunk of a source; with nothing to revert the
  menu item is off.
- **Menus and docs.** Both are in the editor's menu and the palette (they already list Show Change) and in
  `docs/review-shortcuts.md` and `docs/editor.md`.

### N13: Save and Add Note…

A file with unsaved edits (not an untitled one) offers "Save and Add Note…" where it now says "Save first": the
command saves the tab through the editor's own save (its conflict checks included), and only if that succeeds and the
saved text is the buffer's, opens the composer on the same lines. If the save is refused or fails, no composer opens
and the editor says why. An untitled document keeps "Save first" (it has no worktree). Outside a repository the item
stays "Copy as Note…" (nothing to save for). The key (⌥⌘N) does the same.

### N4: status bar controls that look pressable

One `ButtonStyle` for the bar (replacing `.buttonStyle(.plain)` on the bar) gives an enabled button a rounded fill on
hover (a low-contrast tint of the foreground, a little more while pressed), no fill when disabled, and the
pointing-hand cursor (`NSCursor.pointingHand`, pushed on entering and popped on leaving and on disappearing, so it
cannot stick). The bar's `Menu`s (syntax, indentation) take the same fill and cursor through a view modifier. Layout
does not change: the fill is a background with a few points of padding that the label already has, so no item grows
and the bar's width fits as before.

## Risks and trade-offs

- **N11 depends on a Review session that may never have been shown.** Its first read costs one listing, off the main
  thread; on a large repository the command waits and says "Finding the next file…".
- **N12 changes what pressing "3 notes" does** (a popover, then Open in Review). It is one click more for the person
  who only wanted the tray, and the price of a send that names its target.
- **N10 ring and notes share 13 pt.** The precedence rule drops a ring rather than crowd a mark.
- **N18 keys are recommended, not discoverable by luck**: they appear in menus, the palette and the docs.
- **The editor's `WorkspaceDocumentView` body is near the type-checker's limit**: every new modifier goes in an
  `xHooks` group with named bindings, not inline.
