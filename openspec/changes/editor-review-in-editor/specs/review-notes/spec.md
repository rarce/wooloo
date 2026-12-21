## MODIFIED Requirements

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

## ADDED Requirements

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
