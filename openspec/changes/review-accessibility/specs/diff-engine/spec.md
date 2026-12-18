## MODIFIED Requirements

### Requirement: Every row has an accessibility label
Each row SHALL report a label that names what it is, on the table's row element and not on a view inside it, and the table SHALL report its role, its row count and its selected rows.
#### Scenario: Lines
- **WHEN** a line is an added line numbered 4
- **THEN** its label starts "Line 4 added:" followed by its text; removed lines say "removed", and context lines say "Line N:" with their new number.
#### Scenario: Other rows
- **WHEN** a file header, a hunk header or a gap is read
- **THEN** the labels say the file with its status and counts, the hunk's position among its file's hunks with its old and new line ranges and its counts of added and removed lines ("Hunk 2 of 5, old lines 9 to 11, new lines 9 to 11, 1 added, 1 removed"), and "Show N unchanged lines" (a button).
#### Scenario: Split rows and long text
- **WHEN** a split row has a removed and an added line, or a line is longer than 200 characters
- **THEN** the label has both lines ("no line" for an empty side), and text over 200 characters is cut with "…".
#### Scenario: One element per row
- **WHEN** VoiceOver walks a diff
- **THEN** each row is one element, and the only element inside a row is a gap's button.
#### Scenario: Selected rows
- **WHEN** the line selection changes, or assistive technology sets the table's selected rows
- **THEN** the table's selected rows follow the selection (a split row counts when either side is selected), the matching selection change is applied, and `selectedRowsChanged` is posted.

## ADDED Requirements

### Requirement: VoiceOver can move through a diff by file, change and changed line
The table SHALL offer three VoiceOver rotors, Files, Changes and Changed Lines, whose items are the table's own row elements: the file headers, the hunk headers of hunks with an added or removed line, and the rows that contain an added or removed line. A rotor SHALL step from the current row to the next or previous of its kind, from the first or last when no row is current, and SHALL report nothing at its end. Its filter text SHALL keep the rows whose label contains it.
#### Scenario: Next change
- **WHEN** VoiceOver is on a line of the first hunk and asks the Changes rotor for the next item
- **THEN** it gets the second hunk's header row, scrolled into view, with that hunk's label.
#### Scenario: Off-screen rows
- **WHEN** the next item is a row that is not on screen
- **THEN** its row is made and scrolled into view and is the item.
#### Scenario: The end
- **WHEN** the current row is the last of its kind and the search goes forward
- **THEN** there is no item.
#### Scenario: Context-only hunks
- **WHEN** a hunk has only context lines (after context was expanded)
- **THEN** it is not an item of the Changes rotor.
#### Scenario: Split
- **WHEN** a split row has an added line on one side and nothing on the other
- **THEN** it is an item of the Changed Lines rotor.
#### Scenario: A filter
- **WHEN** the Changed Lines rotor is searched with the text "retry"
- **THEN** only the changed rows whose label contains it are items.

### Requirement: A header row offers its actions to assistive technology
The file header row and the hunk header row SHALL offer as VoiceOver custom actions the actions their buttons have, named for the target ("Stage Hunk", "Unstage File", "Discard Hunk", "Add Note", "Mark Viewed"), omitting those the diff's actions refuse at that moment, and performing one SHALL be the same call as pressing its button.
#### Scenario: A hunk
- **WHEN** VoiceOver asks the actions of a hunk header in a review of the unstaged scope
- **THEN** the actions are the available ones of Stage Hunk, Unstage Hunk, Discard Hunk and Add Note, and performing Stage Hunk stages that hunk, announces it and can be undone, as a click does.
#### Scenario: A file
- **WHEN** VoiceOver asks the actions of a file header
- **THEN** they also include Mark Viewed.
#### Scenario: No actions on other rows
- **WHEN** VoiceOver asks the actions of a line or a gap
- **THEN** a line has the table's actions on the selected lines and a gap has none beyond its button.
#### Scenario: A view with no actions
- **WHEN** the diff is a file tab or a commit
- **THEN** its header rows have no custom actions.

### Requirement: The VoiceOver cursor follows the review's own movement
When a person moves the review's selection to a hunk or a file, by a key or a command, and VoiceOver is running, the table SHALL tell VoiceOver the row is the focused element. It SHALL NOT do so for a move the review makes by itself, nor when VoiceOver is off.
#### Scenario: Next change
- **WHEN** VoiceOver is on and the next-change key is pressed
- **THEN** VoiceOver's cursor is on the next hunk's header and reads it.
#### Scenario: A refresh
- **WHEN** the diff refreshes and the review restores its selection
- **THEN** VoiceOver's cursor is not moved.

### Requirement: The review's file list reads as one thing per file
Each row of the review's file list SHALL be one accessibility element that says the file's name, its directory, its state, its counts and whether it is viewed, with an action to mark it viewed or not.
#### Scenario: A modified file
- **WHEN** VoiceOver reads the row of src/a.txt, modified, with 3 added and 1 removed lines, not viewed
- **THEN** it reads "a.txt in src, modified, 3 added, 1 removed, not viewed" and offers "Mark as viewed".
