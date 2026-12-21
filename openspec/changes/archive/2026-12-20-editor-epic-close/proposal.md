## Why

Issue #455 closes the editor epic (#441). Its thirteen issues (#442–#454) each left an openspec change, a design and a spec behind, and a few notes in `docs/`, but nothing says how the pieces fit: someone who touches the editor next has to read thirteen archived designs to learn that the baseline of "changed on disk" lives in the store, that the walk and the mark-viewed key are Review's own commands served by the editor, or why a note is anchored to the saved file and not to the buffer. Three documents also still point at changes that have since been archived (`openspec/changes/editor-changed-on-disk`, `-keep-mine` and `-viewed-marks`) and one still says nothing writes a note on a file.

## What Changes

- **`docs/editor.md`** (new): the map of the editor for an ADE, in the tone and depth of `docs/diff-review.md`. Each section states what the person sees, the decision and its reason, the files that own it, and links the spec and the archived design. It covers the changed-on-disk notice and its baseline, walking the changes (⌃⌘↓/↑), the peek and revert, notes from the editor (⌥⌘N) and in the margin, the viewed mark (⌥⌘V, shared with Review), Keep Mine, the jump history, review entry points, polish, and the shortcuts. Every claim is checked against the code at the tip of `epic/editor-ade`.
- **`CLAUDE.md`**: the sentence "except Next and Previous Change" corrected to the four commands, the editor's shortcuts, and a short editor paragraph in Architecture that points to `docs/editor.md`.
- **`docs/review-notes.md`**: notes anchored to the work-tree file and added from the editor, brought up to what the code does now (it still says nothing writes one).
- **`docs/review-shortcuts.md`**: the editor serves four `ReviewCommand`s (Next and Previous Change, Add Note…, Mark Viewed and Go to Next File), not two; its ⌥⌘V row says the editor only marks.
- **`docs/editor-disk-changes.md`, `docs/editor-viewed-marks.md`**: their pointers to designs now archived, and anything else a claim check finds wrong.
- **A check of `openspec/`**: `openspec/changes/` holds only `archive/`, every change of the epic is archived, and every archived delta is merged into `openspec/specs/`, which reflects what the epic decided. What does not is fixed in a spec delta of this change; the findings are written in the design.

No behaviour changes in the app.

## Capabilities

Three requirements are modified, because the check found them behind the code: `change-review` (the editor also serves Mark Viewed), `editor-polish` (indentation detection needs two indented lines) and `editor-git-changes` (the 1,000-line bound of the diff). The design lists them.

## Impact

`docs/editor.md` (new), `CLAUDE.md`, `docs/review-notes.md`, `docs/review-shortcuts.md`, `docs/editor-disk-changes.md`, `docs/editor-viewed-marks.md`, and `openspec/`. No Swift, no `project.pbxproj`. The Mac checks, the final critique and the integration PR of the epic stay with the lead on #455.
