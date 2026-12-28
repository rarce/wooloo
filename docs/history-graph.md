# The graph of Explorer > History

History answers someone who supervises several agents: what each of them committed, where its branch left the base, what is not pushed, and what is merged. The reasons, with the measurements and what other tools do, are in [the proposal](proposals/git-graph.md); the requirements are in `openspec/changes/history-graph` (#602).

## What it shows

- **The base** is one line on the left: the branch that Review compares with (`reviewBranchBase`; a crew's base goes first), or HEAD in a repository without one.
- **Each branch with work the base lacks** is a group above the commit it left. The branches are those checked out in a worktree and the local ones, 30 at most; a row leads to the Branches tab for the rest. Worktrees where nothing was done yet are the first to give way. Branches that exist only on a remote are not shown.
- **The header** has the crew role (in Spaces of this Mac, where the crew's manifest is) or the agent in that worktree, its state, the branch, and the counts of the list of Spaces: "↑2" (its own commits that no remote has) and "↓12" (what landed on the base since). Or "Merged #588". Whether the branch was ever published is in its tooltip and in what VoiceOver says. Of several agents in one worktree, it names the one that most needs the person.
- **A filled dot** is pushed, a hollow one is not. The accent marks the Space's own branch.
- **Runs of the base's commits** between two forks are folded in one row, and so are merged branches.

"↓" and "Merged" are as old as the last fetch, which the tooltip of the base's name gives. wooloo doesn't fetch for this.

| | |
|---|---|
| Click or Return on a commit | Its page; Escape goes back |
| Click or Return on a header | Review Changes of the worktree, or fold when there is none to open |
| ↑ ↓ | Move the selection |
| ← → | Fold and unfold |
| Menu of a header | Review Changes, Open Space, fold, copy the branch or the path, Reveal in Finder |

## How it works

```
WorkspaceFiles.history  ──▶ HistoryReading ──▶ HistoryGraph ──▶ rows(folds:merged:) ──▶ WorkspaceHistoryView
   one script on the host      the parser         who owns what      order and lanes          HistoryGutter draws the lines
WorkspaceFiles.historyPatches ──▶ HistoryMerged ──▶ marks
session panes, crew manifest  ──▶ HistoryAgents ──▶ names and states
```

`WorkspaceHistoryModel` holds it together: one read at a time, answers for another Space dropped, and selection, folds and pages kept across refreshes. Everything but the views is Foundation-only and runs on Linux (`scripts/linux_logic_tests.py`).

**An unchanged repository costs one short command.** The script first computes a checksum of the refs, the worktrees, the base and the last fetch. If it is the one the app sent, it answers `same` and stops. Anything new that the graph shows must be part of that checksum, or it will not refresh (`testEveryChangeTheGraphShowsIsSeen`).

**Every value is text of someone else.** Fields end in NUL, names are compared as bytes, and no name is passed to Git where an option could be.

**A branch is a chain of first parents.** A merge of the base into it is one row and moves its fork up. A commit in several branches belongs to one of them: the Space's own branch first, then those in a worktree, then the most recent. The others stand on top of it.

**Merged needs two proofs.** This repository squashes, so ancestry can't tell. `git patch-id` finds candidates among the 200 newest commits of the base that landed since the branch left. Then:

1. *It is the squash:* merging the branch where the commit landed gives that commit's files, to the byte (`git merge-tree`). Comparing patches is not enough: the same line added to another of several equal blocks has the same patch.
2. *It is still there:* making the commit's change once more on the newest base merges without a conflict and gives the newest base's files, modes included. A conflict is a no. It means that later work touched those lines or the ones beside them, and the lines don't tell whether the change is still there: a rule that compared them was wrong for a revert in a moved file and for a function taken out while its call stayed. The merge is made twice, following renames and not, and both have to agree. Following them, a copy of the file that has the change can pass for a file that was reverted and moved; not following them, a file that was deleted, restored and moved looks deleted.

The first is asked once for each pair, the second again with each new commit on the base; the mark stays meanwhile. What can't be read counts as unknown, and there is no "not merged": without both proofs there is just no mark. `merge-tree` writes objects, so they go to a temporary folder that ends with the script, and the merge drivers of the person's configuration don't run.

**The search can be stopped.** Git runs in the background of its script, since a shell runs a trap only when the command it waits for ends. A signal kills Git and removes the folder. The script also stops itself after 8 s, because nothing else would over SSH, and says that it is late. Then the next question is for fewer things, down to one; one that is late alone is given up until another Space is shown.

## Limits

- 200 commits of the base at first and with each Show Older Commits; 100 of each branch.
- "↓" counts a merge on the base as one, and there is none for a branch that left from inside such a merge, nor for one that merged another branch, which may have had newer commits of the base.
- Clones apart are not seen, only the worktrees of one repository.
- A branch that was squashed with changes made during the merge, or that got commits afterwards, has no mark.
- A branch loses its mark once later work touches the same lines or the next ones. In this repository all of the last 100 pull requests had it when they were merged, and with the `main` of 2026-12-28 21 still do: 5 of the last 10, 11 of the last 30.
- "Merged" needs Git 2.40 on the Space's host, and History, like the rest of wooloo's worktrees, Git 2.36.
- herdr-core panes that run on another host name no branch.
