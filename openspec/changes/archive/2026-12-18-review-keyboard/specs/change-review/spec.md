## ADDED Requirements

### Requirement: Review commands have keys that fall through elsewhere
Wooloo SHALL give the review's movement, action, note, context and find commands the keys of one table (⌃⌘↓/↑ change, ⌃⌘⇧↓/↑ file, ⌘Y stage and next, ⇧⌘Y unstage and next, ⌘⌫ discard, ⌥⌘V mark viewed and next file, ⌥⌘N add note, ⌃⌘→/← expand or collapse context, ⌘F find in review), SHALL enable a keyed command only while the review's diff table has the keyboard, and SHALL leave every other key, text fields included, to the editor, the terminal or the field that has the keyboard. No two commands available at the same time SHALL share a key.
#### Scenario: The review has the keyboard
- **WHEN** the diff table of the focused review is the first responder and the person presses ⌘Y with lines selected
- **THEN** the selection is staged and the selection moves to the next change.
#### Scenario: A terminal has the keyboard
- **WHEN** a terminal pane has the keyboard and the person presses ⌘⌫ or ⌘Y
- **THEN** the review's commands are unavailable and the terminal receives the key, as does every Herdr direct binding.
#### Scenario: The palette
- **WHEN** the command palette is opened from the review's table and the person runs Stage and Go to Next
- **THEN** it runs, and the table has the keyboard again afterwards; opened from a terminal or the editor, the keyed review commands are not listed.
#### Scenario: A text field of the review has the keyboard
- **WHEN** the find bar or a note field has the keyboard and the person presses ⌘⌫
- **THEN** the field deletes to the start of the line and nothing is discarded.
#### Scenario: The explorer has the keyboard
- **WHEN** the explorer tree has the keyboard and the person presses ⌥⌘N
- **THEN** a new folder is started and no note is added.

### Requirement: Keyboard movement selects
Wooloo SHALL make Next and Previous Change select the changed lines of the next or previous hunk, across files, and Next File selects the first changed line of the next file and Previous File, from a change that is not its file's first, that file's own first change, else the previous file's, and SHALL scroll the target to the top; at the ends of the list the selection SHALL stay and the person SHALL be told by a beep.
#### Scenario: Previous File inside a file
- **WHEN** the selection is in the second hunk of a file and the person goes to the previous file
- **THEN** the first change of the same file is selected; pressed again, the first change of the file before.
#### Scenario: Across files
- **WHEN** the selection is in the last hunk of a file and the person goes to the next change
- **THEN** the first hunk of the next file is selected and its header is at the top.

### Requirement: Keyboard actions act on the selection and go on
Wooloo SHALL apply Stage, Unstage and Discard from the keyboard to the line selection only, SHALL treat a selection of every changed line of a hunk as that hunk, SHALL be unavailable with a reason when nothing is selected, and, for the commands "and Go to Next", SHALL select, once the action's refresh has landed, the hunk now at the same index of the same file, else the first hunk of the next file, deciding only once the touched file's patch has been read again or the file has left the list, and SHALL leave the selection alone when the action was refused. The result of an action SHALL be announced to assistive technology.
#### Scenario: Stage and go on
- **WHEN** the second of three hunks of a file is selected as a whole and the person presses ⌘Y
- **THEN** that hunk is staged and the hunk now second, formerly third, is selected.
#### Scenario: A file with three hunks
- **WHEN** the first of three hunks is staged with Stage and Go to Next and the file's patch is read again after the list
- **THEN** the hunk now first, formerly second, of the same file is selected.
#### Scenario: Nothing selected
- **WHEN** no line is selected and the person opens the Review menu
- **THEN** Stage, Unstage and Discard are off and say to select lines or go to a change.
#### Scenario: A refused action
- **WHEN** the file changed since the diff was shown and the person presses ⌘Y
- **THEN** the refusal is shown and the selection stays where it was.

### Requirement: Find in Review is exclusive with the other finds
Wooloo SHALL offer Find in Review (⌘F) only while a review is the focused document, SHALL leave ⌘F to the editor while a file document is focused and to the terminal while a terminal is, and SHALL search the loaded lines of the patches, selecting each match.
#### Scenario: Three places, one find
- **WHEN** a review, an editor and a terminal are in turn the focused place and the person presses ⌘F
- **THEN** exactly that place's find opens.

### Requirement: Add Note has a key and says why not
Wooloo SHALL open the note composer on the selected lines with ⌥⌘N while the review's diff table has the keyboard, SHALL leave the key to the explorer, the editor and the terminal anywhere else, and SHALL refuse it, saying why, with nothing selected, while whitespace is ignored and for lines revealed from between hunks or of two files.
#### Scenario: Lines selected
- **WHEN** a changed line is selected and the person presses ⌥⌘N
- **THEN** the composer opens on those lines, quoted as the diff shows them.
#### Scenario: Whitespace ignored
- **WHEN** whitespace is ignored and the person presses ⌥⌘N
- **THEN** no composer opens and the reason of the note action is shown.
