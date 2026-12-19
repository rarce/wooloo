## Why

Issue #415 of the diff-review epic (#385), finding N1 (P1) of the final critique (31/40): Review Changes has no visible entry point. A person reaches it only from the Review menu, the command palette or ⌥-click in the editor's margin; it has no key; and the Changes list, where a person looks for "what changed", still opens the old one-file-per-tab diff. A surface that cannot be found is not used.

## What Changes

- **A "Review" button in the Changes tab's header and in `WorkspaceGitBar`'s status row** that opens Review Changes of that view's worktree. It is disabled, with its reason as its help text and accessibility hint, when the worktree has no changes or no repository.
- **A key for Open Review Changes: ⇧⌘R**, checked against the menus, the palette, Herdr's default direct bindings, the editor, the explorer and the terminal, and shown in the Review menu and the palette.
- **Opening a file from Changes opens the review revealed at that file** (double click and the Open key, ⏎). A single click, and Space, keep the preview diff tab; the per-file tab stays in the context menu as "Open Diff in Tab".
- **The review opens in the scope that holds the file**: a file with only staged changes is not in the default Unstaged scope, so opening it from Changes selects Staged.
- **A reveal has a lifetime**: it is cleared by a scope change and dropped, with a message in the status line, after the first complete listing that does not hold its file, so it never fires later and unasked. This touches `requestReveal`, `applyPendingReveal` and one line of `resetForScope` in `ReviewSurfaceView.swift` (#415 owns exactly those).

## Capabilities

### Modified Capabilities

- `change-review`: one requirement is ADDED ("Review Changes has visible entry points"). No existing requirement is modified; the review keyboard's and the notes' stay as they are.
