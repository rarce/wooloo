# Review notes

Notes in the Review Changes tab turn a remark on some lines into text an agent can read, and paste it into the agent's input. Epic #385, issue #393; the behaviour is in `openspec/specs/review-notes/spec.md`.

## Writing a note

Add Note is on a line selection (context menu, ⌥⌘N, VoiceOver action), on a hunk header, and in the action bar of a hunk. The composer shows where the note will sit and what it quotes (up to 40 lines of 300 characters; the text you write is limited to 8 KiB). It is offered only while whitespace is not ignored, because under `-w` a patch's context is not the file's.

A note belongs to the scope it was written in (Unstaged, Staged, All, Branch), and a line number means what that scope's two sides are: Unstaged is the index and the work tree, Staged is HEAD and the staged version, All is HEAD and the work tree, Branch is the branch point and the work tree.

## Finding the lines again

A note keeps, for each end, the side, the line number, the line's text and up to two lines before it in the hunk. When the diff changes it is looked for in two steps: the same side, number and text; then the nearest line with the same text and the same two lines before it (only when two lines before were kept, so a note at the start of a hunk never lands on another hunk that starts the same). No match is "Not in this diff": the note stays, and is sent with its quotation as it was and that remark. A note that was written in another scope than the one shown says "Written in <scope>" and is not judged (notes on a file are different, see below).

## Notes on a file

