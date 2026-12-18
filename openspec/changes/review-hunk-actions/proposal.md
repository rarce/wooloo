## Why

Issue 2b (#392) of the diff-review epic (#385, decisions D4 and D6). #389 gives wooloo a tested staging core (`HunkSelection.apply`, stage, unstage and discard over Git plumbing) and #390 gives it the Review Changes surface, but nothing in the interface calls the core: the person still has to leave wooloo to accept or reject a hunk. Without the interface the epic's first P1, "no per-hunk actions" (F1), stays open.

The risk is the same as in the core, one level up. A discard is the only action that destroys work Git does not have, so the interface decides when that is acceptable without asking (one hunk, with an undo that can be refused safely), when it must ask (a file, several files, content too large to keep), and what it must refuse (a file open and edited in a tab, a file that changed under the diff on screen).

## What Changes

- Add `ReviewActions`, the review surface's implementation of `DiffActions` (the seam from #386): availability by scope and by what is selected (file, hunk, lines), with the reason when an action is not offered, and `perform` through the staging core of #389.
- Offer stage and discard in Unstaged and unstage in Staged, from the hunk header, the context menu and the line selection (#388). All and Branch stay read-only, and the reason names the scope that does allow the action.
- Add `ReviewUndo`, an `UndoManager` that belongs to the review surface and answers the Undo and Redo commands only while the surface has focus. An entry keeps the state before and after the action, not a recipe to re-run: undo restores it only if the file is still as the action left it, and otherwise refuses and says so. Discards keep the previous content up to 1 MB; above that the discard asks for confirmation and has no undo.
- Confirmation rules: discarding one hunk or a line selection inside one file does not ask; discarding a whole file, or hunks in several files, does. A whole untracked or new file goes to the Trash and its undo takes it back, never `unlink`.
- Refuse a discard (and a stage, which would diverge from what the tab shows) when an editor tab has unsaved changes in the file; reload a clean tab after the action.
- Add "Stage all viewed" (D8): stage, at file level, every file marked viewed in Unstaged.

Not in this change: notes (#393), keyboard navigation of hunks (#391), the All scope's "open in Unstaged/Staged at this hunk", any change to the staging core.

## Capabilities

### Modified Capabilities

- `git-hunk-staging`: the interface requirements on top of #389's core (this change adds them; if #389 has not archived yet, the capability is created by whichever archives first).

## Impact

New `wooloo/ReviewActions.swift` and `wooloo/ReviewUndo.swift` (reserved by #386, so no project lines to add) and their tests; additive changes in `ReviewSurfaceView.swift` (the session owns the actions and the undo manager), `DiffTableView.swift` (hunk header buttons, context menu items, first-responder undo) and `ContentCommands.swift` (Edit menu Undo/Redo and "Stage all viewed" routed to the focused review). It depends on #389 and #390 and merges after both, so the work on the code starts from an epic tip that has them; this change's openspec can be reviewed before. Mac checks (real repository, local and SSH) are listed in `tasks.md`.
