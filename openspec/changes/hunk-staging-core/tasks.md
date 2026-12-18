## 1. Pure core

- [ ] 1.1 `HunkSelection.swift`: `Direction`, `Failure`, `apply(base:hunks:chosen:direction:)`, `changedLines(of:)`, as in design 1. Foundation only.
- [ ] 1.2 `HunkSelectionTests.swift`: the vectors of design 1, each forward and reverse, plus the round trip and the refusals.

## 2. Git side

- [ ] 2.1 `WorkspaceFiles.shell` takes `input: Data? = nil`.
- [ ] 2.2 `WorkspaceFiles+GitStaging.swift`: `StagingBase`, `IndexEntry`, `GitStagingRefusal`, `GitStagingError`, `StagingResult` and `stagingBase(for:at:)`.
- [ ] 2.3 `stage` and `unstage` with the one script of design 3: entry and work tree checks, `hash-object -w --stdin --no-filters`, `update-index` with `--add`, `--force-remove` and the tree mode, lock retries inside the script, verdict lines.
- [ ] 2.4 `discard` with the two scripts of design 4: clean blob and raw hash; then smudge to a temporary file next to the destination, permissions of the destination, token check, `mv`.
- [ ] 2.5 Refusals of design 5 from `stagingBase` and again in each action; messages as in the table.
- [ ] 2.6 `forgetRecentResults(at:)` after every write, through `WorkspaceFiles.blocking(at:)`.

## 3. Tests (CI, macOS)

- [ ] 3.1 `GitStagingTests.swift` with `WorkspaceGitSandbox` and the same stage/unstage/discard expectations compared with `git diff --cached` / the work tree:
  - plain file; a CRLF file; `core.autocrlf=true`; `.gitattributes` `* text eol=crlf`; `ident`; a fake clean/smudge filter script in the repository;
  - executable file and `core.fileMode=false`; a new file in the index only, an untracked file with `--add`; a deleted file staged whole (`--force-remove`); intent-to-add loses its mark;
  - refusals: unmerged entry, symlink, gitlink (with a nested repository), skip-worktree, sparse checkout, binary file, non-UTF-8 file, truncated patch, mode-only change;
  - `index.lock` created by the test: 3 retries then "Git is busy"; the lock removed after the first retry succeeds;
  - a stale base (index changed, work tree changed) refuses and writes nothing;
  - discard: restores a deleted file with the index mode; keeps the destination's mode; leaves no temporary file behind, including after a refusal;
  - `SharedLoads` result is invalidated after each write.
- [ ] 3.2 Fake SSH (`WorkspaceFiles.sshExecutable`): `stagingBase`, `stage` and `unstage` make one connection each, `discard` two; the new content arrives on stdin; the script and the path are quoted for a path with a space and a quote.
- [ ] 3.3 No test touches the user's repositories or their global Git configuration; all run under the sandbox.

## 4. Checks on a Mac

- [ ] 4.1 A partial stage of a CRLF file in a real repository: `git diff --cached` shows exactly the selected lines and the work tree is untouched.
- [ ] 4.2 A partial unstage and a partial discard of a file with a clean/smudge filter or `autocrlf=true`: no line-ending churn in `git diff` afterwards.
- [ ] 4.3 Stage while an agent runs `git add` in a loop in the same repository: the app either succeeds or says Git is busy; never a corrupted index (`git fsck` and `git diff --cached` after).
- [ ] 4.4 The same through SSH to another machine (macOS and Linux remote).
- [ ] 4.5 Discard a hunk of a file open in an editor tab with unsaved changes: the core is not asked (#392 refuses first); with a clean tab the file changes on disk.

## 5. Docs and archive

- [ ] 5.1 `docs/` note on the index-space writes, the windows and the refusals (a short section in the existing Git research file).
- [ ] 5.2 Archive this change and merge the delta into `openspec/specs/git-hunk-staging/spec.md`.
