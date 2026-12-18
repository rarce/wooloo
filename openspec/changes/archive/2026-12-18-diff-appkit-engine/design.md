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
- `DiffTableController` is the API #390 and #392 bind commands to, so the Review menu stays theirs: `selection`, `move(by:extending:)`, `selectAll(in:)`, `clearSelection()`, `copy(_ kind: DiffCopyKind)`, `scroll(to: DiffRowID, align:)`, `nextHunk()`/`previousHunk()`, `nextFile()`/`previousFile()`, `rowFrame(of:)` (for #5's note tray), `topRowAnchor` and `restore(anchor)`. `DiffTableController` exposes **no `NSTableView` or `NSScrollView` type**: its inputs and results are `DiffRowID`, `DiffLineID`, `DiffSelection`, `CGRect` and `CGFloat`, so a late switch to a custom drawing view stays inside `DiffTableView`. Side effects (the pasteboard) go through an injected `DiffTableEffects`, as the commands do (`ContentCommandEffects`), so tests replace them.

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

**One cell rule, for heights and for drawing** (`DiffCellRule` in `DiffRowHeights.swift`, Foundation-only). The rule turns a line's text into a list of `DiffCell`s, each a display string and a cell count, and both the height computation and the drawing code read that list; nothing else decides how wide a cluster is. The cell width is measured once, on `"M"` (as `TerminalPaneView` does), and every cluster sits at `column × cellWidth`.

