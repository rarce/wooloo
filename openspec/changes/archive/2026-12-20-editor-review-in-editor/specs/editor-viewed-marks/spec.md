## MODIFIED Requirements

### Requirement: Mark Viewed has a key in the editor
Wooloo SHALL run Review's "Mark Viewed and Go to Next File" (⌥⌘V) in the editor while an editor's text view has the keyboard and the file can be marked, and SHALL leave the key to the place that has the keyboard otherwise. It SHALL mark the open file viewed if it is not, and open the next file of its worktree that has changes and is not viewed, taken from the worktree's one Review session in its scope with the function Review's own command uses, so the list and the order are Review's; it SHALL NOT unmark. Whenever no Review tab of the worktree is on screen, the command SHALL refresh the session once, off the main thread, before it chooses; with one on screen it SHALL use the list as it is. The next file's path SHALL go through the one helper that maps the top-level paths Review lists to the location paths the editor opens (#458), so that a Space inside the worktree opens its files at its own paths and a listed file outside the Space's subfolder opens at a worktree-rooted location, as Review does. The next file SHALL open in the same pane at its first change; a file the editor cannot open (a deleted one) SHALL be skipped. The menu item and the palette item SHALL be on whenever the file can be marked or is viewed and the buffer is clean, whatever the list holds, because their validation is synchronous and the list may be unread or stale, and SHALL be off while the buffer has unsaved edits ("Save first"). When the command finds nowhere to go it SHALL say "No more files to review"; at the last such file it SHALL only mark and say so.
#### Scenario: The editor has the keyboard
- **WHEN** the editor's text view has the keyboard, the file has changes and is saved, and the person presses ⌥⌘V
- **THEN** the file is viewed and the next file of the worktree that is not viewed opens at its first change.
#### Scenario: The same list as Review
- **WHEN** Review's Unstaged list is a.txt, b.txt, c.txt with b.txt viewed and the editor has a.txt
- **THEN** ⌥⌘V marks a.txt and opens c.txt, as Review's command from a.txt selects c.txt.
#### Scenario: Already viewed
- **WHEN** the file is viewed and the person presses ⌥⌘V
- **THEN** nothing is unmarked and the next file that is not viewed opens.
#### Scenario: The last file
- **WHEN** the open file is the last one that is not viewed
- **THEN** it is marked, no other file opens, and the editor says "No more files to review".
#### Scenario: Nowhere to go from a viewed file
- **WHEN** the open file is viewed and the list has no other file that is not viewed
- **THEN** the command was available, nothing changes, and the editor says "No more files to review".
#### Scenario: A Review on screen and one not
- **WHEN** a Review tab of the worktree is on screen
- **THEN** the command uses its list as it is; and with none on screen it refreshes the session first, off the main thread, so an agent's new file is found.
#### Scenario: A Space inside the worktree
- **WHEN** the Space is `app/` of a repository and Review lists `app/b.swift` after the open `app/a.swift`
- **THEN** the editor opens `b.swift` of the Space, through the same helper as Review's own opening.
#### Scenario: A listed file outside the Space
- **WHEN** the Space is `app/` and the next file Review lists is `lib/y.swift`
- **THEN** it opens exactly the way `ReviewRepositoryPaths.opening` opens it, at the worktree's top-level location, and so has the limit that issue #489 fixes: the editor shows it under another root than the Space's, so its viewed mark, its notes and "Open in Review" are keyed to that root. This change does not solve it.
#### Scenario: One session for both
- **WHEN** the editor and a Review tab of the same worktree ask for the session
- **THEN** both get the one session, created with the tab's rule for its Space root (the Space's root only when the Space is local), whichever asked first.
#### Scenario: A deleted file
- **WHEN** the next file in the list was deleted
- **THEN** it is skipped and the one after it opens.
#### Scenario: A Review never shown
- **WHEN** the worktree has no Review tab open and the session has read nothing
- **THEN** the command refreshes the session once, then marks and moves; no second listing code is used.
#### Scenario: Unsaved edits
- **WHEN** the buffer has unsaved edits
- **THEN** nothing is marked or opened and the item says "Save first".
#### Scenario: Two panes
- **WHEN** two editors are shown and one has the keyboard
- **THEN** ⌥⌘V is served by that one and by no other: only the editor that has the keyboard registers the row as available.
