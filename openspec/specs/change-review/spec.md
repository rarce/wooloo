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
The surface SHALL offer Unstaged (index to working tree, with untracked files), Staged (HEAD to index), All (HEAD to working tree) and Branch (merge base with the base branch to working tree), and SHALL disable Branch, with the reason, when no base resolves. Choosing a disabled Branch by any path SHALL change nothing but the message, and no read of it SHALL end in the full-screen error.
#### Scenario: Branch base order
- **WHEN** the base is resolved
- **THEN** the crew role's base wins over `origin/HEAD`, which wins over `init.defaultBranch`, which wins over `main`, then `master`; each is used only if it exists.
#### Scenario: No base
- **WHEN** none of them exists
- **THEN** the Branch scope is disabled and says why: its reason is the segment's help text, `branchNote`.
#### Scenario: Choosing Branch with no base
- **WHEN** the person chooses Branch by a click the control lets through, by the menu command or by the palette
- **THEN** the scope does not change, the reason is in the message strip, and the review does not show "Could not read changes"; the menu and palette entries are unavailable.
#### Scenario: The base disappears
- **WHEN** Branch is shown and a refresh finds that its base branch no longer exists
- **THEN** the review returns to Unstaged and the strip says why, instead of the full-screen error.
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

Checks. CI: `ReviewCritiqueFixesTests` (no base: note, refusal, no error, command unavailable; a base that goes), `ReviewScopeTests` for the base order. Mac: the segment looks disabled in a repository with no base.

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
#### Scenario: No buttons for what a scope never does
- **WHEN** the review shows the All or Branch scope
- **THEN** file and hunk headers show no Stage, Unstage or Discard button, only Add Note; the menu items and keys of those actions still say why they are unavailable.
#### Scenario: An action is running
- **WHEN** an action runs in the Unstaged scope
- **THEN** the headers show Stage and Discard disabled with "Working…", and no Unstage.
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
#### Scenario: From the file list
- **WHEN** the person stages a hunk, clicks a file in the review's file list and chooses Edit > Undo
- **THEN** the stage is undone, and the menu item named the step ("Undo Stage Hunk") while the list had the keyboard.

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

### Requirement: Keyboard movement selects
Wooloo SHALL make Next and Previous Change select the changed lines of the next or previous hunk, across files, and Next File selects the first changed line of the next file and Previous File, from a change that is not its file's first, that file's own first change, else the previous file's, and SHALL scroll the target to the top; at the ends of the list the selection SHALL stay and the person SHALL be told by a beep.
#### Scenario: Previous File inside a file
- **WHEN** the selection is in the second hunk of a file and the person goes to the previous file
- **THEN** the first change of the same file is selected; pressed again, the first change of the file before.
#### Scenario: Across files
- **WHEN** the selection is in the last hunk of a file and the person goes to the next change
- **THEN** the first hunk of the next file is selected and its header is at the top.

### Requirement: Keyboard actions act on the selection and go on
Wooloo SHALL apply Stage, Unstage and Discard from the keyboard to the line selection only, SHALL treat a selection of every changed line of a hunk as that hunk, SHALL be unavailable with a reason when nothing is selected, and, for the commands "and Go to Next", SHALL select, once the action's refresh has landed, the hunk now at the same index of the same file, else the first hunk of the next file, deciding only once the touched file's patch has been read again or the file has left the list, and SHALL leave the selection alone when the action was refused. The result of an action SHALL be announced to assistive technology.
#### Scenario: Stage and go on
- **WHEN** the second of three hunks of a file is selected as a whole and the person presses ⌘Y
- **THEN** that hunk is staged and the hunk now second, formerly third, is selected.
#### Scenario: A file with three hunks
- **WHEN** the first of three hunks is staged with Stage and Go to Next and the file's patch is read again after the list
- **THEN** the hunk now first, formerly second, of the same file is selected.
#### Scenario: Nothing selected
- **WHEN** no line is selected and the person opens the Review menu
- **THEN** Stage, Unstage and Discard are off and say to select lines or go to a change.
#### Scenario: A refused action
- **WHEN** the file changed since the diff was shown and the person presses ⌘Y
- **THEN** the refusal is shown and the selection stays where it was.

