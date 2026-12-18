## ADDED Requirements

### Requirement: Rows are drawn by a reusable-row table
The diff view SHALL draw its rows in an `NSTableView` with reused row views, from the rows `DiffRows.build` returns, in both display modes, and SHALL NOT hold a view per row of the diff.
#### Scenario: A long diff
- **WHEN** a diff of 10,000 rows is shown
- **THEN** the number of live row views is bounded by the rows that fit the viewport (plus the table's reuse margin), not by the number of rows.
#### Scenario: Same rows as before
- **WHEN** a patch is shown in unified or split mode with the default inputs
- **THEN** the table lists the same rows, in the same order, as `DiffRows.build` returns for it, including gap rows and their counts.

Checks. CI: `DiffTableViewTests` (an offscreen table; row count and reuse). Mac: scroll a large diff and watch memory.

### Requirement: Row heights are computed, not measured
The height of a row SHALL be computed from its cell count and the number of columns that fit, with no text measurement, and cached per column count. The rows a line takes SHALL be the result of a greedy fill by grapheme cluster: a cluster that does not fit in the rest of a row starts the next row, a cluster wider than the row takes a row of its own, and an empty line takes one row.
#### Scenario: Narrow text
- **WHEN** a line has only one-cell clusters and no tabs
- **THEN** it takes `max(1, ceil(cells / columns))` rows.
#### Scenario: A wide cluster at the edge
- **WHEN** a two-cell cluster would start in the last column
- **THEN** it starts the next row and the first row is one cell short.
#### Scenario: Tabs and marker
- **WHEN** a line has a tab, or shows the "no newline at end of file" marker
- **THEN** the tab counts as 4 cells and the marker's cells count as part of the line.
#### Scenario: Split rows
- **WHEN** a split row's two sides need different numbers of rows
- **THEN** the row is as tall as the taller side.
#### Scenario: Offsets
- **WHEN** heights are known
- **THEN** a row's top is a lookup in a prefix sum and the row at a y position is a binary search, and moving to the next or previous hunk or file header does not measure anything.
#### Scenario: A width that fits the same columns
- **WHEN** the table's width changes but the number of columns does not
- **THEN** no height is recomputed.

Checks. CI: `DiffRowHeightsTests` (Docker, Foundation-only: ASCII, wide at the edge, columns of 1, tabs, empty line, prefix sums, cache), and a test that draws a line and compares each cluster's right edge with `column × cellWidth`. Mac: a paragraph of Japanese and one of Latin text at several widths, drawn rows against computed rows.

### Requirement: The place in the diff survives a resize and a refresh
Before the width or the rows change the table SHALL record the row at the top of the viewport and the offset inside it, and afterwards SHALL scroll so that the same row (by `DiffRowID`) is at the same offset; when that row no longer exists it SHALL use the nearest row after it.
#### Scenario: Narrowing the window
- **WHEN** the table is narrowed so lines above the viewport wrap more
- **THEN** the row that was at the top is still at the top.
#### Scenario: A row replaced
- **WHEN** rows are applied that no longer contain the top row
- **THEN** the table shows the next row that still exists at the top.

Checks. CI: `DiffTableViewTests`. Mac: narrow the window while reading the middle of a large diff.

### Requirement: Lines are selected by line, not by text
The diff view SHALL NOT offer the system's text selection, and SHALL provide a line selection over `DiffSelection`: a click selects a line, shift-click extends to the clicked line, dragging extends to the line under the pointer, and the keyboard moves and extends it.
#### Scenario: Click and shift-click
- **WHEN** a line is clicked and another line of the same file is shift-clicked
- **THEN** every line between them in patch order is selected and drawn as selected over the whole row width.
#### Scenario: Another file
- **WHEN** a line of a different file is shift-clicked
- **THEN** the selection does not change.
#### Scenario: Split sides
- **WHEN** the right half of a split row is clicked
- **THEN** the row's new-side line is selected, and clicking the left half selects the old-side line; on a side with no line the row's other line is selected.
#### Scenario: Headers and gaps
- **WHEN** a hunk header, a file header or empty space is clicked
- **THEN** the selection is cleared; clicking a gap's button reveals the lines and leaves the selection as it is.
#### Scenario: Keys
- **WHEN** the table has focus and ↓, ⇧↓, ⌘A or ⎋ is pressed
- **THEN** the selection moves by a line, extends by a line, takes every line of the head's file, or is cleared, and the head is kept visible; a key with a modifier the table does not handle goes on along the responder chain.
#### Scenario: After a refresh
- **WHEN** rows are applied from a new diff of the same files
- **THEN** the selection is the lines `DiffSelection.remapped(from:to:)` gives, and is empty when none of its lines remain.

Checks. CI: `DiffTableViewTests` (the controller's selection and key handling; synthesized mouse events for click, shift-click and drag), `DiffSelectionTests` from #386. Mac: click, shift-click, drag across hunks and files, and the keys, in both modes.

### Requirement: Four copy commands
The diff view SHALL copy the selection as lines, as the old side, as the new side, or as a patch, from ⌘C (lines), the row context menu and the controller.
#### Scenario: Lines
- **WHEN** an added, a removed and a context line are selected and copied as lines
- **THEN** the pasteboard holds their text in patch order, without markers or numbers, joined by LF.
#### Scenario: Old and new side
- **WHEN** the same selection is copied as the old side, and as the new side
- **THEN** the old side has the removed and context lines and the new side the added and context lines; with nothing on that side the command is disabled.
#### Scenario: Patch
- **WHEN** a selection is copied as a patch
- **THEN** the pasteboard holds each touched file's header bytes and each touched hunk's raw bytes, verbatim, so CRLF, a BOM and "\ No newline at end of file" are kept, and a selection of part of a hunk copies the whole hunk and the menu says "Copy Hunk Patch".
#### Scenario: A file that is not UTF-8
- **WHEN** the patch of a file that is not UTF-8 is copied
- **THEN** its bytes are not altered: the pasteboard also carries them as `dev.wooloo.diff-patch` data.
#### Scenario: Nothing selected
- **WHEN** no line is selected
- **THEN** every copy command is disabled.

Checks. CI: `DiffCopyTests` (Docker: unified and split selections, CRLF, BOM, no-newline marker, old and new side of a rename, a lossy file) and `DiffTableViewTests` (the pasteboard through the injected effects). Mac: copy each kind and paste it into the editor and into a terminal running `git apply --check`.

### Requirement: Backgrounds cover the row
The backgrounds of added, removed, emphasised and selected lines SHALL cover the full width of the row in both modes, including when unified mode scrolls sideways.
#### Scenario: Scrolled sideways
- **WHEN** a unified diff has a line longer than the viewport and is scrolled right
- **THEN** every added or removed row's background reaches both edges of the viewport.
#### Scenario: Short lines
- **WHEN** a line is shorter than the viewport
- **THEN** its background still reaches the right edge.

Checks. CI: none (pixels). Mac: `diff-unified` and `diff-split` snapshots, and a long line scrolled sideways.

### Requirement: Every row has an accessibility label
Each row SHALL report a label that names what it is, and the table SHALL report its role and row count.
#### Scenario: Lines
- **WHEN** a line is an added line numbered 4
- **THEN** its label starts "Line 4 added:" followed by its text; removed lines say "removed" and context lines have only the number.
#### Scenario: Other rows
- **WHEN** a file header, a hunk header or a gap is read
- **THEN** the labels say the file with its status and counts, the hunk's old and new line ranges, and "Show N unchanged lines" (a button).
#### Scenario: Split rows and long text
- **WHEN** a split row has a removed and an added line, or a line is longer than 200 characters
- **THEN** the label has both lines ("no line" for an empty side), and text over 200 characters is cut with "…".

Checks. CI: `DiffRowLabelsTests` (Docker) and `DiffTableViewTests` (labels on the live row views). Mac: VoiceOver reads a diff row by row.

### Requirement: A collapsed file costs nothing
A file the owner marks collapsed SHALL show only its header row, and SHALL NOT load its whole-file sides or its syntax. Whole-file sides SHALL be loaded for a file when its rows are first shown and it is not collapsed, one file at a time, and attaching them SHALL change only that file.
#### Scenario: Collapsed
- **WHEN** a file is collapsed
- **THEN** the table has its header row and no more of its rows, and the sides provider is not called for it.
#### Scenario: Expanded later
- **WHEN** a collapsed file is expanded
- **THEN** its rows appear, its sides are requested once, and its syntax colours are added when they arrive without moving the other files' rows.
#### Scenario: One file
- **WHEN** a diff has a single file
- **THEN** it behaves as before: the patch is shown first and the colours and expandable gaps follow once its sides load.

Checks. CI: `DiffTableViewTests` and a `DiffRowsTests` case for `collapsedFiles`; `ParsedDiffTests` unchanged. Mac: collapse and expand files of a large diff and watch the process log for git calls.

### Requirement: The engine meets its budgets
For a diff of 10,000 wrapped rows the engine SHALL, on the maintainer's Mac in a Release build, build its model off the main thread in at most 30 ms, show the first rows in at most 100 ms, scroll with no frame over 16 ms, and show the visible rows after a width change in at most 50 ms. CI runners report the numbers and do not fail on them.
#### Scenario: The harness
- **WHEN** `scripts/diff-bench.sh` runs
- **THEN** it writes one JSON line per scenario (model, first paint, scroll, resize) to `build/perf/`, compares them with `docs/perf/diff-baseline.jsonl`, and the delivery report carries the numbers.

Checks. CI: `DiffEngineBenchmarks` runs a small workload and asserts the answers (row count, heights sum equals the table's document height). Mac: `scripts/diff-bench.sh` against the budgets.

### Requirement: The three diff views use the engine without changing what they offer
A file's diff tab, Compare with Disk and the Settings comparison SHALL draw through the engine, keep their controls, their initializer and their display-mode choice, and show the same content, colours, line numbers, status text and "no newline" marker as before.
#### Scenario: Same content
- **WHEN** the `diff-unified`, `diff-split`, `compare-disk-unified` and `compare-disk-split` fixtures are drawn
- **THEN** the re-recorded images show the same rows with the same gutter, marker, padding and colours as the old images, differing only in text anti-aliasing and in backgrounds that now reach the row's right edge.
#### Scenario: Syntax and emphasis
- **WHEN** the whole files arrive
- **THEN** syntax colours and word emphasis appear on the rows already shown, with the same colours as before.

Checks. CI: `ViewSnapshotTests` (re-recorded), `ParsedDiffTests`, `DiffHighlighterTests`, `EditorSyntaxTests`. Mac: compare the old and new snapshot images, and open a diff from Changes, a commit, Compare with Disk and the Settings comparison.
