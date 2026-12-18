## Context

Issue #386 (1a) of epic #385; the epic body (decisions D1–D13) is the design of the whole. This document fixes what 1a decides for the issues that follow: the file split, the types the seams are made of, and the pbxproj ids reserved for every file the epic plans. The goal is that #388 (1b), #390 (3), #392 (2b), #394 (4) and dev-2's issues (#387 and the staging core, reading, notes and accessibility issues) edit mostly different files.

The model files are Foundation-only (no AppKit, SwiftUI, CodeEdit or tree-sitter import), so they can be compiled and tested in a `swift:6.2` Docker package on a host without Xcode. CI on macOS still runs the same tests.

## Decisions

### 1. The model reads bytes (D2)

`ParsedDiff.init(_ patch: Data)` is the primary initializer; `ParsedDiff(String)` stays and uses the string's UTF-8 bytes. The parser splits on LF (0x0A) only.

- `DiffFile.headerRaw: Data`: the bytes from `diff --git` up to the first `@@`, for exporting a patch.
- `DiffHunk.raw: Data`: from the `@@` line through the last body line, with terminators exactly as in the patch, including `\r`, a BOM at the start of a line, and a `\ No newline at end of file` line.
- `DiffLine.rawRange: Range<Int>`: the line's bytes inside `DiffHunk.raw`, terminator included, so a selection of lines can be rebuilt from bytes later (`HunkSelection`, #2a).
- `DiffLine.text` is unchanged (CR dropped, decoded as UTF-8), so views and the highlighter do not change.
- A line that is not valid UTF-8 decodes with replacement characters and sets `ParsedDiff.isLossless = false`; callers that need bytes check it. `WorkspaceFiles` never hands the model such a patch (see 5).

### 2. Stable ids and anchors (D1, D7, D9)

- `DiffFileKey`: the file's old and new paths, as in the patch.
- `DiffHunkID`: file key, a 64-bit FNV-1a hash of the hunk's function context (the text after the closing `@@`) and its first changed line, and an occurrence number among hunks of the same file with the same hash. FNV-1a, not `Hasher`, so ids are the same on every run. A hunk added or removed above does not change the ids below it.
- `DiffRowID`: hunk id plus what the row is (`fileHeader`, `hunkHeader`, `line(ordinal)`, `gap(position)`, `placeholder`).
- `DiffAnchor`: file key, side (old or new), line number, the line's text, and up to two lines of text before it. `DiffAnchor.resolve(in:)` returns the line it now names: the same number and text; else the nearest line with the same text and the same preceding lines; else the nearest with the same text; else nil. It is pure, and #390 (scroll anchor) and #5 (notes) use it.

### 3. Row builder inputs (D1, D11, F8)

`DiffRows.build(_ diff: ParsedDiff, mode: DiffDisplayMode, inputs: DiffRowInputs) -> [DiffRowItem]` where `DiffRowItem` is an id and a `DiffRow`. `DiffRowInputs` is `{ expansion: DiffExpansion, options: DiffOptions, headers: any DiffHunkHeaderFormatting }`, all with defaults that give today's rows.

- `DiffExpansion`: for each gap (before a hunk, or the end of the file) how many lines are revealed from its top and from its bottom. Revealing all is the existing "Show N unchanged lines". A partly revealed gap leaves a gap row with the count still hidden. #6a adds the 20-line steps in `DiffExpansion+Steps.swift`; 1a only defines the value and the builder's handling of it.
- `DiffOptions`: `ignoresWhitespace = false` and `contextLines = 3`, with `gitArguments` (empty by default, `-w` and `-U<n>` otherwise). `WorkspaceFiles+Diff` appends them to every diff command. #6a turns them on. `allowsHunkActions` is false while whitespace is ignored (D11).
- `DiffHunkHeaderFormatting`: `title(for:in:) -> String`, defaulting to the raw `@@` line. #6a supplies `HunkHeaderFormatter`.
- `ParsedDiff.rows(_:expanded:)` stays as a thin wrapper over `DiffRows.build` for the existing SwiftUI view, so the view does not change in 1a.
- Gap identity moves from file and hunk indexes to `DiffRowID`; the view's `expanded: Set<DiffGap>` is mapped to a `DiffExpansion` at the call.

### 4. Selection and actions (D1, D2)

- `DiffSelection` (pure, over the built rows): an anchor and a head line, replaced by a click, extended by shift-click, drag or arrow keys, cleared; it only covers lines of one file and moves across hunks; `selectedLines(in:)` and `touchedHunks(in:)` list what is selected. #388 wires gestures to it and #392 and #5 use it.
- `DiffActions` (protocol) with `DiffAction` (`stage`, `unstage`, `discard`, `addNote`, `openAtLine`, `markViewed`), `DiffTarget` (a file, a hunk, selected lines) and `DiffActionAvailability` (`available`, or `unavailable(reason)`). `NoDiffActions` makes everything unavailable without a reason. `WorkspaceDiffView` takes one (default `NoDiffActions`) and ignores it in 1a; #388 puts it in the environment of the table.

### 5. `WorkspaceFiles+Diff.swift` (D12, D7, D2)

Moved out of `WorkspaceFiles+Git.swift` unchanged in behavior: `diff`, `comparisonPatch`, `untrackedPatch`, `diffSides`, `commitDiff`, `changeLineCounts`, and the private `blob` helper (now internal, `gitBases` still uses it). A move-only commit comes first so the reviewer sees the diff of the moves as empty. Then three changes:

- **Non-UTF-8 patches say why.** `diff` decoded a patch with `String(data:encoding:) ?? ""`, which came out empty and the tab said "No text diff available". `patchText(_ data: Data, path:)` returns the patch when it is valid UTF-8 and otherwise a message ("<path> isn't UTF-8 text, so wooloo can't show its diff. Open the file or use git in a terminal."), which the existing view already shows when a patch has no files. `commitDiff` uses it too instead of replacing bytes with U+FFFD.
- **Renames from status (D12).** `diff(_:originalPath:at:)` passes `[originalPath, path]` as pathspecs and `-M` when the Changes listing knows the original path (a staged rename). `onOpenDiff` carries `WorkspaceFileChange.originalPath` to `WorkspaceDocumentStore`, which already has `document.originalPath` for commits. `diffSides` uses `HEAD:./<originalPath>` for the old side of a rename. A working-tree move that git has not staged stays an addition and a deletion (out of scope).
- **No optional locks (D7).** Every diff read passes `optionalLocks: false`. `git()` ignored it on a remote: it now adds `GIT_OPTIONAL_LOCKS=0` to the `env` words of the SSH command, as the batch script already does. `comparisonPatch` runs a diff of temporary files, takes no repository lock, and is left alone.

### 6. Review seams (D10, D4)

- `ReviewCommand` (Foundation-only enum, raw value the palette action id, `title`, `group`): next and previous change and file, stage and next, unstage and next, discard, mark viewed and next file, add note, expand and collapse context, open at line, find in review, and the copy commands (lines, old side, new side, patch). No key is assigned in 1a: the shortcut table is #394's, after it checks them against the menu, `HerdrShortcuts`, the terminals and the Spanish layout.
- A `Review` menu in `WoolooApp`, after Pane, with one `item` per command; `WoolooCommandItem.all` lists them in the palette with `requires: .reviewAction`. `WoolooCommandAvailability.reviewActions: Set<String>` is empty until a view registers, so every item is disabled and no key falls through.
- `typealias ReviewCommandTarget = PaletteCommandTarget<ReviewCommand>`, held by the window like the editor's and explorer's targets; `ContentCommands.perform` routes `review_*` actions to it and `availability` fills `reviewActions` from `isAvailable`.
- `WorkspaceDocumentKind.review` (icon `checklist`), handled in every switch over the kind, with no way to open it yet and no display; #390 gives it its view.

### 7. Ownership, so later issues do not collide

| Area | Owner after 1a |
|---|---|
| `DiffModel`, `DiffAnchors`, `DiffRows`, `DiffSelection`, `DiffActions`, `ReviewCommand` | read-only for everyone; a change needs a note in its issue |
| `DiffRowHeights`, `DiffCopy`, `DiffTableView`, `DiffTableHost`, `DiffRowViews`, `DiffFileSection` | #388, then 6b for `DiffRowViews` and `DiffPlaceholders` |
| `HunkSelection`, `WorkspaceFiles+GitStaging` | 2a |
| `DiffExpansion+Steps`, `HunkHeaderFormatter`, the argument builder of `WorkspaceFiles+Diff` | 6a |
| `Review*` model, scope, live updates, worktrees, `WorkspaceFiles+Review`, surface, file list | #390 |
| `ReviewActions`, `ReviewUndo` | #392 |
| `ReviewNote*` | 5 and S |
| `ReviewCommands`, shortcut table | #394 |
| `WoolooApp`, `CommandPalette`, `ContentCommands`, pbxproj | each issue edits its own lines only; 1a puts every file in the project |

### 8. pbxproj ids

1a adds every planned file to the project once, as a one-line stub (`// Reserved for epic #385, issue N.`) unless it is real in 1a, so later issues replace a stub's contents and do not touch the project file. Ids are `C9000000000000000000D1xx`: the file reference is `xx` and its build file `xx + 0x80`. App sources are `01`–`2A`, test sources `50`–`61`. They do not meet the `CA` ids dev-2 uses.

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
| `ReviewNoteDelivery.swift` (stub) | S | `C9000000000000000000D125` | `C9000000000000000000D1A5` | yes |
| `ReviewNoteTray.swift` (stub) | 5 | `C9000000000000000000D126` | `C9000000000000000000D1A6` | no |
| `ReviewCommands.swift` (stub) | 4 | `C9000000000000000000D127` | `C9000000000000000000D1A7` | no |
| `DiffPlaceholders.swift` (stub) | 6b | `C9000000000000000000D128` | `C9000000000000000000D1A8` | no |
| `DiffWrap.swift` (stub) | 6b | `C9000000000000000000D129` | `C9000000000000000000D1A9` | yes |
| `DiffAccessibility.swift` (stub) | 7 | `C9000000000000000000D12A` | `C9000000000000000000D1AA` | no |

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

## Risks / Trade-offs

- `DiffSyntaxSpan.capture` becomes a `String` (the capture name) so the model needs no editor import; `DiffHighlighterTests` compare names and so are unaffected, and the editor-facing files convert with `CaptureName.fromString`.
- Moving code and changing it in one PR is hard to review: the moves are separate commits, with `git diff --color-moved` expected to show no other change in them.
- Stubs add compile units that do nothing until their issue. The cost is small and later issues no longer conflict in the pbxproj.
- A stable hunk id derived from content can collide when two hunks of a file start with the same change; the occurrence number keeps them distinct, in file order.
