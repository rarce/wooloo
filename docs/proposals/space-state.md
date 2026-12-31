# One Git state per worktree, shared by the Space list, Explorer and the panels

Status: accepted, 2026-12-28; done in #606, see [`docs/space-git-state.md`](../space-git-state.md). What changed since: the index is in the slow pace, not the fast one. "Today" is `main` at `1e983e2` (0.6.1); code references are to it. It takes into account three pull requests in flight: #604 (History graph), #603 and #601.

**Measured** marks what a run showed: real Git and wooloo's own code (`WorkspaceExplorerModel`, `WorkspaceGitBarModel`, `BlockingWork`, `SharedLoads`) on Linux, with a stand-in for the view, for FSEvents and for `ssh`. **Read** marks what the code says. Everything else is reasoning. Nothing here ran on a Mac.

## Recommendation

1. **Keep the Git state of a worktree once per app**, in a small store keyed by machine and folder. The Git bar under Explorer, the Branches and Worktrees panels and the ↑↓ of the Space list read it.
2. **The store owns its reads.** A refresh never cancels one; it asks for one more after it. This alone ends the longest wrong branch we could reproduce while the app is in use.
3. **Never show one Space's branch under another's name**, and say when a value could not be refreshed.
4. **Keep Git state fresh while the window can be seen**, not only while wooloo is the active app.
5. **Let Herdr's own Git values start a read.** Herdr looks every 1.5 s; when its answer changes, ours is read again.

One pull request, seven commits, about 15 files and 1,100 added lines, half of them tests. It is not a global store for everything: listings, Review, documents, GitHub, ports and host figures stay where they are.

## Why the list was right and Explorer was not

The two have nothing in common today (Read):

| | Space list (left) | Branch under Explorer (right) |
|---|---|---|
| Shows | the Space's label and ↑ahead ↓behind; no branch name | branch, ↑↓, worktree, Sync |
| Reader | Herdr's server, every 1.5 s, by fingerprints of HEAD and refs | wooloo, `WorkspaceFiles.gitBar` |
| Arrives by | the terminal's binary connection (`HerdrConnection.swift:1331`) | `.task(id:)` of `WorkspaceGitBar`, restarted by `gitReloadToken` |
| Folder | where the shell of the first tab's first pane is **now** | the worktree's checkout, or that folder **at the last JSON event** (`WorkspaceFiles.swift:506`) |
| App not active | keeps updating | held until it is active |
| Read cancelled | does not happen | the answer is thrown away |
| Herdr-core connections | no Git data at all | as above |

### Causes, by weight

| # | What happens | How long it is wrong | Evidence |
|---|---|---|---|
| 1 | **wooloo is visible but another app is active.** Explorer holds every refresh; the list does not. | until the person clicks wooloo, then about 0.5 s | **Measured**: still wrong after 10 s, right 0.47 s after activation. The list's half is Read |
| 2 | **Files keep changing (agents working) and a Git read is slow.** Every refresh cancels the bar's read and discards its answer; the files list still publishes. | until the writing pauses | **Measured**, table below |
| 3 | **Another Space is chosen.** The bar draws the previous Space's branch until its own read ends; `select()` clears neither `status` nor `repository`. | one read; with cause 2, as long as it lasts | **Measured**: `feature-of-one` shown for Space `two`, which is on `main` |
| 4 | **The shell changed folder.** Herdr sends no event for `cd`, so wooloo doesn't learn it. In a worktree Space the list follows the shell and Explorer the checkout, by design. | until some other event | **Measured** with an isolated Herdr 0.9.5: 0 events in 6 s, while a new snapshot had the new folder |
| 5 | **The SSH line hangs** (sleep, Wi-Fi). Herdr's bridge has keep-alives (10 s × 2) and recovers; the files' SSH has none, and its batch may wait minutes. | up to minutes | Read. **Measured**: with a batch that hangs, reads the bar already abandoned fill the machine's 8 slots in about 18 s |
| 6 | **A clean branch switch noticed only on activation.** That path reloads the bar only if the list of changes differs. | until the next event | **Measured**: files of the new branch listed, bar still on the old one 3 s later. Rare: normally the held event reloads it |
| 7 | FSEvents arrives late (up to 8 s, a comment in `WorkspaceFileWatcher.swift`) | seconds | Read |

