## 1. Moves (no behavior change)

- [x] 1.1 Move the diff commands to `WorkspaceFiles+Diff.swift` (`diff`, `comparisonPatch`, `untrackedPatch`, `diffSides`, `commitDiff`, `changeLineCounts`, `blob` made internal); a move-only commit (e5cc769)
- [x] 1.2 Move `DiffHighlighter` and the syntax half of `ParsedDiff` (`withSides`, `attachSides`) to `DiffHighlighter.swift` and `ParsedDiff+Syntax.swift`; a move-only commit (37078bc)
- [x] 1.3 Split `DiffModel.swift` and `DiffRows.swift` out of `WorkspaceDiffView.swift`, with `DiffDisplayMode`; `SyntaxPalette` stays with the view (3c7db88)

## 2. Model (Foundation-only)

- [ ] 2.1 `DiffModel.swift`: byte parser split at `diff --git`, `headerRaw`, `raw`, `rawRange`, per-file `isLossless` and note, unquoting of C-style paths; `ParsedDiff(String)` kept; `DiffSyntaxSpan.capture` as the capture name
- [ ] 2.2 `DiffAnchors.swift`: `DiffFileKey`, `DiffHunkID` (FNV-1a over the function context and the marked first changed line, plus occurrence), `DiffLineID`, `DiffRowID`, `DiffAnchor` and `resolve(in:)`
- [ ] 2.3 `DiffRows.swift`, `DiffExpansion.swift`, `DiffOptions.swift`, `DiffHunkHeader.swift`, `DiffRowDecorations.swift`: the builder with its inputs; `ParsedDiff.rows(_:expanded:)` becomes a wrapper; rows identical to today's for the default inputs
- [ ] 2.4 `DiffSelection.swift` and `DiffActions.swift`

## 3. `WorkspaceFiles+Diff` changes

- [ ] 3.0 One helper builds every diff command with the pinned `-c` and format flags (M1); the `--no-index` diffs take it too; tests set each hostile config
- [ ] 3.1 `patchText`: per-file decoding with the `wooloo-note: not-utf8` line, in `diff` and `commitDiff`; the file header shows the note; the four conditions (position, not exported, preamble passes, content line) each with a test
- [ ] 3.2 `diff(_:originalPath:at:)` with both pathspecs and `-M`; `onOpenDiff` and the document store carry `originalPath` for changes; `diffSides` uses it for All and Staged only
- [ ] 3.3 `git()` adds `GIT_OPTIONAL_LOCKS=0` to the remote command when `optionalLocks` is false; every diff read passes `optionalLocks: false`
- [ ] 3.4 `DiffOptions.gitArguments` (`--unified=<contextLines>`) appended to the diff commands

## 4. Review seams

- [ ] 4.1 `ReviewCommand` with every command of the epic, `WoolooCommandItem` entries, `WoolooCommandAvailability.reviewActions`, `ReviewCommandTarget` on the window, routing in `ContentCommands`
- [ ] 4.2 The Review menu in `WoolooApp`, every item disabled
- [ ] 4.3 `WorkspaceDocumentKind.review` in every switch, no opener; `WorkspaceSessionSnapshot` skips a document of an unknown kind and still fails on other damage
- [ ] 4.4 `WorkspaceDiffView` takes a `DiffActions` (default `NoDiffActions`) and ignores it

## 5. Project and tests

- [ ] 5.1 pbxproj: every file of the design's two tables, stubs for the ones not real here, ids as listed (the files moved so far are already in)
- [ ] 5.2 Tests: `DiffModelTests`, `DiffRowsTests`, `DiffSelectionTests`, `ReviewCommandTests`, `WorkspaceFilesDiffTests`, and the session test in `WorkspaceSessionPersistenceTests`; `ParsedDiffTests` and `DiffHighlighterTests` unchanged and passing
- [ ] 5.3 Scratch check in `swift:6.2` Docker of the Foundation-only files and their tests
- [ ] 5.4 Docs: `docs/diff-review.md` gets a "Model and seams" section only if it exists by then; otherwise this change's design is the record (#385's closing issue writes the guide)

## 6. Archive

- [ ] 6.1 Last commit: move this change to `openspec/changes/archive/<the merge date>-diff-engine-model/` (the date the PR is expected to merge, set when the PR is ready) and add its delta to `openspec/specs/diff-engine/spec.md`
