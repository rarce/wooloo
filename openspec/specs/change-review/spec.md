# change-review Specification

## Purpose
Review the changes of a worktree in one tab: its scopes, reads that never write or lock the index, viewed marks, live refresh and the placeholders for files without hunks, and the stage, unstage and discard actions with their undo.

## Requirements

### Requirement: One review tab per worktree
The app SHALL show a Space's changes in a Review Changes tab for one worktree root, opened or focused by the same rule as a file's tab, restored with the session, and closed like any tab.
#### Scenario: Opening twice
- **WHEN** Open Review Changes runs twice for the same worktree
- **THEN** one tab exists and it has the focus.
#### Scenario: Two worktrees
- **WHEN** a second worktree is chosen in the picker
- **THEN** that worktree's tab is opened or focused and the first tab's content does not change.
#### Scenario: Restoring
- **WHEN** the app is restarted with a review tab open
- **THEN** the tab returns for the same worktree, on the first scope that has changes, with its viewed marks.
#### Scenario: Nothing to review
- **WHEN** a restored tab's worktree has no changes in any scope
- **THEN** it opens on Unstaged with the empty state.

### Requirement: The picker lists the worktrees of the Space
The picker SHALL offer the Space's own checkout and the listed worktrees that are a crew role's worktree or that contain the cwd of a pane of the Space, each with its role, agent or branch and its state, and no other worktree.
#### Scenario: A crew with worktrees
- **WHEN** a Space has a crew whose roles use worktrees
- **THEN** the picker shows the checkout and each role's worktree labelled with the role.
#### Scenario: An unrelated worktree
- **WHEN** the repository has a worktree that no role and no pane of the Space uses
- **THEN** the picker does not list it.
#### Scenario: Nested worktrees
- **WHEN** a pane's cwd is inside a worktree that is itself inside another listed worktree
- **THEN** the pane is attributed to the innermost one.

### Requirement: Four scopes, two of them read-only
The surface SHALL offer Unstaged (index to working tree, with untracked files), Staged (HEAD to index), All (HEAD to working tree) and Branch (merge base with the base branch to working tree), and SHALL hide Branch with the reason when no base resolves.
#### Scenario: Branch base order
- **WHEN** the base is resolved
- **THEN** the crew role's base wins over `origin/HEAD`, which wins over `init.defaultBranch`, which wins over `main`, then `master`; each is used only if it exists.
#### Scenario: No base
- **WHEN** none of them exists
- **THEN** the Branch scope is disabled and says why.
#### Scenario: New file
- **WHEN** an agent created a file and has not added it
- **THEN** it is listed in Unstaged and All as an addition.
#### Scenario: A new directory with files
- **WHEN** an agent created a directory with files and has not added it
- **THEN** each file is listed, not the directory.
#### Scenario: Awkward names
- **WHEN** a changed path contains `[`, `*` or `:` or is read from a subdirectory of the worktree
- **THEN** its patch and counts are those of exactly that file.
#### Scenario: Unborn HEAD
- **WHEN** the repository has no commit
- **THEN** Staged and All compare with the empty tree.

### Requirement: Reading never takes the index lock
Every read of the review SHALL leave the index and its lock as it found them, locally and over SSH.
#### Scenario: A lock is held
- **WHEN** `index.lock` exists during a refresh
- **THEN** the refresh succeeds, shows the same changes as without the lock, and does not remove the lock.
#### Scenario: Stale stat data
- **WHEN** a file has been touched without a change in content
- **THEN** the refresh does not rewrite the index and the file is not listed.
#### Scenario: Mode only and empty files
- **WHEN** a file's only change is its mode, or it is a new empty file
- **THEN** it stays listed with 0 additions and 0 deletions.

### Requirement: A patch is read with the options it is decoded with
Every patch the review reads SHALL be requested and decoded with the same diff options, so a patch made with whitespace ignored always carries the mark that stops staging.
#### Scenario: Whitespace ignored
- **WHEN** a review patch is read with whitespace ignored
- **THEN** its command has `-w` and its text carries the `ignores-whitespace` mark, for every scope.

### Requirement: A list of files and one continuous scroll
The surface SHALL list every changed file with its additions and deletions, status, staged state and viewed mark, and SHALL show all their diffs in one scroll, each file foldable.
#### Scenario: Order
- **WHEN** the files are listed
- **THEN** they are in path order, and choosing one scrolls its header to the top.
#### Scenario: A folded file
- **WHEN** a file is folded
- **THEN** only its header is drawn and its patch is not fetched.

### Requirement: Patches load on demand
The surface SHALL show the list and counts from one read of status and numstat and SHALL fetch the patch of a file only when its rows are about to be visible and it is not folded.
#### Scenario: A large change
- **WHEN** a worktree has thousands of changed files
- **THEN** the list appears before any patch is fetched and the patches of the visible files are fetched in one batch.
#### Scenario: A patch over the limit
- **WHEN** a file's patch is cut by the read limit
- **THEN** the file shows "Too large to show" and offers Open File.