Cause 2, writing a file event every 100 ms and switching branch meanwhile:

| Added to each `git status` | Bar right after | Bar reads started in 12 s |
|---:|---:|---:|
| 0 ms | 0.33 s | – |
| 100–150 ms | 0.1–0.2 s | – |
| 200 ms | **never in 12 s**, 0.6 s after the writes stop | 40 |
| 500 ms | **never in 12 s**, 1.7 s after the writes stop | 39 |

Refreshes come about every 300 ms, and the bar waits 75 ms before reading, so any read over some 225 ms starves. On the Mac of the baseline a bar read takes 99–112 ms when idle (`docs/perf/files-baseline.jsonl`), so it takes a machine about twice as slow, a very large repository, or agents and builds loading it.

**Which one did the person see?** Cause 1 is the best explanation: it needs nothing unusual, always happens, lasts as long as they look, and affects only the right side. Cause 2 is the only one that lasts while wooloo is in use, exactly when agents work. We don't know which, but one gesture tells: if clicking the window corrects the branch, it was 1; if it stays wrong while agents write, 2; if it only follows a change of Space, 3; if it never corrects itself, 4.

**A suspicion that was wrong.** SSH looked worse, since it polls every 3 s whatever is in flight. It does not starve: with batches of 0.5 to 6 s the bar was right at the same moment as the files, because the new read joins the batch already running (`SharedLoads`).

### The sequences asked about

| Sequence | List | Explorer |
|---|---|---|
| checkout or commit in a terminal or by an agent | ≤ 1.5 s plus drawing; a checkout shows only if ↑↓ changes | about 0.4 s; causes 1 and 2 |
| commit in another worktree of the repository | that worktree's row | refreshes for nothing: its index lives in the shared `.git` (**Measured**) |
| fetch, push | ≤ 1.5 s | about 0.4 s: `FETCH_HEAD` and remote refs count (**Measured**) |
| wooloo's own commit, push, switch | ≤ 1.5 s | the bar reloads itself; Branches does after the listing |
| add or remove a worktree in the panel | – | the panel reloads, the bar is not told (Read) |
| change of Space and back | at once | cause 3, both ways: the bar keeps no copy |
| second window | shared by no one: each has its connection | each reads for itself; over SSH each waits for its own poll |
| a connection in the background | ↑↓ disappear: only the presented connection has them | – |

## The map

| Fact | Truth | Owner and scope | Refreshed by | Problem |
|---|---|---|---|---|
| Branch, upstream, ahead/behind | Git | `WorkspaceGitBarModel`, per window; **again** in `HerdrStore.workspaceGitStatuses`; **again** in `ReviewSession` | token; Herdr 1.5 s; own watcher | **contradictory copies** |
| Branches, worktrees, operation in progress | Git | `WorkspaceGitBarModel.repository` **and** `WorkspaceRepositoryModel.listing`, per window | token; `refreshVersion` | **two copies, two triggers**; same cancel and discard |
| Commits of History | Git | the same listing; #604 gives it its own model | `refreshVersion` | solved by #604 |
| Files, changes | Git and disk | `WorkspaceExplorerModel`, per window; `WorkspaceListingCache`, 16, per app | FSEvents; SSH 3 s | read twice for two windows; keyed per Space, so two Spaces in one worktree share nothing |
| Line counts | Git | view state | listing | fine |
| GitHub (PR, checks) | GitHub | `WorkspaceGitHubModel`, per window, 12 kept | by hand | no age shown; a push doesn't refresh it |
| Space's folder | Herdr | JSON snapshot | events only | cause 4 |
| Spaces, tabs, agents | Herdr | `HerdrStore`; `HerdrMetadataPool` shares one per destination | events | fine; #603 works here |
| Connection state | sockets | `HerdrStore` | stream | the files' SSH is a second, unrelated truth: cause 5 |
| Documents, unseen changes | disk and the person | `WorkspaceDocumentStore`, per window | notifications; SSH 3 s / 30 s | right as it is |
| Review: scope, patches | Git | `ReviewSession`, per document | own watcher; SSH signature 2 s / 10 s | right to be apart; good pacing to copy |
| Viewed marks, notes | the person | app-wide boards | writes | right |
| Ports, host figures | the machine | per sidebar section, 5 s | timer | repeated per window; no contradiction |
| Search, Go to File | disk | per window | on demand | fine |
| Crew | files in `.herdr` | `CrewBoardModel`, own watcher | events | fine; runs Git itself |

