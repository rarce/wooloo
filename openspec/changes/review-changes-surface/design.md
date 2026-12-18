## Context

Issue #390 (3) of epic #385. The epic body (D5, D6, D7, D8, D13) is the design of the whole; this document fixes what #390 decides for the issues that follow (#392 actions, #393 notes, #394 keyboard, #395 reading views). It builds on what exists:

- #386 reserved the files `ReviewWorktrees`, `ReviewScope`, `ReviewViewedKeys`, `ReviewModel`, `ReviewUpdates`, `ReviewLiveUpdates`, `ReviewFileList`, `ReviewSurfaceView` and `WorkspaceFiles+Review` (comment-only stubs, already in the project), `WorkspaceDocumentKind.review` (icon `checklist`, skipped by older readers), `ReviewCommand` (every command, the Review menu, palette entries, `ReviewCommandTarget`), `DiffRowDecorations` (per file viewed and struck out, per hunk staged), `DiffActions`/`NoDiffActions`, `DiffAnchor`, and a `git()` that honours `optionalLocks: false` over SSH.
- #388 gave `DiffTableHost`/`DiffTableController` (selection, next and previous hunk or file, `scroll(to:align:)`, `topRowAnchor`/`restore`, collapsed files, per-file sides through a `DiffSideProvider`), which accepts a multi-file `ParsedDiff`.

Model-side files stay Foundation-only so their tests run in the `swift:6.2` Docker scratch package: `ReviewWorktrees`, `ReviewScope`, `ReviewViewedKeys`, `ReviewModel`, `ReviewUpdates`. The files that run git or draw (`WorkspaceFiles+Review`, `ReviewLiveUpdates`, `ReviewFileList`, `ReviewSurfaceView`) are checked on macOS CI and by hand.

## Decisions

### 1. The tab (D5)

- `.review` is one document per worktree root: `WorkspaceDocument.location` is the worktree root (a local path, or an SSH machine and path), `path` is `.`, so `id` (`space|location|review||.`) is unique per worktree and "open or focus" is the existing `WorkspaceDocumentStore.open` rule. A review tab is never a preview tab and never dirty; its title is the worktree's label ("Review · agent-a").
- What is saved with the tab is its location only. The scope is not saved: a restored tab opens on Unstaged, or on Staged, All, then Branch if the ones before it are empty. Folds and the scroll position are not saved either; viewed marks are (section 7).
- Closing the tab stops its watcher and poller. A tab in the background does neither (section 6).

### 2. Which worktrees belong to a Space (D5)

`ReviewWorktrees.entries(...)` is a pure function over: the Space's root location, `git worktree list --porcelain -z` (already parsed by `WorkspaceFiles.repository`, as `WorkspaceWorktree`), the crew roles' worktree paths (`CrewManifest.worktreePath(role)`, local Spaces only) and the Space's panes (`HerdrPane.cwd`, `agentStatus`). An entry is:

1. the Space's own checkout (always first, even if clean);
2. every listed worktree that is a crew role's `worktreePath`, labelled with the role;
3. every other listed worktree that contains a pane's cwd of this Space (longest path wins when worktrees nest), labelled with that pane's agent when it has one, else with its branch.

Bare, prunable and unlisted worktrees are left out; worktrees that belong to no role and no pane are not offered (D5: not "all worktrees of the repository"). The state shown on a row is the pane's `agentStatus` when there is one, and the number of changed files once the worktree has been read. Choosing an entry calls `open(.review, at: thatWorktree)`: it opens or focuses that tab and leaves the current one as it is. The picker is read again whenever the Space's snapshot or its repository listing changes. **Review Worktree…** shows the same entries in a menu at the pointer (a sheet in the palette's style is #394's, if wanted).

### 3. Scopes and the reads behind them (D6, D7, D12)

