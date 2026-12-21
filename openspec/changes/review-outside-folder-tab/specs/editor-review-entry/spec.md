## ADDED Requirements

### Requirement: A file outside the Space's folder, opened from its Review, belongs to that Review
In a Space whose root is a folder of its repository, a file of the repository outside that folder that is opened in an editor tab **from the Space's Review** (a row, a note, Open File at a line, or ⌥⌘V's next file) SHALL have, for the editor, the Review's own worktree: the root SHALL be the Review's root as `reviewLocation(root:)` spells it, and the path SHALL be the one Review lists, from the repository's top level. So the file's viewed mark (the editor's item and ⌥⌘V), its notes inbox, Review File, Review Change at Cursor and Open in Review SHALL be those of that Review, and Open in Review SHALL show the Review's one tab, never a second one for the repository's top level. A tab opened any other way, a file inside the folder, and a file of another worktree SHALL resolve as they do without this requirement. The root SHALL apply only while the file is in the same repository top level as the root's folder; otherwise the tab resolves as if it had none.
#### Scenario: A viewed mark made in the editor
- **WHEN** the Space is `<repo>/app`, Review lists `lib/y.swift`, the file is opened from Review and marked viewed in the editor
- **THEN** the file is viewed in the Space's Review at once, and stays viewed when that Review saves its marks.
#### Scenario: A viewed mark made in Review
- **WHEN** the file is marked viewed in the Space's Review
- **THEN** the editor's item for that tab shows it viewed.
#### Scenario: ⌥⌘V
- **WHEN** the person presses ⌥⌘V in that tab, and when the walk of ⌥⌘V opens a file outside the folder
- **THEN** the file is marked in the Space's Review, and the walk's next tab has the Review's root too.
#### Scenario: A note
- **WHEN** a note is added in that tab
- **THEN** it is in the inbox of the Space's Review, with the path `lib/y.swift`, and that Review's tray shows it.
#### Scenario: Open in Review
- **WHEN** Review File or the peek's Open in Review is chosen in that tab while the Space's Review is open
- **THEN** that tab is shown at the file and no other Review is opened.
#### Scenario: A file inside the folder
- **WHEN** a file of `app/` is opened from Review
- **THEN** it is the Space's own tab with no root of its own, as the explorer would open it.
#### Scenario: The same file from two Reviews
- **WHEN** the file is opened from the Space's Review and then from a Review of `<repo>` itself
- **THEN** there are two tabs, each with its Review's marks and notes, and their titles say which Review.
#### Scenario: A root that does not hold the file
- **WHEN** a tab's root is no longer in the file's repository (the folder is gone, or the file is in another worktree)
- **THEN** the tab resolves as a tab with no root does.

### Requirement: A tab keeps the Review it was opened from
The Review a tab was opened from SHALL be part of the tab's identity and SHALL be saved with the session and restored with it. A session saved without it SHALL restore tabs that have none, and a saved root that is not an absolute path SHALL be dropped.
#### Scenario: Relaunch
- **WHEN** wooloo is restarted with such a tab open
- **THEN** the tab comes back with the same root, and its mark, inbox and Open in Review are the Space's Review's again.
#### Scenario: An older session
- **WHEN** a session saved before this change is restored
- **THEN** its tabs have no root and resolve as they did.
