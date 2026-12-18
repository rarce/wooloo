## Context

The row builder (`DiffRows.build`) takes `DiffRowInputs { expansion, options, headers, decorations }`. With the defaults it shows what the view always showed: a gap row per run of unchanged lines, git's raw header, `--unified=3` and no `-w`. `DiffExpansion` stores, by gap, how many lines are revealed from each end (`DiffGapReveal`), clamped to the gap, and `DiffGapKey` names a gap by file and by the hunk that follows it (`before == nil` is the gap after the last hunk). Whole new-file lines (`DiffFile.newLines`) must be loaded for any gap to have content.

D11: `-w` is off by default; when on, a notice says how many whitespace-only changes are hidden and hunk and line actions are off with a note, because the hunks of a `-w` patch are not the hunks git would stage. F7 and F8 are in the issue.

## Evidence

Checked against the tree at `d4eb04f` (#386 landed).

| Claim | Where |
|---|---|
| The row builder reveals `top` lines from the start of a gap and `bottom` lines before the next hunk, clamped to the gap; nothing outside `newLines` | `DiffRows.swift` `gap(...)`, `DiffExpansion.swift` `DiffGapReveal.clamped` |
| A gap exists only when `file.newLines` is loaded, `first < next` and `next - 1 <= newLines.count` | `DiffRows.swift` |
| Gaps: before hunk `i` from `hunks[i-1].newNext` (or line 1) to `hunk.newFirst`; the last from `last.newNext` to `newLines.count + 1` | `DiffRows.swift` |
| `DiffHunk` keeps `header`, `oldStart/oldCount/newStart/newCount`, `newFirst`, `newNext` and `functionContext` (text after the closing `@@`) | `DiffModel.swift` |
| `DiffHunkHeaderFormatting.title(for:in:)` is the seam, `RawDiffHunkHeader` the default | `DiffHunkHeader.swift` |
| `DiffOptions.gitArguments` is `--unified=N` plus `-w`; `allowsHunkActions` is `!ignoresWhitespace` | `DiffOptions.swift` |
| `pinnedDiff` adds `options.gitArguments`; `pinnedNumstat` has no options and no prefixes | `WorkspaceFiles+Diff.swift` |
| `changeLineCounts` reads the tracked numstat with `pinnedNumstat` and untracked files with `--no-index` | `WorkspaceFiles+Diff.swift` |
| `parseNumstat` returns `[path: WorkspaceLineCounts]` and leaves binary records out | `WorkspaceFiles+Git.swift` |
| `DiffFileDecoration.banner` carries a file's banner text to its header row | `DiffRowDecorations.swift` |
| `Expand Context` and `Collapse Context` commands exist, unbound to a view | #386's declared review commands |

## Decisions

### 1. Steps of 20 from either end of a gap

`DiffExpansion.stepSize = 20`. A gap is revealed from its ends, so a step names the end:

| Direction | Reveals | Stored in |
|---|---|---|
| `up` | the next 20 lines directly above the hunk that follows the gap | `fromBottom` |
| `down` | the next 20 lines directly below the hunk that precedes the gap | `fromTop` |

- `expand(gap, direction, size:)` adds one step to that end, clamps so that `fromTop + fromBottom <= size` (the end being expanded takes what is left), and when nothing would remain, stores `DiffGapReveal.all` so a fully opened gap stays opened if the gap later grows. A gap of 25 lines opened `up` twice shows 20 and then the last 5.
- The gap before the first hunk offers only `up` (there is no hunk above it to grow downward), and the gap after the last hunk only `down`; a gap between hunks offers both. `directions(of:in:)` says which, and an empty set when the gap is already fully shown.
- `expandFile(file)` reveals every gap of the file, those before the first and after the last hunk too: that is "the whole file". `isFullyExpanded(file)` is true when no gap row would remain. `collapse(gap)`, `collapse(file)` and `collapseAll()` forget the reveals, which is "fold back": the rows return to exactly the default ones.
- A file offers no expansion when its new lines are not loaded, or it has no hunks (rename, mode, binary, new or deleted file whose single hunk covers it). `gaps(of:)` returns the gaps with their key, size and position; with `newLines == nil` it returns none and `expansionUnavailable(for:)` gives the reason "The whole file is not loaded" (no hunks: "Nothing to expand"). The surface shows the reason as the disabled item's note.
- Refresh keeps what the person opened: `pruned(to: diff)` drops the entries whose file or following hunk no longer exists (ids are stable across refresh, #386) and keeps the others, whose counts the row builder clamps again to the new gap.
- `gaps(of:)` mirrors the row builder's gap arithmetic. It does not replace it (the builder stays untouched), and a test asserts that, with nothing revealed, the gap rows of `DiffRows.build` and `gaps(of:)` agree for files of different shapes.

### 2. A header that reads, with the raw text behind it

`HunkHeaderFormatter: DiffHunkHeaderFormatting`:

| Hunk | Title |
|---|---|
| new side has lines, several | `Lines 4–10` (en dash) |
| new side has one line | `Line 4` |
| new side empty (a pure deletion) | `Deleted lines 4–6` / `Deleted line 4`, numbered on the old side |
| both sides empty, or counts that do not add up | git's raw header |
| plus function context | ` · ` and the context |

The function context is what git printed after the closing `@@` (`DiffHunk.functionContext`): its whitespace runs, tabs and other control characters become one space, it is trimmed and cut to 60 characters with `…`. It is shown as git gave it; it is not parsed (no `func`, `{` or language rules), because git's own heuristics already picked the line. `tooltip(for:)` returns the raw header unchanged, and the raw header stays on the hunk, so the bytes the staging core reads (`DiffHunk.raw`) never depend on the title. The title is for reading and for the accessibility label; it is not localized, like the rest of the app's English strings.

### 3. `-w` reaches the diff and the counts

- The patch already takes `-w` through `DiffOptions.gitArguments`. The numstat builder gets it too: `pinnedNumstat(_:ignoresWhitespace:)` puts `-w` after `--no-color` when asked, and nothing otherwise, so every existing call is unchanged. `changeLineCounts(at:changes:ignoresWhitespace:)` passes it to the tracked numstat only (default `false`): untracked files are read against `/dev/null`, where every line is an addition and `-w` hides nothing.
- Hidden changes are counted without reading any patch: for each path, the additions of the plain numstat minus the additions of the `-w` numstat, never below zero. This is exact for a minimal diff: every change `-w` hides is one old line and one new line that git matched while ignoring whitespace, so additions and deletions both fall by that count, and additions are used. A path missing from the `-w` result changed only in whitespace and hides all of its additions; a path missing from the plain result has nothing to hide.
- `WhitespaceOnlyChanges` (in `DiffOptions.swift`) holds `byPath` and `total`, and gives `summary` ("3 whitespace-only changes hidden"; "1 whitespace-only change hidden"; `nil` when none), `banner(for:)` for a file, `onlyWhitespace(path)` (the `-w` result has no changes for a path that the plain one has) and `decorations(for: ParsedDiff)`, which sets each shown file's banner. Files whose `-w` patch is empty are not in the parsed diff and so carry no row: the surface lists them from `onlyWhitespace`.
- `DiffOptions.hunkActionsNote` is `nil` by default and, with whitespace ignored, "Hunk and line actions are off while whitespace is ignored. Whole-file actions still work." File-level actions stay on: staging a whole file does not depend on its hunks. #392 must ask `allowsHunkActions` before it builds a selection; that is its acceptance criterion, and the staging core's own refusal of a stale patch (`HunkSelection.baseDiffers`, the `index` line) is only the second line of defence.

### 4. What stays the same

With `DiffExpansion()`, `RawDiffHunkHeader`, `DiffOptions()` and no decorations the rows are exactly today's (the engine's "Default inputs" scenario). Nothing here changes a default, so no snapshot moves; the only default-valued additions are the two new parameters above.

## Risks / Trade-offs

- **`-w` count heuristics.** Git's default diff is not guaranteed minimal on huge inputs, so plain minus `-w` can differ from the true number by a few; the number is a notice, not an invariant, and is clamped at zero.
- **Rename detection under `-w`.** `-M` with `-w` can pair a rename the plain run does not; the counts then differ for reasons that are not whitespace. Rare; the clamp keeps the notice from going negative, and the per-path map ignores a path that exists in only one result.
- **Gap arithmetic is mirrored, not shared.** A consistency test catches drift; sharing the code would mean editing the row builder, which belongs to #388.
- **Expansion size.** A fully expanded 10 000-line file adds 10 000 context rows: the row engine's budgets (D1) already cover that size.

## Checks on a Mac

Recorded on the epic's list for #397: expand 20 lines up and down in a real diff and fold back; expand the whole file; the notice and the per-file banner with a real reformatting commit; a file with only whitespace changes; a hunk title next to a language git has a function pattern for and one it has not.
