## ADDED Requirements

### Requirement: A note is anchored to the lines it is about
Wooloo SHALL keep, with each review note, the worktree, the path, the scope it was written in, the side and number of its first and last line, the text of those lines with the up to two lines before each, and the quoted lines as the person saw them, and SHALL NOT change the quotation afterwards.
#### Scenario: A line
- **WHEN** a note is added on one line of the diff
- **THEN** it is a line note: its start and end are that line, and its quotation is that line with its mark.
#### Scenario: A range
- **WHEN** a note is added on several selected lines of one file
- **THEN** it is a range note anchored at its first and its last line, each on its own side (a removed line on the old side, any other on the new side), quoted in patch order.
#### Scenario: A hunk
- **WHEN** a note is added on a hunk
- **THEN** it is a hunk note anchored at the hunk's first and last changed line and quoting the hunk's lines, context included.
#### Scenario: The quotation stays
- **WHEN** the lines change after the note was written
- **THEN** the quotation is still the lines as they were.

### Requirement: Notes find their lines again and say when they cannot
Wooloo SHALL find a note's lines only in a diff of the scope the note was written in, by their number and text or by their text and the lines before them and never by their text alone, SHALL call a note outdated when its lines are not in such a diff whose patch for that file is loaded, and SHALL say which scope a note was written in when another scope is shown.
#### Scenario: A line moved
- **WHEN** lines are added above a noted line
- **THEN** the note is located at the line's new number.
#### Scenario: A line edited or removed
- **WHEN** the noted line's text changes, or the line is gone
- **THEN** the note is outdated.
#### Scenario: Other lines with the same text
- **WHEN** a note is on a `}` whose line is removed and other `}` lines remain that do not have the same lines before them
- **THEN** the note is outdated, not placed on another `}`.
#### Scenario: A range with an edited inside
- **WHEN** the first and last lines of a range are found and a line between them changed
- **THEN** the note is located, and its quotation is unchanged.
#### Scenario: The patch is not loaded
- **WHEN** the diff has no hunks yet for the note's file
- **THEN** the note is neither located nor outdated.
#### Scenario: Another scope is shown
- **WHEN** a note written in Unstaged is in the inbox and the Staged view is shown
- **THEN** the tray says "Written in Unstaged" and says nothing about the note's lines; staging a hunk does not make a note outdated in the Staged view.
#### Scenario: Whitespace is ignored
- **WHEN** the diff shown ignores whitespace
- **THEN** notes are not resolved against it, and show no state.
#### Scenario: Nothing is removed
- **WHEN** a note is outdated
- **THEN** it stays in the inbox and can be sent with its original quotation.

### Requirement: Notes wait in an inbox per worktree
Wooloo SHALL keep the notes of a worktree, in the order they were written, until they are sent or deleted, save them in `review-notes.json` beside the viewed marks, and keep every worktree's notes apart.
#### Scenario: Notes survive a restart
- **WHEN** notes were added to a worktree and the app is opened again
- **THEN** the same notes are in that worktree's inbox.
#### Scenario: Another worktree
- **WHEN** a note is added in one worktree
- **THEN** another worktree's inbox, on this machine or another, does not have it, and saving one worktree leaves the others as they were.
#### Scenario: The storage root
- **WHEN** `WOOLOO_SESSION_STORAGE_ROOT` is set
- **THEN** the notes are read from and written to that folder, and the real notes are not touched.
#### Scenario: The file
- **WHEN** notes are saved
- **THEN** the write happens off the main thread on one serial queue, waiting writes for the same worktree are coalesced to the last, the file is replaced atomically with mode 0600, and a file that does not decode counts as empty.
#### Scenario: Two windows
- **WHEN** two review tabs, in one window or two, are on the same worktree and each adds a note
- **THEN** both notes are in the inbox, and in the file after saving.
#### Scenario: An unreadable file
- **WHEN** the file does not decode and a note is saved
- **THEN** the file is first moved to `review-notes.json.unreadable-<UTC time>` with mode 0600, the three newest of those are kept, and the move is logged.
#### Scenario: A newer file
- **WHEN** the file says it was written by a newer version
- **THEN** the inbox is empty and the file is not overwritten.
#### Scenario: Limits
- **WHEN** a note's text is over 8 KiB, its quotation over 40 lines or a line over 300 characters, or the inbox has 200 notes
- **THEN** the text is not accepted past the limit, the quotation is cut with `…`, and a note is not added to a full inbox, with a message that says so.

### Requirement: Add Note works on a line, a range or a hunk
Wooloo SHALL offer Add Note… for the selected lines of one file and for a hunk, open a composer that shows the quotation, and add the note only when the person confirms with text.
#### Scenario: A selection
- **WHEN** lines of one file are selected and Add Note… is chosen from the menu, the palette or the shortcut
- **THEN** the composer opens with the quotation and a focused text field.
#### Scenario: Whitespace is ignored
- **WHEN** the diff ignores whitespace
- **THEN** Add Note… is unavailable with the reason "Hunk and line actions are off while whitespace is ignored".
#### Scenario: Nothing selected
- **WHEN** no line is selected
- **THEN** Add Note… is unavailable.
#### Scenario: A hunk
- **WHEN** the table's own actions ask for a note on a hunk
- **THEN** the composer opens with that hunk's quotation.
#### Scenario: Cancel and empty text
- **WHEN** the person cancels, or the text is empty
- **THEN** no note is added; nothing is sent in either case.

