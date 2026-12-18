## 1. Moves (no behavior change)

- [ ] 1.1 Move the diff commands to `WorkspaceFiles+Diff.swift` (`diff`, `comparisonPatch`, `untrackedPatch`, `diffSides`, `commitDiff`, `changeLineCounts`, `blob` made internal); a move-only commit
- [ ] 1.2 Move `DiffHighlighter` and the syntax half of `ParsedDiff` (`withSides`, `attachSides`) to `DiffHighlighter.swift` and `ParsedDiff+Syntax.swift`; a move-only commit
- [ ] 1.3 Move `DiffDisplayMode` with the row code; `SyntaxPalette` stays with the view

## 2. Model (Foundation-only)

- [ ] 2.1 `DiffModel.swift`: byte parser, `headerRaw`, `raw`, `rawRange`, `isLossless`; `ParsedDiff(String)` kept; `DiffSyntaxSpan.capture` as the capture name
- [ ] 2.2 `DiffAnchors.swift`: `DiffFileKey`, `DiffHunkID` (FNV-1a), `DiffRowID`, `DiffAnchor` and `resolve(in:)`
- [ ] 2.3 `DiffRows.swift`, `DiffExpansion.swift`, `DiffOptions.swift`, `DiffHunkHeader.swift`: the builder with its inputs; `ParsedDiff.rows(_:expanded:)` becomes a wrapper; rows identical to today's for the default inputs
- [ ] 2.4 `DiffSelection.swift` and `DiffActions.swift`

## 3. `WorkspaceFiles+Diff` changes

- [ ] 3.1 `patchText`: a non-UTF-8 patch gives its reason, in `diff` and `commitDiff`
- [ ] 3.2 `diff(_:originalPath:at:)` with both pathspecs and `-M`; `onOpenDiff` and the document store carry `originalPath` for changes; `diffSides` uses it
- [ ] 3.3 `git()` adds `GIT_OPTIONAL_LOCKS=0` to the remote command when `optionalLocks` is false; every diff read passes `optionalLocks: false`
- [ ] 3.4 `DiffOptions.gitArguments` appended to the diff commands (empty by default)

## 4. Review seams

- [ ] 4.1 `ReviewCommand`, `WoolooCommandItem` entries, `WoolooCommandAvailability.reviewActions`, `ReviewCommandTarget` on the window, routing in `ContentCommands`
- [ ] 4.2 The Review menu in `WoolooApp`, every item disabled
- [ ] 4.3 `WorkspaceDocumentKind.review` in every switch, no opener
- [ ] 4.4 `WorkspaceDiffView` takes a `DiffActions` (default `NoDiffActions`) and ignores it

## 5. Project and tests

- [ ] 5.1 pbxproj: every file of the design's two tables, stubs for the ones not real here, ids as listed
- [ ] 5.2 Tests: `DiffModelTests`, `DiffRowsTests`, `DiffSelectionTests`, `ReviewCommandTests`, `WorkspaceFilesDiffTests`; `ParsedDiffTests` and `DiffHighlighterTests` unchanged and passing
- [ ] 5.3 Scratch check in `swift:6.2` Docker of the Foundation-only files and their tests
- [ ] 5.4 Docs: `docs/diff-review.md` gets a "Model and seams" section only if it exists by then; otherwise this change's design is the record (#385's closing issue writes the guide)

## 6. Archive

- [ ] 6.1 Last commit: move this change to `openspec/changes/archive/2026-12-18-diff-engine-model/` and add its delta to `openspec/specs/diff-engine/spec.md`
