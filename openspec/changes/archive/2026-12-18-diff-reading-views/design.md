Issue #395 (6b) of epic #385. The epic's D13 and findings F6, F14 and F15 are the design of the whole; this document fixes what 6b decides and what it leaves. It builds on #388's table (arithmetic heights, own drawing), #390's review and #391's reading model, and changes none of their contracts: the new inputs have defaults that give the rows and the table as they are today.

## Decisions

### 1. One wrap option for both modes (F6)

Today `DiffRowMetrics.wraps` is a table input and the hosts disagree on it: `ReviewSurfaceView` passes `wraps || mode == .split` with `wraps` from View > Wrap Lines (`EditorWrapLines`); `WorkspaceDiffView` passes `mode == .split` and ignores the option; Compare with Disk and the Settings preview go through `WorkspaceDiffView`. Split is forced to wrap because `DiffTableView.applyColumnWidth` gives an unwrapped table a sideways extent only in Unified.

Decision: **the option decides, in every host and both modes.** A host passes `wraps` from `@AppStorage(EditorLineWrapping.storageKey)` and nothing else. The three call sites lose their `|| mode == .split`. The review's header toggle and ⌥Z (`.toggleWrap`) flip the same key, as they do.

An unwrapped Split needs a sideways extent, and the separator must stay put. The table has one column, so a plain "wide row" (each side drawing from `bounds.width / 2`) would put the separator at half of the *content's* width: one 400-cell Markdown or lockfile line would push it about 2,800 pt out and every file would show only its old side. The decision (M1): **the separator stays in the middle of the viewport and the two sides share one horizontal offset.**

Mechanism, one of the two the review named: **the clip view's x is the offset, and the row view draws both halves relative to its visible rect.**

- `V` is the viewport (clip) width, `o` the clip's x, `half = (V − separator) / 2`. The column is `V + R` wide, with the scroll range `R = max(0, widestSideCells × cellWidth − (half − sideTextX(maxDigits) − trailingPadding))`: how far the widest line of either side overflows the narrowest text area. A line that fits needs no range (`R = 0`: the table is exactly as today).
- In a row, the old half is `[o, o + half]`, the separator is at `o + half`, the new half is `[o + half + separator, o + V]`. **Each half's gutter (line number, marker) is drawn at its half's left edge, so it stays put on screen.** Its text origin is where a native scroll would leave it, i.e. in row coordinates the same for every `o` (`sideTextX` for the old side, `half + separator + sideTextX` for the new side), and it is **clipped to its half's text area** `[halfMinX + sideTextX(digits), halfMaxX − trailingPadding]`. So both texts move left by `o` and the gutters, the separator and the empty-side fill follow the visible rect.
- Everything geometric is one pure value, `DiffSplitLayout(viewport:offset:digits:metrics)`, giving the two half rects, the separator rect, each side's text origin and text clip. `DiffLineView.draw`, `side(atX:)` (the click's side: `x < o + half` is old) and `lineID(at:)` all read it, so drawing and hit-testing cannot disagree. A wrapped Split and Unified use `R = 0`, `o = 0`, which is today's geometry.
- The table asks its visible rows to redraw when `o` changes (`clipBoundsChanged`, already observed), and only when the table is an unwrapped Split. The cost is the visible rows (a screenful), not the table.
- One offset is shared by the files, whose gutters differ in width by their digits: the range is computed with the widest gutter, so every file can scroll to the end of its widest line, and a file with a narrower gutter simply has a little more room.

The cost of a wrapped Split's heights is untouched. An unwrapped Split's heights are one line each, so it is cheaper than today's Split.

**Behaviour change, stated.** A person who used Split with View > Wrap Lines off (the default) saw wrapped lines and now sees them scroll sideways until they turn the option on. The alternative, keeping Split always wrapped, is exactly the inconsistency F6 names. The release note says so.

### 2. Unified below a width

`DiffDisplayMode.effective(preferred:width:)` is `.unified` when `preferred == .split` and `0 < width < 900`, else `preferred`. The width is the **width of the table's scroll view** (its frame, which the owner's layout decides), not the window's: a review with a wide file list and a narrow diff pane is narrow. It is deliberately not the clip view's width: with legacy (always visible) scrollers the clip view is about 15 pt narrower while a vertical scroller shows, and a mode switch changes the content's height and so whether the scroller shows. A threshold on the clip width could then flip the mode back across 900 by itself. 900 pt is VS Code's `diffEditor.renderSideBySideInlineBreakpoint` default; it leaves each side about 430 pt, around 50 cells at the default code font, which is what the hunk headers and a 72-column line need.

