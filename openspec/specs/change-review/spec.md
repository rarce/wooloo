# change-review Specification

## Purpose
Review the changes of a worktree in one tab: its scopes, reads that never write or lock the index, viewed marks, live refresh and the placeholders for files without hunks.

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

Checks. CI (Docker-checked where Foundation-only): `ReviewWorktreesTests`, `ReviewScopeTests`, `ReviewViewedKeysTests`, `ReviewModelTests`, `ReviewUpdatesTests` (fake clock); macOS CI: `WorkspaceFilesReviewTests` (sandbox repositories: scopes, rename, untracked, unborn HEAD, `index.lock` held, index bytes and mtime unchanged, fake `ssh`), `ReviewSurfaceTests` (the opening commands without a view, the picker, the editor gutter). Mac: capture the surface, edit through a real agent, a crew with role worktrees.