| Text | Display | Cells |
|---|---|---|
| Printable ASCII 0x20–0x7E | itself | 1 |
| Tab | four spaces | 4, fixed: a tab is not a tab stop (today's replacement), so a tab at column 1 still takes 4 cells and the next character is at column 5 |
| Other grapheme clusters | itself | `DisplayColumns`' cluster width: 2 for East Asian wide and emoji, 0 for combining marks (part of their cluster), 1 otherwise |
| C0 controls except tab (U+0000–U+001F) | Control Picture U+2400 + n (`␀`, `␛`, …) | 1 |
| DEL (U+007F) | `␡` (U+2421) | 1 |
| C1 controls (U+0080–U+009F) | `⍰` (U+2370) | 1 |
| Every General_Category Cf scalar, and U+2028 and U+2029, **unless it is part of an emoji cluster** (a ZWJ between two pictographs, a variation selector 15 or 16 after one or after a keycap base, the tag characters of a flag sequence started by U+1F3F4) | the escape text `\u{202E}`, `\u{AD}`, `\u{E0041}` (uppercase hex, no leading zeros; the form #387's sanitiser writes), in the warning colour | the escape text's own length (U+202E is 8 cells, U+00AD is 6) |
| Variation selectors U+FE00–FE0F and U+E0100–E01EF outside an emoji or ideographic-variation cluster (an ideograph or a pictograph before them) | the escape text | its length |

These are display only: the copy commands copy the line's own text, and the selection and emphasis ranges (UTF-16 offsets in the original text) map through each cell's source range. **There is no bidi reordering: every line draws in logical order**, left to right, so a right-to-left override cannot reorder or hide anything: it shows as `\u{202E}`, which is what lets a Trojan Source change be seen in a review. The class rule also catches Unicode tag characters (U+E0000–E007F), which can carry invisible ASCII text, and a byte order mark, at the start of line 1 as anywhere else. It leaves other invisible characters that are not Cf (a Hangul filler, a braille blank, a combining grapheme joiner) alone; they are not part of this change. A line's cell count includes the `⊘ no newline at end of file` marker when it is shown. The fast path is a line of only printable ASCII: it skips the cluster walk and uses `ceil(cells / columns)`.

**Rows of a line** for `columns = max(1, floor(contentWidth / cellWidth))` is the number of rows a greedy fill makes: clusters go in order; a cluster that does not fit in what is left of the row starts the next one (a 2-cell cluster never straddles the edge); a cluster wider than `columns` takes a row of its own; an empty line is one row. For a line whose cells are all 1 this is `ceil(cells / columns)`, min 1 (the epic's formula), and `DiffRowHeights` takes that path without walking clusters when a line is printable ASCII, which is nearly all of them. No text is measured by Core Text anywhere in the height computation.

- **Row height** = `rows × cellHeight + vertical padding`. A split row's height is the larger of its two sides', each side with `columns = floor(((contentWidth − 1) / 2 − gutterWidth) / cellWidth)` (the separator is one point).
- **Cache.** A line's rows are cached per `(text identity, columns)`; a width change that leaves `columns` unchanged recomputes nothing. Heights and the prefix-sum offsets live in two arrays; `rowAtY` is a binary search and `y(of: rowIndex)` a lookup, which makes `nextHunk` O(1) (the hunk header rows are indexed when the rows are set).
- **A width that changes `columns`**, in this order:
  - (a) the rows in the viewport plus a margin of one viewport above and below are computed synchronously on the main thread (a few hundred rows of cached or fast-path arithmetic) and applied at once, so what is on screen is right immediately;
  - (b) the rest are computed off the main thread under a **generation token**: each width change increments it, a pass checks it between chunks and stops when it is stale, and a finished pass applies only if its token is still current. A newer width therefore cancels an older pass;
  - (c) the scroll anchor, `(DiffRowID, offset inside the row)` of the row at the top, is captured **once, before the first change of a live resize**, and every apply during that resize restores that anchor, not one re-read from an intermediate state; it is released when the resize ends (`viewDidEndLiveResize`) or when a non-resize change (new rows) begins and captures its own;
  - (d) if the user scrolls while a pass is pending, the anchor is captured again from the new scroll position and later applies restore that one.
- **Conditions the arithmetic needs, and where they are enforced** (m1):
  - Wrapping cuts at cluster boundaries, not words, in the height code and in the drawing code, which both use the cell rule above.
  - Bold and italic keep the cell advance because **every glyph is drawn at `column × cellWidth` on every path, the ASCII fast path included**: glyphs of printable ASCII come straight from the font's character map (`CTFontGetGlyphsForCharacters`, no shaping, so no ligature or contextual alternate can form: `->`, `!=` and `===` are the plain glyphs) and are placed with `CTFontDrawGlyphs` at explicit positions; every other cell is shaped alone as a one-cluster `CTLine` with ligatures off and drawn at its column. No run's own advances are used.
  - A test draws lines with bold and italic runs and with `->`, `!=` and `===`, reads each glyph position and compares it with `column × cellWidth`, and does the same for a line with a wide cluster and one with a tab.
- **Scroll anchor.** The same capture-and-restore serves a refresh (#390's live updates): ids come from #386, so the row at the top is found again by id, or the nearest row after it.

### 3. Drawing

One reusable view class per row kind in `DiffRowViews`; `tableView(_:viewFor:row:)` configures a reused view with its `DiffRowItem`, the metrics, the palette and the selection. Header rows (file, hunk, gap) use ordinary `NSTextField`s and an `NSButton` for a gap so they are accessible for free. **Line rows draw themselves** in `draw(_:)` from a small `DiffLineLayout` (the line's wrapped cluster runs, built when the row is configured and cached on the row item for the current width):

- Backgrounds first: the kind's tint over the **full width of the row** (the larger of the viewport and the content, F5), the emphasis ranges' stronger tint under the changed words, and the selection tint over the whole row.
- Then the gutter numbers (right-aligned in their column), the marker, and the glyphs of each wrapped row, every glyph at `column × cellWidth` as `TerminalPaneView` draws (see the conditions above). A fallback font, a bold run or a ligature font cannot move the next glyph.
- Colours come from the same theme tokens as now (`diffAdded`, `diffRemoved`, `diffHunk`, `muted`, `SyntaxPalette` for syntax); emphasis keeps the 0.35 tint.
- Drawing needs only the row's own rect; no layout pass depends on a neighbour, which is what keeps a scroll frame cheap.

Unified mode scrolls horizontally when `wraps` is false: the table's width is `max(viewport, longest line in cells × cellWidth + gutters)`, known from the cell counts without measuring. Split wraps and never scrolls sideways.

### 4. Selection and keyboard (D1)

The table does not use `NSTableView`'s own selection (`selectionHighlightStyle = .none`, rows are not selectable by it). The model is `DiffSelection` from #386 over `DiffLineID`s:

- **Click** on a line row (gutter or text, anywhere on it) selects that line; a double or triple click acts as a single click, and ⌘-click acts as a plain click (nothing toggles); **shift-click** extends the head; **drag** from a line extends the head to the line under the pointer, auto-scrolling at the edges; a click on a header or gap row clears it. In split mode `DiffSelection.line(in:side:)` picks the old or new side from the x position. A click on a gap row's button reveals it and does not change the selection. A **right-click** on a line outside the selection first selects that line and then shows the context menu; a right-click inside the selection keeps it.
- The table is the first responder when clicked; it draws no focus ring on rows (the selection is the focus), but exposes one for the whole view in the accessibility tree.
- **Keys** when the table has focus: ↑/↓ move the selection by a line, ⇧↑/⇧↓ extend it, ⌘A selects every line of the file the head is in, ⎋ clears it, ⌘C copies lines, Page Up/Down, Home and End scroll as usual. `⌥↓`/`⌥↑` and the Review shortcuts are #394's. Keys with a modifier the table does not handle fall to the responder chain, so the editor's and the terminal's shortcuts are not eaten.
- Selecting never touches git and never scrolls except to keep the head visible. The selection survives a refresh through `DiffSelection.remapped(from:to:)`, which the owner calls with the old and new diff.

### 5. Copy (D1)

`DiffCopy` (Foundation-only) takes the `ParsedDiff` and the selected `[DiffLineID]` and returns a `String`; the controller writes it to the pasteboard.

| Kind | Result |
|---|---|
| Lines | The text of the selected lines in patch order, without `+`/`−`/gutter, joined with LF, no trailing newline. |
| Old side | The text of the selected removed and context lines; a block with none gives an empty string and the command is disabled. |
| New side | The same for added and context lines. |
| Patch | A valid unified patch for the hunks the selection touches: the file's `headerRaw` then each touched hunk's `raw` bytes, verbatim, so CRLF, a BOM and `\ No newline at end of file` are kept. With only part of a hunk selected it still copies that whole hunk and is labelled "Copy Hunk Patch"; turning unselected changes into context is `HunkSelection.apply` (#2a), and #392 MODIFIES this requirement when that lands. |

**A file that is not UTF-8 cannot be copied as a patch.** Every host hands the engine a `String` (`patchText` → `ParsedDiff(text)`), so such a file's `raw` is the replacement characters plus nothing of the original bytes; copying it would silently give an altered patch. When `file.isLossless == false`, Copy Patch is unavailable for that file with the reason "Not UTF-8: the patch can't be copied exactly" (shown as the disabled item's help and as the controller's `DiffCopyAvailability.unavailable(reason:)`). Lines, Old side and New side still copy the lossy text. No custom pasteboard type is added; if a host ever passes `Data`, this is revisited. `DiffActions.availability` is not consulted for copy: copy never changes anything. `DiffCopy` returns a `DiffCopyAvailability` for each kind and the selection; the menu and the controller use it.

### 6. Files, collapsing and whole-file sides

- `DiffFileSection` holds, per `DiffFileKey`: `collapsed`, and the state of its whole-file sides (`notLoaded`, `loading`, `loaded`). A collapsed file contributes its header row and nothing else to `DiffRows.build` (a new input, `collapsedFiles`, in `DiffRowInputs`; its header shows a disclosure triangle and the counts).
- Sides are loaded when a file's rows first become visible and the file is not collapsed, through a `DiffSideProvider` closure `(DiffFile) async -> (old: String?, new: String?)` the owner supplies (`WorkspaceDiffView` supplies the existing `WorkspaceFiles.diffSides`; #390 supplies one that reads per worktree). A file out of view or collapsed loads nothing and so costs no git process and no tree-sitter parse.
- `ParsedDiff.attachSides` is generalised from `files[0]` to a file index (`withSides(file:old:new:…)`); `files.count == 1` callers (the three current hosts) behave as before. The result for one file replaces that file only, so the rows of other files do not change identity.
- A file whose sides never match its patch (edited since) stays plain, as today.

### 7. Accessibility labels (D1, #7 builds on them)

`DiffRowLabels` (Foundation-only) turns a `DiffRowItem` into the string a row reports.

- **Where.** The label, `accessibilityRole = .row` and `isSelected` live on the `NSTableRowView`, the row the accessibility tree sees; the cell view inside it is not an accessibility element (`isAccessibilityElement = false`), so VoiceOver never meets a row inside a row. A gap row's button is the one child that stays an element (role button).
- **Selection.** The table implements `accessibilitySelectedRows` (get: the row views whose lines are selected, a split row counting when either side is; set: the first and last of the given rows become the anchor and the head of the `DiffSelection`) and posts `NSAccessibility.Notification.selectedRowsChanged` whenever the selection changes.

| Row | Label |
|---|---|
| File | "File src/a.swift, modified, 3 added, 1 removed" (status and a note, such as "Not UTF-8", included) |
| Hunk | "Hunk, old lines 5 to 7, new lines 5 to 7" |
| Gap | "Show 12 unchanged lines" (a button) |
| Line | "Line 4 added: text" / "Line 6 removed: …" / "Line 8: …" for context, which reads its new line number |
| Split row | "Line 4 removed: …, line 4 added: …"; a side with no line says "no line" |
| Empty text | "empty line" |

Text is the line's own text, truncated at 200 characters with "…" so a minified line does not become a minute of speech. The table reports its row count and `accessibilityRole = .table`. #7 adds the rotor and announcements.

### 8. Hosts and the parity of what they show

The three hosts keep calling `WorkspaceDiffView`. What changes under them:

- **File diff tab** (`WorkspaceDocumentView.jsonDiff` and the diff document body): same loading and syntax detection; `onDetectedSyntax` still fires once the sides arrive.
- **Compare with Disk** (`WorkspaceDiskComparisonView`): the sheet's controls and 700×420 minimum are untouched; the diff area becomes the table.
- **Settings comparison** (`HerdrSettingsView`, snapshots from `DiffSnapshotSides`): the same, including `SheetResizeGrip`. The table must resize with the sheet in both dimensions and never force the sheet larger than its minimum. This is the `settings-conflict-comparison` capability, whose delta says so.
- `WorkspaceDiffView` keeps what it shows around the table: the patch text as a message when the parse finds no files (a binary or empty diff), and the `ProgressView` while the first parse runs.
- Split mode used to let SwiftUI wrap a line at word boundaries; the table wraps at cluster boundaries (the arithmetic needs it), so a wrapped split line breaks in a different place than before. Unified mode does not wrap, as before.
- `NotebookDiffView`'s cell diff is untouched.

### 9. Performance harness and budgets (D1)

`DiffEngineBenchmarks` (gated by `WOOLOO_BENCH_DIFF=1`, as `EditorFindHighlightTests` is by its variable) builds a synthetic worktree diff of **10,000 rows with wrapping on**: 200 files × 25 hunks-worth of mixed rows, about a third added or removed, line lengths from 0 to 400 cells with some wide clusters and tabs, a few 4,000-cell lines. Scenarios, all in a Release build in an offscreen window sized 1200×800:

| Scenario | What is timed | Budget (Mac) |
|---|---|---|
| model | patch bytes → `ParsedDiff` → `DiffRows.build` → heights, off the main thread | ≤ 30 ms |
| first paint | `apply(items:)` to the first completed `draw` of the visible rows (`displayIfNeeded`) | ≤ 100 ms |
| scroll | 120 programmatic scroll steps top to bottom, each followed by `displayIfNeeded`; the worst frame | no frame > 16 ms |
| resize | with wrapping on, width 1200 → 900 and back, from `setFrameSize` to the visible rows redrawn at the new heights | ≤ 50 ms |

`scripts/diff-bench.sh` mirrors `scripts/editor-bench.sh` (Release build, `--save-baseline`, `--check`, `--no-baseline`, JSONL in `build/perf/`, compared with `docs/perf/diff-baseline.jsonl`), and `docs/perf/README.md` gets a section. The budgets are the epic's; on CI runners they are advisory and the test only asserts the harness ran and the answers are right (row count, heights sum equals the table's document height, no crash). The baseline is recorded on the maintainer's Mac in the delivery report. `scripts/diff-bench.sh` is a final Mac check, not a gate: nothing waits on it to merge, and a miss is reported with the numbers.

## Risks and open questions

- **Greedy fill vs the epic's formula.** The epic writes `ceil(cells / floor(width / cell))`. That is exact only without wide clusters at the edge; the greedy fill is the exact rule and the formula is its fast path. A test pins both, and a Mac check draws a Japanese paragraph at several widths and compares the drawn rows with the computed ones.
- **No native text selection** is a loss for people who copy part of a line. Mitigation: the four copy commands and the menu; a future "select text within a line" is not planned. The reviewer should confirm D1 still stands now the cost is concrete.
- **Decided with the reviewer:** a click anywhere on a line selects it (double and triple click, ⌘-click and right-click behave as described in 4); Copy Hunk Patch stays until #392 modifies it; snapshots are judged by eye and `settings-compare` is on the Mac list.
- **Fallback.** If an `NSTableView` with 10,000 variable-height rows misses the first-paint budget, a custom view that draws only the visible rows from the same offsets replaces it inside `DiffTableView`; nothing outside changes because the controller exposes no AppKit table types.
- **Snapshots change.** Anti-aliasing of Core Text drawn text differs from SwiftUI's. Parity is judged by eye on the re-recorded images (layout, colours, spacing identical to the pixel where no text is), and the recorded images are in the PR.
- **`NSTableView` with 10,000 variable-height rows** asks the delegate for every row's height on reload; with cached heights that is an array read, but it is the part most likely to miss the 100 ms budget (see Fallback).
- **Reduced motion, Dynamic Type:** the code font follows the typography setting; there is no animation to reduce in 1b.
- **Session restore** is unaffected: diff documents are loaded again on open as today.

## New files

Ids follow the ranges #386 reserved; the three files below are the only additions to that table.

| File | Id (file ref) | Id (build file) | Foundation-only |
|---|---|---|---|
| `DiffRowLabels.swift` (real in #388) | `C9000000000000000000D12E` | `C9000000000000000000D1AE` | yes |
| `DiffRowLabelsTests.swift` (real in #388) | `C9000000000000000000D164` | `C9000000000000000000D1E4` | yes |
| `DiffTableViewTests.swift` (real in #388) | `C9000000000000000000D165` | `C9000000000000000000D1E5` | no |

`DiffRowHeights`, `DiffCopy`, `DiffTableView`, `DiffRowViews`, `DiffFileSection`, `DiffTableHost`, `DiffRowHeightsTests`, `DiffCopyTests` and `DiffEngineBenchmarks` are the reserved stubs, filled in. `DiffRowsTests` and `ParsedDiffTests` (existing files) gain cases. The Foundation-only column for tests means the test runs in the Docker scratch package: this change sets it to yes for `DiffRowHeightsTests`, `DiffCopyTests` and `DiffRowLabelsTests` (the #386 table says no for the first two, which were stubs then); `DiffTableViewTests` and `DiffEngineBenchmarks` are AppKit. `scripts/diff-bench.sh` and `docs/perf/diff-baseline.jsonl` are new and are not in the project file.
