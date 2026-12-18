## ADDED Requirements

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
- **THEN** the chosen changes are undone and the unchosen ones stay, and applying the forward result then the reverse of the same selection returns the base.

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

`stage` and `unstage` SHALL compute the new blob in the app, write it with `hash-object -w --stdin --no-filters` and set the entry with `update-index --cacheinfo`, in one round trip, and SHALL check first that the index entry (and, for stage, the work tree file's clean hash) is the one the patch was made from.

#### Scenario: A line of a CRLF file is staged
- **WHEN** one changed line of a CRLF file is staged
- **THEN** `git diff --cached` shows exactly that line and the work tree file is not modified.

#### Scenario: A file added only to the index
- **WHEN** lines of an untracked file are staged
- **THEN** the entry is added with the work tree's mode (executable only if the file is executable and `core.fileMode` is on).

#### Scenario: A whole deletion is staged
- **WHEN** every line of a deleted file is chosen for stage
- **THEN** the entry is removed from the index.

#### Scenario: The index changed since the diff
- **WHEN** another process changed the index entry after the base was read
- **THEN** nothing is written and the error says to refresh the diff.

#### Scenario: Git is busy
- **WHEN** `index.lock` is held and still held after three retries with growing waits
- **THEN** nothing is written and the error says Git is busy, perhaps another git process or an agent.

### Requirement: Discard replaces the work tree file through Git's filters

`discard` SHALL apply the reverse selection to the file's clean content and write the work tree form with `cat-file --filters` to a temporary file next to the destination, with the destination's permissions, and SHALL replace the destination with `mv` only after checking again that its raw hash is the token it started from.

#### Scenario: A filter or line-ending setting is configured
- **WHEN** a hunk is discarded in a repository with `autocrlf=true`, `eol=crlf`, `ident` or a clean/smudge filter
- **THEN** the file afterwards equals what Git would check out for that content, and `git diff` shows no change from line endings or filters.

#### Scenario: The file changed while the action ran
- **WHEN** the work tree file differs from the token at the final check
- **THEN** the destination is left as it was, the temporary file is removed and the error says the file changed.

#### Scenario: Discarding everything
- **WHEN** the result would be empty
- **THEN** the action is refused and the file-level discard is offered instead.

### Requirement: Unsafe files get a reason, not a partial action

Hunk and line actions SHALL be refused, with a reason, for unmerged entries, symlinks, gitlinks, `skip-worktree` or sparse paths, binary files, files that are not UTF-8, patches cut by the output limit and mode-only changes.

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
