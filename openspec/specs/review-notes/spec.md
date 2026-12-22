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
Wooloo SHALL keep, with each review note, the worktree, the path, how it is anchored (to a diff, as before, or to the file in the work tree), the scope it was written in, the side and number of its first and last line, the text of those lines with the up to two lines before each, and the quoted lines as the person saw them, and SHALL NOT change the quotation afterwards. A note anchored to the work tree SHALL be scope All, a line or range note, on the new side at both ends, with its quoted lines marked as context and its path relative to the worktree; a note with no anchoring recorded SHALL be a note of a diff.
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
#### Scenario: A note on the file
- **WHEN** a note is made on lines 10 to 12 of `src/a.swift` from the file's text
- **THEN** it is anchored to the work tree, a range note of scope All with both ends on the new side, line numbers 10 and 12 each with the up to two lines before it in the file, a quotation of three lines each marked `" "`, and the path `src/a.swift`.
#### Scenario: The anchoring is only recorded for the file
- **WHEN** a note of a diff is saved and read again, and when a note anchored to the work tree is
- **THEN** the first has no anchoring in the file and reads back as a note of a diff, and the second records it and reads back anchored to the work tree; a note saved by an earlier wooloo, which has no anchoring, is a note of a diff.
#### Scenario: The scopes are the same four
- **WHEN** a note is anchored to the work tree
- **THEN** the scope picker, the scopes and what each side of each scope means do not change.
#### Scenario: A line that is too long
- **WHEN** a note is made whose first or last line is of more than 4 KiB
- **THEN** no note is made.
#### Scenario: A long line before the note
- **WHEN** a line before the note's first or last line is of more than 4 KiB
- **THEN** the note is made, and keeps fewer than two lines before that end, so it is not moved by text alone.

### Requirement: Notes find their lines again and say when they cannot
Wooloo SHALL find the lines of a note of a diff only in a diff of the scope the note was written in, and the lines of a note anchored to the work tree only in the text of its file on disk, in both cases by their number and text or by their text and the lines before them and never by their text alone; SHALL call a note of a diff outdated when its lines are not in such a diff whose patch for that file is loaded, and a note on the file outdated only when its text is not in the file or the file is gone, never because the lines are not in a diff; and SHALL say which scope a note of a diff was written in when another scope is shown, and never name a scope for a note on the file.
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
- **THEN** notes of a diff are not resolved against it, and show no state; notes on the file are resolved against the file as always.
#### Scenario: Nothing is removed
- **WHEN** a note is outdated
- **THEN** it stays in the inbox and can be sent with its original quotation.
#### Scenario: A note on the file, moved
- **WHEN** lines are added above a note's line in the file on disk, so its number differs, and the line has the same text and the same two lines before it
- **THEN** the note is located at the line's new number.
#### Scenario: A note on the file, by number
- **WHEN** the file's line at the note's number has the note's text
- **THEN** the note is located there, whatever precedes it.
#### Scenario: The start of the file
- **WHEN** a note is on a line with fewer than two lines before it in the file, and the line's number or text no longer matches
- **THEN** the note is outdated and not placed on another line that has the same text.
#### Scenario: The text is gone from the file
- **WHEN** the noted text is no longer anywhere in the file, or the file was deleted
- **THEN** the note is outdated, in every scope, whether or not the file is in the diff shown.
#### Scenario: Not in a diff
- **WHEN** a note on the file is on a file that has no changes, or is in no list of the scope shown
- **THEN** the note is located in the file and is not outdated.
#### Scenario: No scope is named
- **WHEN** a note on the file is in the inbox and any scope is shown, including All
- **THEN** the tray says it is in the file, never "Written in" a scope.
#### Scenario: A file that is not read
- **WHEN** the file is not text, is over the size limit or cannot be read
- **THEN** the note shows no state and is neither located nor outdated; and while the file's text has not been read it is shown as loading.
#### Scenario: The file is read once and off the main thread
- **WHEN** several notes are on one file and the review refreshes
- **THEN** the file is read once, off the main thread, and read again only after its content hash changes; a note on a file that has no changes does not make the file appear in the list, its counts or its viewed marks.

