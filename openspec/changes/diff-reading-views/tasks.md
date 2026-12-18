## 1. Pure rules (Foundation only, also tested on Linux)

- [ ] 1.1 `DiffReadingViews.swift`: `DiffDisplayMode.effective(preferred:width:)` with `DiffDisplayMode.sideBySideMinimumWidth = 900`; `DiffFilePlaceholder.banner(for: DiffFile) -> String?` (binary, LFS pointer, submodule with `abc1234 → def5678`, from the parsed patch) and `DiffFilePlaceholder.tooLarge(bytes:)`, using the strings of `ReviewFileKind.banner(detail:)` so the review and the tab read the same.
- [ ] 1.2 `DiffRowInputs.showsFileHeaders` (default true) and `DiffRows.build` leaving the `.file` rows out when it is false.
- [ ] 1.3 `DiffRowHeights.widest()` split-aware: the widest side in cells, so an unwrapped Split has one sideways extent for both sides.

## 2. Table and hosts

- [ ] 2.1 `DiffTableView.applyColumnWidth` for an unwrapped Split (`2 × (sideTextX + widest × cell + trailing) + separator`), and the row view drawing each side at half of the row. Both sides scroll as one.
- [ ] 2.2 `DiffTableHost` passes the scroll view's frame width (not the clip view's, design 2) to `DiffDisplayMode.effective`; the rows and the refresh key use the effective mode; a change of the effective mode keeps the scroll anchor. A one-line hint ("Narrow view: shown as Unified") in the owner's header, from a `onEffectiveMode` callback.
- [ ] 2.3 Every host passes `wraps` from `EditorLineWrapping` (review, file tab, commit, Compare with Disk, Settings preview); the review's `wraps || mode == .split` and `WorkspaceDiffView`'s `mode == .split` go.
- [ ] 2.4 Compare with Disk: `showsFileHeaders: false`; the caption under the sheet's heading stays, the duplicate row goes; `pathOverride` and `showsFileStatus` are no longer needed there and are removed if nothing else uses them.
- [ ] 2.5 Emphasis: `WoolooTheme.diffEmphasisAlpha(_ kind:)` chooses, per theme and kind, the highest alpha in 0.35…0.15 (step 0.05) at which the text colour and each syntax colour keep the contrast of design 4; `DiffPalette` reads it.
- [ ] 2.6 Placeholders in a file tab: `WorkspaceDiffView` puts `DiffFilePlaceholder.banner` in the file header's `decorations`.
- [ ] 2.7 Typed over-limit outcome: `WorkspaceFileError.outputTooLarge` (description "Output is too large", unchanged), thrown at the two sites; the three `catch` clauses in `WorkspaceFiles.swift`, `CrewClaudeAvailability` and the review's `message.contains("too large")` use the case; `WorkspaceDocumentStore` turns it into the document's placeholder for `.change` and commit documents, and any other error stays the error banner. No code matches the message text for this.

## 3. Tests (CI, macOS; the pure ones also on Linux)

- [ ] 3.1 `effective`: Split at 899.5 → Unified, at 900 → Split, Unified never changes, the preference value is untouched; a width of 0 (not laid out yet) is the preference.
- [ ] 3.2 `DiffRows.build` with `showsFileHeaders = false`: no `.file` row, the rows of the hunks are the same ones, both modes; the review's default is unchanged.
- [ ] 3.3 `DiffRowHeights.widest()` for a split table: both sides counted; the unwrapped split extent is the same for every row.
- [ ] 3.4 Emphasis contrast in `WoolooThemeTests`, over `WoolooTheme.all`, both kinds, the text colour and the six syntax colours: ≥ 3:1 on the emphasised fill, and ≥ 4.5:1 wherever the colour has 4.5:1 on the plain line background; and the alpha is never below 0.15.
- [ ] 3.5b Over-limit: a read over `maximumDiffBytes` (local, and through the fake `ssh`) throws `.outputTooLarge`, its description is still "Output is too large"; the review marks the file `.tooLarge` from the case; a `.change` document over the limit has the placeholder and no error; a failure whose text merely contains "too large" is an error, in the review and in the tab.
- [ ] 3.5c No oscillation: the table laid out at 899 and 901 with content that shows and hides a legacy scroller has the same effective mode at each width.
- [ ] 3.5 Placeholders: the banner of a binary patch (`Binary files a/x and b/x differ`, `GIT binary patch`), an LFS pointer patch (the same fixture as `ReviewReadParsing.isLFSPointer`), a submodule patch (`Subproject commit` pairs), a text patch (nil), and the same strings as `ReviewFileKind`.
- [ ] 3.6 View snapshots (`ViewSnapshotTests`, local only): Unified and Split, wrapped and not, a narrow Split shown as Unified, Compare with Disk with one header.

## 4. Checks on a Mac (recorded on the epic's list, #397)

- [ ] 4.1 Screenshots with and without wrap in Unified and Split, in the review, a file tab and Compare with Disk.
- [ ] 4.2 Narrow the window across 900 pt in a Split review: it switches to Unified and back with the scroll position kept, and Split in the picker stays selected.
- [ ] 4.3 Word emphasis in each included theme with syntax colours on a changed line (a keyword, a string and a comment edited), looked at, not only measured.
- [ ] 4.4 A binary file, a Git LFS pointer, a submodule bump and a very large file opened from Changes and from a commit: the placeholder, no raw git text.

## 5. Docs and archive

- [ ] 5.1 `docs/perf/README.md`: the unwrapped Split's extent and the effective-mode switch are rebuilds of the rows, and the diff benchmark's 10 000-row Split case covers them (measure and note, no new budget unless it regresses).
- [ ] 5.2 Archive this change and merge the delta into `openspec/specs/diff-reading/spec.md`.
