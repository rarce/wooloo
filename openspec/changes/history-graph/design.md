## Context

The research, the measurements and the user's decisions are in `docs/proposals/git-graph.md`; how the code works is in
`docs/history-graph.md`. This file has only the decisions that a change must respect.

## Decisions

- **Ordered by fork, not by date.** Two lanes are enough for any number of independent branches.
- **A checksum before the history.** The script answers `same` when the refs, worktrees, crew base and last fetch are those
  the app has. It replaces a cache of recent results.
- **Pages never move rows.** Runs of the base fold only for forks inside the first page.
- **The own commits that no remote has** give "↑n", so the number and the hollow dots agree; `%(upstream:track)` counts others.
- **"Merged" needs an equal patch and no later revert.** Never "not merged".
- **The state of an agent comes from the session,** so it changes without reading Git.

## Risks

- Titles are cut at one line in a narrow sidebar; the tooltip and the page of the commit have them whole.
- "Behind" and "Merged" are as old as the last fetch.