### Requirement: Find in Review is exclusive with the other finds
Wooloo SHALL offer Find in Review (⌘F) only while a review is the focused document, SHALL leave ⌘F to the editor while a file document is focused and to the terminal while a terminal is, and SHALL search the loaded lines of the patches, selecting each match.
#### Scenario: Three places, one find
- **WHEN** a review, an editor and a terminal are in turn the focused place and the person presses ⌘F
- **THEN** exactly that place's find opens.

### Requirement: Add Note has a key and says why not
Wooloo SHALL open the note composer on the selected lines with ⌥⌘N while the review's diff table has the keyboard, and SHALL open it on the editor's selected lines with the same key while an editor's text view has the keyboard (the editor's command is the one of "A note can be written from the editor" in review-notes: it serves the key only then, and says why when it does not apply). Anywhere else, including the explorer's tree, which has its own ⌥⌘N, and the terminal, wooloo SHALL leave the key to that place. In the review it SHALL refuse the key, saying why, with nothing selected, while whitespace is ignored and for lines revealed from between hunks or of two files.
#### Scenario: Lines selected
- **WHEN** a changed line is selected and the person presses ⌥⌘N
- **THEN** the composer opens on those lines, quoted as the diff shows them.
#### Scenario: Whitespace ignored
- **WHEN** whitespace is ignored and the person presses ⌥⌘N
- **THEN** no composer opens and the reason of the note action is shown.
#### Scenario: The editor has the keyboard
- **WHEN** an editor's text view has the keyboard and the person presses ⌥⌘N
- **THEN** the composer opens on the lines of the editor's selection, and the review's table is not asked.
#### Scenario: The explorer has the keyboard
- **WHEN** the explorer's tree has the keyboard while an editor is the panel clicked last and the person presses ⌥⌘N
- **THEN** the explorer's New Folder runs and no composer opens.

### Requirement: The result of an action is seen, with Undo
After a stage, unstage or discard that wrote something, the review SHALL show what it did, with the text it announces to VoiceOver, in its message strip with an Undo button, and SHALL show an undo or redo step's result in the same place. The strip SHALL float over the top of the diff, so that showing or hiding a message never moves the diff. The strip SHALL hold one message at a time, the newest. A result SHALL expire after a few seconds and a refusal after ten. The announcement to VoiceOver SHALL be unchanged.
#### Scenario: After a discard
- **WHEN** the person discards hunk 2 of 5 with ⌘⌫
- **THEN** the strip says "Discarded hunk 2 of 5 in a.txt; ⌘Z to undo" with an Undo button, and VoiceOver is told the same text once.
#### Scenario: Undo from the strip
- **WHEN** the person presses Undo in the strip
- **THEN** the step ⌘Z takes is taken, the strip says "Undid discard hunk" with no button, and the table has the keyboard again.
#### Scenario: Undo without the table's focus
- **WHEN** the person discards a hunk, moves the keyboard to the find bar and presses Undo in the strip
- **THEN** the discard is undone, though ⌘Z in that bar would not have been the review's.
#### Scenario: Undo that no longer applies
- **WHEN** the file changed after the discard and the person presses Undo in the strip
- **THEN** nothing is written and the strip shows the same reason ⌘Z gives, with no button.
#### Scenario: Expiry
- **WHEN** a result has been shown for its lifetime (6 seconds)
- **THEN** it goes; a result that was replaced earlier is not cleared by its old timer.
#### Scenario: Not while it is being reached for
- **WHEN** the lifetime passes while the pointer is over the strip or its button has the keyboard
- **THEN** the message stays, and goes 1.5 seconds after the pointer and the keyboard have left, unless it is held again or a newer message has replaced it.
#### Scenario: Let go twice
- **WHEN** the person lets go of a due message, holds the strip again and lets go again within the grace
- **THEN** the message goes 1.5 seconds after the last release; the first grace does not end it sooner.
#### Scenario: VoiceOver is running
- **WHEN** VoiceOver is running
- **THEN** the result does not expire: it stays until the next message or action.
#### Scenario: A newer message
- **WHEN** a refusal arrives while a result is shown, or a result while a refusal is
- **THEN** only the newer one is shown.
#### Scenario: Another action or an undo step
- **WHEN** another action starts, or an undo or redo step starts
- **THEN** the earlier result is gone at once, so its Undo does not name an action that is no longer the last.
#### Scenario: An action is running
- **WHEN** a result is shown and an action or step is running
- **THEN** the Undo button is disabled, as the Edit menu's Undo is.
#### Scenario: Refusals
- **WHEN** an action is refused or fails
- **THEN** the strip shows the reason, with no Undo button, for ten seconds or until the next message, under the same rules as a result while held and while VoiceOver runs.
#### Scenario: The diff does not move
- **WHEN** a message appears or goes while the person reads a line
- **THEN** the line stays where it was on screen; the strip covers the top of the diff and does not push it.
#### Scenario: A refusal for a file that is being reread
- **WHEN** an action is refused because the file changed after the diff was read
- **THEN** the reason says the review is reading the file's new version, not that the person must refresh.

