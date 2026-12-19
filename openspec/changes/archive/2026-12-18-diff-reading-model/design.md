## Context

The row builder (`DiffRows.build`) takes `DiffRowInputs { expansion, options, headers, decorations }`. With the defaults it shows what the view always showed: a gap row per run of unchanged lines, git's raw header, `--unified=3` and no `-w`. `DiffExpansion` stores, by gap, how many lines are revealed from each end (`DiffGapReveal`), clamped to the gap, and `DiffGapKey` names a gap by file and by the hunk that follows it (`before == nil` is the gap after the last hunk). Whole new-file lines (`DiffFile.newLines`) must be loaded for any gap to have content.

D11: `-w` is off by default; when on, a notice says how many whitespace-only changes are hidden and hunk and line actions are off with a note, because the hunks of a `-w` patch are not the hunks git would stage. Git prints a context line from the new side when the two sides differ only in whitespace, so a `-w` hunk may show text that is in neither blob as the base the staging core compares: the `index` line names the same blobs, so #389's check passes, and the comparison catches such a line only when it falls inside context, never for a changed line. Unstage and discard, which read the new side as their base, go through. The guard has to be structural. F7 and F8 are in the issue.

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
| `patchText` writes `wooloo-note: not-utf8` after the `diff --git` line of a file that is not UTF-8; the parser reads it only while the extended header is open (`headerOpen`) and keeps it out of `headerRaw` and `raw` | `WorkspaceFiles+Diff.swift` `patchText`, `DiffModel.swift` `parse` (`notUTF8Mark`, `marked`) |
| `patchText` is called by `diff` (one closure for every scope), `comparisonPatch` and `commitDiff`; only `diff` takes `DiffOptions` | `WorkspaceFiles+Diff.swift` |
| `stage`, `unstage` and `discard` take a `LineSelection` that holds the `DiffFile`, and refuse with `GitStagingError.refused(reason)` | #389 (`WorkspaceFiles+GitStaging.swift`; PR #402, not yet in the epic) |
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

