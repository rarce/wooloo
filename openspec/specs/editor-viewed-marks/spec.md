# editor-viewed-marks Specification

## Purpose
How the editor marks a file viewed with Review's key and shows its viewed state, from the same marks Review keeps for the worktree.

## Requirements

### Requirement: The editor marks a file viewed with Review's key
The editor SHALL show whether the file it has open is viewed, and let the person mark it viewed and unmark it, with the same mark Review uses: the key SHALL be the worktree's root (as Review spells it), the file's path from that root, the path's blob in HEAD, taken as Review's list takes it (the left side of the path's record in the work tree's and the index's `diff-index -M --raw` against HEAD, so a renamed file has the blob of its old path, and for any other path its blob in HEAD, the repository's empty blob when HEAD lacks it), and the hash of the working-tree file's bytes computed as the review listing computes it, so that a symbolic link is hashed by what `readlink` prints (its link text and a newline, as Review's does) and not by the target the editor opens, and the hash itself runs no filter (`--no-filters`). Reading the file's state SHALL write no object and SHALL NOT touch the index; as the listing's own `status` does, it may run a clean filter that the repository configures for the path, so the editor runs no filter that Review does not. The editor SHALL NOT take the hash from the version it read. The key SHALL be computed again when the file's version, its path, its worktree or the repository's state changes, off the main thread, and an answer for an older state SHALL be dropped. The mark SHALL be available for a file that Review lists in some scope, in a repository, with a known key: one that `status` has an entry for (so not an ignored file, and a new empty file is), and that is not only stat-dirty, which is a tracked file whose work tree differs from HEAD, whose index differs from HEAD (also after the change was undone in the file), or whose mode changed. The read SHALL be the one batch that names the whole repository's changes, so its cost is that of Review's first batch and no second parser is written.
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
#### Scenario: The repository changes
- **WHEN** the file's HEAD or index changes (a commit by an agent, a `git restore --staged`) while it is open
- **THEN** the key is read again, and the item, the mark and the availability of ⌥⌘V follow what Review lists now.
#### Scenario: An ignored file
- **WHEN** the open file is ignored by Git (`.env`, build output)
- **THEN** there is no viewed item.
#### Scenario: A new empty file
- **WHEN** the open file is new and empty
- **THEN** it can be marked, as Review lists it.
#### Scenario: A file Review lists nowhere
- **WHEN** the open file's work tree and index are both its HEAD blob
- **THEN** there is no viewed item and ⌥⌘V does not apply.
#### Scenario: Staged and then undone in the file
- **WHEN** a file was staged with another content and then returned to its HEAD content in the work tree
- **THEN** it can be marked, as in Review, which lists it in Staged and Unstaged.
#### Scenario: A renamed file
- **WHEN** a file was renamed with Git, with or without changes
- **THEN** the editor's key has the old path's blob as `headBlob`, as Review's has, and the mark made in one is seen in the other.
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
#### Scenario: Two panes
- **WHEN** two editors are shown and one has the keyboard
- **THEN** ⌥⌘V is served by that one and by no other: only the editor that has the keyboard registers the row as available.

### Requirement: The viewed item is in the status bar
The status bar SHALL show the viewed state of a markable file as a leading item after the counts: "Mark Viewed" with an empty circle when it is not viewed and "Viewed" with a filled one when it is, a button that marks or unmarks, disabled with its reason as help when it cannot. The item SHALL be one element for VoiceOver with its state as its value.
#### Scenario: Toggling
- **WHEN** the person presses the item twice on a saved file that Review lists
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
