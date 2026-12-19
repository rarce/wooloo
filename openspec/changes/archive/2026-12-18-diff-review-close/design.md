## Context

The epic (#385) was built as ten issues on one branch, `epic/diff-review`, each with its own change, design and spec delta, archived when it merged. The designs are accurate for their issue and say little about each other. The risk after the epic is not missing behaviour but lost reasons: the decisions that explain why a read uses plumbing commands, why undo goes through the responder chain or why ⌃⌥ keys were dropped live in different places.

## Decisions

**One map, not a second copy.** `docs/diff-review.md` has one section per area, each a short statement of the decision and its reason, the files that own it and a link to the spec and the archived design that hold the detail. It does not restate requirements: a requirement lives in `openspec/specs/` and nowhere else, so the document cannot drift from it. Where an archived design was overtaken (the window-delegate undo of #392, the keys of #394) the document says what holds now and why the first idea failed.

**Reasons that a reader cannot get from the code come first.** The lock-free reads, the lock protocol of staging, the raw-byte viewed keys, the single in-flight Find batch, the F15 emphasis rule and the undo through the responder chain each get the failure that led to them.

**Accessibility is a placeholder until #396 lands.** The section lists what is known to be required and says which issue fills it; it is completed from #396's design in a later commit rather than guessed.

**CLAUDE.md stays short.** The review's paragraph there already tells an agent which commands never to run; this change adds the keyboard, notes, undo and the pointer to the document, and nothing that the document says better.

**The perf pass is a recipe, not a result.** `scripts/diff-bench.sh` builds Release and needs a Mac. The document says what to run, what file to compare with and what counts as a regression, and the lead records the numbers on #397.

## Risks

A map goes stale. The document names its source of truth for each area (a spec, a table in code) so a reader can tell which side to believe, and the closing check of `openspec/` is repeated by whoever archives the next change.

## Findings of the closing check

Every requirement of every archived delta of the epic is in `openspec/specs/`, with one difference of wording: `diff-reading-views`' delta says "Word emphasis does not hide the syntax colours" with a 3:1 rule, and the spec holds the requirement as amended while #395 was reviewed, "Word emphasis does not hide the text or the syntax colours", with the proportional 0.8 rule. The spec is the one to believe; the archived delta keeps its first wording as history. `docs/perf/diff-baseline.jsonl` does not exist yet (the script's `--save-baseline` writes it from the first Mac run).
