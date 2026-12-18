# Review notes

Notes in the Review Changes tab turn a remark on some lines into text an agent can read, and paste it into the agent's input. Epic #385, issue #393; the behaviour is in `openspec/specs/review-notes/spec.md`.

## Writing a note

Add Note is on a line selection (context menu, ⌥⌘N, VoiceOver action), on a hunk header, and in the action bar of a hunk. The composer shows where the note will sit and what it quotes (up to 40 lines of 300 characters; the text you write is limited to 8 KiB). It is offered only while whitespace is not ignored, because under `-w` a patch's context is not the file's.

A note belongs to the scope it was written in (Unstaged, Staged, All, Branch), and a line number means what that scope's two sides are: Unstaged is the index and the work tree, Staged is HEAD and the staged version, All is HEAD and the work tree, Branch is the branch point and the work tree.

## Finding the lines again

A note keeps, for each end, the side, the line number, the line's text and up to two lines before it in the hunk. When the diff changes it is looked for in two steps: the same side, number and text; then the nearest line with the same text and the same two lines before it (only when two lines before were kept, so a note at the start of a hunk never lands on another hunk that starts the same). No match is "Not in this diff": the note stays, and is sent with its quotation as it was and that remark. A note that was written in another scope than the one shown says "Written in <scope>" and is not judged.

## The inbox

One inbox per worktree per process, shared by every window that shows it. It is saved in `review-notes.json` beside `review-viewed.json` (`WOOLOO_SESSION_STORAGE_ROOT` moves both), at most 200 notes, file mode 0600, written after a short pause and at quit. A file that cannot be decoded is moved aside to `review-notes.json.unreadable-<UTC time>` (three newest kept) before it is written over; a file from a newer wooloo is never written over; a file that cannot be read now (not "missing") keeps the notes in memory with saving off, and is read again when the tray opens or a note is added.

## Sending

The message is built when Send is pressed, each note resolved again in its own scope, and says only what is true: the worktree, each note's place ("line 12", "line 12 of the staged version", "line 7 of HEAD", "lines 12-14 (from old 12 to new 14; …)"), the quotation (changed lines first, at most 20) and your text. It adds no instruction.

The target is the first that applies:

1. the crew role whose worktree this is: a live terminal whose `crew.tab` label is the role, on a pane of this Space, when exactly one claims it;
2. an agent whose pane is in this worktree (the innermost known one), the most recently focused first, then one that is not blocked;
3. the Space's last focused agent.

With none, Send is off and Copy puts the message on the clipboard. The button names its target; if the target changed since it was shown, Send says so and sends nothing, and the next press goes to what is shown. The paste is a bracketed paste into a pane that is shown, never Enter, through `ReviewNoteDelivery`; when the agent cannot take it the notes go to the clipboard and stay in the tray. Notes that were pasted leave the tray, and Restore Last Sent brings them back (kept in memory only).
