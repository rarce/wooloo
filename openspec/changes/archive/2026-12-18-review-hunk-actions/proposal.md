## Why

Issue 2b (#392) of the diff-review epic (#385, decisions D4, D6 and D8). #389 gives wooloo a tested staging core for **lines and hunks** (`HunkSelection.apply`, `stagingBase`, `stage`, `unstage`, `discard`) and #390 gives it the Review Changes surface, but nothing in the interface calls the core, and the core does not cover whole files (binary, new and untracked files, deletions, renames), undo, or any restore. The person still has to leave wooloo to accept or reject what an agent wrote, so the epic's first P1, "no per-hunk actions" (F1), stays open.

The risk is the core's, one level up. A discard is the only action that destroys work Git does not have, and an undo that writes over a file an agent has since edited destroys it a second time. The interface decides when a discard may run without asking, what it must refuse, and what an undo may touch.

## What Changes

- Add `ReviewActions`, the review surface's `DiffActions` (the seam from #386): availability by scope, target and file, with the reason when an action is not offered, and `perform` through the core, with the token the core already defines (`stagingBase` at action time, the patch on screen as a `LineSelection`, `patchWasCut`).
- Add the **whole-file** operations the core lacks, in a new `WorkspaceFiles+GitRestore.swift`: stage a file (with `git add` semantics, which covers binary, new and untracked files and deletions), unstage a file (including renames), discard a tracked file (index content to the work tree through smudge), and the two restore primitives undo needs (index entry, raw bytes), all guarded.
- Share the index lock with #389: its `writeIndex` and the discard's write become `internal` or one small shared function (access level or extraction only, no behaviour change), so every index write follows the same lock discipline (`index.lock` with `O_EXCL`, check under the lock, copy into the lock, rename, release before any verdict, trap PIPE). No second copy of the protocol.
- Offer stage and discard in Unstaged and unstage in Staged, from the hunk header, the context menu and the line selection (#388). All and Branch stay read-only. Untracked files offer file-level actions only.
- Add `ReviewUndo`, an `UndoManager` that belongs to the review surface and answers Undo and Redo only while it has focus. An entry keeps the state before and after, not a recipe: undo applies only if the file is still as the action left it, and otherwise refuses whole and says why.
- Decide, before anything is written, whether a discard asks and whether it can be undone, from the size the action-time read returned (1 MB per file, 4 MB per entry).
- Whole untracked files and intent-to-add files go to the Trash (an intent-to-add file also loses its index entry, under the lock, in one undoable step). A staged-added file restores its index content instead.
- Discard is refused while an editor tab of the file has unsaved changes; stage is allowed (it stages the disk content that was reviewed). A clean tab is reloaded.
- "Stage all viewed" (D8): stage the viewed files of Unstaged, one at a time, stopping at the first refusal; one undo entry covers the files already done.

Not in this change: notes (#393), keyboard navigation (#391), the All scope's "open in Unstaged/Staged at this hunk", any behaviour change in the core's line and hunk actions.

## Capabilities

### Modified Capabilities

- `change-review` (created by #390): the action requirements. The `git-hunk-staging` capability (#389) is not extended: the core's line and hunk rules stay as they are.

## Impact

New `wooloo/ReviewActions.swift`, `wooloo/ReviewUndo.swift` (reserved by #386) and `wooloo/WorkspaceFiles+GitRestore.swift` (new: three project lines with `C9` ids), and tests. Edits to existing files: `ReviewSurfaceView.swift` (the session owns actions and undo), `DiffTableView.swift` (header buttons, context menu, first-responder undo), `ContentCommands.swift`, `WoolooApp` menu and `WoolooCommandAvailability` ("Stage all viewed", Undo/Redo routing), and, in #389's `WorkspaceFiles+GitStaging.swift`, **access level or extraction only** (lead-approved; #391's task 3.4 also touches that file). It depends on #389 and #390 and merges after both; the openspec can be reviewed before. Mac checks (real repository, local and SSH) are in `tasks.md`.
