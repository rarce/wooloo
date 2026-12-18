## 1. Expansion steps

- [ ] 1.1 `DiffExpansion+Steps.swift`: `stepSize`, `Direction`, `expand(_:direction:size:)`, `expandFile`, `collapse(gap)`, `collapse(file)`, `collapseAll`, `gaps(of:)` (key, size, position), `directions(of:in:)`, `isFullyExpanded`, `expansionUnavailable(for:)`, `pruned(to:)` (design 1).

## 2. Hunk header

- [ ] 2.1 `HunkHeaderFormatter.swift`: `HunkHeaderFormatter: DiffHunkHeaderFormatting`, `tooltip(for:)`, the title table and the context clean-up of design 2.

## 3. Whitespace

- [ ] 3.1 `WorkspaceFiles+Diff.swift`: `pinnedNumstat(_:ignoresWhitespace:)` and `changeLineCounts(at:changes:ignoresWhitespace:)`, both defaulting to `false`; no other caller changes.
- [ ] 3.2 `DiffOptions.swift`: `WhitespaceOnlyChanges` (compare two numstat maps, `summary`, `banner(for:)`, `onlyWhitespace(_:)`, `decorations(for:)`) and `DiffOptions.hunkActionsNote`.

## 4. Tests (CI, macOS; the pure ones also on Linux)

- [ ] 4.1 `DiffReadingTests.swift`, expansion: 50-line gap up and down in steps; both ends meeting; a 25-line gap; directions of the first, middle and last gap; whole file equals the new file's lines in order; folding back equals the default rows, in unified and in split; no lines or no hunks; pruning after a refresh in which a hunk disappears and a gap shrinks; `gaps(of:)` agrees with the gap rows of `DiffRows.build` for one hunk, several, one at the start and one at the end.
- [ ] 4.2 `DiffReadingTests.swift`, headers: each row of the title table, the context clean-up (tabs, runs of spaces, control characters, more than 60 characters, exactly 60), counts that do not add up, the tooltip, and a row built with the formatter against the default.
- [ ] 4.3 `DiffReadingTests.swift`, whitespace: the counting scenarios (positive, only-whitespace file, never negative, a path only in `-w`), the summary wording, banners in the file header row in unified and split, `hunkActionsNote`.
- [ ] 4.4 `WorkspaceFilesDiffTests.swift`: argument lists of `pinnedDiff` and `pinnedNumstat` with and without `-w`; a sandbox repository with one indentation-only and one real change: `changeLineCounts` with and without the flag gives one hidden change, and the patch with `-w` has only the real one; the untracked file's counts do not change with the flag.
- [ ] 4.5 The existing `DiffRowsTests` and `WorkspaceFilesDiffTests` pass unchanged.

## 5. Checks on a Mac (recorded on the epic's list, #397)

- [ ] 5.1 Expand 20 lines up and down at a gap in a real diff, then the whole file, then fold back: the rows return to the default ones and the scroll anchor stays on the hunk.
- [ ] 5.2 Hunk titles in a Swift or Python file (git names a function) and in a plain-text file (git names none); the tooltip shows git's header.
- [ ] 5.3 Turn on ignoring whitespace on a reformatting change: the notice and the file banner show the counts, a file with only whitespace changes is named, hunk and line actions are disabled with the note, and file actions still work.

## 6. Docs and archive

- [ ] 6.1 Note the reading model in `docs/git-and-files-research.md` (the numstat comparison and why additions are enough).
- [ ] 6.2 Archive this change and merge the delta into `openspec/specs/diff-reading/spec.md`.
