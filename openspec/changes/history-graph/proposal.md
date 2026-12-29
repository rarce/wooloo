## Why

Issue #602. Explorer > History lists the last 50 commits of the checked out branch. Someone who supervises several agents
can't see there what each one committed, where its branch left `main`, what is not pushed or what landed already.

## What Changes

- History shows the base branch as a line, and each branch in a worktree or local with work of its own above the commit it left.
- The headers name the crew role or agent and its state; a click opens Review Changes, the menu opens the Space.
- A branch that was squashed into the base says "Landed as #588", also when that was reverted later.
- One line per commit, keyboard and VoiceOver, more than 50 commits.
- The history of one file, the page of a commit and the Branches tab stay as they are.

## Impact

- New: `History*.swift`, `WorkspaceHistory*.swift`, `WorkspaceFiles+History.swift`; `docs/history-graph.md`.
- `git log` leaves the batch that every refresh of the Git bar runs.
- Reads over SSH: one command for each refresh, and a few more after a change to find the branches that landed.
