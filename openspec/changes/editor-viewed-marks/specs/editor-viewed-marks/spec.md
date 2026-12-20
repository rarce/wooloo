## ADDED Requirements

### Requirement: The editor marks a file viewed with Review's key
The editor SHALL show whether the file it has open is viewed, and let the person mark it viewed and unmark it, with the same mark Review uses: the key SHALL be the worktree's root (as Review spells it), the file's path from that root, the path's blob in HEAD (the repository's empty blob when HEAD lacks it) and the hash of the working-tree file's bytes computed as the review listing computes it, so that a symbolic link is hashed by its link text and not by the target the editor opens, and no clean filter is run. The editor SHALL NOT take the hash from the version it read. The key SHALL be computed again when the file's version, its path or its worktree changes, off the main thread, and an answer for an older state SHALL be dropped. The mark SHALL be available only for a file with changes against HEAD, in a repository, with a known key.
#### Scenario: The same key as Review
- **WHEN** a file is open in the editor and in a Review tab of its worktree
- **THEN** the editor's key equals the Review entry's key, also when the file is a symbolic link.
#### Scenario: A mark made in the editor
- **WHEN** the person marks the open file viewed
- **THEN** the file shows as viewed in a Review tab of that worktree at once, and stays viewed when that tab saves its marks.
#### Scenario: A mark made in Review
- **WHEN** the person marks the file viewed in Review
- **THEN** the editor's item shows it viewed.
#### Scenario: An edit
- **WHEN** the file changes on disk after it was marked
- **THEN** it is no longer viewed, in the editor and in Review.
#### Scenario: A file that equals HEAD
- **WHEN** the open file has no changes against HEAD
- **THEN** it cannot be marked and the item says why.
#### Scenario: Outside a repository
- **WHEN** the file is in no repository
- **THEN** there is no viewed item and the command does not apply.

### Requirement: A buffer with unsaved changes cannot be marked
While the open file has unsaved changes, marking it viewed SHALL be unavailable and the reason SHALL be "Save first", because the mark is of the content on disk, which is not what the person is reading. Unmarking SHALL be unavailable for the same reason.
#### Scenario: Dirty buffer
- **WHEN** the buffer has unsaved changes and the person looks at the item or presses ⌥⌘V
- **THEN** nothing is marked, the item is disabled and its help says "Save first".

### Requirement: Mark Viewed has a key in the editor
Wooloo SHALL mark the open file viewed with ⌥⌘V (Review's "Mark Viewed and Go to Next File") while an editor's text view has the keyboard and the file can be marked, and SHALL leave the key to the place that has the keyboard otherwise. In the editor the command only marks: it does not move to another file, and it does not unmark.
#### Scenario: The editor has the keyboard
- **WHEN** the editor's text view has the keyboard, the file has changes and is saved, and the person presses ⌥⌘V
- **THEN** the file is viewed.
#### Scenario: Already viewed
- **WHEN** the file is viewed and the person presses ⌥⌘V
- **THEN** nothing changes and the menu item is disabled.

### Requirement: The viewed item is in the status bar
The status bar SHALL show the viewed state of a markable file as a leading item after the counts: "Mark Viewed" with an empty circle when it is not viewed and "Viewed" with a filled one when it is, a button that marks or unmarks, disabled with its reason as help when it cannot. The item SHALL be one element for VoiceOver with its state as its value.
#### Scenario: Toggling
- **WHEN** the person presses the item twice on a saved file with changes
- **THEN** the file is viewed and then not viewed.

### Requirement: Marking a file advances the baseline of what changed on disk
When the open file becomes viewed, whether the mark was made in the editor or in Review, the tab's baseline of changes on disk (the unseen change) SHALL be dropped, with its notice, tint and marker.
Unmarking SHALL NOT bring the notice or the baseline back: the baseline is not kept once dropped.
#### Scenario: Marking after a reload
- **WHEN** a file was rewritten on disk, its notice says "Changed on disk", and the person marks it viewed
- **THEN** the notice is gone.
#### Scenario: Unmarking
- **WHEN** the person marks that file viewed and then unmarks it
- **THEN** the notice does not come back.
