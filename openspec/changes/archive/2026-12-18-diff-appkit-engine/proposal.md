## Why

Epic #385 (diff review, decisions D1–D13) needs a diff view that can hold a worktree's whole diff: thousands of rows, wrapped lines, a line selection that stage, discard, notes and copy all share, and a row for every unit the keyboard walks. Issue #388 (1b) is where the epic decides how rows are drawn and measured, before #390 (the Review surface) and #392 (actions in the view) build on it.

Today `WorkspaceDiffView` is a SwiftUI `LazyVStack` of `Text` rows. Three things do not scale or cannot be extended:

- A row's height is whatever SwiftUI measures, so a wrapped diff cannot know where row N is without laying out rows 0…N−1. Jumping to the next hunk, keeping the reader's place when the width changes, and scrolling to an anchor are all guesses.
- Selection is the system's text selection (`.textSelection(.enabled)`): it crosses the gutter and the `+`/`−` marker, cannot select a line without its neighbours, and cannot feed an action. Stage by line, discard and notes need a line selection of their own.
- Unified mode scrolls sideways and paints each line's background only as wide as its text, so an added line's green stops where its text does (F5), and none of the rows carries a label VoiceOver can read as "Line 4 added".

## What Changes

- `DiffTableView`: a view-based `NSTableView` in an `NSScrollView` that draws the rows `DiffRows.build` produces (#386). Rows are reused views; line rows draw with Core Text at fixed cell advances, as `TerminalPaneView` does.
- **Arithmetic row heights** (`DiffRowHeights`, Foundation-only): a wrapped line's height is computed from its cell count and the number of columns that fit, never measured, and cached per width. Row offsets are a prefix sum, so "next hunk" and "scroll to this anchor" are lookups, and a width change keeps the row at the top of the viewport where it is.
- **A line selection**, not text selection: click and shift-click in a line, drag, and the keyboard, over `DiffSelection` (#386). Four copy commands: lines, old side, new side and patch (`DiffCopy`, Foundation-only), also in the row context menu and on ⌘C.
- Full-width backgrounds for added, removed and selected lines, in both modes (F5).
- An accessibility label on every row (`DiffRowLabels`, Foundation-only): "Line 4 added: …".
- Collapsed files (`DiffFileSection`): a collapsed file is its header row only and loads neither its whole-file sides nor its syntax.
- The three places that show a diff move to the engine without changing their API: a file's diff tab (`WorkspaceDocumentView`), Compare with Disk (`WorkspaceDiskComparisonView`) and the Settings write-conflict comparison (`HerdrSettingsView`). All three keep `WorkspaceDiffView(text:source:mode:…)`.
- A performance harness (`DiffEngineBenchmarks`, `scripts/diff-bench.sh`, `docs/perf/diff-baseline.jsonl`) with the epic's budgets for 10,000 wrapped rows.

## Capabilities

### New Capabilities

None. `diff-engine` is introduced by #386 (archived before this change merges).

### Modified Capabilities

- `diff-engine`: requirements for the table, heights, selection, copy, backgrounds, row labels and collapsed files are added.
- `settings-conflict-comparison`: the comparison is drawn by the new engine; its size and resize guarantees must keep holding, and a new one says what it shows and that it is read-only.

## Impact

- **A visible change, on purpose.** The three diffs are redrawn, so `diff-split`, `diff-unified`, `compare-disk-split` and `compare-disk-unified` are re-recorded (and a snapshot of the Settings comparison is added). The layout keeps today's metrics (gutter, marker, padding, colours) so the pictures should differ only in text anti-aliasing and the full-width backgrounds; the reviewer compares old and new images.
- **Text can no longer be selected with the mouse inside a diff.** The line selection and the copy commands replace it. This is the epic's decision (D1); the context menu and ⌘C make it discoverable.
- `ParsedDiff.attachSides` highlights one file today (`files.count == 1`); it becomes per file so a collapsed or distant file in a multi-file diff stays plain until it is shown.
- #390 gets a controller with the operations it binds to the Review commands (move the selection, jump to hunk or file, copy, scroll to an anchor, collapse a file), not the commands themselves.