Checks. CI: `ReviewCritiqueFixesTests` (the text, Undo through the manager with and without the table's focus, the refusal, expiry of results and refusals, one grace at a time, replacement both ways, the announcer once, the file list's responder). Mac: the strip after ⌘⌫, Undo from it, ⌘Z and the keys after pressing it.

### Requirement: Review Changes has visible entry points
Wooloo SHALL offer Review Changes where changes are listed: a "Review" button in the header of the Changes tab and one in the Git bar, each opening the review of that view's worktree (the Git bar's button SHALL give up its label and show its symbol alone before the branch name shortens at all, and then the sync button SHALL show its icon and chevron alone, each keeping its help and accessibility label), disabled with its reason (no repository, no changes) in its help and its accessibility hint; the key ⇧⌘R for Open Review Changes, in the Review menu and the command palette, available from any view of the window; and opening a file of the Changes list (double click, ⏎ or Open, ⌘↓) SHALL open the review revealed at that file, in a scope that holds it, while a single click and Space keep the preview diff tab and the context menu keeps "Open Diff in Tab". ⇧⌘R SHALL be shared by no other command.
#### Scenario: The button opens the worktree's review
- **WHEN** the Changes tab lists changes and the person chooses Review in its header or in the Git bar
- **THEN** the review tab of that worktree opens, or is shown if it is open.
#### Scenario: Little room in the Git bar
- **WHEN** the Git bar is too narrow for the worktree, the branch, the Review label and Sync
- **THEN** the Review button shows its symbol alone and, if that is not enough, the sync button shows its icon alone; the branch name is shown whole, and truncates only when it does not fit even then.
#### Scenario: Nothing to review
- **WHEN** the worktree is not a Git repository, or has no changes
- **THEN** the buttons are disabled and say "Not a Git repository" or "No changes to review".
#### Scenario: The key works from a terminal
- **WHEN** a terminal pane has the keyboard and the person presses ⇧⌘R
- **THEN** the review of the focused pane's worktree opens, and the terminal receives no key (unless the person bound ⇧⌘R in Herdr's config, which the terminal then takes as it takes any bound key).
#### Scenario: A file is opened from Changes
- **WHEN** the person double-clicks a file of the Changes list, or presses ⏎ on it
- **THEN** the review of the worktree opens with that file at the top (a deleted file: its first hunk, one row below its header), and the preview diff tab is not opened.
#### Scenario: A staged-only file
- **WHEN** the person opens from Changes a file whose changes are all staged, in a review on the Unstaged scope
- **THEN** the review shows the Staged scope and reveals that file.
#### Scenario: A reveal does not wait for a file that is not there
- **WHEN** the review is opened from Changes for a file that the scope it opens in does not list, and the listing has been read
- **THEN** the reveal is dropped and the status line says "a.txt has no changes in Staged"; if the file appears later the review does not move, and a scope change by the person also cancels a pending reveal.
#### Scenario: A single click is unchanged
- **WHEN** the person clicks a file of the Changes list once
- **THEN** its diff opens in the preview tab, as before.
#### Scenario: ⏎ in Changes is not taken by Rename
- **WHEN** a file of the Changes list is selected, the list has the keyboard, and the person presses ⏎ or ⌘↓
- **THEN** the review opens at that file; ⏎ still renames in the Files tab, and a file key that Changes does not offer (Rename, Copy, Trash) is not taken there.
#### Scenario: The first entry after launch lands on the file
- **WHEN** the review tab was restored but not yet shown, and the person opens a file of Changes from it
- **THEN** the review shows that file at the top once the patches being read have arrived, though rows of files above it arrived after the first scroll.

