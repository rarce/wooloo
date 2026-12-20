## ADDED Requirements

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