A note can also be on lines of a **file in the work tree** rather than on a diff (editor epic #441, issue #447; the editor writes them from #448, see "Notes from the editor" below). It has no scope: the tray says **In the file** whichever scope is shown, never "Written in". Its place is the file's own line number, written "src/a.swift, line 42" in a message. It keeps the two lines before each end, taken from the file, and is found again in the file as it is on disk, in the same two steps as above. It is "Not in the file" only when its text is gone or the file is, never because the lines are not in a diff, and a start-of-file line is not found by its text alone. A file that is not text, is over 1,000,000 bytes or cannot be read claims nothing.

Review marks such a note in the margin only in Unstaged, All and Branch, whose new side is the work tree, on the hunk line that has the number where its last line is now (none if no hunk shows it); Staged's new side is the index, so it has no mark. The tray lists it in every scope.

The text of each noted file is read off the main thread (up to `maximumFileBytes`), kept by its content hash and read again only when the hash changes. A noted file with no change is not in the list, so its path is hashed in the same batch as the refresh and the hash comes back apart (`ReviewListing.extraHashes`); it never joins the entries, so the list, its counts and the viewed marks do not see it. At send time each such note is resolved against the file as it is then.

A noted file that is a symlink is hashed by its link text, as every work-tree hash is, but read by following the link: when only the target changes, the hash does not, and the note is not read again until the link or a refresh of the listing changes it. This is rare and left as it is.

In the file, `anchoring` is an optional key written only for these notes (a note without it is a note of a diff, as every note written by 0.5.x). The file's `version` is decided at every save over **all** worktrees' notes: 2 while any worktree has a note on a file, 1 otherwise, and `anchoring` appears only in a version 2 file.

> **Release note.** While a note on a file exists, `review-notes.json` is version 2 and a wooloo older than the one that introduced them (0.5.x) reads it as a newer file: it shows an empty inbox, for notes of diffs too, and does not write to it. Nothing is lost: the file goes back to version 1 as soon as the last note on a file is sent or deleted, and a wooloo that reads version 2 shows everything.

## Notes from the editor

With a saved file open in the editor, **Add Note…** (⌥⌘N, the Review menu, the command palette, or the right-click menu) writes a note on the selected lines (the caret's line when nothing is selected; with several cursors, the first selection; a selection that ends at the start of a line does not include it). It opens the same composer as Review, with the lines it will quote, and the note, anchored to the file as in "Notes on a file", goes to the inbox of the file's worktree: the one the Review tab of that worktree shows, found as Review spells the worktree, whichever way the file was opened. Its path is relative to the worktree, also when the Space's folder is a subfolder of it, and a file outside that folder that was opened from the Space's Review goes to that Review's inbox (the tab remembers the Review's root, #489). Sending stays in Review's tray.

- **Unsaved edits**: the command is **Save and Add Note…** (in the menu, the palette, the right-click item and ⌥⌘N). It saves the tab with the editor's own save, announces "Saved", and opens the composer on the same lines only if the save wrote exactly the text the lines were selected in; a save that asks first (the file changed on disk) or fails opens none. An untitled document still says "Save first: the agent reads the file on disk". A file that changed on disk since the editor read it makes no note and says "Reload first: the file changed on disk".
- **A file outside a Git repository** has no inbox: the command is **Copy as Note…**, the same composer with a Copy button, and the clipboard gets the text a send would paste. Nothing is stored.
- The status bar says **"3 notes"** while the file's worktree has notes (all of its notes, not only this file's); pressing it opens a popover (#481): the count, who a send goes to ("Send to Claude", the session's live target, looked at again when the popover opens and while it is open), **Copy**, and **Open in Review**, the default button, which does what pressing the item used to (opens, or shows, the Review tab of that worktree with the tray visible). Send and Copy are the tray's own (`ReviewSession.sendNotes` and `copyNotes`: the same check that the target did not change, the same message, pasted into the agent's input and never submitted, the clipboard only as a fallback), through the review's session of that worktree, so a worktree listed in the Space picks its own agent, not the Space's. "Send Notes to Agent…" opens the same popover while the editor's text has the keyboard. A buffer with unsaved edits can send: the notes resolve against the file on disk.
- A right click outside the selection puts the caret where it landed first, and a control-click opens the menu; the editor's Copy and Paste items work.
- The command is titled **Add Note…** in the Review menu, the command palette and the right-click menu, and only the right-click menu says **Copy as Note…** outside a Git repository. ⌥⌘N is the editor's only while its text has the keyboard; it is the explorer's New Folder when the explorer has it (see `review-shortcuts.md`).

## Notes in the editor's margin

An editor tab marks the lines its worktree's notes are on: a small note icon in the gutter, left of the line numbers, one per line (a digit when several notes end there). A note counts when it is in the file as saved: a note on the file that resolves (see "Notes on a file"), or a note of a diff whose scope's new side is the work tree (Unstaged, All, Branch) and whose last line is a new-side line found in the file. A note of the Staged scope, on a removed line, outdated or unread is not marked.

With unsaved edits the saved line is moved onto the buffer with the line diff the change bars use: lines the diff kept keep their mark, a line the edits removed or replaced has none and the notes item in the status bar adds an icon, "Save to see the notes on their lines". The marks follow the text 0.2 s after typing stops (the pause of the change bars' diff), and never run while the file has no notes.

Pressing a mark opens a popover with the text of its notes (the first three) and "Open in Tray". In the tray a note on a file has a "Go to Line" button that opens the editor at its line; when that file is open with unsaved edits the editor shows the line where the mark is.

## The inbox

One inbox per worktree per process, shared by every window that shows it. It is saved in `review-notes.json` beside `review-viewed.json` (`WOOLOO_SESSION_STORAGE_ROOT` moves both), at most 200 notes, file mode 0600, written after a short pause and at quit. A file that cannot be decoded is moved aside to `review-notes.json.unreadable-<UTC time>` (three newest kept) before it is written over; a file from a newer wooloo is never written over; a file that cannot be read now (not "missing") keeps the notes in memory with saving off, and is read again when the tray opens or a note is added.

## Sending

The message is built when Send is pressed, each note resolved again in its own scope, and says only what is true: the worktree, each note's place ("line 12", "line 12 of the staged version", "line 7 of HEAD", "lines 12-14 (from old 12 to new 14; …)"), the quotation (changed lines first, at most 20) and your text. It adds no instruction.

The target is the first that applies:

1. the crew role whose worktree this is: a live terminal whose `crew.tab` label is the role, on a pane of this Space, when exactly one claims it;
2. an agent whose pane is in this worktree (the innermost known one), the most recently focused first, then one that is not blocked;
3. the Space's last focused agent.

With none, Send is off and Copy puts the message on the clipboard. The button names its target; if the target changed since it was shown, Send says so and sends nothing, and the next press goes to what is shown. Another agent started in the same pane is another target too, also when the open tray or the editor's popover has already read it again: the first Send sends nothing and says so, and the next one goes to it. That is compared until the moment of the paste, and starts afresh when you pick a target or a send goes out. On herdr-core the program in front tells them apart, on classic Herdr only the kind of agent does. The paste is a bracketed paste into a pane that is shown, never Enter, through `ReviewNoteDelivery`; when the agent cannot take it the notes go to the clipboard and stay in the tray. Notes that were pasted leave the tray, and Restore Last Sent brings them back (kept in memory only).