### Requirement: File headers count only what there is to count
A file header SHALL show the file's added and removed line counts from its hunks, or, while its patch is not read, the counts of the listing. It SHALL show no counts for a file with no lines to count (binary, too large, a submodule, a rename or mode change alone) rather than "+0 −0".
#### Scenario: A binary file
- **WHEN** the review lists a binary file
- **THEN** its header says "Binary file" and shows no counts.
#### Scenario: A file not read yet
- **WHEN** a file's patch is not read yet and the listing counted 3 added and 1 removed lines
- **THEN** its header shows "+3 −1".

### Requirement: Collapse Context without a selection
Collapse Context SHALL fold the reveals of the selected file, and, when nothing is selected, every reveal of the review, so that context revealed with the mouse, which selects nothing, can be folded.
#### Scenario: Revealed with the mouse
- **WHEN** the person clicks "Show 596 unchanged lines" and then chooses Collapse Context with nothing selected
- **THEN** the revealed lines are folded again.
#### Scenario: A selection
- **WHEN** lines of a.txt are selected and context is revealed in a.txt and b.txt
- **THEN** Collapse Context folds a.txt's reveals only.

### Requirement: The header says where the reader is
The review's header SHALL say which listed file and which of its changes the reader is at ("File 3 of 22 · Change 2 of 4"), from the selection, else from the row at the top of the diff, and the file list SHALL select that file and scroll to it without moving the diff.
#### Scenario: Scrolling
- **WHEN** the person scrolls the diff until long.txt, the 6th listed file, is at the top
- **THEN** the header says "File 6 of 22" and the list selects long.txt.
#### Scenario: A selected change
- **WHEN** a line of the first hunk of b.txt, the second of two files, is selected
- **THEN** the header says "File 2 of 2 · Change 1 of N", N being b.txt's hunks.
#### Scenario: A narrow header
- **WHEN** the header has no room for the whole text
- **THEN** it says "2/2 · 1/N", and the whole text is its tooltip.

### Requirement: The reading options are in one menu
The review's header SHALL hold the layout, wrap lines, ignore whitespace, the file list and the "not viewed" filter in one View Options menu, whose icon shows when an option hides something, and the narrow hint SHALL be in that menu next to the layout.

#### Scenario: Ignoring whitespace from the menu
- **WHEN** the person chooses Ignore Whitespace in View Options
- **THEN** whitespace is ignored as with the command, and the menu's icon is filled.

### Requirement: The file list can be resized and hidden
The file list SHALL be resized by dragging its divider, between 160 and 520 points, and hidden from View Options; both SHALL be kept for every review and across launches.
#### Scenario: Dragging
- **WHEN** the divider is dragged 100 points to the right of a 240-point list
- **THEN** the list is 340 points wide, and a drag past 520 stops there.
#### Scenario: A narrow review
- **WHEN** the chosen width would leave the diff less than 320 points
- **THEN** the list is drawn narrower, down to 160 points; the chosen width is kept, and a drag starts from the width drawn and saves only a width that changes it.

