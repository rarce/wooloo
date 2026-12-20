## 1. Documents

- [ ] 1.1 `docs/editor.md`: the map of the editor (changed on disk and its baseline, walking changes, peek and revert, notes from the editor and in the margin, the viewed mark, Keep Mine, jump history, review entry, polish, shortcuts), with the specs and archived designs linked and every claim checked against the code.
- [ ] 1.2 `CLAUDE.md`: the editor's shortcuts, `ReviewCommand` serving the editor, an editor paragraph in Architecture.
- [ ] 1.3 `docs/review-notes.md`: notes on a file in the work tree and from the editor, as the code does them now.
- [ ] 1.4 `docs/editor-disk-changes.md`, `docs/editor-viewed-marks.md`: pointers to archived designs, and any claim the check finds wrong.

## 2. OpenSpec

- [ ] 2.1 `openspec/changes/` holds only `archive/`; each of the thirteen changes of the epic is archived (E0a `editor-chrome-host-actions`, E0b `editor-change-model`, E1 `editor-changed-on-disk`, E2 `editor-walk-changes`, E3 `editor-hunk-peek`, E4a `review-notes-worktree-anchor`, E4b `editor-notes`, E5 `editor-margin-notes`, E6 `editor-viewed-marks`, E7 `editor-keep-mine`, E8 `editor-review-entry`, E9 `editor-jump-history`, E10 `editor-polish`).
- [ ] 2.2 Every archived delta is merged into `openspec/specs/`, and each editor spec agrees with the code; corrections go in this change's delta.
- [ ] 2.3 Archive this change, merging its delta if it has one.

## 3. Checks

- [ ] 3.1 Every relative link of the new and edited documents resolves, and every file name they cite exists at the tip.

## 4. Mac checks, the critique and the integration PR (the lead's, on #455)

- [ ] 4.1 The consolidated Mac checks, the final critique and the PR of the epic to main.
