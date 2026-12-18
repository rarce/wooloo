## Context

Issue #388 (1b) of epic #385. Decision D1 of the epic fixes the direction (an AppKit row engine, arithmetic heights, a line selection of our own, budgets for 10,000 wrapped rows); this document fixes how, for #390 (the surface that hosts one table per review), #392 (actions) and dev-2's #6a/#6b (reading options, which turn on wrapping, placeholders and context steps through the inputs #386 made).

It builds on #386 and does not redo it: `DiffRows.build` already returns `[DiffRowItem]` (id, row, decoration) from a `ParsedDiff` plus `DiffRowInputs`; `DiffSelection` and `DiffLineIndex` hold the selection; `DiffAnchor` finds a line again after a refresh; `DiffActions` says what can be done and why not; `DiffRowDecorations` carries what to paint besides text. 1b is the part that puts those rows on screen.

Model-side files stay Foundation-only (`DiffRowHeights`, `DiffCopy`, `DiffRowLabels`) so their tests run in the `swift:6.2` Docker scratch package; AppKit files (`DiffTableView`, `DiffRowViews`, `DiffFileSection`, `DiffTableHost`) are checked on macOS CI and by hand.

## Decisions

### 1. Layers

```
WorkspaceDiffView (SwiftUI, API unchanged)      load + parse + sides, as today, off the main thread
  └─ DiffTableHost (NSViewRepresentable)         inputs in, DiffTableController out
       └─ DiffTableView (NSScrollView)           table, selection, copy, scroll, keyboard
            ├─ DiffRowMetrics + DiffRowHeights   pure: cells, columns, heights, offsets
            ├─ DiffRowViews                      one reusable NSView per row kind
            └─ DiffFileSection                   per file: collapsed, sides loaded or loading
```

