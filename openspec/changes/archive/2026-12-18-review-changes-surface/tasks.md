## 1. Pure models (Foundation-only, Docker-checked)

- [x] 1.1 `ReviewWorktrees.swift`: entries from the checkout, `git worktree list`, the crew's worktree paths and the panes' cwds; labels and state; nested worktrees; `ReviewWorktreesTests`
- [x] 1.2 `ReviewScope.swift`: the four scopes, the command arguments each reads, `branchBase` order and its reasons (crew base, `origin/HEAD`, `init.defaultBranch`, `main`, `master`, detached HEAD, no remote), the default scope on open; `ReviewScopeTests`
- [x] 1.3 `ReviewViewedKeys.swift`: key, the saved set and its pruning; `ReviewViewedKeysTests` (raw-bytes key, survives staging, resets on an edit and on a HEAD move, cache keyed by path and entry)
- [x] 1.4 `ReviewUpdates.swift`: `ReviewClock`, `ReviewThrottle` (300 ms, 2 s maximum), `ReviewPoll` (2 s, 10 s after 60 s, not hidden, not inactive, not in flight, `max(interval, 3 × lastDuration)`); `ReviewUpdatesTests` with a fake clock, including the slow-read back-off
- [x] 1.5 `ReviewModel.swift`: `ReviewState` (order, load states, what a refresh keeps, struck-out files, counters, the Staged-hunk matching for All); `ReviewModelTests`
- [x] 1.6 `WorkspaceEventFilter` extracted from the explorer's `eventsAffectListing` with its tests moved or kept; the explorer calls it, behaviour unchanged

## 2. Reads

- [x] 2.1 `WorkspaceFiles+Review.swift`: the first-load batch, per-scope numstat, patches for paths with `:(top,literal)` pathspecs, untracked files from `status --untracked-files=all`, HEAD blobs from `diff-index --raw -z HEAD`, the repository's empty tree and blob ids, raw-bytes hashes in one script, the SSH signature with its `cksum` fingerprint; the one `ReviewPatchRead` helper through which every patch read takes its `DiffOptions` for both its arguments and `patchText(_:options:)`; local and SSH through `gitBatch`; every call `optionalLocks: false`
- [x] 2.2 `WorkspaceFilesReviewTests` in sandboxes: each scope, rename, untracked, unborn HEAD, detached HEAD, `core.splitIndex`, CRLF and a clean filter for the key, a held `index.lock`, the index bytes and mtime unchanged, a new directory with files, a mode-only change and an empty new file that stay listed, a path with `[`, `*` and `:` read from a subdirectory, the key stable across staging and changed by an edit, every patch reader with `ignoresWhitespace = true` passing `-w` and returning the whitespace mark, none without it, viewed → a→b→c edit → not viewed (SSH fingerprint and local event paths), a viewed path equal to HEAD under `autocrlf` still viewed after `touch`, a Branch path found by `cat-file --batch-check` and a new one getting the empty blob, a git-lfs-like clean filter that records every run and is never run by the key script run alone (against a baseline with the key stubbed), an edit that keeps the line counts that changes the fingerprint (`a`→`b`→`c`), the fake `ssh` command shape and a one-batch poll

## 3. The surface

- [x] 3.1 `ReviewSurfaceView.swift` and `ReviewFileList.swift`: header (picker, scope control, counter, Commit…), the list (flat or tree), `DiffTableHost` with the review's decorations; registers its `ReviewCommandTarget` and says which commands apply
- [x] 3.2 `ReviewLiveUpdates.swift`: watcher or poll driver, timer from `ReviewThrottle`/`ReviewPoll`, visibility and window activity, manual refresh
- [x] 3.3 `WorkspaceDocumentStore`, `ContentView`: open or focus a `.review` tab, title, persistence of its location, restore on launch; `ReviewSurfaceTests`
- [x] 3.4 `ContentCommands`: `openReviewChanges` and `reviewWorktree` without a registered view, `canOpenReview`; a test performs both with none
- [x] 3.5 `DiffFileHeaderView` draws `DiffRowDecorations.banner`; placeholders for binary, LFS, submodule and too large; Open File and Copy Path
- [x] 3.6 `EditorLineChanges`: ⌥-click and a menu item open the review at the hunk
- [x] 3.7 pbxproj (the files are already in it; add the test files, ids with the `C9` prefix)

## 4. Docs

- [x] 4.1 `CLAUDE.md`: the paragraph under UI (design 12)
- [ ] 4.2 `docs/perf/README.md`: the poll cost on a large worktree, measured on the Mac

## 4b. Follow-up after review (done in this change except the last)

- [x] Viewed marks pruned per path; viewed file instead of UserDefaults; table keeps its state across refreshes (`diffRevision`); quiet folders; reads serialised; initial scope order; the picker's panes, realpath and crew base
- [x] (done in #391's change, task 3.5) Whichever of #390 and #391 merges second: `ReviewPatchRead.text` switches to `patchText(_:options:)` (it asserts today that whitespace is not ignored), `DiffRefresh.merge` switches from `DiffExpansion.pruned(to:)` to #391's `pruned(from:to:)` and the local one goes, the Ignore Whitespace command and header toggle are enabled for the review, and the "-w carries the mark" test of every reader is turned on

## 5. Archive

- [x] 5.1 Last commit, when CI is green and the review approved: move this change to `openspec/changes/archive/<that day>-review-changes-surface/` and add its delta to `openspec/specs/change-review/spec.md`

## Mac checks (the reviewer's list for the delivery)

Not run: they need a Mac and stay unticked here, collected on #397 together with task 4.2's perf numbers.

Run isolated: `WOOLOO_SESSION_STORAGE_ROOT=/private/tmp/wooloo-review-check`, `WOOLOO_APP_BUNDLE_IDENTIFIER=dev.wooloo.reviewcheck`, its own `-derivedDataPath`, Herdr session `wooloo-ui-test` (design 11). Never open that root with an installed older wooloo, except on a copy to check the downgrade.

1. Capture the surface in each scope, with and without untracked files, and the empty state.
2. A real agent editing for several minutes, and a 10,000-row review scrolled with lazy loads while it edits: the list and rows update, the reader's row does not jump, `git status` and `git commit` in the same worktree keep working, and `ls .git/index.lock` never shows a lock the review took (loop it in a terminal).
3. While a build writes into `node_modules`/`build`, no refresh runs (the metrics file shows no review reads).
4. An SSH worktree: the poll is one batch per tick, stops when the tab is hidden or the window is inactive, and slows to 10 s when idle.
5. A crew with role worktrees: the picker shows each role; choosing one opens or focuses its tab.
6. Stat-dirty storm: `find . -type f -exec touch {} +` in a large repository; the review stays responsive and its read time goes in the PR.
7. Mark a file viewed, stage a hunk with the Changes list, edit the file with an agent, then commit: viewed, still viewed, not viewed, not viewed.
8. Binary, LFS pointer, submodule and a 10 MB file show their placeholders.
9. ⌥-click a marker in the editor; a plain click still reveals it.
10. The downgrade: a copy of the isolated root opened by the last release without #386 (expect the session moved aside) and by one with #386 (expect the review tab skipped).
