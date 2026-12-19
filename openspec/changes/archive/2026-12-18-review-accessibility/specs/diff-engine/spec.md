## MODIFIED Requirements

### Requirement: Every row has an accessibility label
Each row SHALL report a label that names what it is, on the table's row element and not on a view inside it, and the table SHALL report its role, its row count and its selected rows.
#### Scenario: Lines
- **WHEN** a line is an added line numbered 4
- **THEN** its label starts "Line 4 added:" followed by its text; removed lines say "removed", and context lines say "Line N:" with their new number.
#### Scenario: Other rows
- **WHEN** a file header, a hunk header or a gap is read
- **THEN** the labels say the file with its status and counts, the hunk's position among its file's hunks with its old and new line ranges ("no old lines", "old line 9" or "old lines 9 to 11") and its counts of added and removed lines ("Hunk 2 of 5, old lines 9 to 11, new lines 9 to 11, 1 added, 1 removed"), and "Show N unchanged lines" (a button).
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
The table SHALL offer three VoiceOver rotors, Files, Changes and Changed Lines, whose items are the table's own row elements: the file headers, the hunk headers of hunks with an added or removed line, and the rows that contain an added or removed line. Each item's label SHALL name its file ("a.txt, hunk 2 of 5, …"). A rotor SHALL step from the current row to the next or previous of its kind, from the first or last when no row is current, and SHALL report nothing only at its real end: a file whose changes the table does not hold (collapsed, or its patch not read yet) SHALL be one stand-in item with the file's line counts, when known. Landing on an item SHALL select its target (a hunk's changed lines, a changed line, a file's first change; a stand-in shows its header and clears the selection) without moving VoiceOver's cursor a second time. The rotor's filter text SHALL keep the items whose label contains it.
#### Scenario: Next change
- **WHEN** VoiceOver is on a line of the first hunk and asks the Changes rotor for the next item
- **THEN** it gets the second hunk's header row, scrolled into view, with that hunk's label.
#### Scenario: Off-screen rows
- **WHEN** the next item is a row that is not on screen
- **THEN** its row is made and scrolled into view and is the item.
#### Scenario: The end
- **WHEN** the current row is the last of its kind in the last file and the search goes forward
- **THEN** there is no item.
#### Scenario: A rotor move selects
- **WHEN** VoiceOver moves to the third hunk with the Changes rotor
- **THEN** the selection is that hunk's changed lines, so Stage and Discard act on it, and no focus notification is posted.
#### Scenario: A collapsed file
- **WHEN** the next file is collapsed and the Changes rotor steps into it
- **THEN** the item reads "src/b.txt, collapsed, 3 added, 1 removed", landing on it shows its header and clears the line selection (so stage and discard keys act on nothing), and the file stays collapsed, and the next search continues past it.
#### Scenario: A file not read yet
- **WHEN** the next file's patch has not been read
- **THEN** the item reads "src/b.txt, changes not loaded yet, 3 added, 1 removed" (without the counts when unknown), landing on it asks for the patch, and the next search continues into its hunks once they are in the table.
#### Scenario: Listing the rotor
- **WHEN** VoiceOver searches a rotor once per item to list them
- **THEN** the diff is not scrolled, the selection does not change and no patch is read until the turn ends, and only the last search of a turn lands.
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
The file header row and the hunk header row SHALL offer as VoiceOver custom actions the actions their buttons have, named for the target ("Stage Hunk", "Unstage File", "Discard Hunk", "Add Note" on a hunk), omitting those the diff's actions refuse at that moment, and performing one SHALL be the same call as pressing its button. A file header in the review SHALL also offer a viewed action, named for what it will do ("Mark as viewed" or "Mark as not viewed"), which is not a Git action and is offered only where the host has viewed state.
#### Scenario: A hunk
- **WHEN** VoiceOver asks the actions of a hunk header in a review of the unstaged scope
- **THEN** the actions are the available ones of Stage Hunk, Unstage Hunk, Discard Hunk and Add Note, and performing Stage Hunk stages that hunk, announces it and can be undone, as a click does.
#### Scenario: A file
- **WHEN** VoiceOver asks the actions of a file header in the review
- **THEN** they are the available ones of Stage File, Unstage File and Discard File, and "Mark as viewed" ("Mark as not viewed" on a viewed file); there is no Add Note, as a note refuses a whole file.
#### Scenario: Discard
- **WHEN** Discard Hunk is chosen from the actions menu
- **THEN** it applies at once and can be undone; Discard File asks first, as the button does.
#### Scenario: No actions on other rows
- **WHEN** VoiceOver asks the actions of a line or a gap
- **THEN** a line has the table's actions on the selected lines and a gap has none beyond its button.
#### Scenario: A view with no actions
- **WHEN** the diff is a file tab or a commit
- **THEN** its header rows have no custom actions, and no viewed action.

### Requirement: The VoiceOver cursor follows the review's own movement
When a person moves the review's selection to a hunk or a file, by a key or a command, and VoiceOver is running, the table SHALL tell VoiceOver the row is the focused element. It SHALL NOT do so for a move the review makes by itself, for a move VoiceOver made through a rotor or an action, nor when VoiceOver is off.
#### Scenario: Next change
- **WHEN** VoiceOver is on and the next-change key is pressed
- **THEN** VoiceOver's cursor is on the next hunk's header and reads it.
#### Scenario: A refresh
- **WHEN** the diff refreshes and the review restores its selection
- **THEN** VoiceOver's cursor is not moved.
#### Scenario: VoiceOver's own move
- **WHEN** VoiceOver moves with a rotor or runs an action
- **THEN** nothing is posted, so the move does not echo.
#### Scenario: VoiceOver off
- **WHEN** VoiceOver is not running
- **THEN** nothing is posted.

### Requirement: The review's file list reads as one thing per file
Each row of the review's file list SHALL be one accessibility element that says the file's name, its directory, its state, its counts and whether it is viewed, with an extra action to mark it viewed or not; its default action still selects the file and scrolls to it.
#### Scenario: A modified file
- **WHEN** VoiceOver reads the row of src/a.txt, modified, with 3 added and 1 removed lines, not viewed
- **THEN** it reads "a.txt in src, modified, 3 added, 1 removed, not viewed" and offers "Mark as viewed".
