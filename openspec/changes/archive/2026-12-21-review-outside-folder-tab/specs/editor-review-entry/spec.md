## ADDED Requirements

### Requirement: A file outside the Space's folder, opened from its Review, belongs to that Review
In a Space whose root is a folder of its repository, a file of the repository outside that folder that is opened in an editor tab **from the Space's Review** (a row, a note, Open File at a line, or ⌥⌘V's next file) SHALL have, for the editor, the Review's own worktree: the root SHALL be the Review's root as `reviewLocation(root:)` spells it, and the path SHALL be the one Review lists, from the repository's top level. So the file's viewed mark (the editor's item and ⌥⌘V), its notes inbox, Review File, Review Change at Cursor and Open in Review SHALL be those of that Review, and Open in Review SHALL show the Review's one tab, never a second one for the repository's top level. A tab opened any other way, a file inside the folder, and a file of another worktree SHALL resolve as they do without this requirement. The root SHALL apply only while Git says that the root's folder and the file are in the same repository top level (a nested repository, a submodule, another linked worktree, and a folder that is gone are not), whatever way the paths are spelled; otherwise the tab resolves as if it had none.
#### Scenario: A viewed mark made in the editor
- **WHEN** the Space is `<repo>/app`, Review lists `lib/y.swift`, the file is opened from Review and marked viewed in the editor
- **THEN** the file is viewed in the Space's Review at once, and stays viewed when that Review saves its marks.
#### Scenario: A viewed mark made in Review
- **WHEN** the file is marked viewed in the Space's Review
- **THEN** the editor's item for that tab shows it viewed.
#### Scenario: ⌥⌘V marks
- **WHEN** the person presses ⌥⌘V in that tab
- **THEN** the file is marked in the Space's Review.
#### Scenario: ⌥⌘V opens the next file
- **WHEN** the walk of ⌥⌘V opens a file outside the folder
- **THEN** the tab it opens has the Space's Review's root.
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
- **WHEN** Git answers that a tab's root is not in the file's repository (the file is in another worktree, a nested repository), or the local folder is gone
- **THEN** the tab resolves as a tab with no root does.
#### Scenario: Git does not answer for the root
- **WHEN** the root's folder may be there but Git does not answer for it (a dropped connection, a timeout, no repository any more)
- **THEN** the worktree of the file is unknown, as when Git does not answer for the file, and not the top level's.
#### Scenario: A root spelled through a symbolic link
- **WHEN** the Space's root is spelled through a symbolic link, so Git's top level is another spelling of the same place
- **THEN** the tab has the root as the Review spells it.

### Requirement: Saving one tab of a file brings its clean twin along
When a save succeeds, the other tabs of the same file at the same location (the Space's Review's tab with a root, and one without) that have no unsaved edits SHALL take what was saved, with no notice of a change on disk, since the person made the write. A twin with unsaved edits SHALL be treated as it is when another program changes the file: marked changed, with Keep Mine.
#### Scenario: Saving one of the two tabs
- **WHEN** the same file is open in a tab with a root and in one without, and the person edits and saves one
- **THEN** the other, which had no edits, shows the saved text and no "changed on disk" notice.
#### Scenario: A twin with edits
- **WHEN** the other tab has unsaved edits of its own
- **THEN** it is marked as changed on disk and offers Keep Mine.
#### Scenario: A second tab after edits
- **WHEN** a tab without a root has unsaved edits and the file is opened from the Space's Review
- **THEN** the new tab is clean and shows the text on disk; its notes quote and place lines by its own text.

### Requirement: A tab keeps the Review it was opened from
The Review a tab was opened from SHALL be part of the tab's identity, SHALL NOT change while the tab is open, and SHALL be saved with the session and restored with it. A session saved without it SHALL restore tabs that have none. A saved root SHALL be dropped when it is not an absolute normalized path without `.` or `..` components or a NUL byte, when it is the tab's own location root, and when the tab is not a file or is a draft.
#### Scenario: Relaunch
- **WHEN** wooloo is restarted with such a tab open
- **THEN** the tab comes back with the same root, and its mark, inbox and Open in Review are the Space's Review's again.
#### Scenario: A root that cannot be one
- **WHEN** a saved tab's root is relative, has a `..` component or a trailing slash, equals the tab's location, or is on a tab that is not a file
- **THEN** the tab comes back without it.
#### Scenario: An older session
- **WHEN** a session saved before this change is restored
- **THEN** its tabs have no root and resolve as they did.
