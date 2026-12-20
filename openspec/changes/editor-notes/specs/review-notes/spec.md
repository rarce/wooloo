## ADDED Requirements

### Requirement: A note can be written from the editor
Wooloo SHALL offer Add Note… (the Review menu's command, its shortcut and the command palette) while an editor has the keyboard, on the selected lines of the file it shows, and in the editor's context menu; it SHALL open the composer of Review with the quotation, and SHALL add the note, anchored to the work tree, to the inbox of the file's worktree, the one the Review tab of that worktree shows. It SHALL be unavailable while the buffer has unsaved edits, saying "Save first: the agent reads the file on disk", and SHALL offer Copy as Note… instead of an inbox for a file that is not in a Git repository.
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
- **WHEN** the buffer has unsaved edits
- **THEN** Add Note… is unavailable, in the menu, the palette and the context menu, and the context menu's item says "Save first: the agent reads the file on disk"; an untitled document is the same.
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
#### Scenario: Sending stays in Review
- **WHEN** a note is written in the editor
- **THEN** nothing is sent and the clipboard is not written (except Copy as Note); the note waits in the tray with the others.

### Requirement: The notes waiting are shown by the editor and open in Review
The editor SHALL show, among the status bar's leading items, how many notes wait in the file's worktree, and pressing it SHALL open or show the Review tab of that worktree, the only one, with the notes tray visible. It SHALL show nothing when there are none.
#### Scenario: The count
- **WHEN** three notes wait in the file's worktree
- **THEN** the status bar says "3 notes", and "1 note" for one; it follows the inbox as notes are added, sent or deleted.
#### Scenario: Opening the tray
- **WHEN** the person presses "3 notes"
- **THEN** the review of that worktree opens, or is shown if it is open, with its tray visible.
#### Scenario: None
- **WHEN** the worktree has no notes
- **THEN** the status bar has no notes item.
