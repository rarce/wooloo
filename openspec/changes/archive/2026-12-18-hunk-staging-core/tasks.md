## 1. Pure core

- [x] 1.1 `HunkSelection.swift`: `Direction`, `Failure`, `apply(base:hunks:chosen:direction:)`, `changedLines(of:)` and `indexLine(of:)`, as in design 1. Foundation only.
- [x] 1.2 `HunkSelectionTests.swift`: the vectors of design 1, each forward and reverse, plus the round trip, the refusals, and `indexLine` on a header with a mode suffix, with zeros, and with none.

## 2. Git side

- [x] 2.1 No change to `WorkspaceFiles.shell` was needed: the scripts call `run` and `ssh` directly (design 6).
- [x] 2.1b `WorkspaceFiles+Diff.swift` (from #386): `--full-index` in the pin helper, as its own commit after merging the epic; adjust the #386 tests that assert header bytes.
- [x] 2.2 `WorkspaceFiles+GitStaging.swift`: `StagingBase`, `IndexEntry`, `GitStagingRefusal`, `GitStagingError`, `StagingResult` and `stagingBase(for:at:)` (skip-worktree from `ls-files -t`, LFS from `check-attr`, intent-to-add from `status --porcelain=v2`), and the `index` line check against the base.
- [x] 2.3 `stage` and `unstage` with the one script of design 3, a loop of up to 4 attempts that repeats the entry and work tree checks before every `update-index` (`--cacheinfo` with the entry's mode, or `--force-remove`), `WorkspaceFiles.stagingRetryDelays`, verdict lines. (Revised after macOS CI: the script takes `index.lock` itself, checks under it, changes a `cp -p` copy of the index through `GIT_INDEX_FILE` and renames it over the index; see design 3.) A hunk or line stage of a path with no index entry is refused.
- [x] 2.4 `discard` with the two scripts of design 4: fixed fields, byte count, content, unique marker and verdict; then `mkdir -p` of a missing parent, smudge to a temporary file next to the destination, the destination's permissions, token check, `mv`. Every script starts with `top=$(git rev-parse --show-toplevel)` and uses `:(top,literal)` pathspecs.
- [x] 2.5 Refusals of design 5 from `stagingBase` and again in each action; messages as in the table.
- [x] 2.6 `forgetRecentResults(at:)` after every write, through `WorkspaceFiles.blocking(at:)`.

## 3. Tests (CI, macOS)

- [x] 3.1 `GitStagingTests.swift` with `WorkspaceGitSandbox` and the same stage/unstage/discard expectations compared with `git diff --cached` / the work tree:
  - plain file; a CRLF file; `core.autocrlf=true`; `.gitattributes` `* text eol=crlf`; `ident`; a fake clean/smudge filter script in the repository;
  - executable file keeps its mode; a file new in the index only (unstage back to nothing removes the entry); a deleted file staged whole (`--force-remove`); an intent-to-add entry (empty base, `-0,0` hunk, `index 0000…..<blob>`) is detected, then loses its mark when one line is staged, and one line of it can be discarded;
  - **untracked files:** an untracked CRLF file with `autocrlf=true` and an untracked Latin-1 file: a line or hunk stage is refused with "Stage the whole file first", and the existing whole-file `stage` works on both;
  - **path space:** the whole set of stage, unstage and discard with the Space root at `<repo>/sub` and the file in `sub/` and in a sibling folder of the repository;
  - refusals: unmerged entry, symlink, gitlink (with a nested repository), skip-worktree (`update-index --skip-worktree`), sparse checkout, a file with `filter=lfs` in `.gitattributes`, binary file, non-UTF-8 file, truncated patch, mode-only change, a patch of the wrong scope (Staged patch to stage) and a patch made before the file changed (the `index` line);
  - **`index.lock`:** held for the whole call gives "Git is busy" after 3 retries; released after the first retry (by writing a prepared index into `index.lock` and `mv index.lock index`, as Git does) succeeds; **held, then the entry changed and released the same way → `index-changed` and nothing of ours written**; **the lock is held by the script from the check to the write** (`stagingWriteHold`: another `git add` fails meanwhile; the copy keeps the index's time; the lock is gone after a refusal); a split index stays valid (`status` and `fsck` clean);
  - a stale base (index changed, work tree changed) refuses and writes nothing;
  - discard: restores a deleted file with the index mode and also when its folder is gone (`mkdir -p`); keeps the destination's mode; leaves no temporary file behind, including after a refusal; file content that looks like the marker or a verdict line does not change the result;
  - `SharedLoads` result is invalidated after each write.
- [x] 3.2 Fake SSH (`WorkspaceFiles.sshExecutable`): `stagingBase`, `stage` and `unstage` make one connection each, `discard` two; the new content arrives on stdin; the script and the path are quoted for a path with a space and a quote.
- [x] 3.3 No test touches the user's repositories or their global Git configuration; all run under the sandbox.

## 4. Checks on a Mac

- [ ] 4.1 A partial stage of a CRLF file in a real repository: `git diff --cached` shows exactly the selected lines and the work tree is untouched.
- [ ] 4.2 A partial unstage and a partial discard of a file with a clean/smudge filter or `autocrlf=true`: no line-ending churn in `git diff` afterwards.
- [ ] 4.3 Stage while an agent runs `git add` in a loop in the same repository: the app either succeeds or says Git is busy; never a corrupted index (`git fsck` and `git diff --cached` after).
- [ ] 4.4 The same through SSH to another machine (macOS and Linux remote).
- [ ] 4.5 Discard a hunk of a file open in an editor tab with unsaved changes: the core is not asked (#392 refuses first); with a clean tab the file changes on disk.

## 5. Docs and archive

- [x] 5.1 `docs/` note on the index-space writes, the lock held from the check to the write, the lock retries and the refusals (a short section in the existing Git research file).
- [x] 5.2 Archive this change and merge the delta into `openspec/specs/git-hunk-staging/spec.md`.