- The stored preference is never written. The picker keeps showing Split; one hint, "Narrow: shown as Unified", appears next to the picker while the effective mode differs, from a callback `onEffectiveMode(DiffDisplayMode)` that the owner turns into a `@State`. It is one text for every host, a `Text` that VoiceOver reads as the picker's neighbour (not a tooltip), and it is present only while the modes differ. The review's header, the file tab's toolbar and Compare with Disk each have a picker and show it; the Settings preview has none and shows the same text under its preview.
- The table measures its width in `layout()` and the host reads it through the coordinator, so `key()` includes the **effective** mode, not the preference: a resize that stays on one side of 900 changes nothing, and one that crosses it is one `refresh()` (a row rebuild, which the table keeps anchored as it does for any mode change).
- No oscillation, by construction: the measured width is the scroll view's frame width, which depends only on the owner's layout (the window, the split between the file list and the diff). Neither the display mode, nor the rows, nor their height, nor whether a scroller shows can change it, so the effective mode is a pure function of an input that the mode does not affect. The unwrapped Split's extent is applied to the column, not to the scroll view's frame. A test lays the table out at 899 and 901 with content tall and short enough to show and hide a legacy scroller and expects the same effective mode at each width. No hysteresis margin is then needed. (If the owner ever lets the diff pane's width depend on the diff's own content, that rule is broken and a margin must be added: the design records it so the next change checks it.)
- A window held exactly at 900 flips on a one-point change, which is what a threshold does; the rebuild is cheap and anchored.
- A width of 0 (not laid out yet) is the preference: the first build uses the preference and is rebuilt once the width is known, so a narrow table builds its rows twice on first show. That throwaway build is accepted as cheap, and no synchronous width path is added.

### 3. Compare with Disk has one header (F14)