### Requirement: Notes wait in an inbox per worktree
Wooloo SHALL keep the notes of a worktree, in the order they were written, until they are sent or deleted, save them in `review-notes.json` beside the viewed marks, and keep every worktree's notes apart. After every save the file SHALL be version 2 if any worktree holds a note anchored to the work tree and version 1 otherwise, and SHALL record an anchoring only in a version 2 file.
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
- **WHEN** the file says it was written by a newer version, one above version 2
- **THEN** the inbox is empty and the file is not overwritten.
#### Scenario: Limits
- **WHEN** a note's text is over 8 KiB, its quotation over 40 lines or a line over 300 characters, or the inbox has 200 notes
- **THEN** the text is not accepted past the limit, the quotation is cut with `…`, and a note is not added to a full inbox, with a message that says so.
#### Scenario: No note on a file
- **WHEN** no worktree holds a note anchored to the work tree and a save is made
- **THEN** the file is version 1 and has no anchoring key, so an earlier wooloo reads it as before.
#### Scenario: A note on a file
- **WHEN** a worktree holds a note anchored to the work tree and any worktree saves
- **THEN** the file is version 2, and an earlier wooloo reads it as a newer file: it shows an empty inbox and does not write.
#### Scenario: Another worktree saves
- **WHEN** worktree A holds a note on a file and worktree B saves only notes of diffs
- **THEN** the file stays version 2, with A's note intact.
#### Scenario: The last note on a file leaves
- **WHEN** the last note anchored to the work tree is sent or deleted and the list is saved
- **THEN** the file is version 1 again, with no anchoring key.
#### Scenario: The release note
- **WHEN** a release has notes on files
- **THEN** its notes say that, while such a note exists, an earlier wooloo shows an empty inbox.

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
Wooloo SHALL build the message from the chosen notes in order, each with its place, its quotation and the person's text, SHALL resolve each note again when the message is made, a note of a diff in the scope it was written in and a note on a file in the file as it is on disk, and SHALL say that lines are not in the diff, or not in the file, any more only when that resolution does not find them.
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
#### Scenario: A note on a file
- **WHEN** a note on line 42 of `src/a.swift` is sent and the file still has the line, at line 44 now
- **THEN** its entry reads "src/a.swift, line 44", with the quotation as written, whatever scope is shown, and no listing or patch of any scope is read for it.
#### Scenario: A note on a file that lost its text
- **WHEN** the file on disk no longer has the note's text, or is gone
- **THEN** its place is the original one and the message says the lines are not in the file any more, quoted as they were.
#### Scenario: A note on a file that cannot be read
- **WHEN** the file cannot be read as text
- **THEN** the place is the original one and the message says nothing about whether the lines remain.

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
A note of the scope shown SHALL be marked by a bar in the margin of its last line, in the accent colour; an outdated note whose file is still in the diff SHALL be marked on the line of its side nearest where it was, in the warning colour. A note anchored to the work tree SHALL be marked the same way only in Unstaged, All and Branch, whose new side is the work tree, on the hunk line of the new side that has the number where its last line is located now, and SHALL NOT be marked in Staged or when outdated. The tray SHALL list a note on a file in every scope, as in the file. The review's notes button SHALL always be in the header, with the count.
#### Scenario: Two notes on a line
- **WHEN** two notes are located on the same line
- **THEN** that line has one bar and counts two notes.
#### Scenario: An outdated note
- **WHEN** a note's old line 10 no longer has its text and old line 10 is still in the diff
- **THEN** that line has the warning-coloured bar.
#### Scenario: No notes yet
- **WHEN** the review has no notes
- **THEN** the header shows the notes button with 0, and Show Notes opens the empty tray.
#### Scenario: A note on a file, in a scope of the work tree
- **WHEN** a note on a file is located at line 42 and the Unstaged, All or Branch view has a hunk with a line whose new number is 42 in that file
- **THEN** that line has the bar.
#### Scenario: A note on a file, in Staged
- **WHEN** the Staged view is shown
- **THEN** no line is marked for a note on a file, and the tray still lists it as in the file.
#### Scenario: A note on a file outside the hunks
- **WHEN** no hunk of the scope shown has a line with the note's number, or the file is not in the scope's list
- **THEN** nothing is marked and the tray lists the note; the file is not added to the list.

