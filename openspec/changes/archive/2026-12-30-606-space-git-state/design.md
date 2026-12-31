## Context

The causes, the measurements, the options and the user's decisions are in `docs/proposals/space-state.md`; how the code works is
in `docs/space-git-state.md`. This file has only the decisions that a change must respect.

## Decisions

- **One entry per worktree, one lease per view.** A lease names a folder; after a read, leases whose folder has the same
  `rev-parse --show-toplevel` on the same machine share the entry. A failed read, or another root, separates them again.
- **Only leases that can be seen cause reads.** The rows of the Space list watch and never ask.
- **The entry owns its read.** Nothing cancels it. What is asked for meanwhile is one more read, which starts after it.
- **Whoever waits, waits for a read that started late enough.** After one of wooloo's own operations, the controls come back
  with a read that started when the operation had ended, also in a window that can't be seen.
- **Two paces.** What moves HEAD, refs, `FETCH_HEAD` or the configuration: 0.1 s, and reads that follow one another leave at
  least 0.5 s between them. Files and the index: 0.3 s of quiet, 2 s at most. The proposal had the index in the fast path;
  nothing shown depends on it and every `git status` of an agent can write it.
- **Over SSH the explorer's poll is the clock while wooloo is active,** and the state comes from the batch that the listing just
  ran. Otherwise the entry asks by itself every 10 s, never sooner than three times what the last read took.
- **A failure keeps the value and disables Commit, Push and Switch.** A late answer only dims it: a repository whose reads take
  more than 5 s must still be usable, and Git checks again what it is asked to do.
- **The list shows the shared value only while it is being kept up to date,** and Herdr's otherwise.
- **The state is published only when it differs.** The time of the read isn't.

## Risks

- Reads that didn't happen before, while another app is active: bounded by visibility and pace.
- `occlusionState` says "visible" for a window that is partly covered; one behind a transparent window counts as visible.
- A `cd` between folders with the same branch and ↑↓ is still unnoticed: that needs an event in Herdr.
