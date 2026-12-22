## Why

Issue 5 (#393) of the diff-review epic (#385, decision D9). A person reviewing what an agent changed wants to say "this line is wrong, do it like that" on the line itself, collect several remarks, and hand them to the agent that wrote the change, without leaving wooloo and without anything being sent by itself. #387 made the last step safe (`ReviewNoteDelivery`: a paste into a live agent's input, never Enter, with the clipboard as the fallback). What is missing is everything before it: writing a note on a line, a range or a hunk; keeping it attached to those lines while the agent keeps editing; keeping the notes of a worktree until they are sent or deleted; choosing the agent that gets them; and the message they become.

## What Changes

- **Notes and anchors** (`ReviewNoteAnchors.swift`, Foundation only): a `ReviewNote` is anchored to a worktree, a path, the quoted lines and the context around them, with the `DiffAnchor` that #386 made for finding a line again in a later diff. A note records the scope it was written in and is found again only in a diff of that scope; when its lines are not there it is *outdated* and can still be sent with its original quotation. A line is found only by its number and text, or by its text and the lines before it, never by its text alone.
- **Inbox** (`ReviewNoteModel.swift`): one inbox per worktree per process, shared by every window's session, kept in `review-notes.json` next to `review-viewed.json`, honouring `WOOLOO_SESSION_STORAGE_ROOT`, written off the main thread through one serial queue, atomically and readable by the user only; an unreadable file is moved aside before it is overwritten.
- **Message** (`ReviewNoteFormat.swift`, Foundation only): the notes of an inbox become one text, each with its place (which version of the file its number refers to), its quotation and the person's words, built from each note resolved again in its own scope at send time.
- **Target** (`ReviewNoteModel.swift`): the agent that gets the notes by default is the crew role whose worktree is this one, else the agent whose pane is in this worktree, else the Space's last focused agent; chosen again at send time against the live snapshot, and changeable for one send.
- **Delivery**: only through `ReviewNoteDelivery.deliver` (#387). The clipboard holds the note only when it was not pasted, or when the person chooses Copy. Nothing presses Enter or Escape.
- **Surface** (`ReviewNoteTray.swift` and the existing `review_add_note`, `review_send_notes`, `review_show_notes` commands): Add Note… on the selected lines or on a hunk, a notes tray with the target, Send, Copy and delete, and the count in the review header.
- `HerdrStore` remembers, per Space, the panes that had focus last, which the last rule of the target needs (a few lines in `HerdrConnection.swift`), and forgets them when it connects to another server.
- Sending is single-flight and removes exactly the notes it sent, only when pasted; the last sent batch can be restored for the session.
- Not in this change: a marker on the noted lines inside the table (the table's rows and gutter are #388's and #392's), notes in the document diff view (it has no actions), and any reply or conversation with the agent.

## Capabilities

### Modified Capabilities

- `review-notes`: adds the notes themselves, their anchoring, inbox, target and message to what #387 promoted (the safe delivery).

## Impact

New content in the files the epic reserved: `ReviewNoteAnchors.swift`, `ReviewNoteFormat.swift`, `ReviewNoteModel.swift`, `ReviewNoteTray.swift`, `ReviewNotesTests.swift`; no `project.pbxproj` change is planned. Small additive edits in shared files: `ReviewSurfaceView.swift` (the session owns an inbox; the commands become available; one modifier shows the tray), `ContentView.swift` and `ContentCommands.swift` (what the review needs from the window: the target's inputs, and "show the terminal, then deliver"), `HerdrConnection.swift` (pane focus history). `DiffActionBar` and the table's context menu, which #392 is changing, are not touched: see design 7. The Mac checks (a real Claude Code, a crew role and a Space with no crew) are in `tasks.md`.
