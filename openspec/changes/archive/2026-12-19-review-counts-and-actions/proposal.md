## Why

Follow-ups of the diff review (#385), from the final critique (#417) and from the Mac pass of #420 (#435):

- **N8.** In All and Branch, every hunk header shows Stage, Unstage and Discard, all three disabled. That's noise on every hunk of a scope that only reads.
- **Disabled buttons while busy.** While an action runs, a header in Unstaged shows a disabled Unstage it never offers, because "busy" was checked before the scope.
- **"+0 −0".** A file with no lines to count (binary, too large, a submodule, an LFS pointer) shows "+0 −0" in its header. So does a file whose patch is not read yet, even when the listing knows its counts.
- **Collapse Context.** Collapse Context is unavailable after context is revealed with the mouse, because a click on "Show N unchanged lines" selects nothing.
- **`rawHeader(of:)`** searched every file and hunk for each hunk row drawn (from the #416 review).
- **Count mismatch.** The list's count for a file sometimes differed from its header's after a discard (#435). It did not reproduce on a Mac after #432; the list and the header agreed with `git diff --numstat`. No change is made for it.

## What Changes

- **`DiffActions.offersButton(_:for:)`** (default true). `ReviewActions` returns false for stage, unstage and discard in All and Branch, so their headers show Add Note alone. The menu items and keys still say why.
- **`ReviewActions.availability`** decides whether the scope has the action before it checks "busy".
- **File header counts:**
  - a file header with no hunks shows the listing's counts when it has them;
  - it shows nothing when there is nothing to count (`DiffFileDecoration.shownCounts`).
- **Collapse Context with nothing selected** folds every reveal: `DiffExpansionControl.canCollapseAll` and `collapseAll`.
- **Hunk header lookup:** `DiffTableView.rawHeaders(of:)` builds a `[DiffHunkID: String]` with the line index, and the tooltip looks it up.

## Capabilities

### Modified Capabilities

- `change-review`:
  - "Actions follow the scope" is modified (no buttons in read-only scopes, the scope before busy).
  - Two requirements are added: "File headers count only what there is to count" and "Collapse Context without a selection".
