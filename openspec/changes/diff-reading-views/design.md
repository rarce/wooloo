Issue #395 (6b) of epic #385. The epic's D13 and findings F6, F14 and F15 are the design of the whole; this document fixes what 6b decides and what it leaves. It builds on #388's table (arithmetic heights, own drawing), #390's review and #391's reading model, and changes none of their contracts: the new inputs have defaults that give the rows and the table as they are today.

## Decisions

### 1. One wrap option for both modes (F6)

Today `DiffRowMetrics.wraps` is a table input and the hosts disagree on it: `ReviewSurfaceView` passes `wraps || mode == .split` with `wraps` from View > Wrap Lines (`EditorWrapLines`); `WorkspaceDiffView` passes `mode == .split` and ignores the option; Compare with Disk and the Settings preview go through `WorkspaceDiffView`. Split is forced to wrap because `DiffTableView.applyColumnWidth` gives an unwrapped table a sideways extent only in Unified.

Decision: **the option decides, in every host and both modes.** A host passes `wraps` from `@AppStorage(EditorLineWrapping.storageKey)` and nothing else. The three call sites lose their `|| mode == .split`. The review's header toggle and ⌥Z (`.toggleWrap`) flip the same key, as they do.

An unwrapped Split needs a sideways extent. The table has one column, so the extent is a single width for both sides: `2 × (sideTextX(digits) + widest × cellWidth + trailingPadding) + separatorWidth`, with `widest` the widest line of either side in cells (`DiffRowHeights.widest()` already visits both sides of a pair; it is the same number). Both sides therefore scroll together and the separator stays between them. A line that is short on one side shows empty cells; nothing aligns by content. The row view already draws each side from `bounds.width / 2`, so a row wider than the viewport lays its sides out wide with no new code in the view beyond the clip, which is checked on a Mac. `digits` differs per file, so the extent uses the widest `digits` among the files, as Unified's does (`maxDigits`).

The cost of a wrapped Split's heights is untouched. An unwrapped Split's heights are one line each, so it is cheaper than today's Split.

**Behaviour change, stated.** A person who used Split with View > Wrap Lines off (the default) saw wrapped lines and now sees them scroll sideways until they turn the option on. The alternative, keeping Split always wrapped, is exactly the inconsistency F6 names. The release note says so.

### 2. Unified below a width

`DiffDisplayMode.effective(preferred:width:)` is `.unified` when `preferred == .split` and `0 < width < 900`, else `preferred`. The width is the **table's visible width** (its clip view), not the window's: a review with a wide file list and a narrow diff pane is narrow. 900 pt is VS Code's `diffEditor.renderSideBySideInlineBreakpoint` default; it leaves each side about 430 pt, around 50 cells at the default code font, which is what the hunk headers and a 72-column line need.

- The stored preference is never written. The picker keeps showing Split; a one-line hint "Narrow: shown as Unified" appears beside it while the effective mode differs, from a callback `onEffectiveMode(DiffDisplayMode)` that the owner turns into a `@State`. Hosts that have no picker in view (Compare with Disk has one) show the hint under it.
- The table measures its width in `layout()` and the host reads it through the coordinator, so `key()` includes the **effective** mode, not the preference: a resize that stays on one side of 900 changes nothing, and one that crosses it is one `refresh()` (a row rebuild, which the table keeps anchored as it does for any mode change).
- No oscillation: the width the table reports does not depend on the mode (the sideways extent is applied to the column, not to the clip view). No hysteresis: a window held at 900 exactly could flip on a one-point change, which is what a threshold does; the rebuild is cheap and anchored.
- A width of 0 (not laid out yet) is the preference, so the first rows are not built in the wrong mode and thrown away.

### 3. Compare with Disk has one header (F14)