- `expand(gap, direction, size:)` adds one step to that end, clamps so that `fromTop + fromBottom <= size` (the end being expanded takes what is left), and when nothing would remain, stores `DiffGapReveal.all` so a fully opened gap stays opened if the gap later grows. A gap of 25 lines opened `up` twice shows 20 and then the last 5; once it is fully shown, a further step in either direction changes nothing.
- The gap before the first hunk offers only `up` (there is no hunk above it to grow downward), and the gap after the last hunk only `down`; a gap between hunks offers both. `directions(of:in:)` says which, and an empty set when the gap is already fully shown.
- `expandFile(file)` reveals every gap of the file, those before the first and after the last hunk too: that is "the whole file". `isFullyExpanded(file)` is true when no gap row would remain. `collapse(gap)`, `collapse(file)` and `collapseAll()` forget the reveals, which is "fold back": the rows return to exactly the default ones.
- A file offers no expansion when its new lines are not loaded, or it has no hunks (rename, mode, binary, new or deleted file whose single hunk covers it). `gaps(of:)` returns the gaps with their key, size and position; with `newLines == nil` it returns none and `expansionUnavailable(for:)` gives the reason "The whole file is not loaded" (no hunks: "Nothing to expand"). The surface shows the reason as the disabled item's note.
- Refresh keeps what the person opened: `pruned(from: old, to: new)` drops the entries whose file or following hunk no longer exists (ids are stable across refresh, #386) and keeps the others, whose counts the row builder clamps again to the new gap. The gap after the last hunk is keyed by no hunk (`before == nil`), so it would outlive a change of the file's last hunk and mean something else; it is kept only when the file's last hunk has the same id in both diffs, and dropped otherwise.
- `gaps(of:)` mirrors the row builder's gap arithmetic. It does not replace it (the builder stays untouched), and a test asserts that, with nothing revealed, the gap rows of `DiffRows.build` and `gaps(of:)` agree for files of different shapes.

### 2. A header that reads, with the raw text behind it

`HunkHeaderFormatter: DiffHunkHeaderFormatting`:

| Hunk | Title |
|---|---|
| new side has lines, several | `Lines 4–10` (en dash) |
| new side has one line | `Line 4` |
| new side empty (a pure deletion) | `Deleted lines 4–6` / `Deleted line 4`, numbered on the old side |
| both sides empty, or counts that cannot be right | git's raw header |
| plus function context | ` · ` and the context |

The function context is what git printed after the closing `@@` (`DiffHunk.functionContext`). It is cleaned for display, in this order: each C0 control, DEL, C1 control and the line and paragraph separators U+2028/U+2029 becomes a space; each other format character (Unicode category Cf: the bidirectional controls U+202A–202E and U+2066–2069, zero-width characters, U+FEFF) is shown as the text `\u{202E}`, like `ReviewNoteSanitizer` shows bidi controls, so a function line cannot reorder or hide the title around it; runs of whitespace become one space; the result is trimmed and cut to 60 Characters (grapheme clusters, so an emoji or an accent is never split) with `…` when it was longer. It is shown as git gave it otherwise; it is not parsed (no `func`, `{` or language rules), because git's own heuristics already picked the line.

**Counts that cannot be right**, for which the title is git's raw header: `newCount > 0` with `newStart == 0`; `oldCount > 0` with `oldStart == 0`; negative counts or starts; or the hunk's parsed lines not adding up to its counts (`context + removed != oldCount` or `context + added != newCount`). A truncated or hand-made patch can have any of them; the raw header is then the honest title.

`tooltip(for:)` returns the raw header unchanged, and the raw header stays on the hunk, so the bytes the staging core reads (`DiffHunk.raw`) never depend on the title. The title is for reading and for the accessibility label; it is not localized, like the rest of the app's English strings.

### 3. `-w` reaches the diff and the counts

- The patch already takes `-w` through `DiffOptions.gitArguments`. The numstat builder gets it too: `pinnedNumstat(_:ignoresWhitespace:)` puts `-w` after `--no-color` when asked, and nothing otherwise, so every existing call is unchanged. `changeLineCounts(at:changes:ignoresWhitespace:)` passes it to the tracked numstat only (default `false`): untracked files are read against `/dev/null`, where every line is an addition and `-w` hides nothing.
- Hidden changes are counted without reading any patch: for each path, the additions of the plain numstat minus the additions of the `-w` numstat, never below zero. This is exact for a minimal diff: every change `-w` hides is one old line and one new line that git matched while ignoring whitespace, so additions and deletions both fall by that count, and additions are used. A path missing from the `-w` result changed only in whitespace and hides all of its additions; a path missing from the plain result has nothing to hide.
- `WhitespaceOnlyChanges` (in `DiffOptions.swift`) holds `byPath` and `total`, and gives `summary` ("3 whitespace-only changes hidden"; "1 whitespace-only change hidden"; `nil` when none), `banner(for:)` for a file, `onlyWhitespace(path)` (the `-w` result has no changes for a path that the plain one has) and `decorations(for: ParsedDiff)`, which sets each shown file's banner. Files whose `-w` patch is empty are not in the parsed diff and so carry no row: the surface lists them from `onlyWhitespace`.
- `DiffOptions.hunkActionsOffReason` is "Hunk and line actions are off while whitespace is ignored". `hunkActionsNote` is `nil` by default and that reason when whitespace is ignored. File-level actions stay on: staging a whole file does not depend on its hunks.
- **The guard is structural, in two places.** (1) #392 asks `allowsHunkActions` before it builds a selection, which is its acceptance criterion. (2) The patch itself says how it was made: `WorkspaceFiles.patchText(_:options:)` writes the line `wooloo-note: ignores-whitespace` into each file's extended header when the diff ran with `-w`; the parser reads it with the rules of the not-UTF-8 mark and exposes `DiffFile.ignoresWhitespace`; and `stage`, `unstage` and `discard` refuse a `LineSelection` whose file has it with `GitStagingError.refused(DiffOptions.hunkActionsOffReason)`, before any process starts, so nothing is written. The rules, the same as the not-UTF-8 mark's: (a) it is read only in a file's extended header, after `diff --git` and before `---`, `+++`, `Binary files` or the first `@@`; (b) only `patchText` writes it, and only when the `DiffOptions` its caller passes (the value that built the command, so any reader that appends `options.gitArguments` passes the same one and the mark cannot drift from the arguments) ignore whitespace: `diff` does; `commitDiff` and `comparisonPatch` never run with `-w`; (c) it is in neither `headerRaw` nor `raw` nor anything built from them, and is not a note or a diff line; (d) a content line `+wooloo-note: ignores-whitespace` is an ordinary added line. A file can carry both marks, in either order. The staging core's refusal of a stale patch (`HunkSelection.baseDiffers`, the `index` line) stays as the check for patches made without `-w`; it is not relied on for `-w`.
- **Which files get it.** Every file of a `-w` patch, including those with no whitespace change in the hunk, because a `-w` hunk's context is the new side's for any file in that run. Copy Patch and other exports are bytes of `headerRaw` and `raw`, so they stay valid git patches.
- **Order of work.** The mark and `DiffFile.ignoresWhitespace` do not need #389. The three guards edit `WorkspaceFiles+GitStaging.swift`, which is the #386 stub on this branch until #389 (PR #402) is in the epic; the branch merges the epic (not rebases) before that commit.
- CRLF to LF: `-w` ignores a carriage return at a line end, so a file whose only change is its line endings (CRLF to LF or the reverse) is whitespace-only: it is absent from the `-w` numstat and counted as hidden, and `onlyWhitespace` is true. A mixed change is counted for its real changes only.

### 4. What stays the same

With `DiffExpansion()`, `RawDiffHunkHeader`, `DiffOptions()` and no decorations the rows are exactly today's (the engine's "Default inputs" scenario). Nothing here changes a default, so no snapshot moves; the only default-valued additions are the two new parameters above.

## Risks / Trade-offs

- **`-w` count heuristics.** Git's default diff is not guaranteed minimal on huge inputs, so plain minus `-w` can differ from the true number by a few; the number is a notice, not an invariant, and is clamped at zero.
- **Rename detection under `-w`.** `-M` with `-w` can pair a rename the plain run does not; the counts then differ for reasons that are not whitespace. Rare; the clamp keeps the notice from going negative, and the per-path map ignores a path that exists in only one result.
- **The mark depends on the caller.** `patchText` marks only what the `DiffOptions` it is given say. A reader that appended `-w` by hand and forgot to pass the options would produce an unmarked `-w` patch. `-w` is spelled in one place (`DiffOptions.gitArguments`), readers that append it pass the same value to `patchText` (#390's review readers use the same signature), and a test makes the real `diff` with `-w` and checks the mark; #392's `allowsHunkActions` check is the second guard, not the mark's replacement.
- **Gap arithmetic is mirrored, not shared.** A consistency test catches drift; sharing the code would mean editing the row builder, which belongs to #388.
- **Expansion size.** A fully expanded 10 000-line file adds 10 000 context rows: the row engine's budgets (D1) already cover that size.

## Checks on a Mac

Recorded on the epic's list for #397: expand 20 lines up and down in a real diff and fold back; expand the whole file; the notice and the per-file banner with a real reformatting commit; a file with only whitespace changes; a hunk title next to a language git has a function pattern for and one it has not.
