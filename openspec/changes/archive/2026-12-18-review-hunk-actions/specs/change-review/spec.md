## ADDED Requirements

### Requirement: Actions follow the scope
Wooloo SHALL offer stage and discard on the Unstaged scope and unstage on the Staged scope, for a file, a hunk or a line selection, and SHALL offer no change action on the All and Branch scopes. An action that is not offered SHALL say why when there is a reason, naming the scope that allows it. An untracked file SHALL offer file-level actions only.
#### Scenario: Staging in Unstaged
- **WHEN** the person stages a hunk in the Unstaged scope
- **THEN** only that hunk is added to the index and the diff refreshes with the hunk gone from Unstaged and present in Staged.
#### Scenario: A read-only scope
- **WHEN** the person looks at a hunk in the Branch scope
- **THEN** stage, unstage and discard are unavailable and the reason says to switch to Unstaged or Staged.
#### Scenario: A file the core refuses at hunk level
- **WHEN** a hunk belongs to a binary file, a symlink or an untracked file
- **THEN** the hunk actions are unavailable with the core's reason and the file-level action stays available when it is allowed.
#### Scenario: Whitespace is ignored
- **WHEN** Ignore Whitespace is on and the person looks at a hunk or selects lines
- **THEN** the hunk and line actions are unavailable with "Hunk and line actions are off while whitespace is ignored", and the file-level actions stay available.

### Requirement: File-level actions behave like Git
Wooloo SHALL stage a whole file as `git add` does (clean filters, executable bit, symlinks, deletion as removal), SHALL unstage a whole file by restoring its HEAD entry or removing the entry when HEAD has none (a renamed file restores both paths together), and SHALL discard a tracked file by writing its index content to the work tree through the smudge filters, and each of them SHALL check the index entry, and the work tree where it matters, while holding `index.lock`.
#### Scenario: A binary or new file
- **WHEN** the person stages a binary file, a new file or a deleted file
- **THEN** the file is staged as `git add` would stage it.
#### Scenario: Unstaging a rename
- **WHEN** the person unstages a file that was renamed in the index
- **THEN** the old path returns to its HEAD entry and the new path leaves the index, in one write.
#### Scenario: Discarding a staged-added file
- **WHEN** the person discards the unstaged changes of a file that is staged as added
- **THEN** the file returns to its staged content, and it does not go to the Trash.
#### Scenario: A conflicted file
- **WHEN** a file has an unmerged entry
- **THEN** no action is offered and the reason says to resolve the conflict first.

### Requirement: An action applies only to the diff the person saw
Wooloo SHALL run an action with the staging base read at the time of the action and the patch on screen, and SHALL refuse it, refresh the file and say so if the index or the work tree no longer match.
#### Scenario: The agent edits the file first
- **WHEN** an agent edits a file after the diff was shown and the person stages one of its hunks
- **THEN** nothing is staged, the file is refreshed and the person is told that the file changed.
#### Scenario: Full ids in the patch
- **WHEN** the review reads a file's patch
- **THEN** the patch's `index` line carries full object ids.

### Requirement: Undo belongs to the review
Wooloo SHALL keep an undo manager for the review surface that answers Undo and Redo only while that surface has focus, SHALL treat one action, even across several files, as one undo step, and an undo SHALL apply only if the file is still as the action left it, and otherwise change nothing and say why.
#### Scenario: Undo of a discard
- **WHEN** the person discards a hunk and then presses Undo with the review focused and the file unchanged since
- **THEN** the hunk's content is back in the working tree, with the file's mode and line endings as before.
#### Scenario: The file changed since
- **WHEN** the file was edited after the discard and the person presses Undo
- **THEN** the file is not touched and the person is told the file changed after the discard.
#### Scenario: Redo of a discard
- **WHEN** the person undoes a discard and presses Redo
- **THEN** the discarded content is removed again only if the file still holds what the undo wrote.
#### Scenario: A file recreated by a discard
- **WHEN** a discard recreates a file that was deleted from the working tree and the person presses Undo
- **THEN** the file is removed, not moved to the Trash, only if it still holds what the discard wrote; otherwise it is left and the undo is refused. Redo recreates it only if the path is still absent.
#### Scenario: An agent writes right after the discard
- **WHEN** an agent writes the file immediately after the discard and the person presses Undo
- **THEN** the agent's content is not overwritten and the person is told the file changed.
#### Scenario: Another view has focus
- **WHEN** an editor or the explorer has focus and the person presses Undo
- **THEN** nothing the review did is undone.
#### Scenario: After clicking a header button
- **WHEN** the person clicks a hunk header button and then presses Undo
- **THEN** the review's action is undone.

