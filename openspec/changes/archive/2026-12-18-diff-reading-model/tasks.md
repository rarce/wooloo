## 1. Expansion steps

- [x] 1.1 `DiffExpansion+Steps.swift`: `stepSize`, `Direction`, `expand(_:direction:size:)`, `expandFile`, `collapse(gap)`, `collapse(file)`, `collapseAll`, `gaps(of:)` (key, size, position), `directions(of:in:)`, `isFullyExpanded`, `expansionUnavailable(for:)`, `pruned(from:to:)` (design 1).

## 2. Hunk header

- [x] 2.1 `HunkHeaderFormatter.swift`: `HunkHeaderFormatter: DiffHunkHeaderFormatting`, `tooltip(for:)`, the title table, the context clean-up (controls to a space, format characters as `\u{…}`, 60 Characters) and the raw-header fallback for counts that cannot be right (design 2).

## 3. Whitespace

- [x] 3.1 `WorkspaceFiles+Diff.swift`: `pinnedNumstat(_:ignoresWhitespace:)` and `changeLineCounts(at:changes:ignoresWhitespace:)`, both defaulting to `false`; no other caller changes.
- [x] 3.2 `DiffOptions.swift`: `WhitespaceOnlyChanges` (compare two numstat maps, `summary`, `banner(for:)`, `onlyWhitespace(_:)`, `decorations(for:)`), `DiffOptions.hunkActionsOffReason` and `hunkActionsNote`.
- [x] 3.3 The mark: `DiffModel.swift` reads `wooloo-note: ignores-whitespace` with the rules of the not-UTF-8 mark and exposes `DiffFile.ignoresWhitespace`; `WorkspaceFiles+Diff.swift` `patchText(_:options:)` (default `DiffOptions()`) writes it after the `diff --git` line of every file when `options.ignoresWhitespace`, and `diff` passes the `DiffOptions` that built the command, so the mark cannot drift from the arguments; `commitDiff` and `comparisonPatch` do not.
- [x] 3.4 The guard (#389 is in the epic, merged here): `stage`, `unstage` and `discard` in `WorkspaceFiles+GitStaging.swift` refuse a selection whose file has `ignoresWhitespace` with `GitStagingError.refused(DiffOptions.hunkActionsOffReason)`, before any process starts. It is the first check of `checkedBase`, which all three call.
- [x] 3.5 Carry-over from #390 (in the epic, merged here; the reviewer checks it in this change's delta): `ReviewPatchRead.text` uses `patchText(data, options: options)` and its `precondition(!options.ignoresWhitespace)` goes; the review's Ignore Whitespace header toggle and command come back; the "-w carries the mark" test for the review read is enabled; `DiffRefresh.merge` uses `DiffExpansion.pruned(from:to:)` and #390's local `pruned(to:)` goes.

- [x] 3.6 The notice in the review (the only view with Ignore Whitespace: `WorkspaceDiffView` shows a patch it is given and has no toggle): `WorkspaceFiles.reviewWhitespaceHidden(scope:revision:at:)` reads the scope's plain and `-w` numstat in one batch; `ReviewSession.whitespace` is refreshed after each list read and on toggling, only while whitespace is ignored (one extra numstat per refresh); the header shows `whitespace.summary` next to the toggle and each file's banner comes from `WhitespaceOnlyChanges.decorations(for:)` as the base of the session's decorations.

## 4. Tests (CI, macOS; the pure ones also on Linux)

- [x] 4.1 `DiffReadingTests.swift`, expansion: 50-line gap up and down in steps; both ends meeting and one more step changing nothing; a 25-line gap; directions of the first, middle and last gap; whole file equals the new file's lines in order; folding back equals the default rows, in unified and in split; no lines or no hunks; pruning after a refresh in which a hunk disappears and a gap shrinks, and the gap after the last hunk kept with the same last hunk and dropped with another; `gaps(of:)` agrees with the gap rows of `DiffRows.build` for one hunk, several, one at the start and one at the end.
- [x] 4.2 `DiffReadingTests.swift`, headers: each row of the title table; the context clean-up (tabs, runs of spaces, C0, DEL and C1 controls, exactly 60 and 61 Characters, an emoji and a combining accent at the cut, U+202E and a zero-width character); each of the counts that cannot be right, and a hunk with no lines, giving the raw header; the tooltip; a row built with the formatter against the default.
- [x] 4.3 `DiffReadingTests.swift`, whitespace: the counting scenarios (positive, only-whitespace file, never negative, a path only in `-w`, a CRLF-to-LF file), the summary wording, banners in the file header row in unified and split, `hunkActionsNote`.
- [x] 4.4 `WorkspaceFilesDiffTests.swift`: argument lists of `pinnedDiff` and `pinnedNumstat` with and without `-w`; a sandbox repository with one indentation-only and one real change: `changeLineCounts` with and without the flag gives one hidden change, and the patch with `-w` has only the real one; a file converted from CRLF to LF is hidden entirely; the untracked file's counts do not change with the flag; `diff` with `-w` marks each file and without it none; `commitDiff` never marks.
- [x] 4.5 `DiffModelTests.swift`: the mark's rules (where it is read, a content line that looks like it, both marks, not in `headerRaw` or `raw`).
- [x] 4.6 `GitStagingTests.swift`, after 3.4 (`testActionsRefuseAPatchReadWithIgnoreWhitespace`; without the guard `discard` changes the work tree and `unstage` reports a changed index): `stage`, `unstage` and `discard` of a `-w` patch of `  b`→`b` plus `d`→`D` are refused with the reason, and the index, the work tree and the directory are unchanged; the same changes read without `-w` work.
- [x] 4.8 `WorkspaceFilesReviewTests.swift` and `ReviewSurfaceTests.swift`: a review read with `-w` decodes marked in every file and without it unmarked; a patch read by `reviewPatches` with `-w` is refused by staging; `toggleIgnoreWhitespace` reads the patches again, marked and then unmarked.
- [x] 4.9 `WorkspaceFilesReviewTests.swift` (`reviewWhitespaceHidden` per scope with real git: unstaged, staged, all; an indentation-only file named) and `ReviewSurfaceTests.swift` (toggling on with an indentation-only file gives the summary, `onlyWhitespace` and the banner decoration; toggling off clears them).
- [ ] 4.7 (left for #397 unless CI runs it) The existing `DiffRowsTests`, `WorkspaceFilesDiffTests` and `GitStagingTests` pass unchanged.

## 5. Checks on a Mac (recorded on the epic's list, #397)

- [ ] 5.1 Expand 20 lines up and down at a gap in a real diff, then the whole file, then fold back: the rows return to the default ones and the scroll anchor stays on the hunk.
- [ ] 5.2 Hunk titles in a Swift or Python file (git names a function) and in a plain-text file (git names none); the tooltip shows git's header.
- [ ] 5.3 Turn on ignoring whitespace on a reformatting change: the notice and the file banner show the counts, a file with only whitespace changes is named, hunk and line actions are disabled with the note, and file actions still work.

## 6. Docs and archive

- [x] 6.1 Note the reading model in `docs/git-and-files-research.md` (the numstat comparison and why additions are enough; why a `-w` patch is marked).
- [x] 6.2 Archive this change and merge the delta into `openspec/specs/diff-reading/spec.md`.
