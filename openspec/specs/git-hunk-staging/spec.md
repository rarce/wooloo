# git-hunk-staging Specification

## Purpose
Stage, unstage and discard single hunks and lines of a Git file without writing wrong bytes or losing work, and say why when it cannot be done safely.

## Requirements

### Requirement: One function selects lines for stage, unstage and discard

`HunkSelection.apply` SHALL produce the new content of a file from its base bytes, the hunks of the patch and the chosen changed lines, for the forward direction (stage) and the reverse direction (unstage, discard). It SHALL work on bytes and SHALL NOT decode or re-encode content.

#### Scenario: An unchosen addition is left out
- **WHEN** a hunk adds two lines and only the first is chosen, forward
- **THEN** the result has the first added line and not the second.

#### Scenario: An unchosen removal stays
- **WHEN** a hunk removes two lines and only the first is chosen, forward
- **THEN** the result lacks the first line and still has the second, as context.

#### Scenario: Reverse undoes the chosen lines
- **WHEN** the same selection is applied in the reverse direction to the file after the change
- **THEN** the chosen changes are undone and the unchosen ones stay: undoing a set of changes from the new side gives the same bytes as making the other changes from the old side, and choosing every change forward gives the new side and reverse gives the old side.

#### Scenario: Bytes survive
- **WHEN** the file uses CRLF, starts with a BOM, or has no final newline
- **THEN** the result keeps those bytes exactly outside the changed lines.

#### Scenario: A line split from its newline change is refused
- **WHEN** the selection would add a line after a last line that has no final newline without choosing that line's own change
- **THEN** `apply` throws `splitsFinalNewline` and returns no content.

#### Scenario: A stale base is refused
- **WHEN** a context or removed line of the patch differs from the base's bytes at its position
- **THEN** `apply` throws `baseDiffers` and returns no content.

### Requirement: Stage and unstage write the index, not the work tree