### Requirement: Undo restores the exact index state
Wooloo SHALL restore an index entry only if the current entry equals the one the action left, and SHALL restore an intent-to-add entry as intent-to-add, not as an empty staged file.
#### Scenario: Intent-to-add file
- **WHEN** the person stages a hunk of an intent-to-add file and then undoes it
- **THEN** the entry is intent-to-add again: the diff shows a new file and the staged diff shows nothing.
#### Scenario: The entry changed
- **WHEN** another process changed the entry after the action and the person presses Undo
- **THEN** the index is not written and the person is told the entry changed.

### Requirement: Discards ask only when they must
Wooloo SHALL discard one hunk or a line selection inside one file without asking, SHALL ask before discarding a whole file or changes in several files, SHALL keep the previous content for undo up to 1 MB per file and 4 MB per undo step, counting both byte strings of a step, and SHALL decide whether to ask and whether it can be undone before writing anything.
#### Scenario: One hunk
- **WHEN** the person discards one hunk
- **THEN** it is discarded at once and Undo is available.
#### Scenario: Several files
- **WHEN** the person discards changes in three files
- **THEN** a confirmation names the three files and says that it can be undone.
#### Scenario: Too large to undo
- **WHEN** a discard would replace more than 1 MB of content
- **THEN** wooloo asks, says it cannot be undone, writes nothing until confirmed, and registers no undo entry.

### Requirement: New files go to the Trash
Wooloo SHALL move a whole untracked file to the Trash when it is discarded, and SHALL move an intent-to-add file to the Trash and remove its index entry as one action, and neither SHALL be deleted outright.
#### Scenario: A new untracked file
- **WHEN** the person discards a whole untracked file
- **THEN** it moves to the Trash and Undo takes it back.
#### Scenario: An intent-to-add file
- **WHEN** the person discards an intent-to-add file
- **THEN** its index entry is removed while `index.lock` is held and the file moves to the Trash, so the file does not show as deleted afterwards.
#### Scenario: Undo of an intent-to-add discard
- **WHEN** the person presses Undo after discarding an intent-to-add file
- **THEN** the file returns from the Trash and its intent-to-add entry is written back, as one step.
#### Scenario: Undo that cannot be whole
- **WHEN** the path is occupied again or the path has an index entry again
- **THEN** the undo is refused as a whole: neither the file nor the entry is restored.

### Requirement: Editor tabs are respected
Wooloo SHALL refuse to discard changes in a file that has an editor tab with unsaved changes, SHALL allow staging and unstaging it, and SHALL reload a clean tab of the file after a discard or its undo.
#### Scenario: A dirty tab and a discard
- **WHEN** a file has an editor tab with unsaved edits and the person discards a hunk in it
- **THEN** nothing is discarded and the reason says to save or close the tab.
#### Scenario: A dirty tab and a stage
- **WHEN** a file has an editor tab with unsaved edits and the person stages a hunk in it
- **THEN** the hunk is staged from the content on disk that was reviewed.
#### Scenario: A clean tab
- **WHEN** the tab has no unsaved edits and the person discards a hunk
- **THEN** the tab shows the file as it is after the discard.

### Requirement: Stage all viewed
Wooloo SHALL offer, in the Unstaged scope, an action that stages every file marked viewed that has unstaged changes, one file at a time, stopping at the first refusal, with one undo step for the files it did stage.
#### Scenario: Some files viewed
- **WHEN** two of five changed files are marked viewed and the person chooses Stage all viewed
- **THEN** exactly those two files are staged, the other three stay unstaged, and one Undo reverts both.
#### Scenario: A file changed meanwhile
- **WHEN** the third of five viewed files changed after its diff was shown
- **THEN** wooloo stages the first two, stops, says "Staged 2 of 5" with the file's name and that it changed, and one Undo restores exactly those two.
