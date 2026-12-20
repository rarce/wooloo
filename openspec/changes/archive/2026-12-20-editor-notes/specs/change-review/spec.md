## MODIFIED Requirements

### Requirement: Add Note has a key and says why not
Wooloo SHALL open the note composer on the selected lines with ⌥⌘N while the review's diff table has the keyboard, and SHALL open it on the editor's selected lines with the same key while an editor's text view has the keyboard (the editor's command is the one of "A note can be written from the editor" in review-notes: it serves the key only then, and says why when it does not apply). Anywhere else, including the explorer's tree, which has its own ⌥⌘N, and the terminal, wooloo SHALL leave the key to that place. In the review it SHALL refuse the key, saying why, with nothing selected, while whitespace is ignored and for lines revealed from between hunks or of two files.
#### Scenario: Lines selected
- **WHEN** a changed line is selected and the person presses ⌥⌘N
- **THEN** the composer opens on those lines, quoted as the diff shows them.
#### Scenario: Whitespace ignored
- **WHEN** whitespace is ignored and the person presses ⌥⌘N
- **THEN** no composer opens and the reason of the note action is shown.
#### Scenario: The editor has the keyboard
- **WHEN** an editor's text view has the keyboard and the person presses ⌥⌘N
- **THEN** the composer opens on the lines of the editor's selection, and the review's table is not asked.
#### Scenario: The explorer has the keyboard
- **WHEN** the explorer's tree has the keyboard while an editor is the panel clicked last and the person presses ⌥⌘N
- **THEN** the explorer's New Folder runs and no composer opens.