`stage` (Unstaged patch) and `unstage` (Staged patch) SHALL compute the new blob in the app, write it with `hash-object -w --stdin --no-filters` and set the entry with `update-index --cacheinfo`, in one round trip, and SHALL check, before every attempt to write, that the index entry (and, for stage, the work tree file's clean hash) is the one the patch was made from, and that the patch's `index` line names it.

#### Scenario: A line of a CRLF file is staged
- **WHEN** one changed line of a CRLF file is staged
- **THEN** `git diff --cached` shows exactly that line and the work tree file is not modified.

#### Scenario: An untracked file is not staged by lines
- **WHEN** lines or a hunk of a file with no index entry are staged
- **THEN** the action is refused with "Stage the whole file first", nothing is written, and staging the whole file still works as a file action, also with `autocrlf` or a Latin-1 file.

#### Scenario: A whole deletion is staged
- **WHEN** every line of a deleted file is chosen for stage
- **THEN** the entry is removed from the index.

#### Scenario: The index changed since the diff
- **WHEN** another process changed the index entry after the base was read
- **THEN** nothing is written and the error says to refresh the diff.

#### Scenario: An intent-to-add entry
- **WHEN** one line of an intent-to-add file (`git add -N`) is staged or discarded
- **THEN** the patch's `old` hash may be all zeros while the entry is the empty blob, the action works from an empty base, and a stage leaves a normal entry without the mark.

#### Scenario: A change that also changes the mode
- **WHEN** lines of a patch that also changes the file's mode are staged
- **THEN** the entry keeps its old mode and the mode change stays unstaged.

#### Scenario: The patch is not from this base
- **WHEN** the `index` line of the patch does not name the base's index blob (stage, discard) or the new blob is not the base's (unstage), or the patch has none
- **THEN** `apply` is not run and nothing is written.

#### Scenario: Git is busy
- **WHEN** `index.lock` is held and still held after three retries with growing waits
- **THEN** nothing is written and the error says Git is busy, perhaps another git process or an agent.

#### Scenario: The entry changes while waiting for the lock
- **WHEN** `index.lock` is held, the entry is changed by the process holding it, and the lock is released while the call waits
- **THEN** the retry repeats the entry check, finds a different entry and reports that the index changed; it does not overwrite what the other process staged.

#### Scenario: Nobody writes the index between the check and the write
- **WHEN** a stage or unstage has checked the entry and has not yet renamed the new index into place
- **THEN** `index.lock` exists, owned by the script, so another Git process that tries to write the index fails with the lock error; and when another writer changed the entry before the script took the lock, the script reports that the index changed, whatever the timing.

#### Scenario: The new index keeps the old index's modification time
- **WHEN** a stage or unstage writes the index
- **THEN** the copy it changes has the modification time of the index it was copied from, so entries Git considered racily clean stay detectable by `status` and `commit`; and a split index (`core.splitIndex`) stays valid, with `git status` and `git fsck` clean.

#### Scenario: The lock is always let go
- **WHEN** a stage or unstage stops after taking the lock (the entry or the work tree changed, an error, a signal)
- **THEN** `index.lock` is removed, and no lock is left behind by a refusal.

#### Scenario: The Space root is a subfolder of the repository
- **WHEN** the Space root is `<repo>/sub` and a patch names `sub/a.txt` or `other/b.txt`
- **THEN** stage, unstage and discard change those files, because every script works from the repository top with `:(top,literal)` pathspecs.

### Requirement: Discard replaces the work tree file through Git's filters

`discard` SHALL apply the reverse selection to the file's clean content and write the work tree form with `cat-file --filters` to a temporary file next to the destination, with the destination's permissions, and SHALL replace the destination with `mv` only after checking again that its raw hash is the token it started from.

#### Scenario: A filter or line-ending setting is configured
- **WHEN** a hunk is discarded in a repository with `autocrlf=true`, `eol=crlf`, `ident` or a clean/smudge filter
- **THEN** the file afterwards equals what Git would check out for that content, and `git diff` shows no change from line endings or filters.

#### Scenario: The file changed while the action ran
- **WHEN** the work tree file differs from the token at the final check
- **THEN** the destination is left as it was, the temporary file is removed and the error says the file changed.

#### Scenario: A deleted file and its folder are gone
- **WHEN** the lines of a deleted file in a folder that no longer exists are discarded
- **THEN** the folder is created and the file restored with the index entry's mode.

#### Scenario: Discarding everything
- **WHEN** the result would be empty
- **THEN** the action is refused and the file-level discard is offered instead.

### Requirement: Unsafe files get a reason, not a partial action

Hunk and line actions SHALL be refused, with a reason, for unmerged entries, symlinks, gitlinks, `skip-worktree` or sparse paths, files stored with Git LFS, untracked paths, binary files, files that are not UTF-8, patches cut by the output limit and mode-only changes.

#### Scenario: A file stored with Git LFS
- **WHEN** `git check-attr filter` for the path is `lfs`
- **THEN** the reason is that it is stored with Git LFS.

#### Scenario: A clean filter that fails
- **WHEN** the clean filter of the path fails while its hash is read
- **THEN** the reason is that Git's clean filter failed, instead of the read throwing; a file stored with Git LFS is refused without running its filter, so a machine without git-lfs gets the LFS reason.

#### Scenario: A read-only file
- **WHEN** lines of a read-only file are discarded
- **THEN** the action is refused with "The file is read-only" and the file is left as it was.

#### Scenario: A submodule
- **WHEN** the path is a gitlink
- **THEN** the reason is that submodules change as a whole and no process writes to the repository.

#### Scenario: A conflict
- **WHEN** the index has a stage greater than 0 for the path
- **THEN** the reason is to resolve the conflict first.

### Requirement: Writes are cheap over SSH and refresh the caches

Every call SHALL run through `WorkspaceFiles.blocking(at:)`; over SSH `stagingBase`, `stage` and `unstage` SHALL use one round trip and `discard` two, with the new content on stdin and every path quoted. After a write the shared loads SHALL be invalidated.

#### Scenario: Stage over SSH
- **WHEN** lines are staged on a machine
- **THEN** one SSH command runs, its stdin holds the new blob content and a path with a space or a quote is intact.

#### Scenario: A repository panel refresh after a write
- **WHEN** a stage, unstage or discard returns
- **THEN** the next `repository()` load reads the repository again, not the shared result.