### Requirement: The notes become one message that says only what is true
Wooloo SHALL build the message from the chosen notes in order, each with its place, its quotation and the person's text, SHALL resolve each note again in the scope it was written in when the message is made, and SHALL say that lines are not in the diff any more only when that resolution does not find them.
#### Scenario: The message
- **WHEN** two notes are chosen
- **THEN** the message starts with a line naming the worktree and the count, and each note is numbered, with its place, the quotation with `> ` and the line's mark, and the text as written, with a blank line after.
#### Scenario: What a number refers to
- **WHEN** a note's place is given
- **THEN** a line of the work tree is "line 12", the new side of Staged "line 12 of the staged version", and an old side "line 7 of HEAD", "of the index" or "of the branch point" according to the scope.
#### Scenario: A mixed range
- **WHEN** a range runs from a removed line to an added one
- **THEN** its place reads "lines 12-14 (from old 12 to new 14; old is HEAD, new is the work tree)" with the names of the two sides in its scope.
#### Scenario: Written in another scope
- **WHEN** a note written in Unstaged is sent while the Staged view is shown, and its lines are still unstaged
- **THEN** it is located in Unstaged, its numbers are those of the index and the work tree, and the message does not say its lines are gone.
#### Scenario: An outdated note
- **WHEN** the note's own scope, read now, does not have its lines
- **THEN** its place is the original one and the message says its lines are not in the diff any more, quoted as they were.
#### Scenario: A scope that cannot be read
- **WHEN** the note's scope cannot be read
- **THEN** the place is the original one and the message says nothing about whether the lines remain.
#### Scenario: A long quotation
- **WHEN** a note quotes more than 20 lines
- **THEN** the first 20 are quoted and a last line says how many more there are; a quoted line over 300 characters is cut with `…`.
#### Scenario: Control characters
- **WHEN** a quoted line has `ESC[201~` or a bidirectional control
- **THEN** the pasted or copied message has no ESC and shows the bidirectional control as a visible escape.
#### Scenario: No instruction
- **WHEN** a message is built
- **THEN** it contains the header, the notes and nothing else.

### Requirement: The notes go to the worktree's agent by default
Wooloo SHALL choose the agent for a send, against the live snapshot, in this order: the crew role whose worktree is the reviewed one, found by the crew's own record of the role's terminal; the agent whose pane is in that worktree; the last agent that had focus in the Space. It SHALL show who it is, and SHALL let the person pick another live agent of the Space for that send.
#### Scenario: A crew role
- **WHEN** the worktree is a crew role's and a live terminal of the Space is labelled `crew.tab` with that role
- **THEN** that terminal's pane is the target, even when another agent's pane is in the same worktree, and an agent merely named like the role on another pane does not take its place.
#### Scenario: A role that cannot be found
- **WHEN** the role has no live terminal, or two terminals claim it, or the backend has no crew
- **THEN** the next rule applies.
#### Scenario: An agent in the worktree
- **WHEN** no role matches and an agent's pane has its cwd in the worktree
- **THEN** that agent is the target; a pane in a nested worktree belongs to the nested one; with several the one that had focus last, else one not waiting for an answer, else the first.
#### Scenario: The last focused agent
- **WHEN** no pane is in the worktree
- **THEN** the target is the agent of the Space that had focus most recently and still exists.
#### Scenario: Focus is remembered once
- **WHEN** a pane is selected through any of the store's paths, or a snapshot reports a different focused pane
- **THEN** it is recorded as the most recent; a snapshot that repeats the same focused pane does not change the order.
#### Scenario: Another server
- **WHEN** the store connects to a session, or its snapshot is lost because the server stopped or the connection failed
- **THEN** the focus history is cleared, so a pane id the new server reuses does not inherit focus.
#### Scenario: No agent
- **WHEN** the Space has no agent
- **THEN** the tray says so and Send copies the message to the clipboard.
#### Scenario: Chosen again
- **WHEN** an agent exits or another starts between writing a note and sending
- **THEN** the target is chosen from the snapshot at the time of sending.
#### Scenario: Another agent for one send
- **WHEN** the person picks another agent from the target's menu
- **THEN** that send goes to it and the default is not changed.

### Requirement: Sending is a paste into the agent, the notes leave only when it is pasted
Wooloo SHALL send notes only through the delivery of this capability, only when the person presses Send, with no Enter, Escape or key, and SHALL remove the sent notes from the inbox only when the paste was accepted.
#### Scenario: Pasted
- **WHEN** the paste is accepted
- **THEN** exactly the notes that were in the message are removed from the inbox, whatever else was added meanwhile, the clipboard is not touched, and the message says they were pasted into the agent's input and to check them.
#### Scenario: One send at a time
- **WHEN** a send is under way
- **THEN** Send, Copy and every change to the inbox from the tray are unavailable until its outcome arrives, so a second press cannot start a second send.
#### Scenario: Restoring the last sent
- **WHEN** notes were pasted and the person chooses Restore Last Sent in the same session
- **THEN** those notes are back in the inbox in their original order and the batch is cleared; a later pasted send replaces the batch, and quitting drops it.
#### Scenario: Not pasted
- **WHEN** delivery falls back to the clipboard for any of its reasons
- **THEN** the notes stay in the inbox, the clipboard has the message, and the reason is shown.
#### Scenario: Copy
- **WHEN** the person chooses Copy
- **THEN** the sanitised message is on the clipboard, the notes stay, and no terminal is written to.
#### Scenario: The terminal is shown
- **WHEN** the person sends from the review tab
- **THEN** the terminal is shown before the paste, because notes are pasted only into a pane that is shown, and the person sees where it went.
#### Scenario: Nothing by itself
- **WHEN** a note is added, edited, found again, found outdated or saved
- **THEN** nothing is sent and the clipboard is not written.
