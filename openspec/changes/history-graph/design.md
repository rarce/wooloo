## Context

The research, the measurements and the user's decisions are in `docs/proposals/git-graph.md`; how the code works is in
`docs/history-graph.md`. This file has only the decisions that a change must respect.

## Decisions

- **Ordered by fork, not by date.** Two lanes are enough for any number of independent branches.
- **A checksum before the history.** The script answers `same` when the refs, worktrees, base and last fetch are those
  the app has. It replaces a cache of recent results.
- **Pages never move rows.** Runs of the base fold only for forks inside the first page.
- **The own commits that no remote has** give "↑n", so the number and the hollow dots agree; `%(upstream:track)` counts others.
- **"Landed as #588" needs proof:** merging the branch where the commit landed gives that commit's files. Patch ids only find
  candidates. No mark is better than a false one, and there is never a "not landed".
- **It says that the branch landed, not that its change is still there** (the user's decision). A revert keeps the mark, and
  the tooltip and VoiceOver say so. Whether the change is still there can't be told from the lines once later work touches them.
- **A mark is permanent for a tip and a commit.** It goes when the tip moves or the commit leaves the base, and nothing is
  asked again when the base moves on.
- **A branch that landed is folded,** also with an agent or after a revert: only commits that went into the base are hidden,
  the header keeps the agent and its state, and a new commit opens it.
- **"Merged" is only what Git calls so,** a tip that is in the base.
- **The search ends by itself** after 8 s, stops Git, removes its folder and asks for less the next time.
- **The counts are "↑2 ↓12",** as in the list of Spaces. "Not published" took the room of the agent's name in a narrow sidebar.
- **The state of an agent comes from the session,** so it changes without reading Git.

## Risks

- Titles are cut at one line in a narrow sidebar; the tooltip and the page of the commit have them whole.
- "↓" and "Landed" are as old as the last fetch.
