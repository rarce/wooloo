## Why

Issue #397 closes the diff-review epic (#385). Its issues each left an openspec change, a design and a spec behind, but nothing says how the pieces fit: whoever touches the review next has to read ten archived designs to learn which file owns what, why the review never writes the index outside an action, or why a key is not where the epic first proposed it. This change records that map, checks that the specs hold everything the epic decided, and writes down what only a Mac can verify.

## What Changes

- **`docs/diff-review.md`**: the final design as a reference map: the diff engine and model, staging and its lock protocol, the review surface with viewed keys and live refresh, actions and undo, notes and delivery, the keyboard, the reading views and their emphasis rule, and accessibility. It links the specs and the archived designs and states decisions and reasons, not code.
- **`CLAUDE.md`**: a paragraph on the review surface and the pointer to the document, and the diff benchmark among the performance commands.
- **A check of `openspec/`**: no active change is left apart from #396's and this one, and every archived delta is merged into `openspec/specs/`.
- **A perf note** (in the document): what to run on a Mac, and against which baseline.

No behaviour changes in the app.

## Capabilities

None. The delta is "—": no spec requirement is added, modified or removed.

## Impact

`docs/diff-review.md` (new), `CLAUDE.md`, and `docs/perf/README.md` if the benchmark's comparison needs a line. No Swift, no `project.pbxproj`. The Mac checks of the epic stay on #397 and are run by the lead.