Every read is a plumbing command, with the format pins of `pinnedNumstat`/`pinnedDiff` (#386) and `-z`:

| Scope | Files and counts | A file's patch | Untracked files |
|---|---|---|---|
| Unstaged | `diff-files --numstat -z` and `status --porcelain=v2 -z` | `diff-files -p -- <path>` | listed; patch by `diff --no-index /dev/null` as `untrackedPatch` does |
| Staged | `diff-index --cached -M --numstat -z HEAD` (the empty tree when HEAD is unborn) | `diff-index --cached -M -p HEAD -- <path…>` | none |
| All | `diff-index -M --numstat -z HEAD` | `diff-index -M -p HEAD -- <path…>` | listed, as additions |
| Branch | `diff-index -M --numstat -z <merge-base>` | `diff-index -M -p <merge-base> -- <path…>` | listed, as additions |

- A rename is shown when git reports one (staged, or already in the index): the patch passes both paths, as #386 does (D12). An unstaged move stays an addition and a deletion.
- **Untracked files are in All and Branch too** (a deliberate reading of D6, which lists them only under Unstaged): All is "what the worktree has that HEAD does not", and an agent's new file is the most important thing to review. See the open questions.
- All draws hunks that are also staged hollow (`DiffRowDecorations.staged`): for each file in view the Staged patch is read as well, and a hunk of All is `full` when every changed line of it also appears in the Staged patch (same kind, same text, within an overlapping old range), `partial` when some do, `none` otherwise. It is a drawing aid, not an index of the truth; stage and discard are not offered in All. "Open in Unstaged" and "Open in Staged at this hunk" switch the scope and put the `DiffAnchor` of the hunk's first changed line in view.
- **Branch base (D6)**, `ReviewScope.branchBase(...)`, a pure function over what `git` answered: for a crew role, the crew's worktree base (`CrewManifest.worktrees`: its remote and branch, as `remote/branch`); else `origin/HEAD` (`symbolic-ref --short refs/remotes/origin/HEAD`); else `init.defaultBranch`; else `main`, else `master`, each only if it resolves with `rev-parse --verify`. The diff is from `merge-base <base> HEAD`. With none, or no common ancestor, the scope is shown disabled in the control with the reason in its help text. A detached HEAD and a repository with no remote both work (the merge base only needs two commits).
- Whitespace options (`DiffOptions`) are not touched here (#391).

### 4. Reading without taking the index lock (D7)

The epic left a choice: read through a copy of the index (`GIT_INDEX_FILE`), or through the plumbing commands. #386 measured that `git diff` still refreshes a stale index despite `GIT_OPTIONAL_LOCKS=0`. #390 measured the plumbing in git 2.43 in a scratch repository after `touch`ing a file and editing another:

- `diff-files --raw|-p`, `diff-index -p|--numstat`, `diff-index --cached` and `ls-files -o` left `.git/index` byte for byte and mtime for mtime as it was; `git diff --stat` on the same state rewrote it.
- With `.git/index.lock` held, `diff-files -p`, `diff-index --numstat` and `GIT_OPTIONAL_LOCKS=0 git status --porcelain=v2` all succeeded.

**Decision: the plumbing commands, no copy.** A copy costs a file copy per poll (an index of tens of MB over SSH), does not follow `core.splitIndex` (the shared index file is looked up beside the copy), and still leaves a writer. The plumbing never writes. Its one difference: a file that is only stat-dirty (touched, same content) is listed by `diff-files --raw` with a zero hash and has no `-p` or `--numstat` output. So the cheap *signature* of the poll is built from `--numstat` and `status --porcelain=v2`, not from `--raw`, and a file with no counts and no patch is dropped from the list. `status` is the only porcelain command used, and always with `GIT_OPTIONAL_LOCKS=0` (honoured: it is what the Changes list already does). `ReviewReadTests` assert that the index's bytes and mtime are unchanged by a refresh of each scope and that a held `index.lock` neither fails nor is removed by it.

### 5. The model and what a refresh keeps (D7)

`ReviewModel` (`@MainActor`, `ObservableObject`) wraps a pure `ReviewState` value so the rules are testable without a window:

- `files: [ReviewFile]` sorted by path in byte order (git's order); each has path, original path, status letters, `WorkspaceLineCounts?` (nil while unknown), `kind` (text, binary, LFS pointer, submodule, symlink, too large), the viewed key, and a load state: `notLoaded`, `loading`, `loaded(ParsedDiff file)` or `failed(message)`.
- **First load**: one batch (`gitBatch`): status, numstat, `ls-tree -z HEAD -- paths` for the HEAD blobs and, for untracked ones, the existing `--no-index` numstat. The list and the counters appear from this alone.
- **Patches on demand**: when a file's rows are about to be visible and it is not folded (the host's `visibleFilesChanged`), its patch is fetched with the others that became visible in one `gitBatch`, each under the 2 MB cap `gitBatch` already has; a larger or cut patch becomes the "too large" placeholder (section 8). The whole review is one `ParsedDiff` rebuilt from the loaded files in list order (files not loaded are headers only), so `DiffRows.build` and the table are unchanged.
- **A refresh** re-reads the first-load batch; the files whose entry (status, counts, HEAD blob) differs get their patch invalidated and refetched if visible. Kept across a refresh: the table's `topRowAnchor` (restored by `DiffAnchor` through #388), folded files, viewed marks, the selection (by `DiffLineID`; dropped for a file whose patch changed under it). New files are inserted without moving what is above the anchor. A file with no changes left stays in the list **struck out** (`DiffRowDecorations.struckOut`) until the next manual Refresh, as D7 says, and keeps its fold and mark.
- **Failure**: a read that fails shows a banner with the message and Retry; the last good state stays on screen. Nothing is lost when git is busy.

### 6. Live updates (D7)

Two pure pieces in `ReviewUpdates.swift`, driven by an injected `ReviewClock` (`now`, no timers), so tests use a fake:

- `ReviewThrottle(wait: 0.3, maximum: 2)`: `note(_ now)` records a change; `due(_ now) -> Bool` is true when 300 ms have passed since the last change or 2 s since the first unserved one; `served(_ now)`. A steady writer therefore still refreshes every 2 s.
- `ReviewPoll(fast: 2, slow: 10, idleAfter: 60)`: `next(now:, visible:, windowActive:, inFlight:) -> Date?` returns nil when the tab is not shown or its window is not active or a poll is in flight, else the next time to poll: 2 s after the last poll, 10 s once 60 s have passed without a changed signature; a changed signature (or becoming visible again) resets to 2 s.

`ReviewLiveUpdates` (not Foundation-only) owns the sources and one `DispatchSourceTimer` set from those answers:

- **Local**: a `WorkspaceFileWatcher` on the worktree root and `localGitWatchPaths` (index, HEAD, refs; both git dirs in a linked worktree). Events pass the same filter as the explorer's: the explorer's `eventsAffectListing` is extracted, behaviour unchanged, into `WorkspaceEventFilter.affects(events, root:, gitPaths:, isQuiet:)` (`isQuiet` says a relative path lies in a collapsed ignored or nested-repository folder; the review passes the Space's `ignored` and `nestedRepositories` with nothing expanded), so a storm in `node_modules` does not start `git status`. Accepted events feed the throttle. The watcher is not polled in addition.
- **SSH**: the poll. Each poll is **one `gitBatch`** (counted against `WorkspaceFiles.blocking(on:)` of that machine) that returns the signature: `status --porcelain=v2 -z`, the `--numstat` of the scope and `rev-parse HEAD`. A changed signature triggers the refresh of section 5 for the paths that differ, as a second batch; an unchanged one costs nothing more.
- Only the visible tab of an active window reads; hiding the tab or deactivating the window cancels the timer, and coming back does one immediate refresh.
- Manual **Refresh Review** (`ReviewCommand.refresh`) always refreshes and clears the struck-out files.

### 7. Viewed marks (D8)

`ReviewViewedKeys` (pure): `key(root, path, headBlob, cleanHash)`, with `headBlob` the HEAD blob of the path or the empty-blob id for an added file, and `cleanHash` what `git hash-object` gives for the working-tree file (the clean filters apply), or `-` for a deleted one. The batch of section 5 computes it in one script over the changed paths: regular files with `hash-object -- <path>`, symlinks with the link text, missing files `-`; a submodule uses the raw record of `diff-files --raw` (its commit ids). Note that `hash-object --stdin-paths` is not used: it stops at the first path that does not exist. The key does not name a scope, so it is the same everywhere: staging a hunk leaves HEAD and the working tree alone and the file stays viewed; an edit by the agent changes `cleanHash`, a commit or checkout changes `headBlob`, and the file is unviewed.

- The set of marks is saved per profile in `review-viewed.json` next to the session files (in `WOOLOO_SESSION_STORAGE_ROOT` when set), as `[worktreeRoot: [key]]`. Marks whose key no longer matches any changed file of that worktree are dropped when it is read, and a worktree with no marks left is removed.
- The header counter reads "N of M viewed" (M counts files that have changes). **Mark Viewed and Go to Next File** and the file row's checkmark toggle a mark; **Stage All Viewed Files** belongs to #392 (the command stays unavailable).

### 8. Placeholders and the Commit button (D13)

A file whose `kind` is not a text patch has no hunks in the `ParsedDiff` the review builds and carries a `DiffRowDecorations.banner` on its file header: "Binary file", "Git LFS pointer", "Submodule changed (abc1234 → def5678)", "Too large to show (N MB)". `DiffRowDecorations.banner` exists since #386 but no view draws it yet: #390 makes `DiffFileHeaderView` draw it as a second line under the header (a small addition to #388's file, noted on #395, which owns the placeholders' final look; the banner text and the decoration stay). The row-level `DiffRow.placeholder` kind stays unused. Until #392 the file offers Open File and Copy Path (the file header's context menu); #392 adds the file-level actions with their reasons. **Commit…** focuses the Git bar's commit field for this worktree's location (`WorkspaceGitBar` owns the field; if the bar is not showing that worktree, it is shown first).

### 9. Opening (commands, gutter)

- `ContentCommands.perform(.review(command))` first handles `.openReviewChanges` and `.reviewWorktree` itself: they do not need `window.review`, which is only registered once a review view is shown. `openReviewChanges` opens the review of the current Space's checkout (the focused pane's worktree when it is one of the Space's entries); `reviewWorktree` opens the picker menu. `canOpenReview` is set in `ContentCommands.availability` when the Space has a git location (the same test the Changes list uses). A test registers no review view and performs both.
- The Review menu keeps every other command disabled until a review view registers (#386's rule). This issue registers its view and says which of its commands apply: scopes, `refresh`, `nextFile`/`previousFile`/`nextChange`/`previousChange` (through the table controller), `markViewedAndNextFile`, `toggleSplit`, `commit`, `copy*`; the rest stay unavailable for #392, #393, #394, #395.
- **Editor gutter**: a ⌥-click on a change marker in `EditorLineChanges`, and a "Review This Change" item in its context menu, open the review of the file's worktree on the marker's scope at the hunk containing the line (`ReviewModel.reveal(path:line:)`, by `DiffAnchor`). A plain click keeps revealing the marker in the editor, as it does now.

### 10. The hunkless header note (#389 m3)

#388 already skips lines starting with `index ` in `DiffFileHeaderView`, the single place a hunkless file's note is chosen; every host (file tab, commit, Compare with Disk, Settings, the review) draws through it. No change here, one test: a review of a mode-only change and of an empty new file shows `new file mode`/`old mode` and not an `index` line, also with `--full-index`.

### 11. Downgrade hazard and how the Mac checks run

A build without #386 reads a session file that holds a `.review` document as corrupt and moves it aside, so the user's other tabs are not restored by that build until they restore the file. Builds with #386 skip the document. #390 persists `.review` documents anyway (restoring a review is the point of a tab), and the hazard is stated in the PR and the release notes of the first release that contains it. For the Mac checks:

- Run the app with `WOOLOO_SESSION_STORAGE_ROOT=/private/tmp/wooloo-review-check`, `WOOLOO_APP_BUNDLE_IDENTIFIER=dev.wooloo.reviewcheck` and its own `-derivedDataPath`, with the isolated Herdr session `wooloo-ui-test`, so the real profile never holds a `.review` tab.
- Never open that storage root, or the real profile after a review tab was opened in it, with an installed older wooloo. To check the downgrade itself, copy the isolated root, open the copy with the last release, and expect the session moved aside and the other tabs missing, not a crash.

### 12. CLAUDE.md (#388 task 4.3)

One paragraph under UI: the diff engine (`DiffTableView`/`DiffTableHost`, arithmetic heights, our own line selection and copy commands) and the review surface (one `.review` tab per worktree, read through plumbing so it never writes the index, `ReviewModel` with its throttle and poll, viewed keys), with a pointer to `docs/perf/README.md` for the benchmark.

## Ownership

| Area | Owner |
|---|---|
| `ReviewWorktrees`, `ReviewScope`, `ReviewViewedKeys`, `ReviewModel`, `ReviewUpdates`, `ReviewLiveUpdates`, `ReviewFileList`, `ReviewSurfaceView`, `WorkspaceFiles+Review`, `WorkspaceEventFilter` | #390 |
| `ReviewCommand`, `DiffModel`, `DiffRows`, `DiffRowDecorations`, `DiffActions` | read-only; a change needs a note on the issue |
| `WorkspaceDocumentStore`, `ContentView`, `ContentCommands`, `WoolooApp`, `EditorLineChanges`, pbxproj | each issue edits its own lines only |

## Risks and open questions

- **Untracked files in All and Branch** go beyond D6's table. If the reviewer prefers the table's letter, they are dropped from All and Branch and a new file is seen only in Unstaged (where it is stageable).
- **Hollow staged hunks in All** use a text match, not an index lookup (section 3). Exact would need the three blobs of every file.
- **Stat-dirty storms** (a build that touches every file): `diff-files` compares contents of every stat-dirty entry on every read, since nothing refreshes the index. For a large worktree the poll could be slow; the poll skips while one is in flight, and the numbers go in the PR. If it hurts, a second option is a `GIT_INDEX_FILE` copy for that case only.
- **Split index**: plumbing reads work with `core.splitIndex`; the explorer already does.
- **Crew roles on SSH Spaces**: the crew is local, so an SSH Space offers its checkout and its panes' worktrees only.
