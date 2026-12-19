## Why

Issue 11 (#416) of the diff-review epic (#385). The final critique of the epic (31/40, posted on #397) found six places where the code does not do what its own spec says, or where an action leaves no trace a person can see:

- **F7**: `HunkHeaderFormatter` is tested and specified ("Hunk headers read as text") but nothing passes it to the rows, so every host still shows `@@ -1,6 +1,7 @@`.
- **N6**: seven commands are listed in the Review menu and the palette and never apply: Expand All Files, Collapse All Files, Copy Lines, Copy Old Side, Copy New Side, Copy Patch and Commit….
- **N11**: Branch with no base branch is a live segment; choosing it ends in a full-screen "Could not read changes". The spec says it is disabled with its reason, and `branchNote` exists and is never shown.
- **N3**: after ⌘⌫ (or any stage, unstage or discard) only VoiceOver hears what happened; a person who sees only watches the hunk go away and does not learn that ⌘Z brings it back.
- **N13**, **N14**: a tooltip that says "Also staged" for a hunk that is partly staged, and a command titled "Wrap Lines in Review" that changes the one global setting.

## What Changes

- **Hunk headers read as text in every host** (`DiffRows.swift`, `DiffRowViews.swift`, `DiffTableView.swift`): `DiffRowInputs.headers` defaults to `HunkHeaderFormatter()`, so the review, a file tab, a commit, Compare with Disk and the Settings preview all show "Lines 1–7 · func greet". The header view's tooltip is git's raw header as printed (and, for a hunk that is in the index too, a second line saying so: "Partly staged" or "Also staged").
- **No dead command in the Review menu** (`ReviewCommand.swift`, `ReviewSurfaceView.swift`, `DiffTableHost.swift`, `DiffTableView.swift`): Expand All Files and Collapse All Files fold and unfold every file of the review, available while some file can change; the four copy commands run the same `DiffTableController.copy` as ⌘C and the context menu and are available when the selection allows that copy; **Commit… is removed** from the menu and the palette (see design 2: there is no commit surface in the review to send the person to, and a command that opens another view's sheet is not this epic's).
- **Branch is disabled with its reason when there is no base** (`ReviewSurfaceView.swift`): the session resolves the base when the review opens and on a manual refresh; with none, the Branch segment is disabled, its reason (`branchNote`) is its help text, choosing it anyway (the menu command, the palette, a click the control lets through) says the reason in the message strip and changes nothing, and a base that disappears while Branch is shown returns the review to Unstaged with that message instead of the full-screen error.
- **An action's result is seen** (`ReviewSurfaceView.swift`, `ReviewSession+Actions.swift`, `ReviewSession+Keyboard.swift`): a stage, unstage or discard that wrote something puts its announcement text ("Discarded hunk 2 of 5 in a.txt; ⌘Z to undo") in the message strip with an **Undo** button. The message expires after a few seconds, goes at once when another message arrives, when an undo or redo starts, or when another action starts, and Undo is the review's own undo (the same step ⌘Z takes). Refusals keep their strip, as today. The VoiceOver announcement is unchanged.
- **Two names**: the tooltip of a partly staged hunk says "Partly staged"; "Wrap Lines in Review" is "Wrap Lines".

Not in this change: a Commit surface, a different place for the strip (N16), the resizing of the strip's height, and the screenshot work of N17.

## Capabilities

### Modified Capabilities

- `diff-reading`: the rows built by default carry the readable title; the header view's tooltip.
- `change-review`: Branch with no base; the result of an action in the message strip.
- `diff-engine`: every review command in the menu and palette applies or is not listed.

## Impact

`DiffRows.swift` (one default), `DiffRowViews.swift` and `DiffTableView.swift` (tooltip), `DiffTableHost.swift` (a file-folding closure pair on the controller), `ReviewCommand.swift` (`commit` removed, one title), `ReviewSurfaceView.swift` (availability and handlers, base resolution, picker, strip), `ReviewSession+Actions.swift` and `ReviewSession+Keyboard.swift` (the result message), `docs/diff-review.md` and `docs/review-shortcuts.md`, tests (`DiffReadingTests`, `DiffRowsTests`, `ReviewCommandTests`, a new `ReviewCritiqueFixesTests`, `DiffTableViewTests`). No `project.pbxproj` change if the new tests go into an existing file; one new test file needs its entries. Depends on #397 (merged); #415 adds the Open Review Changes shortcut and its entry-point requirement in `ReviewCommand.swift` and `change-review`, not touched here.
