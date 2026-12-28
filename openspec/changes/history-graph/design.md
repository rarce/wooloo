## Context

The research, the measurements and the user's decisions are in `docs/proposals/git-graph.md`; how the code works is in
`docs/history-graph.md`. This file has only the decisions that a change must respect.

## Decisions

- **Ordered by fork, not by date.** Two lanes are enough for any number of independent branches.
- **A checksum before the history.** The script answers `same` when the refs, worktrees, base and last fetch are those
  the app has. It replaces a cache of recent results.
- **Pages never move rows.** Runs of the base fold only for forks inside the first page.
- **The own commits that no remote has** give "↑n", so the number and the hollow dots agree; `%(upstream:track)` counts others.
- **"Merged" needs proof:** merging the branch gives the squash's files, and making its change again on the newest base changes
  nothing and has no conflict, with and without following renames. Patch ids only find candidates. Later work on the same lines
  takes the mark away: what became of the change can't be told from the lines. No mark is better than a false one, and there is never a "not merged".
- **A mark stays while it is asked for again,** so a merge into the base doesn't open and fold branches.
- **The search ends by itself** after 8 s, stops Git, removes its folder and asks for less the next time.
- **The counts are "↑2 ↓12",** as in the list of Spaces. "Not published" took the room of the agent's name in a narrow sidebar.
- **The state of an agent comes from the session,** so it changes without reading Git.

## Risks

- Titles are cut at one line in a narrow sidebar; the tooltip and the page of the commit have them whole.
- "↓" and "Merged" are as old as the last fetch.