**Rightly separate:** selection, scroll, open folders, filters, the open tab and the commit message, per window; Review's scope; terminal surfaces, which bypass SwiftUI. None is a copy of a fact.

**Repeated work (Measured).** One local refresh in a small repository runs 23 Git commands, scripts included: 5 for the listing, 18 for the bar (14 of them the repository, which rises with its branches). With files changing all the time that is about **75 Git commands per second**, for one window, whether or not anything about the branch changed. Over SSH a refresh is one batch, 58–101 ms.

## Options

| | Fixes | Leaves | Size |
|---|---|---|---|
| A. Repair the bar: don't cancel its read, clear on a change of Space | 2, 3 | 1, 4, 5, the copies, windows apart | 2 files, ~80 lines |
| B. A, plus one invalidation that everybody hears | 2, 3, own operations | the copies: they still finish at different moments | 5 files, ~200 |
| C. Take the branch from Herdr, which already sends it (`branch`, ignored today) | the list and bar say the same | Herdr sends only branch and ↑↓: no upstream, worktrees or Sync target. Nothing on herdr-core. The user's `[ui.sidebar.spaces]` can turn it off. Another folder (cause 4) | 4 files, ~150 |
| **D. One store of Git state per worktree** | 1–6 for what it holds | 7; the listing keeps its own refresh | ~15 files, ~1,100 |
| E. One store for everything | – | rewrites Explorer, Review and documents, which don't contradict each other | several PRs |

**D.** A is its first step, but leaves the reason behind this report: two readers of one fact. C is the wrong truth and a good alarm, so D uses it as one. If D must wait, ship A: it is commits 2 and 3 in small.

## Design

### Store and entry

`SpaceGitStore.shared`, `@MainActor`, in `SpaceGitState.swift`, Foundation-only like #604's model, so that Linux tests it.

```swift
struct SpaceGitKey: Hashable { let machine: String?; let folder: String }

final class SpaceGitEntry: ObservableObject {
    @Published private(set) var value: SpaceGitValue?   // status and repository, Equatable
    @Published private(set) var freshness: Freshness    // .current, .late(since:), .failed(String, since:)
    private(set) var readAt: Date?                      // not published
}
```

- **Identity.** The machine is `SSHEndpoint.connectionKey` (nil here), so the same path on two machines is two entries. The folder is the Space's; once read, `rev-parse --show-toplevel`, which resolves symlinks, joins entries of one worktree. Two Spaces in one worktree, and two windows, then share a value and a read. Branches are kept per worktree, not per repository: `repository.root` differs, and saving that read isn't worth a second level now.
- **Batches.** The three `SharedLoads` in `WorkspaceFiles+Git` take the same key instead of the location's identity, which includes the Space. Without this, the listing and the store would run two SSH batches.
- **Lifetime.** Views take a lease, as in `HerdrMetadataPool`. Only leased entries are read. The last 16 released are kept, so coming back to a Space shows its last value at once, as the listing does.