### Requirement: Names stay readable where there is little room
A file's header SHALL give up the folder before the file's name, and SHALL cut a name only where no other file of the review would read the same. For that its Stage and Discard SHALL become one "…" menu, and only then SHALL its counts go. The file list SHALL give up a row's folder, then its counts, before leaving its name a few letters. The review's header SHALL shorten or drop what matters least, so that its edge cuts nothing.
#### Scenario: Two names that begin and end alike
- **WHEN** ReviewNoteModel.swift and ReviewNoteMarks.swift are shown in a diff 237 points wide, with their Stage and Discard or without
- **THEN** the two headers read differently, and each header's whole path is its tooltip.
#### Scenario: The notes are open
- **WHEN** the review's header has to shorten or drop something, or has room again, while the notes are open
- **THEN** the notes stay open with what was selected in them.

### Requirement: Actions show on the active change
Stage, Unstage, Discard and Add Note SHALL show in a change's header only while the pointer is on the change or a line of it is selected, and a file's in its header only while the pointer is on the header or a line of the file is selected. A row SHALL keep its height, and the commands, the keys and VoiceOver's actions SHALL not depend on it.
#### Scenario: Going to the next change
- **WHEN** the person goes to the next change with the keyboard
- **THEN** that change's header shows its buttons and the one before no longer does.
#### Scenario: The pointer does not move
- **WHEN** the diff scrolls by itself under a pointer at rest
- **THEN** the change now under the pointer shows its buttons, and the one that scrolled away does not.

### Requirement: The review uses the theme's colours
The file list, the note composer and the diff's selection SHALL use the theme's colours (accent, subtext, added, removed, error), not the system's.
#### Scenario: Another accent
- **WHEN** the theme's accent differs from the system accent
- **THEN** selected diff lines and viewed marks are in the theme's accent.

### Requirement: One viewed mark, in the list and the header
The viewed mark SHALL be the same symbol in the file list and in a file's header (a circle, filled when viewed), and in the header it SHALL be a control that marks or unmarks the file. A host without viewed state, or a file that cannot be marked, SHALL show no mark.
#### Scenario: Marking from the header
- **WHEN** the person clicks the empty circle in latin1.txt's header
- **THEN** the file is viewed in the header, the list and the counter.

### Requirement: Only the files not viewed can be shown
View Options SHALL offer "Only Files Not Viewed", which leaves viewed files out of the list and the diff, a file marked while it is on leaving at once; the counter still counts every file. When every file is viewed the review SHALL say so and offer to show all files. The filter is not kept.
#### Scenario: Marking while filtered
- **WHEN** the filter is on and the person marks a.txt viewed
- **THEN** a.txt leaves the list and the diff, and the counter says one more is viewed.
#### Scenario: Nothing left
- **WHEN** the last file shown is marked viewed
- **THEN** the review says "Every file is viewed" with "Show All Files".

### Requirement: A change tab links to the review
A file's change tab (not a commit's) SHALL show "Open in Review Changes", which opens the review of its worktree in the scope that holds the file (Staged for the tab's Staged changes) at the selected change's first new line, else at the file. A reveal asked of a review whose table does not exist yet SHALL wait for the table.
#### Scenario: From a tab
- **WHEN** the person clicks "Open in Review Changes" in latin1.txt's change tab, the review tab being in the background
- **THEN** the review shows with latin1.txt at the top.

### Requirement: The viewed marks of a worktree are one object shared in the process
The viewed marks of a worktree SHALL be kept in one object per file and root for the whole process, which every Review tab and every editor of that worktree reads and writes, so that a mark made in one is seen by the others at once and a tab that saves its marks writes the shared marks and not a copy it loaded earlier. A file that cannot be read SHALL still keep the marks made meanwhile in memory, and save them once it can be read, without replacing other worktrees' marks.
#### Scenario: Two Review tabs of one worktree
- **WHEN** a file is marked viewed in one Review tab of a worktree
- **THEN** another Review tab of the same worktree shows it viewed without reopening, and neither tab's save drops the mark.
#### Scenario: A tab opens before another's save
- **WHEN** a mark is made in one tab, and a Review of the same worktree opens before the mark has been written
- **THEN** the mark is still there in both, and it is written; opening a Review does not read the file over the marks in memory.
#### Scenario: An unreadable marks file
- **WHEN** the marks file cannot be read when a tab opens, and a file is marked
- **THEN** the mark is in memory, nothing is written over the file, and it is saved once the file can be read.
