## MODIFIED Requirements

### Requirement: Review commands have keys that fall through elsewhere
Wooloo SHALL give the review's movement, action, note, context and find commands the keys of one table (⌃⌘↓/↑ change, ⌃⌘⇧↓/↑ file, ⌘Y stage and next, ⇧⌘Y unstage and next, ⌘⌫ discard, ⌥⌘V mark viewed and next file, ⌥⌘N add note, ⌃⌘→/← expand or collapse context, ⌘F find in review), SHALL enable a keyed command only while the review's diff table has the keyboard, except Add Note…, Next Change, Previous Change and Mark Viewed and Go to Next File, which the editor also serves while its text has the keyboard: Add Note when it applies (review-notes), the walks when its file has changes (and then they walk the editor's changes, not the review's), and Mark Viewed when the file can be marked (editor-viewed-marks: in the editor it marks and goes to the next file that is not viewed, as in the review), and SHALL leave every other key, text fields included, to the editor, the terminal or the field that has the keyboard. No two commands available at the same time SHALL share a key, the text view's own aliases (the Emacs keys that stand for Add Cursor Above and Below, kept in one table) and the editor's own commands included.
#### Scenario: The review has the keyboard
- **WHEN** the diff table of the focused review is the first responder and the person presses ⌘Y with lines selected
- **THEN** the selection is staged and the selection moves to the next change.
#### Scenario: A terminal has the keyboard
- **WHEN** a terminal pane has the keyboard and the person presses ⌘⌫ or ⌘Y
- **THEN** the review's commands are unavailable and the terminal receives the key, as does every Herdr direct binding.
#### Scenario: The editor has the keyboard
- **WHEN** the editor of a file with changes is the first responder and the person presses ⌃⌘↓
- **THEN** the cursor goes to the next change of the file, and ⌘Y and ⌘⌫ are unavailable and reach the editor.
#### Scenario: The palette
- **WHEN** the command palette is opened from the review's table and the person runs Stage and Go to Next
- **THEN** it runs, and the table has the keyboard again afterwards; opened from a terminal or the editor, the keyed review commands are not listed, except Add Note…, Next and Previous Change and Mark Viewed from an editor that has the keyboard and where they apply.
#### Scenario: Mark Viewed in the editor
- **WHEN** the editor of a file that Review lists has the keyboard and the person presses ⌥⌘V
- **THEN** the file is marked viewed and the next file that is not viewed opens, as the review's command selects it.
#### Scenario: No two commands share a key
- **WHEN** the keys of the review's commands, the editor's commands and the text view's aliases are listed
- **THEN** no two are equal.
#### Scenario: A text field of the review has the keyboard
- **WHEN** the find bar or a note field has the keyboard and the person presses ⌘⌫
- **THEN** the field deletes to the start of the line and nothing is discarded.
#### Scenario: The explorer has the keyboard
- **WHEN** the explorer tree has the keyboard and the person presses ⌥⌘N
- **THEN** a new folder is started and no note is added.