### Reading

- One worker per entry. `request()` counts; when a read ends and the count moved, it reads once more. Nothing cancels a read except the machine being removed.
- **Order.** The worker is the only writer, so answers can't cross. A mutation forgets the cached batch and then requests, so its follow-up read always starts after it.
- **Pace.** Events on `HEAD`, refs, `FETCH_HEAD`, `config` or the worktree's index: 100 ms. Events on files: `ReviewThrottle` (0.3 s of quiet, 2 s at most). SSH: `ReviewPoll` (never with a read in flight, never sooner than three times the last read's cost).
- **Limits.** `.utility`, at most one read per entry and two per machine of its 8 slots.

**Measured** with a throwaway version of this worker, without the pacing, under the same writes:

| Added to `git status` | Today | Owned reads | Git commands in 8 s: today | Owned |
|---:|---:|---:|---:|---:|
| 0 ms | 0.39 s | 0.37 s | 607 | 606 |
| 200 ms | never in 8 s | 0.14 s | 521 | 453 |
| 500 ms | never in 8 s | 0.97 s | 285 | 336 |

So owning the read fixes the wrong branch and doesn't save commands; the pacing does. At one read per 2 s instead of three per second, the 18 commands of the bar should fall about six times (estimate).

### What asks for a read

| Trigger | Today | With the store |
|---|---|---|
| Explorer's watcher or SSH poll | token, held while inactive | request, while the window can be seen |
| wooloo's own Git operations | each panel for itself | `repositoryDidChange` requests that worktree and the others of its repository, in every window |
| Herdr's branch or ↑↓ for a Space changes | ignored | request, **and** a new JSON snapshot, which brings the folder after a `cd` |
| Activation, wake, connection back | only if the changes differ | request |
| Refresh by hand | global forget | request |

A `cd` between folders with the same branch and ↑↓ is still unnoticed. That needs an event in Herdr.

### Visible, not active

Explorer's own listing stays held while the app is inactive. The Git state is read while its window can be seen (`NSWindow.occlusionState`): local events as above, SSH every 10 s. Minimized or fully covered windows read nothing; today they keep polling while the app is active.

### What the person sees

- **Another Space without a value yet:** a neutral "Reading branch…", never the previous branch.
- **A value that should have been replaced:** after 5 s without the answer it stays, dimmed, with "As of 14:32" in the tooltip and VoiceOver. After a failure it also stays, with the reason and Try Again. Today a failure erases it. Commit, push and switch stay disabled until a read succeeds, as now.
- **Space list:** a row whose worktree has an entry shows the entry's ↑↓; the others show Herdr's. On herdr-core, rows gain ↑↓ only for worktrees on screen. The list never causes a read of its own: with many SSH Spaces it costs nothing.

### Publishing

`value` is published only when it differs, `readAt` never. Views observe their entry, not the store; in the list, the ↑↓ becomes a small view of its own, so a change redraws one row. Nothing here touches terminal input.

### The hung line

`WorkspaceFiles.ssh` gets `ServerAliveInterval=10` and `ServerAliveCountMax=2`, as Herdr's bridge has. A dead line then ends in about 20 s.

## #604, #603 and #601

Start after #604 merges.

- **#604** moves `log` out of `repositorySections` and has its own worker, the pattern used here. Conflicts: `WorkspaceBrowserView`, `WorkspaceRepositoryView`, `WorkspaceFiles+Git`, `linux_logic_plan.py`, `project.pbxproj`. Its `Watcher.swift` stand-in is reused.
- **Its checksum is not the trigger for the rest.** It covers refs, worktrees, base and last fetch, but not the index, remote URLs or a rebase in progress, and runs only while History is on screen. Later, with the index added, it could be a cheap SSH poll; a whole batch is about 100 ms today, so it isn't needed yet.
- **#603** touches `HerdrConnection`, `HerdrDestinations` and `HerdrAgentView`: small conflicts in commit 5.
- **#601**: only `linux_logic_plan.py`.