### Requirement: The review follows the agent
The surface SHALL refresh while its tab is visible in an active window, from file events locally and from a poll over SSH, and SHALL keep the reader's place, folds, viewed marks and selection.
#### Scenario: A steady writer
- **WHEN** files change continuously
- **THEN** a refresh happens at least every 2 seconds and never while another is running.
#### Scenario: An edit that keeps the counts
- **WHEN** over SSH a line is changed from `a` to `b` and, after a poll, from `b` to `c`
- **THEN** the second poll sees the change and the row shows `c`.
#### Scenario: A slow read
- **WHEN** a read takes 2 seconds
- **THEN** the next poll waits at least 6 seconds.
#### Scenario: Hidden or inactive
- **WHEN** the tab is hidden or the window is not active
- **THEN** no read runs, and one refresh runs when it is shown again.
#### Scenario: An idle SSH worktree
- **WHEN** a minute has passed with no change
- **THEN** the poll interval is 10 seconds, and a change brings it back to 2.
#### Scenario: Build output
- **WHEN** a build writes thousands of files in an ignored folder
- **THEN** no refresh starts.
#### Scenario: An edit above the reader
- **WHEN** the agent adds a file whose path sorts above the reader's position
- **THEN** the rows the reader sees do not move.
#### Scenario: A file with no changes left
- **WHEN** a file's changes disappear
- **THEN** it stays in the list struck out until Refresh Review runs.

### Requirement: Viewed marks follow the content
A file's viewed mark SHALL be keyed by worktree, path, the path's blob in HEAD (or the repository's empty blob) and the hash of the working-tree file's bytes, independently of the scope, and computing it SHALL not run a clean filter.
#### Scenario: Staging
- **WHEN** a viewed file's hunk is staged
- **THEN** the file stays viewed.
#### Scenario: An edit
- **WHEN** the agent edits a viewed file
- **THEN** the file is no longer viewed.
#### Scenario: A commit
- **WHEN** HEAD moves to a commit that changes the file
- **THEN** the mark is dropped.
#### Scenario: A filtered file
- **WHEN** a file uses a clean filter that writes objects
- **THEN** computing the viewed key starts no filter and writes no object.
#### Scenario: An edit that keeps counts and size
- **WHEN** a viewed file is edited from `a` to `b` and then to `c`
- **THEN** it is no longer viewed after each edit.
#### Scenario: A touch
- **WHEN** a viewed file is only touched, in a repository with `autocrlf`
- **THEN** it stays viewed.
#### Scenario: Counter
- **WHEN** 3 of 12 changed files are viewed
- **THEN** the header reads "3 of 12 viewed".

### Requirement: Files that are not text have placeholders
A binary file, an LFS pointer, a submodule and a file too large to show SHALL be shown as one line saying what they are, with Open File and Copy Path.
#### Scenario: Binary
- **WHEN** a changed file is binary
- **THEN** the review shows "Binary file" and no hunks.

### Requirement: The review opens without a review view
Open Review Changes and Review Worktree… SHALL work when no review view is shown, whenever the Space has a Git location.
#### Scenario: From the palette
- **WHEN** no review tab exists and Open Review Changes runs
- **THEN** the review of the Space's checkout opens.
#### Scenario: No repository
- **WHEN** the Space has no Git location
- **THEN** both commands are unavailable.

### Requirement: The editor's change marker opens the review at the hunk
An Option-click on a change marker in the editor, or its menu item, SHALL open the review of the file's worktree at the hunk that contains the line.
#### Scenario: Plain click
- **WHEN** a marker is clicked without Option
- **THEN** the editor reveals it as before.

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

Checks. CI (Docker-checked where Foundation-only): `ReviewWorktreesTests`, `ReviewScopeTests`, `ReviewViewedKeysTests`, `ReviewModelTests`, `ReviewUpdatesTests` (fake clock); macOS CI: `WorkspaceFilesReviewTests` (sandbox repositories: scopes, rename, untracked, unborn HEAD, `index.lock` held, index bytes and mtime unchanged, fake `ssh`), `ReviewSurfaceTests` (the opening commands without a view, the picker, the editor gutter). Mac: capture the surface, edit through a real agent, a crew with role worktrees.

Checks (actions and undo, #392). CI (Docker-checked where Foundation-only): `ReviewActionsTests` (availability matrix, discard plan, tab paths, staleness), `ReviewUndoTests` (guarded undo and redo, partial undo, caps, entry names); macOS CI: `GitRestoreTests` (whole-file stage, unstage, discard, restores, modes, symlinks, filters, `index.lock`), `ReviewActionsFlowTests` (index-line ids, Stage all viewed through a session, one undo for several files, the one busy state, staleness), `ReviewUndoManagerTests`, `ReviewUndoWindowTests` (the window answers undo only for the focused review), `WorkspaceDocumentStoreTests` (guarded tab reload after a discard, its undo and redo). Mac, unticked and collected in #397: the real-repository flows, ⌘Z in the review and not in the editor or explorer, a refused undo after an agent edit, the 2 MB discard and the Trash.