The sheet shows "Compare with Disk", the path as a caption, and "Disk → Your Buffer · Read-only snapshots"; the table then draws a file header row with the same path (`pathOverride` replaces the patch's `a/…b/…` text with the path, `showsFileStatus` hides "modified"). Decision: `DiffRowInputs.showsFileHeaders` (default `true`); `DiffRows.build` leaves the `.file` row out when it is `false`; Compare with Disk sets it to `false`. The sheet's heading and caption stay: they say what is compared, which a file header cannot.

The file header row also carries the collapse control, the viewed mark and the action bar; a one-file read-only comparison needs none of them. `pathOverride` and `showsFileStatus` exist only for this view; when nothing else passes them they are removed (task 2.4). Anchors on the file header (`DiffRowID.fileHeader`) are never asked for in this host: it has no keyboard commands and no review.

### 4. Word emphasis keeps the syntax colours readable (F15)

`DiffRowView` fills the emphasised cells with `kindColor` at 0.35 over a line whose background is `kindColor` at 0.12 over the content background, then draws glyphs in the syntax colour. `DiffPalette` takes the syntax colours from the editor theme, which `EditorContrast` keeps readable on the plain background but not on a green or red fill, and the fill's strength does not depend on the theme.

Rule, per theme and per kind (added, removed): let `line` be the line background (`kindColor` at 0.12 over `contentBackground`) and `fill(α)` the emphasised cell (`kindColor` at α over `line`, as drawn). For each foreground `f` in {the text colour, keywords, comments, numbers, strings, types, attributes}:

- `contrast(f, fill(α)) ≥ 3.0`, and
- `contrast(f, fill(α)) ≥ 4.5` whenever `contrast(f, line) ≥ 4.5`.

`WoolooTheme.diffEmphasisAlpha(kind)` is the highest α in {0.35, 0.30, 0.25, 0.20, 0.15} that satisfies the rule for the theme, and 0.15 when none does (the test then fails, naming the theme and colour, instead of the code lowering the bar). The rule cannot be checked on Linux (the colours are the editor theme's), so the numbers are produced by the test and recorded in the PR; task 4.3 looks at them.

3:1 is WCAG's floor for non-body text; syntax colours such as comments are deliberately dimmer than body text and are not held to 4.5 where they never reach it. The second line keeps a colour that reads on the line from being pushed under 4.5 by the emphasis. The text colour is `.labelColor` (the system's, not the theme's): the test resolves it under the theme's appearance (`NSAppearance.performAsCurrentDrawingAppearance`, dark or light by `isDark`), so a dark theme is not tested with the light label colour.

The emphasis must also stay **visible** (m1): the contrast between the emphasis fill and the plain line background must be at least 1.1:1 in each theme (the contrast of a faint tint, not of text; WCAG gives no number for this, so 1.1 is a floor that keeps the fill distinguishable from its line; the test prints each theme's value so the floor can be judged against real numbers, and it is raised or lowered only with a note on the issue). A theme that cannot meet both the readability rule and the visibility floor fails the test by name; the code does not trade one for the other. The values per theme are reported in the PR.

### 5. Placeholders in a file tab (D13)

`ReviewFileKind.banner(detail:)` is the review's text: "Binary file", "Git LFS pointer", "Submodule changed (abc1234 → def5678)", "Too large to show (N MB)". A file tab (`.change` and commit documents), Compare with Disk and the Settings preview go through `WorkspaceDiffView` and `ParsedDiff`, where those files appear as raw git text.

`DiffFilePlaceholder.banner(for: DiffFile) -> String?` classifies a parsed file with no hunks the same way the review does (the same helper decisions, not a second copy): a `Binary files … differ` note or `GIT binary patch` → binary; the LFS pointer's `version https://git-lfs.github.com/spec/v1` line in its lines → LFS pointer (`ReviewReadParsing.isLFSPointer` takes a patch string and is reused); `Subproject commit <old>` and `<new>` lines → submodule with the abbreviated pair. It returns the text of `ReviewFileKind.banner` (the enum's strings move to one place both read). `WorkspaceDiffView` puts it in `decorations.files[key].banner`, which `DiffFileHeaderView` already draws since #390, and a file with a banner shows no hunk rows.

Too large (required, not optional): a `.change` or commit document's read fails when git's output exceeds `maximumDiffBytes`; today that is the document's error banner. The over-limit failure is thrown as `WorkspaceFileError.message("Output is too large")` (`WorkspaceFiles+Transport.swift` and `GitSection` in `WorkspaceFiles+Git.swift`), and the code that wants to know compares that exact text (three `catch` clauses in `WorkspaceFiles.swift`, `CrewClaudeAvailability`), while the review tests `message.contains("too large")`. Neither is acceptable for a new reader of the outcome.

Decision: **a typed outcome.** `WorkspaceFileError` gains `case outputTooLarge`, whose `errorDescription` is the same "Output is too large" (so every message a person or a log sees is unchanged). The two throw sites throw it; the three `catch` clauses match the case. `CrewClaudeAvailability.run` also matches the case: its `catch WorkspaceFileError.message(let output)` receives the **error**, not a string, so it gains a `catch WorkspaceFileError.outputTooLarge { return .unavailable }` before it and drops the `|| output == "Output is too large"` text compare (a `.message` whose text is that string can no longer come from the process layer); the review's `message.contains("too large")` becomes `catch WorkspaceFileError.outputTooLarge`; no code matches on text for this any more. A process's own failure whose stderr says "too large" stays `.message` and is an error, as before. The file tab's loader (`WorkspaceDocumentStore`, `kind == .change`/commit) catches `.outputTooLarge` and keeps the document with a placeholder patch for the file (a synthetic `DiffFile`-less state: `document.diffPlaceholder = "Too large to show (N MB)"`, N from `maximumDiffBytes`), which `WorkspaceDiffView` draws through the same file header banner; every other error keeps the error banner.

## Risks

- **Split unwrapped on a very wide file**: the column is `V + R` with `R` the overflow of the widest line (one side, not twice), so a 10 000-cell line makes a wide column, as Unified does today; rows draw only the visible rect. Measured with `scripts/diff-bench.sh`: an unwrapped Split case with a 10,000-cell line is added to its fixture (m4).
- **Selection and copy in an unwrapped Split** use rows and sides, not x positions, so they do not change. Autoscroll while selecting is the table's and works on the extent.
- **The effective mode changes the rows under a selection**: `DiffSelection` is keyed by line ids, which are the same in both modes; the table already keeps the selection across a mode change.
- **Alpha steps are discrete**; a theme can sit between two steps. Acceptable: the rule is a floor.

## Out of scope

Changing which colours the themes have; a user setting for the threshold; per-file wrap; the editor's own diff gutter.
