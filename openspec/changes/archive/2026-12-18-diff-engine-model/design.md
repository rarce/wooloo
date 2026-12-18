## Context

Issue #386 (1a) of epic #385; the epic body (decisions D1–D13) is the design of the whole. This document fixes what 1a decides for the issues that follow: the file split, the types the seams are made of, and the pbxproj ids reserved for every file the epic plans. The goal is that #388 (1b), #390 (3), #392 (2b), #394 (4) and dev-2's issues (#387 and the staging core, reading, notes and accessibility issues) edit mostly different files.

The model files are Foundation-only (no AppKit, SwiftUI, CodeEdit or tree-sitter import), so they can be compiled and tested in a `swift:6.2` Docker package on a host without Xcode. CI on macOS still runs the same tests.

## Decisions

### 1. The model reads bytes (D2)

`ParsedDiff.init(_ patch: Data)` is the primary initializer; `ParsedDiff(String)` stays and uses the string's UTF-8 bytes. The parser splits on LF (0x0A) only, and splits a patch into files at each line that begins `diff --git `.

- `DiffFile.headerRaw: Data`: the bytes from `diff --git` up to the first `@@`, for exporting a patch.
- `DiffHunk.raw: Data`: from the `@@` line through the last body line, with terminators exactly as in the patch, including `\r`, a BOM at the start of a line, and a `\ No newline at end of file` line.
- `DiffLine.rawRange: Range<Int>`: the line's bytes inside `DiffHunk.raw`, terminator included, so a selection of lines can be rebuilt from bytes later (`HunkSelection`, #2a).
- `DiffLine.text` is unchanged (CR dropped, decoded as UTF-8), so views and the highlighter do not change.
- **UTF-8 is judged per file, never per patch.** Each file's bytes (header and hunks) are validated on their own. A file that is not valid UTF-8 decodes with replacement characters, has `DiffFile.isLossless = false` and `DiffFile.note = "Not UTF-8: shown with replacement characters; actions unavailable"`, which the file header shows; the other files of the patch are untouched. `ParsedDiff.isLossless` is true only when every file is. Actions on lines and hunks (D2) require `isLossless`.
- **The string path.** The views and the document store carry patches as `String`. `WorkspaceFiles.patchText(_ data: Data) -> String` splits the bytes at `diff --git`, decodes each file, and for a file that was not UTF-8 inserts after its `diff --git` line the line `wooloo-note: not-utf8`, which no git version prints. Conditions, each with a test:
  - (a) only `patchText` emits it, and the parser reads it only in a file's extended header, after `diff --git` and before `---`, `+++`, `Binary files` or the first `@@`; anywhere else it is ordinary text (a note line, or a diff line inside a hunk);
  - (b) it never reaches `headerRaw` or `raw`, so no export (Copy Patch, reading F12, the staging core) contains it, and it is neither a note nor a diff line;
  - (c) bytes before the first `diff --git`, such as a commit line, pass through `patchText` unchanged;
  - (d) a valid file with a content line `+wooloo-note: not-utf8` shows it as a normal diff line and has no mark.
- **Quoted paths.** `core.quotePath=true` stays pinned (see 5): with `false` a name that is not UTF-8 would put raw bytes in the header and make its file lossy because of the name. Git then writes unusual paths in C-style quotes (`"a/caf\303\251.txt"`). `diffPath` unquotes them (octal escapes, `\t`, `\n`, `\"`, `\\`) to the exact name bytes, which `DiffFile` keeps (`oldPathBytes`, `newPathBytes`) and `DiffFileKey` is made of; `path` is their lossy text for display. This also fixes names that contain a tab or a quote today.

### 2. Stable ids and anchors (D1, D7, D9)

