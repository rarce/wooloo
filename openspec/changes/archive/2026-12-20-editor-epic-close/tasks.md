## 1. Documents

- [x] 1.1 `docs/editor.md`: the map of the editor (changed on disk and its baseline, walking changes, peek and revert, notes from the editor and in the margin, the viewed mark, Keep Mine, jump history, review entry, polish, shortcuts), with the specs and archived designs linked and every claim checked against the code.
- [x] 1.2 `CLAUDE.md`: fix the sentence "except Next and Previous Change" (the editor serves four `ReviewCommand`s), the editor's shortcuts, an editor paragraph in Architecture that is the index to `docs/editor*.md`.
- [x] 1.3 `docs/review-notes.md`: line 17, "nothing in the app writes one until #448", is stale; the editor sections already exist and are not rewritten, only corrected where the code says otherwise.
- [x] 1.4 `docs/editor-disk-changes.md`, `docs/editor-viewed-marks.md`: pointers to archived designs, and any claim the check finds wrong.
- [x] 1.5 `docs/review-shortcuts.md`: the "except Next and Previous Change" sentence (lines 24-27) covers the four commands; the ⌥⌘V row says the editor only marks.

## 2. OpenSpec

- [x] 2.1 `openspec/changes/` holds only `archive/`; each of the thirteen changes of the epic is archived (E0a `editor-chrome-host-actions`, E0b `editor-change-model`, E1 `editor-changed-on-disk`, E2 `editor-walk-changes`, E3 `editor-hunk-peek`, E4a `review-notes-worktree-anchor`, E4b `editor-notes`, E5 `editor-margin-notes`, E6 `editor-viewed-marks`, E7 `editor-keep-mine`, E8 `editor-review-entry`, E9 `editor-jump-history`, E10 `editor-polish`).
- [x] 2.2 Every archived delta is merged into `openspec/specs/`, and each editor spec agrees with the code; corrections go in this change's delta.
- [x] 2.3 Archive this change, merging its delta if it has one.

## 3. Checks

- [x] 3.1 Lines 17-23 of `docs/review-notes.md` re-read against the code (the symlink case, the 1,000,000-byte limit, the version-2 file).
- [x] 3.2 Every relative link of the new and edited documents resolves, and every file name they cite exists at the tip.

## 4. Mac checks, the critique and the integration PR (the lead's, on #455)

- [ ] 4.1 The consolidated Mac checks, the final critique and the PR of the epic to main.
