# review-notes Specification

## Purpose
Turn the person's remarks on a diff into text an agent can read, and deliver it to a running agent pane without sending anything the person has not checked.

## Requirements

### Requirement: Notes carry no terminal controls
Wooloo SHALL remove every C0 and C1 control character, DEL included, from a review note before it is pasted or copied, except line feed and tab, SHALL treat carriage return, carriage return plus line feed and NEL as one line feed, and SHALL show bidirectional control characters as visible escapes.
#### Scenario: A quotation that tries to end the paste
- **WHEN** a note quotes a line that contains `ESC[201~`
- **THEN** the pasted text has no ESC, so the sequence cannot end the paste, and the characters after it are text.
#### Scenario: A terminator split around its own removal
- **WHEN** a note contains `ESC[2` followed by `ESC[201~` followed by `01~`
- **THEN** no ESC is left and no terminator can form.
#### Scenario: Line breaks and tabs
- **WHEN** a note has line feeds, tabs, carriage returns, CRLF pairs and NEL
- **THEN** tabs and line feeds are kept and every carriage return, CRLF or NEL becomes one line feed.
#### Scenario: Other controls
- **WHEN** a note has NUL, BEL, DEL or a C1 control such as U+009B
- **THEN** they are removed and the text around them is unchanged.
#### Scenario: Bidirectional controls
- **WHEN** a note quotes a line with U+202E or another bidirectional control
- **THEN** it appears as the text `\u{202E}`, so the quotation cannot hide what it says.

### Requirement: Notes go only to a live agent
Wooloo SHALL paste a review note only into a pane Herdr reports as a live agent that is not waiting for an answer, and only if the note is not larger than 64 KiB.
#### Scenario: A live agent
- **WHEN** the target pane has an agent entry in the snapshot and its status is not blocked
- **THEN** wooloo delivers the note to that pane.
#### Scenario: A shell pane
- **WHEN** the target pane has no agent entry
- **THEN** wooloo sends nothing to it and copies the sanitised note to the clipboard.
#### Scenario: An agent waiting for an answer
- **WHEN** the agent's status is blocked
- **THEN** wooloo sends nothing and copies the note, and says the agent is waiting for an answer.
#### Scenario: A pane that is gone
- **WHEN** the target pane is no longer in the snapshot, or there is no target
- **THEN** wooloo sends nothing and copies the note.
#### Scenario: A note that is too large
- **WHEN** the sanitised note is larger than 64 KiB
- **THEN** wooloo sends nothing, selects nothing and copies the note, and says it is too long to paste.
#### Scenario: The agent changes while waiting
- **WHEN** after the wait the pane is no longer a live agent, is blocked, or is no longer the pane shown
- **THEN** wooloo sends nothing and copies the note.

### Requirement: A line break needs a bracketed paste
Wooloo SHALL deliver a note with a line break only when the paste will be bracketed, and a single-line note whenever it is delivered at all.
#### Scenario: A single line
- **WHEN** the note has no line break
- **THEN** it is delivered on classic Herdr and on herdr-core.
#### Scenario: Multiple lines on herdr-core
- **WHEN** the pane's terminal mode 2004 is on
- **THEN** the note is delivered as one bracketed paste.
- **WHEN** the mode is off or not yet known
- **THEN** wooloo sends nothing and copies the note, and says "Multi-line notes need bracketed paste".
#### Scenario: Multiple lines on classic Herdr
- **WHEN** Herdr reports the pane's agent as claude, codex or pi
- **THEN** the note is delivered.
- **WHEN** it reports any other agent, or none
- **THEN** wooloo sends nothing and copies the note, and says "Multi-line notes need bracketed paste".

### Requirement: Notes are pasted into a pane that is shown, in the call that accepts them
Wooloo SHALL select the target pane's Space, tab and pane, wait until a live terminal surface shows that pane, and then paste through the client endpoint without Enter, only if the paste can be written in that call.
#### Scenario: A pane in another tab or Space
- **WHEN** the agent's pane is not in the selected tab
- **THEN** wooloo selects its Space, tab and pane first, and pastes only once its surface shows the pane.
#### Scenario: The surface does not come
- **WHEN** no live surface shows the pane within three seconds
- **THEN** wooloo sends nothing and copies the note.
#### Scenario: The endpoint is not available
- **WHEN** the client endpoint is down or drops before the paste
- **THEN** wooloo does not send the note as JSON text or typed keys, and copies the note.
#### Scenario: The window loses focus between the wait and the paste
- **WHEN** the window is inactive or the terminal panel is hidden when the paste would be written
- **THEN** wooloo sends nothing, queues nothing for later, and copies the note.
#### Scenario: Typed input is still waiting
- **WHEN** keys the person typed are still waiting to be sent to the pane
- **THEN** wooloo does not send the note ahead of them: it waits for them within the same three seconds, pastes after them if they go, and copies the note if they are still waiting when the time runs out.
#### Scenario: Nothing is submitted
- **WHEN** a note is delivered
- **THEN** exactly one paste event is sent to the pane, with no Enter, key or text event, and the agent's unsent draft is left in place.

### Requirement: The clipboard is only a fallback
Wooloo SHALL write to the clipboard only when it does not paste a note, and SHALL say why.
#### Scenario: A note was pasted
- **WHEN** the paste was accepted
- **THEN** the clipboard keeps what the person had.
#### Scenario: A note was not pasted
- **WHEN** the note is not delivered for any reason above
- **THEN** the clipboard holds the sanitised note and the caller is told the reason.

### Requirement: The result is worded as a paste, not a delivery
Wooloo SHALL tell the person that a note was pasted, not that it was delivered, because it knows the connection took the paste and not that the program drew it.
#### Scenario: A note was pasted
- **WHEN** the paste was accepted
- **THEN** the message reads "Pasted into <agent>'s input; check it before sending", with the agent's name, and says nothing about delivery or sending.
#### Scenario: A note was not pasted
- **WHEN** the note went to the clipboard
- **THEN** the message gives the reason and says the note was copied to the clipboard.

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

### Requirement: Notes are marked in the diff
A note of the scope shown SHALL be marked by a bar in the margin of its last line, in the accent colour; an outdated note whose file is still in the diff SHALL be marked on the line of its side nearest where it was, in the warning colour. The review's notes button SHALL always be in the header, with the count.
#### Scenario: Two notes on a line
- **WHEN** two notes are located on the same line
- **THEN** that line has one bar and counts two notes.
#### Scenario: An outdated note
- **WHEN** a note's old line 10 no longer has its text and old line 10 is still in the diff
- **THEN** that line has the warning-coloured bar.
#### Scenario: No notes yet
- **WHEN** the review has no notes
- **THEN** the header shows the notes button with 0, and Show Notes opens the empty tray.
