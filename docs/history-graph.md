# The graph of Explorer > History

History answers someone who supervises several agents: what each of them committed, where its branch left the base, what is not pushed, and what is merged. The reasons, with the measurements and what other tools do, are in [the proposal](proposals/git-graph.md); the requirements are in `openspec/changes/history-graph` (#602).

## What it shows

- **The base** is one line on the left: the branch that Review compares with (`reviewBranchBase`; a crew's base goes first), or HEAD in a repository without one.
- **Each branch with work the base lacks** is a group above the commit it left. The branches are those checked out in a worktree and the local ones, 30 at most; a row leads to the Branches tab for the rest. Branches that exist only on a remote are not shown.
- **The header** has the crew role or the agent in that worktree, its state, the branch, and what is not as usual: "↑2" (commits that no remote has), "Not published", "12 behind", "Merged #588".
- **A filled dot** is pushed, a hollow one is not. The accent marks the Space's own branch.
- **Runs of the base's commits** between two forks are folded in one row, and so are merged branches.

"Behind" and "Merged" are as old as the last fetch, which the tooltip of the base's name gives. wooloo doesn't fetch for this.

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

**An unchanged repository costs one short command.** The script first computes a checksum of the refs, the worktrees, the crew's base and the last fetch. If it is the one the app sent, it answers `same` and stops. Anything new that the graph shows must be part of that checksum, or it will not refresh (`testEveryChangeTheGraphShowsIsSeen`).

**Every value is text of someone else.** Fields end in NUL, names are compared as bytes, and no name is passed to Git where an option could be.

**A branch is a chain of first parents.** A merge of the base into it is one row and moves its fork up. A commit in several branches belongs to one of them: the Space's own branch first, then those in a worktree, then the most recent. The others stand on top of it.

**Merged means an equal patch.** This repository squashes, so ancestry can't tell. `git patch-id` finds the commit of the base with the patch of the whole branch, among the 200 newest that landed since the branch left; a comparison of both patches confirms it, since the ids ignore white space. A later commit that undoes it takes the mark away. There is no "not merged": without a proof, or when a read fails, there is just no mark.

## Limits

- 200 commits of the base at first and with each Show Older Commits; 200 commits of the branches together.
- Clones apart are not seen, only the worktrees of one repository.
- A branch that was squashed with changes made during the merge, or that got commits afterwards, has another patch and no mark.
- herdr-core panes that run on another host name no branch.
