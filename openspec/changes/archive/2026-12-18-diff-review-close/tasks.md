## 1. Documents

- [x] 1.1 `docs/diff-review.md`: engine and model, staging and the lock protocol, surface and live refresh, actions and undo, notes and delivery, keyboard, reading views, accessibility (#396), with links to the specs and the archived designs.
- [x] 1.2 `CLAUDE.md`: the review's Architecture paragraph (files, models, where the specs live), `scripts/diff-bench.sh` in the commands.
- [x] 1.3 The perf recipe for the Mac: each benchmark case with its budget and baseline file, what counts as a regression, and the by-hand check of the review on a large worktree.

## 2. Checks

- [x] 2.1 No active change in `openspec/changes/` besides this one (archived with the close, since #396 has landed); every archived delta of the epic is merged into `openspec/specs/` (listed in the report if not).
- [x] 2.2 Every relative link of the new document resolves.

## 3. Mac checks (the lead's, on #397)

- [ ] 3.1 `scripts/diff-bench.sh` against `docs/perf/` (recipe in `docs/diff-review.md`, "Performance and the Mac pass").
- [ ] 3.2 The epic's Mac checklist and the final critique.
