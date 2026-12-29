# The graph of Explorer > History

History answers someone who supervises several agents: what each of them committed, where its branch left the base, what is not pushed, and what landed. The reasons, with the measurements and what other tools do, are in [the proposal](proposals/git-graph.md); the requirements are in `openspec/changes/history-graph` (#602).

## What it shows

- **The base** is one line on the left: the branch that Review compares with (`reviewBranchBase`; a crew's base goes first), or HEAD in a repository without one.
- **Each branch with work the base lacks** is a group above the commit it left. The branches are those checked out in a worktree and the local ones, 30 at most; a row leads to the Branches tab for the rest. Worktrees where nothing was done yet are the first to give way. Branches that exist only on a remote are not shown.
- **The header** has the crew role (in Spaces of this Mac, where the crew's manifest is) or the agent in that worktree, its state, the branch, and the counts of the list of Spaces: "↑2" (its own commits that no remote has) and "↓12" (what landed on the base since). Or "Landed as #588", when it went into the base as one squashed commit; without a pull request in its title, the short hash: "Landed as 1a2b3c4". Whether the branch was ever published is in its tooltip and in what VoiceOver says. Of several agents in one worktree, it names the one that most needs the person.
- **A filled dot** is pushed, a hollow one is not. The accent marks the Space's own branch.
- **Runs of the base's commits** between two forks are folded in one row. A branch that landed is folded too, whether or not somebody works there or its commit was reverted: only commits that went into the base are hidden, and the header still has the agent and its state. With a new commit it no longer says that it landed, and opens, even if it was folded by hand meanwhile. It never folds by itself under the selection, and what the person opens stays open.

**"Landed" says what happened, not what the base has now.** A later revert, whole or in part, keeps the mark; the tooltip and VoiceOver say so: "Landed on origin/main as #588 (it may have been reverted since)". A branch that landed again names the newest of its commits. "Merged" is left for what Git calls so, a tip that is in the base; such a branch is not in the graph, or it is a worktree with "No commits of its own".

"↓" and "Landed" are as old as the last fetch, which the tooltip of the base's name gives. wooloo doesn't fetch for this.

| | |
|---|---|
| Click or Return on a commit | Its page; Escape goes back |
| Click or Return on a header | Review Changes of the worktree, or fold when there is none to open |
| ↑ ↓ | Move the selection |
| ← → | Fold and unfold |
| Menu of a header | Review Changes, Open Space, fold, copy the branch or the path, Reveal in Finder |

## How it works

```
WorkspaceFiles.history  ──▶ HistoryReading ──▶ HistoryGraph ──▶ rows(folds:landed:) ──▶ WorkspaceHistoryView
   one script on the host      the parser         who owns what      order and lanes          HistoryGutter draws the lines
WorkspaceFiles.historyPatches ──▶ HistoryLanded ──▶ marks
session panes, crew manifest  ──▶ HistoryAgents ──▶ names and states
```

`WorkspaceHistoryModel` holds it together: one read at a time, answers for another Space dropped, and selection, folds and pages kept across refreshes. Everything but the views is Foundation-only and runs on Linux (`scripts/linux_logic_tests.py`).

**An unchanged repository costs one short command.** The script first computes a checksum of the refs, the worktrees, the base and the last fetch. If it is the one the app sent, it answers `same` and stops. Anything new that the graph shows must be part of that checksum, or it will not refresh (`testEveryChangeTheGraphShowsIsSeen`).

**Every value is text of someone else.** Fields end in NUL, names are compared as bytes, and no name is passed to Git where an option could be.

**A branch is a chain of first parents.** A merge of the base into it is one row and moves its fork up. A commit in several branches belongs to one of them: the Space's own branch first, then those in a worktree, then the most recent. The others stand on top of it.

**"Landed" needs a proof.** This repository squashes, so ancestry can't tell. `git patch-id` finds candidates among the 200 newest commits of the base: those that landed since the branch left and are not older than its last commit. Then merging the branch where the commit landed must give that commit's files, to the byte (`git merge-tree`). Comparing patches is not enough: the same line added to another of several equal blocks has the same patch.

That stays true, so a mark is not asked for again. It goes when the tip of the branch moves or the commit is no longer in the base. What can't be read counts as unknown, and there is no "not landed": without the proof there is just no mark. `merge-tree` writes objects, so they go to a temporary folder that ends with the script, and the merge drivers of the person's configuration don't run.

**The search can be stopped.** Git runs in the background of its script, since a shell runs a trap only when the command it waits for ends. A signal kills Git and removes the folder. The script also stops itself after 8 s, because nothing else would over SSH, and says that it is late. Then the next question is for fewer things, down to one; one that is late alone is given up until another Space is shown.

## Limits

- 200 commits of the base at first and with each Show Older Commits; 100 of each branch.
- "↓" counts a merge on the base as one, and there is none for a branch that left from inside such a merge, nor for one that merged another branch, which may have had newer commits of the base.
- Clones apart are not seen, only the worktrees of one repository.
- A branch that was squashed with changes made during the merge, or that got commits afterwards, has no mark. Nor has one whose last commit has a later date than the squash, as when it was amended since or the clock of its machine is ahead.
- Whether the change is still in the base is not told. A rule for that lost the mark with any later work on the same lines: of the last 100 pull requests, only 21 would have kept it.
- After wooloo starts, a branch that landed more than 200 commits ago has no mark.
- "(#77)" at the end of a title is taken for a pull request. In a squash made by hand it may be an issue.
- A stack that landed whole in one pull request has no mark, nor has a branch that landed, went on and landed again.
- "↓" has no number after a `git pull` that merged the branch's own remote.
- In a very slow repository the search may run for long. What fails three times in a row is given up until another Space is shown, whatever the cause.
- "Landed" needs Git 2.40 on the Space's host, and History, like the rest of wooloo's worktrees, Git 2.36.
- herdr-core panes that run on another host name no branch.
