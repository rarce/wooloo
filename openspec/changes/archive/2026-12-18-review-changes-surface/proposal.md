## Why

Epic #385 turns the diff viewer into a place to review what an agent did. #388 gave the diff a table that can hold thousands of rows; nothing yet shows a worktree's whole change in one place. Today the Changes list opens one file at a time as a `.change` tab, so a reviewer opens each file, loses their place when the agent edits, and cannot tell which files they have already read (F2). Issue #390 (3) adds the surface: one `.review` tab per worktree that lists every changed file, scrolls through all their diffs, remembers what was read, and follows the agent as it edits.

## What Changes

- A **Review Changes tab per worktree root** (`WorkspaceDocumentKind.review`, reserved by #386). Its header has a worktree picker (the Space's checkout, the crew roles' worktrees, and the worktrees of the Space's panes), a scope control, a "N of M viewed" counter and Commit….
- **Four scopes** (D6): Unstaged (with untracked files), Staged, All and Branch (merge base with the crew's base, `origin/HEAD`, `init.defaultBranch`, `main` or `master`; hidden with the reason when none exists). This issue only reads: stage, unstage and discard arrive with #392.
- A **file list** (flat or tree) with `+/−`, status, viewed and staged state, beside one continuous, foldable scroll of every file's diff, drawn by `DiffTableHost` (#388).
- **Lazy loading**: status and numstat first, then each file's patch when it is needed, through `gitBatch`.
- **Live updates** (D7): FSEvents locally, a throttled poll over SSH, both without ever taking `index.lock`, keeping the reader's place, folds, viewed marks and selection.
- **Viewed marks** (D8) keyed by worktree, path, HEAD blob and clean working-tree hash.
- **Placeholders** for binary, LFS, submodule and oversized files (D13), and Commit… that opens the Git bar.
- **Open Review Changes** and **Review Worktree…** work with no review view open; the editor's change gutter can open the review at a hunk.
- CLAUDE.md gets its line on the diff engine and the review surface (#388 task 4.3).

## Capabilities

### New Capabilities

- `change-review`: the per-worktree review surface, its scopes, loading, live updates and viewed marks.

### Modified Capabilities

None. `diff-engine` is used as is (a bug found there is fixed in its own file with a note on its issue).

## Impact

- **Persisted tabs.** A saved session can now hold a `.review` document. Builds with #386 skip a kind they do not know; older ones treat the whole session file as corrupt and move it aside. The design says how the Mac checks avoid that.
- **Reads that never write the index.** Review reads use the plumbing commands (`diff-files`, `diff-index`, `ls-files`) and `status` with `GIT_OPTIONAL_LOCKS=0`, because `git diff` rewrites the index (measured in the design). This adds one new file of git calls, `WorkspaceFiles+Review`.
- **Shared code touched:** the explorer's watcher filter is extracted so the review uses the same rules (behaviour unchanged); `ContentCommands` handles the two opening commands itself; `WorkspaceDocumentStore` and `ContentView` learn to open and show a `.review` tab.
- **New Foundation-only models** (`ReviewWorktrees`, `ReviewScope`, `ReviewViewedKeys`, `ReviewModel`, `ReviewUpdates`) are tested in the Docker scratch package; the AppKit/SwiftUI files are checked on macOS CI and by hand.
