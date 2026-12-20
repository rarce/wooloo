## MODIFIED Requirements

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
