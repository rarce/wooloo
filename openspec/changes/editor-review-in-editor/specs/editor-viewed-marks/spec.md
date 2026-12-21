## MODIFIED Requirements

### Requirement: Mark Viewed has a key in the editor
Wooloo SHALL run Review's "Mark Viewed and Go to Next File" (⌥⌘V) in the editor while an editor's text view has the keyboard and the file can be marked, and SHALL leave the key to the place that has the keyboard otherwise. It SHALL mark the open file viewed if it is not, and open the next file of its worktree that has changes and is not viewed, taken from the worktree's one Review session in its scope with the function Review's own command uses, so the list and the order are Review's; it SHALL NOT unmark. When the session has not read its list yet, the command SHALL ask it for one read and wait for it, off the main thread. The next file SHALL open in the same pane at its first change; a file the editor cannot open (a deleted one) SHALL be skipped. At the last such file the command SHALL only mark, and say that no files are left. The menu item and the palette item SHALL be off while the buffer has unsaved edits ("Save first"), and when there is neither a file to mark nor a next file to go to.
#### Scenario: The editor has the keyboard
- **WHEN** the editor's text view has the keyboard, the file has changes and is saved, and the person presses ⌥⌘V
- **THEN** the file is viewed and the next file of the worktree that is not viewed opens at its first change.
#### Scenario: The same list as Review
- **WHEN** Review's Unstaged list is a.txt, b.txt, c.txt with b.txt viewed and the editor has a.txt
- **THEN** ⌥⌘V marks a.txt and opens c.txt, as Review's command from a.txt selects c.txt.
#### Scenario: Already viewed
- **WHEN** the file is viewed and the person presses ⌥⌘V
- **THEN** nothing is unmarked and the next file that is not viewed opens; with no such file the command is off.
#### Scenario: The last file
- **WHEN** the open file is the last one that is not viewed
- **THEN** it is marked, no other file opens, and the editor says that no files are left.
#### Scenario: A deleted file
- **WHEN** the next file in the list was deleted
- **THEN** it is skipped and the one after it opens.
#### Scenario: A Review never shown
- **WHEN** the worktree has no Review tab open and the session has read nothing
- **THEN** the command reads the list once, then marks and moves; no second listing code is used.
#### Scenario: Unsaved edits
- **WHEN** the buffer has unsaved edits
- **THEN** nothing is marked or opened and the item says "Save first".
#### Scenario: Two panes
- **WHEN** two editors are shown and one has the keyboard
- **THEN** ⌥⌘V is served by that one and by no other: only the editor that has the keyboard registers the row as available.