- `WorkspaceDiffView` keeps its initializer and its three call sites. It parses off the main thread as now, builds rows with `DiffRows.build` and hands them to the host; the host is what #390 uses directly with a multi-file `ParsedDiff`.
- `DiffTableHost` takes: the `ParsedDiff`, `DiffDisplayMode`, `DiffRowInputs`, a `DiffSelection` binding, `wraps: Bool` (unified: false, split: true, as today; #6b makes them common), the `DiffActions`, collapsed files, and a `sides` provider (see 6). It publishes a `DiffTableController` the owner holds.
- `DiffTableController` is the API #390 and #392 bind commands to, so the Review menu stays theirs: `selection`, `move(by:extending:)`, `selectAll(in:)`, `clearSelection()`, `copy(_ kind: DiffCopyKind)`, `scroll(to: DiffRowID, align:)`, `nextHunk()`/`previousHunk()`, `nextFile()`/`previousFile()`, `rowFrame(of:)` (for #5's note tray), `topRowAnchor` and `restore(anchor)`. Side effects (the pasteboard) go through an injected `DiffTableEffects`, as the commands do (`ContentCommandEffects`), so tests replace them.

### 2. Row geometry and arithmetic heights (D1)

All metrics come from one `DiffRowMetrics { cellWidth, cellHeight, digits, tabCells = 4, wraps }`, read from the typography's code font once per font change with the same calls as `TerminalPaneView` (`"M"` advance, `NSLayoutManager.defaultLineHeight`). The geometry keeps today's numbers so the pictures stay alike:

| Part | Width |
|---|---|
| Line-number column | `digits × cellWidth + 12`, plus 4 trailing |
| Marker (`+`, `−`, blank) | `cellWidth + 8` |
| Trailing padding | 10 |
| Row vertical padding | 1 above and below |
| Hunk header | 3 above and below, one line, no wrap |
| File header | 6 above and below, one line |

A **cell** is what a monospaced terminal would give a grapheme cluster: 1, 2 for East Asian wide and emoji, 0 for combining marks (the same rules as `DisplayColumns`, reused rather than copied), and a tab is `tabCells` (4) cells, as the view already replaces it with four spaces. A line's cell count includes the `⊘ no newline at end of file` marker when it is shown.

**Rows of a line** for `columns = max(1, floor(contentWidth / cellWidth))` is the number of rows a greedy fill makes: clusters go in order; a cluster that does not fit in what is left of the row starts the next one (a 2-cell cluster never straddles the edge); a cluster wider than `columns` takes a row of its own; an empty line is one row. For a line with only 1-cell clusters this is `ceil(cells / columns)`, min 1 (the epic's formula), and `DiffRowHeights` takes that path without walking clusters when a line is ASCII without tabs, which is nearly all of them. No text is measured by Core Text anywhere in the height computation.

- **Row height** = `rows × cellHeight + vertical padding`. A split row's height is the larger of its two sides', each side with `columns = floor(((contentWidth − 1) / 2 − gutterWidth) / cellWidth)` (the separator is one point).
- **Cache.** A line's rows are cached per `(text identity, columns)`; a width change that leaves `columns` unchanged recomputes nothing, and one that changes it recomputes in one pass over the rows, off the main thread, then applies with `noteHeightOfRows`. Heights and the prefix-sum offsets live in two arrays; `rowAtY` is a binary search and `y(of: rowIndex)` a lookup, which makes `nextHunk` O(1) (the hunk header rows are indexed when the rows are set).
- **Conditions the arithmetic needs, and where they are enforced:** wrapping cuts at cluster boundaries, not words (the draw code cuts the same way); a tab is a fixed cell count; bold and italic keep the cell advance; ligatures are off (`.ligature = 0`) so no run changes width; every cluster is drawn at its cell column. A test draws a line and compares the right edge of each cluster with `column × cellWidth`.
- **Scroll anchor.** Before a width change or a row update the controller records `(DiffRowID, offset inside the row)` of the row at the top of the viewport; afterwards it scrolls so the same row is at the same offset. Ids come from #386, so it works across a refresh (#390's live updates) as well as a resize.

### 3. Drawing

One reusable view class per row kind in `DiffRowViews`; `tableView(_:viewFor:row:)` configures a reused view with its `DiffRowItem`, the metrics, the palette and the selection. Header rows (file, hunk, gap) use ordinary `NSTextField`s and an `NSButton` for a gap so they are accessible for free. **Line rows draw themselves** in `draw(_:)` from a small `DiffLineLayout` (the line's wrapped cluster runs, built when the row is configured and cached on the row item for the current width):

- Backgrounds first: the kind's tint over the **full width of the row** (the larger of the viewport and the content, F5), the emphasis ranges' stronger tint under the changed words, and the selection tint over the whole row.
- Then the gutter numbers (right-aligned in their column), the marker, and the text runs. A line whose clusters are all narrow and ASCII is drawn as one `CTLine` per wrapped row; any other line is drawn per cluster at `column × cellWidth`, as `TerminalPaneView` draws, so a fallback font cannot move the next cluster.
- Colours come from the same theme tokens as now (`diffAdded`, `diffRemoved`, `diffHunk`, `muted`, `SyntaxPalette` for syntax); emphasis keeps the 0.35 tint.
- Drawing needs only the row's own rect; no layout pass depends on a neighbour, which is what keeps a scroll frame cheap.

Unified mode scrolls horizontally when `wraps` is false: the table's width is `max(viewport, longest line in cells × cellWidth + gutters)`, known from the cell counts without measuring. Split wraps and never scrolls sideways.

### 4. Selection and keyboard (D1)

The table does not use `NSTableView`'s own selection (`selectionHighlightStyle = .none`, rows are not selectable by it). The model is `DiffSelection` from #386 over `DiffLineID`s:

- **Click** on a line row (gutter or text) selects that line; **shift-click** extends the head; **drag** from a line extends the head to the line under the pointer, auto-scrolling at the edges; a click on a header or gap row clears it. In split mode `DiffSelection.line(in:side:)` picks the old or new side from the x position. A click on a gap row's button reveals it and does not change the selection.
- The table is the first responder when clicked; it draws no focus ring on rows (the selection is the focus), but exposes one for the whole view in the accessibility tree.
- **Keys** when the table has focus: ↑/↓ move the selection by a line, ⇧↑/⇧↓ extend it, ⌘A selects every line of the file the head is in, ⎋ clears it, ⌘C copies lines, Page Up/Down, Home and End scroll as usual. `⌥↓`/`⌥↑` and the Review shortcuts are #394's. Keys with a modifier the table does not handle fall to the responder chain, so the editor's and the terminal's shortcuts are not eaten.
- Selecting never touches git and never scrolls except to keep the head visible. The selection survives a refresh through `DiffSelection.remapped(from:to:)`, which the owner calls with the old and new diff.

### 5. Copy (D1)

`DiffCopy` (Foundation-only) takes the `ParsedDiff` and the selected `[DiffLineID]` and returns a `String` or `Data`; the controller writes it to the pasteboard.

| Kind | Result |
|---|---|
| Lines | The text of the selected lines in patch order, without `+`/`−`/gutter, joined with LF, no trailing newline. |
| Old side | The text of the selected removed and context lines; a block with none gives an empty string and the command is disabled. |
| New side | The same for added and context lines. |
| Patch | A valid unified patch for the hunks the selection touches: each file's `headerRaw` then each touched hunk's `raw` bytes, verbatim, so CRLF, a BOM and `\ No newline at end of file` are kept. With only part of a hunk selected it still copies that whole hunk; turning unselected changes into context is `HunkSelection.apply` (#2a) and #392 wires it to this command. |

Lines and the two sides use the lines' decoded text, so a file that is not UTF-8 copies its replacement characters; Patch copies the `raw` bytes of such a file too, and the pasteboard gets the bytes as `Data` of type `public.utf8-plain-text` only when they are valid UTF-8, otherwise as `NSPasteboard.PasteboardType("dev.wooloo.diff-patch")` plus a lossy string, so nothing is silently altered. `DiffActions.availability` is not consulted for copy: copy never changes anything.

### 6. Files, collapsing and whole-file sides

- `DiffFileSection` holds, per `DiffFileKey`: `collapsed`, and the state of its whole-file sides (`notLoaded`, `loading`, `loaded`). A collapsed file contributes its header row and nothing else to `DiffRows.build` (a new input, `collapsedFiles`, in `DiffRowInputs`; its header shows a disclosure triangle and the counts).
- Sides are loaded when a file's rows first become visible and the file is not collapsed, through a `DiffSideProvider` closure `(DiffFile) async -> (old: String?, new: String?)` the owner supplies (`WorkspaceDiffView` supplies the existing `WorkspaceFiles.diffSides`; #390 supplies one that reads per worktree). A file out of view or collapsed loads nothing and so costs no git process and no tree-sitter parse.
- `ParsedDiff.attachSides` is generalised from `files[0]` to a file index (`withSides(file:old:new:…)`); `files.count == 1` callers (the three current hosts) behave as before. The result for one file replaces that file only, so the rows of other files do not change identity.
- A file whose sides never match its patch (edited since) stays plain, as today.

### 7. Accessibility labels (D1, #7 builds on them)

`DiffRowLabels` (Foundation-only) turns a `DiffRowItem` into the string a row reports. Header rows set it on their text fields; line rows set `accessibilityLabel`, `accessibilityRole = .row`, and report their selection (`isSelected`).

| Row | Label |
|---|---|
| File | "File src/a.swift, modified, 3 added, 1 removed" (status and a note, such as "Not UTF-8", included) |
| Hunk | "Hunk, old lines 5 to 7, new lines 5 to 7" |
| Gap | "Show 12 unchanged lines" (a button) |
| Line | "Line 4 added: text" / "Line 6 removed: …" / "Line 8: …" for context |
| Split row | "Line 4 removed: …, line 4 added: …"; a side with no line says "no line" |
| Empty text | "empty line" |

Text is the line's own text, truncated at 200 characters with "…" so a minified line does not become a minute of speech. The table reports its row count and `accessibilityRole = .table`. #7 adds the rotor and announcements.

### 8. Hosts and the parity of what they show

The three hosts keep calling `WorkspaceDiffView`. What changes under them:

- **File diff tab** (`WorkspaceDocumentView.jsonDiff` and the diff document body): same loading and syntax detection; `onDetectedSyntax` still fires once the sides arrive.
- **Compare with Disk** (`WorkspaceDiskComparisonView`): the sheet's controls and 700×420 minimum are untouched; the diff area becomes the table.
- **Settings comparison** (`HerdrSettingsView`, snapshots from `DiffSnapshotSides`): the same, including `SheetResizeGrip`. The table must resize with the sheet in both dimensions and never force the sheet larger than its minimum. This is the `settings-conflict-comparison` capability, whose delta says so.
- `NotebookDiffView`'s cell diff is untouched.

### 9. Performance harness and budgets (D1)

`DiffEngineBenchmarks` (gated by `WOOLOO_BENCH_DIFF=1`, as `EditorFindHighlightTests` is by its variable) builds a synthetic worktree diff of **10,000 rows with wrapping on**: 200 files × 25 hunks-worth of mixed rows, about a third added or removed, line lengths from 0 to 400 cells with some wide clusters and tabs, a few 4,000-cell lines. Scenarios, all in a Release build in an offscreen window sized 1200×800:

| Scenario | What is timed | Budget (Mac) |
|---|---|---|
| model | patch bytes → `ParsedDiff` → `DiffRows.build` → heights, off the main thread | ≤ 30 ms |
| first paint | `apply(items:)` to the first completed `draw` of the visible rows (`displayIfNeeded`) | ≤ 100 ms |
| scroll | 120 programmatic scroll steps top to bottom, each followed by `displayIfNeeded`; the worst frame | no frame > 16 ms |
| resize | width 1200 → 900, from `setFrameSize` to the visible rows redrawn at the new heights | ≤ 50 ms |

`scripts/diff-bench.sh` mirrors `scripts/editor-bench.sh` (Release build, `--save-baseline`, `--check`, `--no-baseline`, JSONL in `build/perf/`, compared with `docs/perf/diff-baseline.jsonl`), and `docs/perf/README.md` gets a section. The budgets are the epic's; on CI runners they are advisory and the test only asserts the harness ran and the answers are right (row count, heights sum equals the table's document height, no crash). The baseline is recorded on the maintainer's Mac in the delivery report.

## Risks and open questions

- **Greedy fill vs the epic's formula.** The epic writes `ceil(cells / floor(width / cell))`. That is exact only without wide clusters at the edge; the greedy fill is the exact rule and the formula is its fast path. A test pins both, and a Mac check draws a Japanese paragraph at several widths and compares the drawn rows with the computed ones.
- **No native text selection** is a loss for people who copy part of a line. Mitigation: the four copy commands and the menu; a future "select text within a line" is not planned. The reviewer should confirm D1 still stands now the cost is concrete.
- **Click selects the line anywhere on it**, not only in the gutter as the epic says. With no text selection to conflict with, a gutter-only target is smaller and harder to learn; the gutter click, shift-click and drag all behave the same as a click in the text. Say if you want the gutter only.
- **Copy Patch of part of a hunk copies the whole hunk** until #2a's `HunkSelection.apply` exists; the command's label says "Copy Hunk Patch" when the selection is partial, so nobody mistakes it for a patch of the selected lines. #392 changes this.
- **Snapshots change.** Anti-aliasing of Core Text drawn text differs from SwiftUI's. Parity is judged by eye on the re-recorded images (layout, colours, spacing identical to the pixel where no text is), and the recorded images are in the PR.
- **`NSTableView` with 10,000 variable-height rows** asks the delegate for every row's height on reload. With cached heights that is an array read, but it is the part most likely to miss the 100 ms budget; if it does, the fallback is a custom `NSView` that draws only the visible rows from the same offsets (the heights and layouts are already independent of the table), and nothing outside `DiffTableView` changes.
- **Reduced motion, Dynamic Type:** the code font follows the typography setting; there is no animation to reduce in 1b.
- **Session restore** is unaffected: diff documents are loaded again on open as today.

## New files

Ids follow the ranges #386 reserved; the three files below are the only additions to that table.

| File | Id (file ref) | Id (build file) | Foundation-only |
|---|---|---|---|
| `DiffRowLabels.swift` (real in #388) | `C9000000000000000000D12E` | `C9000000000000000000D1AE` | yes |
| `DiffRowLabelsTests.swift` (real in #388) | `C9000000000000000000D164` | `C9000000000000000000D1E4` | no |
| `DiffTableViewTests.swift` (real in #388) | `C9000000000000000000D165` | `C9000000000000000000D1E5` | no |

`DiffRowHeights`, `DiffCopy`, `DiffTableView`, `DiffRowViews`, `DiffFileSection`, `DiffTableHost`, `DiffRowHeightsTests`, `DiffCopyTests` and `DiffEngineBenchmarks` are the reserved stubs, filled in. `DiffRowsTests` and `ParsedDiffTests` (existing files) gain cases. `scripts/diff-bench.sh` and `docs/perf/diff-baseline.jsonl` are new and are not in the project file.