- `DiffFileKey`: the file's old and new paths, unquoted.
- `DiffHunkID`: file key, a 64-bit FNV-1a hash of the hunk's function context (the text after the closing `@@`), a newline, and the hunk's first changed line **with its `+` or `-` marker**, and an occurrence number among hunks of the same file with the same hash. FNV-1a, not `Hasher`, so ids are the same on every run. A hunk added or removed above does not change the ids below it; two identical hunks get distinct ids by their occurrence number (a named test).
- `DiffLineID`: hunk id and the line's ordinal in the hunk; or, for context revealed from a gap, the file key and the old and new line numbers. It does not depend on the display mode.
- `DiffRowID`: the file key, the kind of row and an optional hunk id. Kinds: `fileHeader`, `hunkHeader`, `gap(position)`, `placeholder` (these have no hunk id except `hunkHeader`), `line(DiffLineID)`, and `pair(old: DiffLineID?, new: DiffLineID?)` for a split row (a context line pairs with itself). In unified mode a line's row id wraps its line id, so the same lines have the same ids in both modes; decorations, selection and anchors use line ids.
- `DiffAnchor`: file key, side (old or new), line number, the line's text, and up to two lines of text before it. `DiffAnchor.resolve(in:)` returns the line it now names: the same number and text; else the nearest line with the same text and the same preceding lines; else the nearest with the same text; else nil. It is pure, and #390 (scroll anchor) and #5 (notes) use it.

### 3. Row builder inputs (D1, D11, F8)

`DiffRows.build(_ diff: ParsedDiff, mode: DiffDisplayMode, inputs: DiffRowInputs) -> [DiffRowItem]` where `DiffRowItem` is an id, a `DiffRow` and the decoration that matches it, if any. `DiffRowInputs` is `{ expansion: DiffExpansion, options: DiffOptions, headers: any DiffHunkHeaderFormatting, decorations: DiffRowDecorations }`, all with defaults that give today's rows.

- `DiffExpansion`: for each gap (before a hunk, or the end of the file) how many lines are revealed from its top and from its bottom. Revealing all is the existing "Show N unchanged lines". A partly revealed gap leaves a gap row with the count still hidden. #6a adds the 20-line steps in `DiffExpansion+Steps.swift`; 1a only defines the value and the builder's handling of it.
- `DiffOptions`: `ignoresWhitespace = false` and `contextLines = 3`, with `gitArguments` (`--unified=<contextLines>`, 3 by default, plus `-w` when whitespace is ignored). `WorkspaceFiles+Diff` appends them to every diff command. #6a turns the options on. `allowsHunkActions` is false while whitespace is ignored (D11).
- `DiffHunkHeaderFormatting`: `title(for:in:) -> String`, defaulting to the raw `@@` line. #6a supplies `HunkHeaderFormatter`.
- `DiffRowDecorations` (`DiffRowDecorations.swift`, Foundation-only): per file `viewed`, `struckOut` and an optional `banner`; per hunk `staged` as none, partial or full; per line a note count and an `outdated` flag. Keyed by `DiffFileKey`, `DiffHunkID` and `DiffLineID`. #388's table renders whatever it is given; #390, #5 and #6a only produce values. The default has none.
- `ParsedDiff.rows(_:expanded:)` stays as a thin wrapper over `DiffRows.build` for the existing SwiftUI view, so the view does not change in 1a.
- Gap identity moves from file and hunk indexes to `DiffRowID`; the view's `expanded: Set<DiffGap>` is mapped to a `DiffExpansion` at the call.

### 4. Selection and actions (D1, D2)

- `DiffSelection` (pure, over the built rows): an anchor and a head line, replaced by a click, extended by shift-click, drag or arrow keys, cleared; it only covers lines of one file and moves across hunks; `selectedLines(in:)` and `touchedHunks(in:)` list what is selected. A range covers every line between anchor and head **in patch order**, so in split mode it covers both sides' lines (removed and added) of the rows between them. A click on the left side of a split row picks the row's old-side line, on the right side its new-side line; on a side with no line it picks the row's other line; a context line is both. #388 wires gestures to it and #392 and #5 use it.
- `DiffActions` (protocol) with `DiffAction` (`stage`, `unstage`, `discard`, `addNote`, `openAtLine`, `markViewed`), `DiffTarget` (a file, a hunk, selected lines) and `DiffActionAvailability` (`available`, or `unavailable(reason)`). `NoDiffActions` makes everything unavailable without a reason. `WorkspaceDiffView` takes one (default `NoDiffActions`) and ignores it in 1a; #388 puts it in the environment of the table.

### 5. `WorkspaceFiles+Diff.swift` (D12, D7, D2)

Moved out of `WorkspaceFiles+Git.swift` unchanged in behavior (the move commits are already in the PR): `diff`, `comparisonPatch`, `untrackedPatch`, `diffSides`, `commitDiff`, `changeLineCounts`, and `blob`. Then:

