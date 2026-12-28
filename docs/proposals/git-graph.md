# A git graph in Explorer > History

Status: accepted and implemented, 2026-12-28 (#602). How it works now is in [the graph of History](../history-graph.md); [what changed while building it](#what-changed-while-building-it) corrects this text. Code references are to `1e983e2`.

**Measured** marks what a run showed, **read** what the code or a page says, and **seen** what a picture shows. Everything else is reasoning.

## Recommendation

1. **Draw a graph, but of the work in progress, not of every ref.** `main` is one line on the left. Each branch with work that is not in `main` hangs from the point where it left it, with the agent that owns it named above its commits.
2. **Keep it two lanes wide.** Rows are ordered so that each branch sits just above its fork point. A second lane is enough for any number of independent branches, and a third appears for a branch stacked on another.
3. **Mark branches that were squash-merged.** This repository only squash-merges, so an ordinary graph shows every merged branch as pending. Comparing patches finds them.
4. **Leave the full graph of all branches for later, in a document tab.** In the sidebar its lanes would take the width of the commit titles.

A plain list of worktrees with ahead and behind counts would answer most of the questions with less code. The graph is still worth it: at two lanes it costs about 22 pt, and it adds what the list can't show, where each branch left `main` and what landed since. The headers of the groups carry the counts, so this design contains that list.

## What people ask for, and what others did

### The Zed discussion

[Discussion 28570](https://github.com/zed-industries/zed/discussions/28570) (112 votes) asks for VS Code's Git Graph extension. It was closed as a duplicate of [26866](https://github.com/zed-industries/zed/discussions/26866) (312 votes).

- **Seen**, the GIF in the request: the [Git Graph extension](https://github.com/mhutchie/vscode-git-graph) in a full editor tab, with columns for graph, description, date, author and commit, branch labels on rows, an "Uncommitted Changes" row, and a commit that opens in place to show its files. I looked at stills, not the whole animation.
- **Seen**, the picture in the most voted reply: VS Code's built-in graph in the sidebar. One line per commit, one lane, a coloured dot, the title, the author, and a label for `main` and `upstream/main`. The colour changes where the local branch ends and the incoming commits start. This is the closest to what fits in Explorer > History.
- **What repeats** in both threads: a visual history, branch filters, working over SSH, and actions on a commit (merge, checkout, delete). One person wants it to "quickly scout history of changes in the era of AI code". Nobody mentions worktrees or agents.

### What Zed shipped

**Read** in its pull requests and source:

- The graph is in stable since [0.231.1](https://github.com/zed-industries/zed/releases/tag/v0.231.1) (2026-04-08), opened by an action or a button in the Git panel. It is a **tab**, not a panel section. Its [Git documentation](https://github.com/zed-industries/zed/blob/main/docs/src/git.md) doesn't mention it.
- It reads hashes, parents and refs with `git log`, in chunks of 1,000, and the text of the visible commits separately ([#44434](https://github.com/zed-industries/zed/pull/44434)). It excludes refs that are not branches, remotes or tags ([#54291](https://github.com/zed-industries/zed/pull/54291)). Lanes are 18 px wide.
- SSH support came a month later ([#55788](https://github.com/zed-industries/zed/pull/55788)). Then a branch switch sent the entire graph, about 27 MB on a clone with 313,000 commits ([#65436](https://github.com/zed-industries/zed/pull/65436)).
- **A compact graph inside the Git panel was refused twice** ([#64871](https://github.com/zed-industries/zed/pull/64871), [#65097](https://github.com/zed-industries/zed/pull/65097)). The reasons given: the panel is too narrow, titles get cut, and few people had asked for it.

### Others

| Tool | What to take from it |
|---|---|
| [VS Code's graph](https://code.visualstudio.com/docs/sourcecontrol/history) | It works in a sidebar: rows of 22 px and lanes of 11 px ([source](https://github.com/microsoft/vscode/blob/main/src/vs/workbench/contrib/scm/browser/scmHistory.ts)). Incoming and outgoing commits are marked. Selecting a commit lists its files. |
| [Sapling's smartlog](https://sapling-scm.com/docs/overview/smartlog) | It shows the commits not pushed yet and where `main` is, and hides the rest. Landed commits are marked. This is the model for the proposal. |
| [Interactive Smartlog](https://sapling-scm.com/docs/addons/isl) | The same as a tree in a window, with each pull request's state on its commit. |

None of the pages I read links branches to agents.

## wooloo today

All **read**:

- **History is a flat list of the last 50 commits of HEAD.** `git log -n 50` without parents or refs (`WorkspaceFiles+Git.swift:289`, format at `:512`), no further pages. A row shows the title on up to two lines, the hash, the author and the age (`WorkspaceRepositoryView.swift:178-201`).
- **A click opens the commit's files in the same panel** (`:209`), and a file opens its diff in a tab (`ContentView.swift:570`). The hash is enough, so this already works for a commit of any worktree.
- **Branches and worktrees are in the next tab,** as three lists without counts, dates or agents (`:316`).
- **Everything is read in one batch** shared for 2 s (`repositoryLoads`, `:105`; over SSH also with the listing and the Git bar, `:121`). The history is read again on every refresh, and an SSH Space refreshes every 3 s (`WorkspaceExplorerModel.swift:449`).
- **Commits in other worktrees already cause a refresh** in a local Space: the watcher includes the common Git directory (`localGitWatchPaths`), and the filter drops only objects, logs, hooks and locks (`WorkspaceEventFilter.swift:27`).
- **The link from a worktree to its agent exists,** for Review: `ReviewWorktrees.entries` matches pane directories and crew roles to worktrees (`ReviewWorktrees.swift:55`). Its caller passes only the panes of the selected Space (`ContentCommands.swift:753`); the graph needs those of every Space of the connection.
- **"Merged" today means an ancestor of the base** (`for-each-ref --merged`, `WorkspaceFiles+Git.swift:314`). A squash-merged branch is never offered for deletion.
- **Review's Branch scope already chooses a base** (`reviewBranchBase`, `WorkspaceFiles+Review.swift:93`): the crew's base, `origin/HEAD`, `init.defaultBranch`, `main`, `master`.
- **The sidebar is 244 pt by default,** from 200 to 560 (`ContentView.swift:113, 537`).

I found no earlier decision about a graph or this list in the specs, `TODO.md`, `docs/git-and-files-research.md` or the issue titles.

## What was measured

git 2.43 on Linux, median of 5 with a warm cache. "wooloo" is a clone with the 460 pull request heads (2,283 commits). "Zed" is a clone with 57,718 commits and 3,342 refs, without file contents.

| Read | wooloo | Zed | Zed with a commit-graph file |
|---|---:|---:|---:|
| Today's `log -n 50` | 3.8 ms, 7.8 KB | 4.0 ms | 3.9 ms |
| `main`, first parent, 50 commits | 8.5 ms, 10 KB | 9.5 ms | |
| … 200 commits | 12 ms, 38 KB | 12 ms, 36 KB | |
| … 1,000 commits | 20 ms, 110 KB (all 621) | 30 ms, 182 KB | |
| **10 branches, only what `main` lacks** | **11 ms, 35 KB** | **9 ms, 9 KB** | **8 ms** |
| All branches, `--topo-order`, 50 | 17 ms, 10 KB | 557 ms, 10 KB | 65 ms |
| … 200 | 19 ms, 41 KB | 555 ms, 38 KB | 68 ms |
| … 1,000 | 23 ms, 132 KB (all 726) | 563 ms, 185 KB | 80 ms |

- **The page size hardly matters for a full graph; the walk does.** Git must read the history before it prints the first row in topological order. Asking for what `main` lacks avoids the walk.
- **The proposed read, whole** (refs, worktrees, 50 commits of `main` and 10 branches): 20 ms and 39 KB for wooloo, 13 KB with gzip. For Zed it took 40 ms and 161 KB, because the clone has every branch of the project as a local one.

### Lanes

From a prototype of the algorithm below, in Swift 6.2 on Linux:

| Graph | Rows | Lanes: median | 90% | Most |
|---|---:|---:|---:|---:|
| wooloo, all pull request heads | 2,283 | 4 | 9 | 12 |
| Zed, all branches, first 5,000 | 5,000 | 17 | 20 | 24 |
| wooloo, its busiest hour (8 open), by date | 200 | 3 | 7 | 9 |
| **The same hour, as proposed** | 228 | 1 | 2 | **2** |
| wooloo, last 10 heads, as proposed | 314 | 1 | 2 | **2** |
| wooloo, last 30 heads, as proposed | 394 | 3 | 3 | 4 |

- 5,000 rows took 8 ms, and the proposed graph under 0.2 ms. Loading in pages of 50 gave the same lanes as one pass.
- The hour is rebuilt from pull request dates with the branches' final commits, so it is close to what was there, not a copy.
- At 11 pt a lane, 9 lanes take 99 of the 244 pt. Two take 22.

### Squash merges

On the 413 pull requests merged to `main`, with their last commit:

| Test for "this branch is in `main`" | Found |
|---|---:|
| Its tip is an ancestor (today's test) | 0 |
| `git cherry`: each commit has an equal one in `main` | 158 (38%) |
| Merging it now would change nothing (`merge-tree`) | 41 (10%) |
| **The patch of the whole branch equals the patch of one commit of `main`** | **407 (98.5%)** |

- The last test costs 17 ms per branch, plus the patches of `main`: 0.77 s for 200 commits here (17 MB, which stay on the host). A commit's patch id never changes, so each is computed once.
- I didn't look into the 6 it misses.

## The questions of a supervisor

| Question | Answer in the first version |
|---|---|
| What did each agent commit? | A group per branch, with the agent's name and state |
| Where did it leave `main`, and what landed since? | Its place on the line, and "12 behind" |
| What is not in `main` yet? | Everything on the second lane |
| What is not pushed? | A hollow dot, and "↑2" or "Not published" on the header |
| Which worktree or agent owns this branch? | The header; its menu opens that Space |
| What merged? | `main`'s own commits, and "Merged" on a finished branch |

### First version

- The graph replaces the History list: `main` and the branches that are checked out in a worktree or are local and not in `main`.
- Runs of `main`'s commits between two forks fold into one row. Below the last fork, `main` goes on as the list does today, now with more pages.
- A click on a commit does what it does today. A click on a header opens Review Changes of that worktree. Menus have what the Branches tab offers for it.
- "Merged" on squash-merged branches, folded to their header.
- Local and SSH Spaces.

### Later

- **All branches,** remote ones too, as a document tab with columns. The parser, the lanes and the drawing are the same.
- **Uncommitted changes per worktree** on the header. Useful, but it is one `git status` per worktree.
- **Pull request number and checks** on the header. It needs the network; the number is already in the title of a squash commit.
- **Deleting a squash-merged branch** from the header. It needs `git branch -D`, so it deserves its own decision.

### Left out

- Merge, rebase, cherry-pick, reset and tags from the graph. The person asks an agent for that, or uses the terminal.
- A colour per branch, avatars, search by author and column settings.
- Fetching by itself. The graph shows `origin/main` as of the last fetch, as Review does.

## What it looks like

At 244 pt. The names are examples. About 27 characters of a title fit beside two lanes and the age; that is an estimate from the font size, not a rendering.

```
┌──────────────────────────────────────┐
│ Files   Changes   History   Branches │
├──────────────────────────────────────┤
│    ▸ dev-2 · fix/497-agen…  ● ↑2     │  header: agent, branch, state, not pushed
│ │ ○  Detect the question scre…   4m  │  hollow: not pushed
│ │ ○  Record Codex 0.60 prompts  22m  │
│ │─╯                                  │  (drawn inside the row, not a row)
│ ●    Release 0.6.1: version a…   2h  │  origin/main
│ ●    Terminal: the panes of a…   3h  │
│    ▸ dev · crew/440-res…  ● 2 behind │
│ │ ●  Restart a remote role       1h  │  filled: pushed
│ │ ●  Merge origin/main           2h  │
│ │ ●  Trust scope of a host       1d  │
│ │─╯                                  │
│ ●    Tests: one that could ha…   5h  │
│ ┊    ⋯ 12 commits                    │  folded; a click opens it
│    ▸ docs/site · Merged #588         │  squash-merged, folded
│ ●    ⌘F works in a terminal r…   1d  │
│ ●    Release 0.6.0               2d  │  from here, main as today
└──────────────────────────────────────┘
```

- **Rows have one height,** `typography.metric(23)`, as in the file tree. A title is cut at the end, and its tooltip has the whole title, author, date and hash. Today's rows show two lines; one line fits about twice the commits.
- **`main` is neutral,** the current worktree's branch uses the accent, and other branches are neutral too. This follows the Color Means State rule of `DESIGN.md`. With two lanes, position tells them apart, so no colour is needed.
- **No meaning rests on colour:** pushed is filled and not pushed is hollow; the agent's state has its usual mark and its name in the tooltip.
- **A stacked branch** takes the third lane. The gutter stops at four lanes; a deeper one is drawn in the fourth with its base's name on the header.

## Design

### Data

One script on the Space's host, so one round trip over SSH:

```sh
git for-each-ref --format='%(refname)%00%(objectname)%00%(HEAD)%00%(upstream:short)%00%(upstream:track)' refs/heads
git worktree list --porcelain -z
git log --first-parent -n 50 --format=… <base> --
git log --topo-order --first-parent --boundary -n 200 --format=… <tips> --not <base> --
```

- The format is today's with `%P` added. Labels come from the refs already read, not from `%D`, whose text has to be parsed.
- **The base is Review's** (`reviewBranchBase`), so a branch's group and its Branch scope agree. A local `main` with commits of its own is one more branch, "main ↑2".
- **Tips**: every worktree's HEAD, detached ones too, then local branches by date. At most 30; the rest are a row, "8 more branches", that goes to the Branches tab.
- **`--first-parent` on the branches** makes each one a line: a merge of `main`, common here because pushed branches are updated by merge, is one row. A commit that came from another branch shows in that branch.
- **"Behind"** is the number of `main`'s rows above the fork, so it costs nothing. It counts landed changes, not the commits inside a merge.
- Without a base (no remote, no `main`), or in an empty repository, it is a plain list of HEAD.

### Order and lanes

Foundation only, in a new `HistoryGraph.swift`:

1. **The fork** of a branch is the newest commit of `main` that is a parent of one of its commits. After a merge of `main` it moves up, which is what "behind" should say.
2. **The order**: for each commit of `main`, first the groups that fork from it, then the commit. Groups with the same fork go current worktree first, then the most recent.
3. **Lanes**: one pass with an array, `wants[lane]`, of the parent that each lane is waiting for. A row takes the first lane that waits for it, or the first free one. Its first parent keeps the lane, unless another lane waits for that parent already: then the line joins that one. Lane 0 is `main`'s.
4. Each row keeps its lane, the lanes that pass through, and those that join or start. A row can be drawn alone.

A group's last commit joins lane 0 right below it, because lane 0 waits for the same commit. That is why independent branches never need a third lane.

If `main` itself has merges and a branch left from inside one, its fork is not in the first-parent list. The boundary commit's date places it, above the first commit of `main` that is not newer.

**Pages.** `main` is read as far as the oldest fork, up to 200 commits. A branch that left earlier goes to a last group, "Older than 200 commits". Pages only add rows at the end, and the pass goes on from its `wants`, so the rows above never move.

### Drawing

- The rows stay in the panel's `LazyVStack`. Each has a small `Canvas` that draws its lanes over the full height, so the lines meet between rows. No overlay follows the scroll.
- Lanes of 11 pt, lines of 1.5 pt, dots of 8 pt, all through `typography.metric`. The line's colour needs 3:1 on the sidebar in every bundled theme, with a test in `WoolooThemeTests` like the ones for text.
- **VoiceOver** reads the gutter as words: "Detect the question screen, dev-2, fix/497-agent-questions, not pushed, 4 minutes ago". A header is a heading, so the rotor goes from branch to branch.
- **Keyboard**: up and down move, Return opens, left and right fold a group, Escape goes back from a commit. The selection is a commit's hash or a branch's name, so a refresh keeps it. Today's list has no keyboard.

### Refresh

- The script starts with the refs and worktrees, and a checksum of them. If it equals the one the app sent, the script stops there. An SSH Space asks every 3 s, so this matters: the answer is a few bytes instead of the history.
- `git log` leaves the shared batch (in PR 3, with the old list). Today it runs on every refresh, with any tab open; the graph is read only while History shows.
- A refresh keeps the rows on screen, the folds and the scroll position, and reads as many commits as were loaded.
- It goes through `WorkspaceFiles.blocking(at:)` and its own `SharedLoads`, which `forgetRecentResults` clears like the others.

### Squash-merged branches

- After the graph is shown, the host computes the patch id of `git diff <fork>...<tip>` for each branch, and those of `main`'s commits after the oldest fork, at most 200. The app receives only the ids.
- Both are kept by commit hash. A new commit on `main` costs one patch.
- Equal ids mean "Merged", with the number from the commit's title when it ends in `(#588)`. A branch that is not found stays as it is: the graph never says "not merged".
- A branch that got more commits after its merge has another patch, so it shows as pending. That is right: the new commits are not in `main`.

### The agent

`ReviewWorktrees.entries` with the panes of every Space of the connection gives the label and the state. A crew role's name wins over the agent's, as in Review. The state comes from the session snapshot, so it changes without reading Git.

The header's menu has Review Changes, Open Space (`openWorktree`, which selects the one already open), and the copy commands of the Branches tab.

## Decisions

| Decision | Reason |
|---|---|
| Replace the list, without a switch | On `main` with no other work the graph is the list with a line. Two views of one thing need a setting. |
| Only unmerged work and `main` | It answers the questions, and is about 50 times faster on a large repository without a commit-graph file |
| Order by fork, not by date | Two lanes instead of nine in the busiest hour. The cost: a recent commit on an old branch is not at the top. History opens at the current worktree's group, and folded runs keep the distances short. |
| Fold `main` between forks | Otherwise a branch 40 commits behind is 40 rows down |
| Patch ids, not `gh` | They work offline, on any host and without an account |
| Our own pass, no library | It is about 60 lines, and it runs on Linux |

## Pull requests

Sizes are rough: product lines, then test lines.

| # | What | Files | Lines | Linux | Mac |
|---|---|---:|---:|---|---|
| 1 | `HistoryGraph`: parser, order, folds, lanes | 3 | 300 + 400 | All of it (`scripts/linux_logic_tests.py`) | – |
| 2 | The read: script, checksum, pages, model | 5 | 300 + 300 | The script and its parsing, with real git | The model; Apple's git |
| 3 | The rows, the gutter, keyboard, VoiceOver; the old list goes | 5 | 400 + 200 | – | Snapshots in light and dark, scroll, VoiceOver |
| 4 | Agents on the headers, Review Changes, Open Space | 5 | 150 + 150 | The matching | The clicks, with two Spaces |
| 5 | "Merged" by patch id | 3 | 200 + 250 | The script, on a sandbox with squash merges | A look |

1 and 2 change nothing on screen. The first version is all five; 3 can be used alone, but shows merged branches as pending until 5. Each Swift file also touches `project.pbxproj`. CI compiles and tests on macOS, so a Mac is needed only for the last column; 2 and 5 touch files over SSH, so they need `full.yml`.

### Tests

- Lanes: one branch, several from the same commit, a stack, a merge of `main`, a detached HEAD, unrelated histories, more than four lanes. For each, pages of any size give the rows of a single pass.
- Order: the fork after a merge of `main`, ties, a fork older than the page, `main` with merges, a base that disappears.
- The script on `WorkspaceGitSandbox`, locally and through the fake `ssh`: an unchanged checksum returns no history, branch names with spaces and non-ASCII letters, an empty repository.
- Merged: a squash with one and with several commits, a branch updated from `main` first, commits after the merge, a revert.
- A Zed-sized read is measured by hand with `scripts/workspace-bench.sh`, not in CI.

## Risks

- **A narrow sidebar.** Zed refused a compact graph for this. Two lanes and one-line rows are the answer, but only a rendering at 200 and 244 pt will tell. Titles on `main` average 58 characters, twice what fits. PR 3 should start with that snapshot.
- **An old fetch.** "Merged" and "behind" are as old as `origin/main`. The tooltip of `main`'s label can say when it was last fetched.
- **The cost of patches** in repositories with huge commits. The limit of 200 and an output limit bound it; past them there is no mark.
- **A branch that was not started from the base.** With another long-lived branch as its real base, it shows that branch's commits as its own. An epic branch that exists locally is itself a group, and the other becomes its stack.
- **Several clones.** The graph covers one repository. Agents in separate clones don't appear.

## What changed while building it

- **No `SharedLoads`.** The checksum already makes a repeated read cheap, and a cache would only add an age to it.
- **"↑2" counts the branch's own commits that no remote has,** not `%(upstream:track)`, which also counts merged commits and disagreed with the hollow dots. A branch made with `git branch x origin/main` follows `origin/main`; that does not make it published.
- **Pages of 200 commits, by a row,** "Show Older Commits". Runs fold only for forks inside the first page; otherwise a page could fold rows above it.
- **No `--topo-order`:** the chains are rebuilt from the hashes, so the order of `git log` doesn't matter.
- **The base has a header of its own,** with its name and, in the tooltip, the last fetch.
- **The sizes follow the text** (11 and 8 pt at a text size of 11) instead of `typography.metric`, which adds the same points to a dot as to a row.
- **"Landed as #588" instead of "Merged #588",** the user's decision. It says that the branch went into the base with that pull request, not that the change is still there, so a later revert keeps it. "Still there" was tried: the commit's change made again on the newest base had to change nothing, without a conflict. It was right, but later work on the same lines took the mark away, and only 21 of the last 100 pull requests kept it.
- **Patch ids don't prove a merge,** they only find candidates. Two equal patches may be in different places of a file. So `git merge-tree` decides: the branch merged there must give the commit's files.
- **"↑2 ↓12" on every branch,** as in the list of Spaces, instead of "Not published" and "12 behind", which left no room for the agent in a narrow sidebar.
- **The search for branches that landed stops itself** after 8 s and then asks for less, since a timeout over SSH stops nothing on the host.
- **A limit for each branch** instead of 200 commits for all, or a long one leaves the others without any.
- **"Behind" has no number** for a branch that left from inside a merge of the base: its place there is by date. Nor for one that merged another branch, which may have had newer commits of the base.

## Not verified

- This was written before any code. What was checked since is in the pull request.
- Nothing was built or seen on a Mac: neither the look, nor the widths, nor VoiceOver.
- No SSH line was measured. The bytes and the single round trip are measured; the delay is not.
- Apple's git was not tried. The measurements are with git 2.43.
- The patch comparison was tried only on this repository.
- I didn't run Zed or VS Code; what they do comes from their code, pages and pictures.

## Decided by the user, 2026-12-28

1. **The graph replaces the History list,** without a switch. The history of one file stays a list.
2. **It shows at first** the branches in a worktree and the local ones not in `main`. Remote-only branches wait for the full graph in a tab.
3. **One line per commit** instead of up to two, with the whole title in the tooltip and in the commit's page.