### Requirement: A note can be written from the editor
Wooloo SHALL offer Add Note… (the Review menu's command, its shortcut and the command palette) while an editor has the keyboard, on the selected lines of the file it shows, and in the editor's context menu; it SHALL open the composer of Review with the quotation, and SHALL add the note, anchored to the work tree, to the inbox of the file's worktree, the one the Review tab of that worktree shows. While the buffer of a file that exists on disk has unsaved edits it SHALL be offered as "Save and Add Note…": it saves the tab with the editor's own save, conflict checks included, says "Saved" (to VoiceOver and in the status line), and only if that succeeds and the saved text is the buffer's opens the composer on the lines that were selected; if the save is refused or fails no composer opens and the editor says why. An untitled document SHALL stay unavailable, saying "Save first: the agent reads the file on disk". For a file that is not in a Git repository it SHALL offer Copy as Note… instead of an inbox.
#### Scenario: A selection
- **WHEN** lines 40 to 44 of `src/a.swift` are selected in a saved editor of a worktree and Add Note… is chosen
- **THEN** the composer shows "src/a.swift, lines 40-44" and the five lines, and confirming with text adds a note on the file to the inbox of that worktree.
#### Scenario: Only a caret
- **WHEN** nothing is selected and Add Note… is chosen
- **THEN** the note is on the caret's line; and a selection that ends at the start of a line does not include that line.
#### Scenario: The same inbox as Review
- **WHEN** a note is written in an editor and the Review tab of the same worktree is open, with the file opened by a path spelled differently (`/tmp` and `/private/tmp`, a symlink, a trailing slash)
- **THEN** the note is in the tab's inbox and its tray, and no second inbox is made.
#### Scenario: Unsaved edits
- **WHEN** the buffer of a file on disk has unsaved edits and the person chooses Save and Add Note… (menu, palette, context menu or ⌥⌘N)
- **THEN** the tab is saved and the composer opens on the selected lines; the context menu's item says "Save and Add Note…".
#### Scenario: Saved is said
- **WHEN** the tab was saved for the note
- **THEN** "Saved" is announced and shown before the composer opens.
#### Scenario: The save fails
- **WHEN** the save is refused (the file changed on disk, no permission) or fails
- **THEN** no composer opens, nothing is added, and the editor says why, with the tab's unsaved edits intact.
#### Scenario: An untitled document
- **WHEN** the document is untitled
- **THEN** Add Note… is unavailable and the context menu's item says "Save first: the agent reads the file on disk".
#### Scenario: A file changed on disk
- **WHEN** the file on disk is not the one the editor read (it was edited elsewhere, or deleted)
- **THEN** no note is made and the editor says "Reload first: the file changed on disk".
#### Scenario: A right click on another line
- **WHEN** the person right-clicks a line outside the selection and chooses Add Note…
- **THEN** the note is on the line clicked; a click inside the selection keeps it; and a control-click opens the same menu.
#### Scenario: A Space inside the worktree
- **WHEN** the Space's root is a subfolder of the worktree
- **THEN** the note's path is relative to the worktree and the note is in the inbox of the Review tab of that worktree.
#### Scenario: Nothing to note
- **WHEN** the file is empty, a preview is shown instead of the source, or the document is not text
- **THEN** Add Note… is unavailable.
#### Scenario: Outside a repository
- **WHEN** the file is not in a Git repository and Add Note… is chosen
- **THEN** the composer's button is "Copy", confirming copies the text a send would paste (the header, "path, line N", the quotation and the text, sanitised) to the clipboard, and nothing is stored.
#### Scenario: A line too long
- **WHEN** a selected line is over 4 KiB
- **THEN** no note is made and the editor says that a line is too long to note.
#### Scenario: Review keeps its own
- **WHEN** a review tab has the keyboard
- **THEN** Add Note… is the review's, on the diff's selection, as before.
#### Scenario: Adding does not send
- **WHEN** a note is written in the editor
- **THEN** nothing is sent and the clipboard is not written (except Copy as Note); the note waits in the inbox until it is sent, from the editor or from Review.

### Requirement: The notes waiting are shown by the editor and open in Review
The editor SHALL show, among the status bar's leading items, how many notes wait in the file's worktree, and pressing it SHALL open a popover with the count, "Send to <agent>", "Copy" and "Open in Review", which opens or shows the Review tab of that worktree, the only one, with the notes tray visible, and is the popover's default button. It SHALL show nothing when there are none.
#### Scenario: The count
- **WHEN** three notes wait in the file's worktree
- **THEN** the status bar says "3 notes", and "1 note" for one; it follows the inbox as notes are added, sent or deleted.
#### Scenario: Opening the tray
- **WHEN** the person presses "3 notes" and then "Open in Review", or presses Return in the popover
- **THEN** the review of that worktree opens, or is shown if it is open, with its tray visible.
#### Scenario: None
- **WHEN** the worktree has no notes
- **THEN** the status bar has no notes item.

### Requirement: Notes are marked in the editor's margin
The editor SHALL mark, in the margin to the left of the line numbers, the lines that carry a note that is found in the file in the work tree: a note on the file, and a note of a diff of the Unstaged, All or Branch scope whose last line is a line of the new side found in the file. It SHALL NOT mark a note of the Staged scope, a note whose last line is a removed line, an outdated note, or a note of another file. Several notes ending on one line SHALL be one mark that says how many. Pressing a mark SHALL show the text of its notes and a button that opens Review on the file's worktree with its tray, and SHALL NOT start anything else the margin does on a click. With unsaved edits a note SHALL be marked on the line the edits leave it on, and SHALL NOT be marked when its line was edited or the edits cannot be followed.
#### Scenario: A note on the file
- **WHEN** a note is on lines 40-44 of the open file
- **THEN** line 44 has a mark, and it is on the line the note is at now when the file changed since.
#### Scenario: A note of a diff
- **WHEN** a note written in Review's Unstaged scope ends on a new-side line found in the file
- **THEN** that line has a mark; and one written in Staged, or ending on a removed line, has none.
#### Scenario: Several notes
- **WHEN** two notes end on one line
- **THEN** it has one mark that says two notes, and pressing it lists both.
#### Scenario: Pressing a mark
- **WHEN** the person presses a mark
- **THEN** the notes' texts are shown with "Open in Tray", which shows the Review tab of the worktree with its tray, and the change peek of the margin does not open.
#### Scenario: Unsaved edits above the note
- **WHEN** two lines are typed above a noted line and the file is not saved
- **THEN** the mark is on the same text two lines lower.
#### Scenario: Unsaved edits on the note
- **WHEN** the noted line is edited and not saved
- **THEN** it has no mark and the notes item of the status bar shows its icon, with "Save to see the notes on their lines".
#### Scenario: Edits that cannot be followed
- **WHEN** the unsaved edits are too many to be followed line by line
- **THEN** the notes between the first and the last changed line are not marked, those above and below are, and the notes item says so.
#### Scenario: Kept current
- **WHEN** a note is added, deleted or sent, the file is saved, or the person types
- **THEN** the marks follow after a short pause when typing and at once otherwise, without work on the main thread.

### Requirement: The tray goes to the line of a note on a file
The tray SHALL offer, for a note on a file that is found in it, a Go to Line button that opens the file in the editor at the line the note is at now. A note of a diff SHALL keep "Show in the diff", and a note that is outdated or whose file is not read SHALL have neither.
#### Scenario: A note that moved
- **WHEN** a note made on line 42 is now at line 47 and Go to Line is pressed
- **THEN** the editor opens the file at line 47.
#### Scenario: An open tab with unsaved edits
- **WHEN** Go to Line is pressed for a note on a file that is open with unsaved edits above the note
- **THEN** the editor shows the line where the note's mark is, not the saved file's number.
#### Scenario: The other notes
- **WHEN** a note of a diff, an outdated note and a note on a file that is not read are listed
- **THEN** the first has "Show in the diff" and the others have no line button.

### Requirement: Notes can be sent from the editor
Wooloo SHALL send the notes waiting in a file's worktree from the editor with the path Review's tray uses, `ReviewSession.sendNotes` of the worktree's one session and `ReviewNoteDelivery`, and SHALL NOT keep a second implementation: the message is built from the same resolution of each note against its own scope or the file as it is on disk now, pasted into the input of a live agent and never submitted, with the clipboard only as the fallback, and the notes leave the inbox only when pasted. The editor SHALL give the session the send context the review tab gives it, built for the review document's worktree location (not the editor's Space location, which in a listed worktree names another agent), by the one helper that creates the session. The popover SHALL render the session's target live, SHALL run a full refresh of it when it opens and SHALL follow the window's changes while it is open, so that the button's name and the guard of the send read the same target. "Send Notes to Agent…" (the Review menu's command and the palette, with no key of its own) SHALL be offered while an editor has the keyboard and its worktree has notes, and SHALL open the notes item's popover. The popover's "Send to <agent>" button SHALL name the agent as the tray's does, the target SHALL be looked up when the popover opens and again on Send, and a send whose target changed SHALL send nothing and say who the target is now. "Send" SHALL be disabled with the tray's reason when there is no agent, and "Copy" SHALL copy the message and keep every note. A buffer with unsaved edits SHALL NOT block a send: the popover says that the notes refer to the file on disk.
#### Scenario: Sending
- **WHEN** three notes wait, the worktree's agent is live and the person presses "Send to Claude" in the popover
- **THEN** one message with the three notes is pasted into the agent's input without Enter, the three notes leave the inbox, and the status line says it was pasted.
#### Scenario: The same message as Review's
- **WHEN** the same inbox is sent from the editor and, on another occasion, from the tray
- **THEN** the pasted text is the same.
#### Scenario: A listed worktree
- **WHEN** the file belongs to a worktree listed in Review that is not the Space's own
- **THEN** the popover names the agent of that worktree and a send goes to it, not to the Space's agent.
#### Scenario: The target moves while the popover is open
- **WHEN** the worktree's agent is replaced while the popover is open
- **THEN** the button's name follows it without reopening, and a press sends to the agent it names or to nobody.
#### Scenario: The target changed
- **WHEN** the agent was replaced between the popover opening and the press
- **THEN** nothing is pasted and the popover says the target is now another one.
#### Scenario: No agent
- **WHEN** no agent is live for the worktree
- **THEN** "Send" is disabled saying so, "Copy" works, and the notes stay.
#### Scenario: A Review that was never shown
- **WHEN** the worktree has no Review tab
- **THEN** the send works from the editor's own context, and the notes it leaves are gone from the inbox a Review opened later shows.
#### Scenario: Unsaved edits
- **WHEN** the buffer has unsaved edits
- **THEN** sending is allowed and the popover says the notes refer to the file on disk.
#### Scenario: By command
- **WHEN** the person chooses "Send Notes to Agent…" from the menu or the palette while the editor has the keyboard
- **THEN** the popover opens at the notes item.