The sheet shows "Compare with Disk", the path as a caption, and "Disk → Your Buffer · Read-only snapshots"; the table then draws a file header row with the same path (`pathOverride` replaces the patch's `a/…b/…` text with the path, `showsFileStatus` hides "modified"). Decision: `DiffRowInputs.showsFileHeaders` (default `true`); `DiffRows.build` leaves the `.file` row out when it is `false`; Compare with Disk sets it to `false`. The sheet's heading and caption stay: they say what is compared, which a file header cannot.

The file header row also carries the collapse control, the viewed mark and the action bar; a one-file read-only comparison needs none of them. `pathOverride` and `showsFileStatus` exist only for this view; when nothing else passes them they are removed (task 2.4). Anchors on the file header (`DiffRowID.fileHeader`) are never asked for in this host: it has no keyboard commands and no review.

### 4. Word emphasis keeps the syntax colours readable (F15)

`DiffRowView` fills the emphasised cells with `kindColor` at 0.35 over a line whose background is `kindColor` at 0.12 over the content background, then draws glyphs in the syntax colour. `DiffPalette` takes the syntax colours from the editor theme, which `EditorContrast` keeps readable on the plain background but not on a green or red fill, and the fill's strength does not depend on the theme.

Rule, per theme and per kind (added, removed): let `line` be the line background (`kindColor` at 0.12 over `contentBackground`) and `fill(α)` the emphasised cell (`kindColor` at α over `line`, as drawn). For each foreground `f` in {the text colour, keywords, comments, numbers, strings, types, attributes}:

- `contrast(f, fill(α)) ≥ 3.0`, and
- `contrast(f, fill(α)) ≥ 4.5` whenever `contrast(f, line) ≥ 4.5`.

`WoolooTheme.diffEmphasisAlpha(kind)` is the highest α in {0.35, 0.30, 0.25, 0.20, 0.15} that satisfies the rule for the theme, and 0.15 when none does (the test then fails, naming the theme and colour, instead of the code lowering the bar). The rule cannot be checked on Linux (the colours are the editor theme's), so the numbers are produced by the test and recorded in the PR; task 4.3 looks at them.

3:1 is WCAG's floor for non-body text; syntax colours such as comments are deliberately dimmer than body text and are not held to 4.5 where they never reach it. The second line keeps a colour that reads on the line from being pushed under 4.5 by the emphasis. The text colour is `.labelColor` (the system's, not the theme's): the test uses the resolved colour for the theme's appearance.

### 5. Placeholders in a file tab (D13)

`ReviewFileKind.banner(detail:)` is the review's text: "Binary file", "Git LFS pointer", "Submodule changed (abc1234 → def5678)", "Too large to show (N MB)". A file tab (`.change` and commit documents), Compare with Disk and the Settings preview go through `WorkspaceDiffView` and `ParsedDiff`, where those files appear as raw git text.

`DiffFilePlaceholder.banner(for: DiffFile) -> String?` classifies a parsed file with no hunks the same way the review does (the same helper decisions, not a second copy): a `Binary files … differ` note or `GIT binary patch` → binary; the LFS pointer's `version https://git-lfs.github.com/spec/v1` line in its lines → LFS pointer (`ReviewReadParsing.isLFSPointer` takes a patch string and is reused); `Subproject commit <old>` and `<new>` lines → submodule with the abbreviated pair. It returns the text of `ReviewFileKind.banner` (the enum's strings move to one place both read). `WorkspaceDiffView` puts it in `decorations.files[key].banner`, which `DiffFileHeaderView` already draws since #390, and a file with a banner shows no hunk rows.

Too large: a `.change` or commit document's read fails when git's output exceeds `maximumDiffBytes`; today that is the document's error banner. The load keeps the error for real failures and turns **only the over-limit failure** into a placeholder text for the file ("Too large to show (N MB)", N from the limit), so the tab opens on the same card the review shows. How the over-limit failure is told from the others (the message `WorkspaceFiles.git` throws) is read in the code when 2.6 is written; if it cannot be told apart without parsing a message, this part is left out and noted on the issue, not guessed.

## Risks

- **Split unwrapped on a very wide file**: the extent is `2 ×` the widest line; a 10 000-cell line makes a very wide column. Unified has the same exposure today; the table's column is one NSView and the rows draw only their visible part. Measured with `scripts/diff-bench.sh` (an unwrapped Split case is added to its fixture).
- **Selection and copy in an unwrapped Split** use rows and sides, not x positions, so they do not change. Autoscroll while selecting is the table's and works on the extent.
- **The effective mode changes the rows under a selection**: `DiffSelection` is keyed by line ids, which are the same in both modes; the table already keeps the selection across a mode change.
- **Alpha steps are discrete**; a theme can sit between two steps. Acceptable: the rule is a floor.

## Out of scope

Changing which colours the themes have; a user setting for the threshold; per-file wrap; the editor's own diff gutter.
