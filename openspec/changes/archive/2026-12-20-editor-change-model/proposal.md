## Why

Issue #443 (E0b) of the editor epic (#441), decision D0 (adjustments v3 and v3.1). Seven of the epic's issues need the same four pieces and would otherwise each invent them: E1 (tint of unseen changes), E2 (the ruler), E3 (peek and revert a hunk from the gutter), E4b and E5 (notes of the work tree, which need the file's worktree key), E6 (viewed marks, same key) and E8 (opening Review at a change). Landing them once, with tests, lets those issues be small and run in parallel.

## What Changes

- **`EditorLineChangeCoordinator` publishes what it computes.** `changes` (the gutter's bars) and `hunks` are `@Published`, set on the main queue only when they differ from the last ones, and an `onChange` callback runs after each such publication. SwiftUI and the commands read the Git changes of the gutter from there instead of from the vendored `GutterView`; the status bar observes it, so an item that shows them redraws.
- **`EditorHunk`**: `newLine`, `newCount`, `oldLine`, `oldCount` and `base`, where `base` is `.head` for a staged hunk and `.index` for an unstaged one, so that `oldLine`/`oldCount` always refer to the text the base holds. It comes from the same traversal as `EditorLineChanges.hunks(from:to:)`, which the gutter keeps using unchanged. Foundation only.
- **Hunk geometry.** A pure function turns a hunk into the vertical span it occupies, from the line frames, with the rules the gutter and the ruler already follow (a deletion is an edge, at the end of the text it is the last line's bottom edge); an AppKit wrapper gives the rect in the text view from `TextLayoutManager`. E1's tint and E3's popover share it.
- **Gutter click.** A pure function turns an x and a y of the gutter into the bar they hit: the leading strip of 12 pt (the bar is 3 pt wide), a line range for added and modified bars, and a vertical reach of 6 pt around a deletion's edge (the wedge the gutter draws is 6 pt).
- **The worktree of a file**: `EditorWorktree` resolves a file of a Space, local or over SSH, to the worktree root spelled as Review spells it (so the notes inbox, the viewed marks and `openReview` agree) and the file's path relative to it. Nothing when the file is in no repository. The Space's worktree list and each directory's answer are cached and dropped when the repository is reloaded.

No visible change: nothing here draws or acts yet.

## Capabilities

### New Capabilities

- `editor-git-changes`: what the editor knows of its file's Git changes and worktree, for the features that build on them: hunks with their base, where a click on the gutter lands, and the key of the file's worktree.

## Impact

- Code: `EditorLineChanges.swift` (the coordinator and a shared traversal), new `EditorHunk.swift`, `EditorHunkGeometry.swift`, `EditorWorktree.swift`, `project.pbxproj`, tests.
- No change to `Vendor/`, to `Review*` or to what the gutter and the ruler draw.
