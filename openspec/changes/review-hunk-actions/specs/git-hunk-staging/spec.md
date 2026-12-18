## ADDED Requirements

### Requirement: Actions follow the scope
Wooloo SHALL offer stage and discard on the Unstaged scope and unstage on the Staged scope, for a file, a hunk or a line selection, and SHALL offer no change action on the All and Branch scopes. An action that is not offered SHALL say why when there is a reason, naming the scope that allows it.
#### Scenario: Staging in Unstaged
- **WHEN** the person stages a hunk in the Unstaged scope
- **THEN** only that hunk is added to the index and the diff refreshes with the hunk gone from Unstaged and present in Staged.
#### Scenario: A read-only scope
- **WHEN** the person looks at a hunk in the Branch scope
- **THEN** stage, unstage and discard are unavailable and the reason says to switch to Unstaged or Staged.
#### Scenario: A file the core refuses at hunk level
- **WHEN** a hunk belongs to a binary file or a symlink
- **THEN** the hunk actions are unavailable with the core's reason and the file-level action stays available when the core allows it.

### Requirement: An action applies only to the diff the person saw
Wooloo SHALL run an action against the index blob and the working-tree content hash of the diff on screen, and SHALL refuse it, refresh the file and say so if either changed.
#### Scenario: The agent edits the file first
- **WHEN** an agent edits a file after the diff was shown and the person stages one of its hunks
- **THEN** nothing is staged, the file is refreshed and the person is told that the file changed.

### Requirement: Undo belongs to the review
Wooloo SHALL keep an undo manager for the review surface that answers Undo and Redo only while that surface has focus, and an undo SHALL restore the state before the action only if the file is still as the action left it.
#### Scenario: Undo of a discard
- **WHEN** the person discards a hunk and then presses Undo with the review focused and the file unchanged since
- **THEN** the hunk's content is back in the working tree, with the file's mode and line endings as before.
#### Scenario: The file changed since
- **WHEN** the file was edited after the discard and the person presses Undo
- **THEN** the file is not touched and the person is told the file changed after the discard.
#### Scenario: Another view has focus
- **WHEN** an editor or the explorer has focus and the person presses Undo
- **THEN** nothing the review did is undone.

### Requirement: Discards ask only when they must
Wooloo SHALL discard one hunk or a line selection inside one file without asking, SHALL ask before discarding a whole file or changes in several files, and SHALL keep the previous content for undo up to 1 MB per file.
#### Scenario: One hunk
- **WHEN** the person discards one hunk
- **THEN** it is discarded at once and Undo is available.
#### Scenario: Several files
- **WHEN** the person discards changes in three files
- **THEN** a confirmation names the three files and says that it can be undone.
#### Scenario: Too large to undo
- **WHEN** a discard would replace more than 1 MB of content
- **THEN** wooloo asks, says it cannot be undone, and registers no undo entry.
#### Scenario: A new untracked file
- **WHEN** the person discards a whole untracked file
- **THEN** it moves to the Trash, never deleted outright, and Undo takes it back.

### Requirement: Editor tabs are respected
Wooloo SHALL refuse to discard changes in a file that has an editor tab with unsaved changes, and SHALL reload a clean tab of the file after a discard or its undo.
#### Scenario: A dirty tab
- **WHEN** a file has an editor tab with unsaved edits and the person discards a hunk in it
- **THEN** nothing is discarded and the reason says to save or close the tab.
#### Scenario: A clean tab
- **WHEN** the tab has no unsaved edits and the person discards a hunk
- **THEN** the tab shows the file as it is after the discard.

### Requirement: Stage all viewed
Wooloo SHALL offer, in the Unstaged scope, an action that stages every file marked viewed that has unstaged changes, as a single undoable action.
#### Scenario: Some files viewed
- **WHEN** two of five changed files are marked viewed and the person chooses Stage all viewed
- **THEN** exactly those two files are staged, the other three stay unstaged, and one Undo reverts both.
