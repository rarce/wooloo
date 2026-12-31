# One Git state per worktree

The branch, the ↑↓, the branches and the worktrees that wooloo shows come from one place, `SpaceGitStore.shared`, for every window (#606). The causes of the old disagreement between the list of Spaces and Explorer, the measurements and the options are in [the proposal](proposals/space-state.md); the requirements are in `openspec/specs/space-git-state`.

## What it shows

- **Under Explorer, in Branches and Worktrees, and in the list of Spaces,** the same state changes at the same time. The list uses it for the worktrees on screen and Herdr's ↑↓ for the others.
- **"Reading branch…"** until a Space's own branch is known, never the branch of the Space before. A Space seen before shows its last state at once; Commit, Push and Switch wait for a new read.
- **Dimmed, "As of 14:32"** (tooltip and VoiceOver) when an answer takes more than 5 s or a read failed. After a failure there is also Try Again, with the reason, and Commit, Push and Switch are off until a read succeeds, as are the operations of Branches and Worktrees. A late answer turns nothing off.

## How it works

```
WorkspaceExplorerModel ─ file events, SSH listing, activation, wake ─┐
WorkspaceFiles.repositoryDidChange ─ wooloo's own Git operations ────┼─▶ SpaceGitEntry ─▶ SpaceGitLease ─▶ WorkspaceGitBarModel
HerdrStore ─ Herdr's branch or ↑↓ changed ───────────────────────────┘   one worker        one per view    WorkspaceRepositoryModel
                                                                         per worktree                      SpaceGitWatch (list)
```

- **`SpaceGitLease`** is a view's interest in a folder. The entry reads only while some lease can be seen (`isVisible`, from the window's occlusion) or someone waits for a refresh. `onlyWatches` leases, the rows of the list, never cause a read.
- **`SpaceGitEntry`** is a worktree. Folders with the same top one on the same machine (a subfolder, a symbolic link) join after their first read; a folder that fails alone, or has another top one, leaves. A read tells the worktree only of the folder it runs in, and a subfolder can become a repository of its own: each subfolder is read once when it is shown before its operations are on, and again when something of a repository changes there. The last 16 without leases are kept.
- **Nothing cancels a read.** A request during a read gives one more after it. `refresh(startedAfter:)` returns after a read that started late enough, which is how an operation waits for its own result.
- **`SpaceGitPace`** decides when: 0.1 s after HEAD, refs, `FETCH_HEAD`, the worktrees or the configuration change (with at least 0.5 s between reads), 0.3 s of quiet or 2 s at most after files or the index change, and at once for a person. `WorkspaceEventFilter.gitTrigger` tells them apart.
- **SSH.** While wooloo is active the explorer's poll runs the batch, and the state is taken from it (`reusingRecent`). Otherwise the entry reads every 10 s, or three times what the last read took. No poll starts while that batch runs. At most two worktrees of an SSH machine are read at a time; this Mac has only the limit of `BlockingWork`, so a volume that hangs does not hold the others.
- **`WorkspaceFiles.gitState`** is the read. `SharedLoads` are keyed by machine and folder (`SpaceGitKey`), not by Space.

Whatever the state newly shows must be in what `gitTrigger` calls `.repository`, or it will arrive up to 2 s late.

## What changes the folder

Herdr sends no event when a shell changes folder, but it looks at the Git of each Space every 1.5 s. When that changes, `HerdrStore` asks for the session's snapshot again, which has the folder. A `cd` between folders with the same branch and ↑↓ is noticed only at the next event.

## Cost

Processes started by one window in 20 s, on a small local repository with a file written every 100 ms (Apple M4 Max, debug build). The first row is all commands less the five of each listing:

| | Before | Now |
|---|---:|---:|
| Commands for the Git state | about 599 | about 90 |
| All commands, with the listing | 904 | 375 |
| Idle | 0 | 0 |

## Not here

Documents, Review, selection and filters keep their own state. So does the explorer's listing, which still reads once per window and pauses while wooloo is inactive or its window can't be seen.
