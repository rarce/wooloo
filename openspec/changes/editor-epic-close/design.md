## Context

The epic was built as thirteen issues on `epic/editor-ade`, with one PR each. Each PR carried its own change, design and spec delta, archived when it merged, and several added a short document of their own (`docs/editor-disk-changes.md`, `docs/editor-viewed-marks.md`, sections of `docs/review-notes.md` and `docs/review-shortcuts.md`). The designs are accurate for their issue and say little about each other. The risk after the epic is lost reasons and dead pointers, not missing behaviour.

## Decisions

**One map that does not restate requirements.** `docs/editor.md` follows `docs/diff-review.md`: a table of areas with their spec, archived design and issues, then one section per area saying what the person sees, what was decided and why, and which files own it. A requirement lives in `openspec/specs/` and nowhere else; the page links it. Where a first design was overtaken in review, the page says what holds now.

**Every claim is a code claim.** A statement about behaviour names its file at the tip of the epic and was read there, not copied from a design. Where a design and the code disagree, the code is what the page says and the disagreement is a finding below (a spec to fix, or a bug to report to the lead, never a Swift change in this PR).

**Shortcuts have one table.** The editor does not own the keys it answers to: ⌃⌘↓/↑ and ⌥⌘V are `ReviewCommand`'s, ⌥⌘N is Review's Add Note, and the editor serves them while its text view has the keyboard. `docs/editor.md` lists the keys in one table with where each applies and does not repeat `docs/review-shortcuts.md`'s rules. `CLAUDE.md` gets the same fact in one sentence.

**Documents point at archived designs by their archive path.** `openspec/changes/<name>` stops existing at archive. The three documents that still use it are corrected to `openspec/changes/archive/2026-12-20-<name>`.

**CLAUDE.md stays short.** One paragraph in Architecture, the editor shortcuts where the commands are listed, and nothing the page says better.

## Risks

A map goes stale. Each section names its source of truth (a spec, a table in code) so a reader can tell which side to believe, and the closing check of `openspec/` is repeated by whoever archives the next change.

## Findings of the closing check

Written in this section as the check proceeds; the first commit holds the plan only.