## The pull request

| Commit | Files | Lines, about |
|---|---|---:|
| 1. `SharedLoads` keyed by machine and folder | `WorkspaceFiles`, `+Git`, tests | 60 |
| 2. The store, its worker and pacing, with tests | `SpaceGitState.swift`, tests, project, Linux plan | 550 |
| 3. The Git bar reads it; no other Space's branch; age and error | `WorkspaceGitBar`, `WorkspaceBrowserView`, `WorkspaceExplorerModel` (`gitReloadToken` goes), tests | 200 |
| 4. Branches and Worktrees read it | `WorkspaceRepositoryView`, tests | 80 |
| 5. The list reads it; Herdr as trigger | `HerdrDestinations`, `HerdrConnection`, `HerdrAgentView`, tests | 120 |
| 6. Visible instead of active; wake; SSH keep-alive | `WorkspaceExplorerModel`, `WorkspaceFiles+Transport`, tests | 70 |
| 7. Docs and spec | `CLAUDE.md`, `docs/git-and-files-research.md`, `openspec/specs/space-git-state` | 80 |

Each commit builds. After 3 the reported problem is gone for cause 2 and 3; after 6, for 1.

### Tests

**Linux:** the worker (no cancel, one follow-up, answers in order), leases and the 16 kept, identity (symlink, subfolder, two Spaces, two machines), pacing with a fake clock, failure keeps the value, and with real Git: checkout under continuous writes, commit in another worktree, fetch, push, clean switch.
**Mac CI:** `WorkspaceGitBarTests` and `WorkspaceExplorerModelTests` changed to the store; new: a change of Space never shows the other branch, a clean switch while inactive. Run `full.yml` by hand, since SSH reads change.
**By hand on a Mac,** listed in the pull request:

1. wooloo beside another active app; `git switch` and a commit in an outside terminal. Bar and list are right within 2 s, without a click.
2. Two agents writing, `git switch` in a pane: right within 2 s.
3. Go back and forth between two Spaces on different branches, local and SSH: never the other's branch.
4. `cd` to another worktree in a plain Space.
5. SSH: turn Wi-Fi off for a minute, and sleep and wake. The bar says "As of…" and recovers.
6. Two windows on one worktree: push in one, both change.
7. Minimized for a minute: no Git processes.

### Before and after

`scripts/workspace-bench.sh` for one refresh (it should not change), and `WorkspaceProcessLog` for 60 s of continuous writes, 60 s idle and 60 s inactive. Targets: Git state right within 2 s in every case above, at least three times fewer bar commands under writes, and no more SSH batches than today while active.

## Risks

- **Regression in what works.** The bar's guards (`canMutate`, commit plan, Sync target) must keep their meaning: they compare the location, which stays per Space.
- **More work while inactive.** New reads that today don't happen: bounded by visibility and pace, but battery needs the Mac measurement.
- **A slower first answer under writes.** File events wait up to 2 s for ↑↓ and status, though a checkout or commit goes by the fast path.
- **Herdr's values off or absent.** They are only a trigger; the watcher and poll remain.
- **`occlusionState`** can't be tested on Linux.

## Left for later

The listing shared per worktree, so two windows read once; its pacing under writes (5 commands, and most of the time in a large repository); quieting other worktrees' indexes; GitHub's age and refresh after a push; ports and host figures per machine; Review reading HEAD from the store; #604's checksum as an SSH poll; an event for `cd` in Herdr; ↑↓ for every Space on herdr-core.

## Decided by the user, 2026-12-28

1. **The Git state keeps updating while wooloo is visible but not the active app.** Only the Git state.
2. **When a read fails, the last branch stays,** dimmed and with its time.
3. **The branch's name in each row of the Space list comes later,** not in this pull request.
4. **The whole pull request (D), after #604 merges,** without the small repair first.