- **The patch format is pinned (M1).** A helper builds every repository diff command: `-c diff.suppressBlankEmpty=false -c diff.noprefix=false -c diff.mnemonicPrefix=false -c diff.relative=false -c core.quotePath=true` before `diff` or `diff-tree`, and `--no-color --src-prefix=a/ --dst-prefix=b/` and `DiffOptions.gitArguments` (`--unified=<contextLines>`, 3 by default, so #6a's context option still works) after it. The last is an addition to the list so a `diff.context` setting cannot change hunks either. `--relative` of `changeLineCounts` stays: it is a flag, which wins over `-c diff.relative`. The `--no-index` diffs (untracked line counts, Compare with Disk and Settings) take the same pins, since a global `diff.noprefix` would otherwise reach them. A test sets each of these in a sandbox repository's own config and compares the parsed bytes with the same repository without it.
- **Non-UTF-8 per file (M2).** `diff` and `commitDiff` read bytes and return `patchText(_:)`, which replaces `String(data:encoding:) ?? ""` and `String(decoding:)`. Nothing comes out empty and no message replaces the diff.
- **Renames from status (D12).** `diff(_:originalPath:at:)` passes `[originalPath, path]` as pathspecs and `-M` for the All and Staged patches when the Changes listing knows the original path (a staged rename). `onOpenDiff` carries `WorkspaceFileChange.originalPath` to `WorkspaceDocumentStore`, which already has `document.originalPath` for commits. `diffSides` takes the old side from `HEAD:./<originalPath>` for the HEAD-based scopes (All, Staged); for Unstaged the old side is the index at the new path (`:./<path>`) and the patch has no rename. A working-tree move that git has not staged stays an addition and a deletion (out of scope).
- **No optional locks (D7).** Every diff read passes `optionalLocks: false`. `git()` ignored it on a remote: it now adds `GIT_OPTIONAL_LOCKS=0` to the `env` words of the SSH command, as the batch script already does. Checked with git 2.43 in a scratch repository: `git status` honours the variable, but `git diff` still refreshes a stale index when it can, whatever the variable says; with `index.lock` held it skips the refresh silently and succeeds. So the variable is the same guard the other reads have, and the test asserts that a held lock does not break or delay a read and that every command carries the variable; it does not assert that the index is never rewritten. A read that must never touch the index would need `GIT_INDEX_FILE` on a copy, which is not worth it for 1a. #390 owns this: its live-update design weighs plumbing `git diff-files -p` / `git diff-index -p [--cached] HEAD`, which never refresh or write the index (a stat-dirty file then shows as a change with an empty patch, which is filtered out), against `GIT_INDEX_FILE` on a temporary copy.

### 6. Review seams (D10, D4)

- `ReviewCommand` (Foundation-only enum, raw value the palette action id, `title`, `group`) declares every command of the epic, so later issues only implement them: Open Review Changes, Review Worktree…; scopes Unstaged, Staged, All and Branch; next and previous change and file; stage and next, unstage and next, discard (hunk or lines); stage, unstage and discard file, stage all viewed; mark viewed and next file; add note, send notes, show notes; expand and collapse context, expand and collapse all files; unified or split, wrap lines, ignore whitespace; open at line; copy lines, old side, new side and patch; find in review; refresh; Commit…. No key is assigned in 1a: the shortcut table is #394's, after it checks them against the menu, `HerdrShortcuts`, the terminals and the Spanish layout.
- A `Review` menu in `WoolooApp`, between Space and Pane (inserted before Pane), with one `item` per command in the groups above; `WoolooCommandItem.all` lists them in the palette with `requires: $0.requirement` (`ReviewCommand.requirement`: `.review` for a registered review view, `.openReview`, which reads `canOpenReview`, for Open Review Changes and Review Worktree…, so the issue that implements a command edits `ReviewCommand.swift` and not the palette). `WoolooCommandAvailability.reviewActions: Set<String>` is empty until a view registers, so every item is disabled and no key falls through.
- `typealias ReviewCommandTarget = PaletteCommandTarget<ReviewCommand>`, held by the window like the editor's and explorer's targets; `ContentCommands.perform` routes `review_*` actions to it and `availability` fills `reviewActions` from `isAvailable`.
- `WorkspaceDocumentKind.review` (icon `checklist`), handled in every switch over the kind, with no way to open it yet and no display; #390 gives it its view.
- The saved active document is an id (`activeDocument`), not a position, so skipping a document leaves the others and the active one as they were; if the skipped one was the active one, no tab is active, as for a missing backup. A test covers both.
- **A build that does not know a kind keeps the other tabs.** `WorkspaceSessionSnapshot.documents` decodes each element by reading its `kind` as a string first: an unknown kind skips that document; any other failure still fails the decode as it does now. This is in 1a so that a build without `.review` can open a session saved by one with it.

### 7. Ownership, so later issues do not collide

| Area | Owner after 1a |
|---|---|
| `DiffModel`, `DiffAnchors`, `DiffRows`, `DiffRowDecorations`, `DiffSelection`, `DiffActions`, `ReviewCommand` | read-only for everyone; a change needs a note in its issue |
| `DiffRowHeights`, `DiffCopy`, `DiffTableView`, `DiffTableHost`, `DiffRowViews`, `DiffFileSection` | #388, then 6b for `DiffRowViews` and `DiffPlaceholders` |
| `HunkSelection`, `WorkspaceFiles+GitStaging` | 2a |
| `DiffExpansion+Steps`, `HunkHeaderFormatter`, the argument builder of `WorkspaceFiles+Diff` | 6a |
| `Review*` model, scope, live updates, worktrees, `WorkspaceFiles+Review`, surface, file list | #390 |
| `ReviewActions`, `ReviewUndo` | #392 |
| `ReviewNoteModel`, `ReviewNoteFormat`, `ReviewNoteAnchors`, `ReviewNoteTray` | 5 |
| `ReviewNoteSanitizer` (Foundation: C0 and C1 control removal) | S; `ReviewNoteDelivery` (needs `HerdrStore`) uses it |
| `ReviewCommands`, `ReviewFind` (a Foundation search model over rows; it does not reuse the editor's document find), shortcut table | #394 |
| `WoolooApp`, `CommandPalette`, `ContentCommands`, pbxproj | each issue edits its own lines only; 1a puts every file in the project |

### 8. pbxproj ids

1a adds every planned file to the project once, as a one-line stub (`// Reserved for epic #385, issue N.`) unless it is real in 1a, so later issues replace a stub's contents and do not touch the project file. Ids are `C9000000000000000000D1xx`: the file reference is `xx` and its build file `xx + 0x80`. App sources are `01`–`2D`, test sources `50`–`63`. They do not meet the `CA` ids dev-2 uses. Files added after the first revision of this table take the next free number, so no earlier id changed.

#### App target

| File | Issue | Id (file ref) | Id (build file) | Foundation-only |
|---|---|---|---|---|
| `DiffModel.swift` (real in #386) | 1a | `C9000000000000000000D101` | `C9000000000000000000D181` | yes |
| `DiffAnchors.swift` (real in #386) | 1a | `C9000000000000000000D102` | `C9000000000000000000D182` | yes |
| `DiffRows.swift` (real in #386) | 1a | `C9000000000000000000D103` | `C9000000000000000000D183` | yes |
| `DiffExpansion.swift` (real in #386) | 1a | `C9000000000000000000D104` | `C9000000000000000000D184` | yes |
| `DiffOptions.swift` (real in #386) | 1a | `C9000000000000000000D105` | `C9000000000000000000D185` | yes |
| `DiffHunkHeader.swift` (real in #386) | 1a | `C9000000000000000000D106` | `C9000000000000000000D186` | yes |
| `DiffActions.swift` (real in #386) | 1a | `C9000000000000000000D107` | `C9000000000000000000D187` | yes |
| `DiffSelection.swift` (real in #386) | 1a | `C9000000000000000000D108` | `C9000000000000000000D188` | yes |
| `ReviewCommand.swift` (real in #386) | 1a | `C9000000000000000000D109` | `C9000000000000000000D189` | yes |
| `ParsedDiff+Syntax.swift` (real in #386) | 1a | `C9000000000000000000D10A` | `C9000000000000000000D18A` | no |
| `DiffHighlighter.swift` (real in #386) | 1a | `C9000000000000000000D10B` | `C9000000000000000000D18B` | no |
| `WorkspaceFiles+Diff.swift` (real in #386) | 1a | `C9000000000000000000D10C` | `C9000000000000000000D18C` | no |
| `DiffRowHeights.swift` (stub) | 1b | `C9000000000000000000D10D` | `C9000000000000000000D18D` | yes |
| `DiffCopy.swift` (stub) | 1b | `C9000000000000000000D10E` | `C9000000000000000000D18E` | yes |
| `DiffTableView.swift` (stub) | 1b | `C9000000000000000000D10F` | `C9000000000000000000D18F` | no |
| `DiffRowViews.swift` (stub) | 1b | `C9000000000000000000D110` | `C9000000000000000000D190` | no |
| `DiffFileSection.swift` (stub) | 1b | `C9000000000000000000D111` | `C9000000000000000000D191` | no |
| `DiffTableHost.swift` (stub) | 1b | `C9000000000000000000D112` | `C9000000000000000000D192` | no |
| `HunkSelection.swift` (stub) | 2a | `C9000000000000000000D113` | `C9000000000000000000D193` | yes |
| `WorkspaceFiles+GitStaging.swift` (stub) | 2a | `C9000000000000000000D114` | `C9000000000000000000D194` | no |
| `DiffExpansion+Steps.swift` (stub) | 6a | `C9000000000000000000D115` | `C9000000000000000000D195` | yes |
| `HunkHeaderFormatter.swift` (stub) | 6a | `C9000000000000000000D116` | `C9000000000000000000D196` | yes |
| `ReviewScope.swift` (stub) | 3 | `C9000000000000000000D117` | `C9000000000000000000D197` | yes |
| `ReviewModel.swift` (stub) | 3 | `C9000000000000000000D118` | `C9000000000000000000D198` | yes |
| `ReviewViewedKeys.swift` (stub) | 3 | `C9000000000000000000D119` | `C9000000000000000000D199` | yes |
| `ReviewUpdates.swift` (stub) | 3 | `C9000000000000000000D11A` | `C9000000000000000000D19A` | yes |
| `ReviewLiveUpdates.swift` (stub) | 3 | `C9000000000000000000D11B` | `C9000000000000000000D19B` | yes |
| `ReviewWorktrees.swift` (stub) | 3 | `C9000000000000000000D11C` | `C9000000000000000000D19C` | no |
| `WorkspaceFiles+Review.swift` (stub) | 3 | `C9000000000000000000D11D` | `C9000000000000000000D19D` | no |
| `ReviewSurfaceView.swift` (stub) | 3 | `C9000000000000000000D11E` | `C9000000000000000000D19E` | no |
| `ReviewFileList.swift` (stub) | 3 | `C9000000000000000000D11F` | `C9000000000000000000D19F` | no |
| `ReviewActions.swift` (stub) | 2b | `C9000000000000000000D120` | `C9000000000000000000D1A0` | no |
| `ReviewUndo.swift` (stub) | 2b | `C9000000000000000000D121` | `C9000000000000000000D1A1` | no |
| `ReviewNoteModel.swift` (stub) | 5 | `C9000000000000000000D122` | `C9000000000000000000D1A2` | yes |
| `ReviewNoteFormat.swift` (stub) | 5 | `C9000000000000000000D123` | `C9000000000000000000D1A3` | yes |
| `ReviewNoteAnchors.swift` (stub) | 5 | `C9000000000000000000D124` | `C9000000000000000000D1A4` | yes |
| `ReviewNoteDelivery.swift` (stub) | S | `C9000000000000000000D125` | `C9000000000000000000D1A5` | no |
| `ReviewNoteTray.swift` (stub) | 5 | `C9000000000000000000D126` | `C9000000000000000000D1A6` | no |
| `ReviewCommands.swift` (stub) | 4 | `C9000000000000000000D127` | `C9000000000000000000D1A7` | no |
| `DiffPlaceholders.swift` (stub) | 6b | `C9000000000000000000D128` | `C9000000000000000000D1A8` | no |
| `DiffWrap.swift` (stub) | 6b | `C9000000000000000000D129` | `C9000000000000000000D1A9` | yes |
| `DiffAccessibility.swift` (stub) | 7 | `C9000000000000000000D12A` | `C9000000000000000000D1AA` | no |
| `DiffRowDecorations.swift` (real in #386) | 1a | `C9000000000000000000D12B` | `C9000000000000000000D1AB` | yes |
| `ReviewFind.swift` (stub) | 4 | `C9000000000000000000D12C` | `C9000000000000000000D1AC` | yes |
| `ReviewNoteSanitizer.swift` (stub) | S | `C9000000000000000000D12D` | `C9000000000000000000D1AD` | yes |

#### Test target

| File | Issue | Id (file ref) | Id (build file) | Foundation-only |
|---|---|---|---|---|
| `DiffModelTests.swift` (real in #386) | 1a | `C9000000000000000000D150` | `C9000000000000000000D1D0` | no |
| `DiffRowsTests.swift` (real in #386) | 1a | `C9000000000000000000D151` | `C9000000000000000000D1D1` | no |
| `DiffSelectionTests.swift` (real in #386) | 1a | `C9000000000000000000D152` | `C9000000000000000000D1D2` | no |
| `ReviewCommandTests.swift` (real in #386) | 1a | `C9000000000000000000D153` | `C9000000000000000000D1D3` | no |
| `WorkspaceFilesDiffTests.swift` (real in #386) | 1a | `C9000000000000000000D154` | `C9000000000000000000D1D4` | no |
| `DiffRowHeightsTests.swift` (stub) | 1b | `C9000000000000000000D155` | `C9000000000000000000D1D5` | no |
| `DiffCopyTests.swift` (stub) | 1b | `C9000000000000000000D156` | `C9000000000000000000D1D6` | no |
| `DiffEngineBenchmarks.swift` (stub) | 1b | `C9000000000000000000D157` | `C9000000000000000000D1D7` | no |
| `HunkSelectionTests.swift` (stub) | 2a | `C9000000000000000000D158` | `C9000000000000000000D1D8` | no |
| `GitStagingTests.swift` (stub) | 2a | `C9000000000000000000D159` | `C9000000000000000000D1D9` | no |
| `DiffReadingTests.swift` (stub) | 6a | `C9000000000000000000D15A` | `C9000000000000000000D1DA` | no |
| `ReviewModelTests.swift` (stub) | 3 | `C9000000000000000000D15B` | `C9000000000000000000D1DB` | no |
| `ReviewLiveUpdatesTests.swift` (stub) | 3 | `C9000000000000000000D15C` | `C9000000000000000000D1DC` | no |
| `ReviewViewedTests.swift` (stub) | 3 | `C9000000000000000000D15D` | `C9000000000000000000D1DD` | no |
| `ReviewNotesTests.swift` (stub) | 5 | `C9000000000000000000D15E` | `C9000000000000000000D1DE` | no |
| `ReviewNoteDeliveryTests.swift` (stub) | S | `C9000000000000000000D15F` | `C9000000000000000000D1DF` | no |
| `ReviewKeyboardTests.swift` (stub) | 4 | `C9000000000000000000D160` | `C9000000000000000000D1E0` | no |
| `DiffAccessibilityTests.swift` (stub) | 7 | `C9000000000000000000D161` | `C9000000000000000000D1E1` | no |
| `ReviewActionsTests.swift` (stub) | 2b | `C9000000000000000000D162` | `C9000000000000000000D1E2` | no |
| `DiffWrapTests.swift` (stub) | 6b | `C9000000000000000000D163` | `C9000000000000000000D1E3` | no |

## Risks / Trade-offs

- `DiffSyntaxSpan` stores the capture as `captureCode`, an `Int8` (`CaptureName`'s raw value), so the model needs no editor import; `ParsedDiff+Syntax.swift` gives it back as `capture: CaptureName` and an `init(range:capture:)`, so the highlighter, the view and the existing tests do not change.
- Moving code and changing it in one PR is hard to review: the moves are separate commits, with `git diff --color-moved` expected to show no other change in them.
- Stubs add compile units that do nothing until their issue. The cost is small and later issues no longer conflict in the pbxproj.
- A stable hunk id derived from content can collide when two hunks of a file start with the same change; the occurrence number keeps them distinct, in file order. It is not stable if the hunk above is changed into one with the same text: then the ids swap, which only moves a selection or a note's anchor, and anchors resolve by text.
- The pins change the argument lists of every diff command, which `WorkspaceFilesRemoteTests` and the fake-`ssh` tests may match on; they are updated in the same commit.
