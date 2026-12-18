## 1. Pure rules (Foundation only, also tested on Linux)

- [x] 1.1 `DiffWrap.swift` and `DiffPlaceholders.swift`: `DiffDisplayMode.effective(preferred:width:)` with `DiffDisplayMode.sideBySideMinimumWidth = 900`; `DiffFilePlaceholder.banner(for: DiffFile) -> String?` (binary, LFS pointer, submodule with `abc1234 → def5678`, from the parsed patch) and `DiffFilePlaceholder.tooLarge(_:)` with `sizeText(bytes:)`, using the strings of `ReviewFileKind.banner(detail:)` so the review and the tab read the same.
- [x] 1.2 `DiffRowInputs.showsFileHeaders` (default true) and `DiffRows.build` leaving the `.file` rows out when it is false.
- [x] 1.3 `DiffRowHeights.widest()` split-aware: the widest side in cells (it already visits both sides of a pair), and `DiffSplitLayout(viewport:offset:range:)` (the offset clamped to `0…range`, so a rubber band does not pull the gutters off): the half rects, the separator rect, each side's text origin and text clip, and `scrollRange(widestCells:maxDigits:viewport:metrics:)`.

## 2. Table and hosts

- [x] 2.1 Unwrapped Split (design 1): the column is `viewport + scrollRange`; `DiffLineView.draw`, `side(atX:)` and `lineID(at:)` read `DiffSplitLayout` with the row's visible rect and the clip's x; gutters, separator and empty-side fill follow the visible rect, texts are clipped to their half; `clipBoundsChanged` redraws the visible rows when the table is an unwrapped Split, and the clip view does not blit (`copiesOnScroll` is off there), so a fast sideways scroll cannot drag drawn gutters along.
- [x] 2.2 `DiffTableHost` passes the scroll view's frame width (not the clip view's, design 2) to `DiffDisplayMode.effective`; the rows and the refresh key use the effective mode; a change of the effective mode keeps the scroll anchor. A one-line hint ("Narrow: shown as Unified") in the owner's header, from a `onEffectiveMode` callback.
- [x] 2.3 Every host passes `wraps` from `EditorLineWrapping` (review, file tab, commit, Compare with Disk, Settings preview); the review's `wraps || mode == .split` and `WorkspaceDiffView`'s `mode == .split` go.
- [x] 2.4 Compare with Disk: `showsFileHeaders: false`; the caption under the sheet's heading stays, the duplicate row goes; `pathOverride` and `showsFileStatus` stay: the Settings comparison (a snapshot-sourced `WorkspaceDiffView`) still uses them.
- [x] 2.5 Emphasis (m1, m2): `WoolooTheme.diffEmphasis(_ kind:)` (a `DiffEmphasis`) chooses, per theme and kind, the highest alpha in 0.35…0.15 (step 0.05) at which the text colour and each syntax colour keep the contrast of design 4 and the fill stays visible against its line (≥ 1.1:1); the text colour is resolved under the theme's appearance with `performAsCurrentDrawingAppearance`; `DiffPalette` reads the alpha.
- [x] 2.6 Placeholders in a file tab: `WorkspaceDiffView` puts `DiffFilePlaceholder.banner` in the file header's `decorations`.
- [x] 2.8 The hint (m3): one "Narrow: shown as Unified" `Text` for every host, VoiceOver-readable, shown only while the effective mode differs. Release note (n1): "Wrap Lines now also governs diffs, Split included".
- [x] 2.9 `scripts/diff-bench.sh` (m4): an unwrapped Split case with a 10,000-cell line; `split-unwrapped-first-paint` and `split-unwrapped-hscroll-worst-frame` in `DiffEngineBenchmarks`, with the script's budgets; the numbers are recorded in `docs/perf/README.md` from the Mac (not measured on the Linux host).
- [x] 2.7 Typed over-limit outcome: `WorkspaceFileError.outputTooLarge` (description "Output is too large", unchanged), thrown at the two sites; the three `catch` clauses in `WorkspaceFiles.swift`, `CrewClaudeAvailability.run` (it gets the error: a `catch outputTooLarge` replaces its text compare) and the review's `message.contains("too large")` use the case; `WorkspaceDocumentStore` turns it into the document's placeholder for `.change` and commit documents, and any other error stays the error banner. No code matches the message text for this.

## 3. Tests (CI, macOS; the pure ones also on Linux)

- [x] 3.1 `effective`: Split at 899.5 → Unified, at 900 → Split, Unified never changes, the preference value is untouched; a width of 0 (not laid out yet) is the preference.
- [x] 3.2 `DiffRows.build` with `showsFileHeaders = false`: no `.file` row, the rows of the hunks are the same ones, both modes; the review's default is unchanged.
- [x] 3.3 `DiffRowHeights.widest()` for a split table: both sides counted. **`DiffSplitLayout`** (pure): for a viewport and an offset the halves are `[o, o+half]`, the separator at `o+half`, the new half `[o+half+sep, o+V]`; the text origins are the same for every offset, the text clips are the halves' text areas and move with `o`; at `o = 0` the geometry is exactly today's `bounds.width / 2` one; `scrollRange` is 0 when every line fits, and for a 400-cell line in a 1,000 pt viewport it is the line's overflow, not twice it (M1's case); `side(atX:)` agrees with the layout at several offsets.
- [x] 3.4 Emphasis contrast in `WoolooThemeTests`, over `WoolooTheme.all`, both kinds, the text colour (resolved under the theme's appearance) and the six syntax colours: ≥ 3:1 on the emphasised fill, and ≥ 4.5:1 wherever the colour has 4.5:1 on the plain line background; the fill is ≥ 1.1:1 against the line and its value is printed per theme; the alpha is never below 0.15. A theme that fails names itself and the colour.
- [x] 3.5b Over-limit (R2): a read over a small limit in a sandbox repository (local, and through the fake `ssh`) throws `.outputTooLarge` and its description is still "Output is too large"; a `.change` document opens on "Too large to show (N MB)" with no error; the review marks the file `.tooLarge` from the typed case; Crew's availability read still treats it as unavailable; a failure whose text merely contains "too large" is an error, in the review and in the tab.
- [x] 3.5c No oscillation (host test): `scrollerStyle = .legacy`, an autohiding table in a scroll view 905 pt wide whose Split overflows vertically and whose Unified fits; lay out three times; the effective mode is the same after each and `refresh` ran once. At 899 and 901 the modes are Unified and Split. A feedback loop fails on the refresh count, not only on the final state.
- [x] 3.5d Host inputs (R3): every host takes `wraps` from `DiffWrapping.wraps(option:mode:)` (tested: the option, in both modes, with no `|| mode == .split`); Compare with Disk's host sets `showsFileHeaders = false` (`WorkspaceDiskComparisonView.showsFileHeaders`) and a table built with it has no `.file` row. Not tested: that each SwiftUI host passes its `@AppStorage` value, which needs hosting the views; it is on the Mac list (4.1).
- [x] 3.5e Crossing 900 (R3): one rebuild, the scroll anchor and the selection kept, the stored `DiffDisplayMode` not written (the defaults suite is read back), and a width of 0 gives the preference.
- [x] 3.5 Placeholders: the banner of a binary patch (`Binary files a/x and b/x differ`, `GIT binary patch`), an LFS pointer patch (the same fixture as `ReviewReadParsing.isLFSPointer`), a submodule patch (`Subproject commit` pairs), a text patch (nil), and the same strings as `ReviewFileKind`.
- [ ] 3.6 View snapshots (`ViewSnapshotTests`, local only): Unified and Split, wrapped and not, a narrow Split shown as Unified, Compare with Disk with one header. **Not done:** they are recorded per macOS version on a Mac; moved to 4.5.

## 4. Checks on a Mac (recorded on the epic's list, #397)

- [ ] 4.1 Screenshots with and without wrap in Unified and Split, in the review, a file tab and Compare with Disk; and, in an unwrapped Split, a fast horizontal trackpad scroll and a rubber band at both ends with no gutter smearing and no gutters pulled off their edges.
- [ ] 4.2 Narrow the window across 900 pt in a Split review: it switches to Unified and back with the scroll position kept, and Split in the picker stays selected.
- [ ] 4.3 Word emphasis in each included theme with syntax colours on a changed line (a keyword, a string and a comment edited), looked at, not only measured.
- [ ] 4.4 A binary file, a Git LFS pointer, a submodule bump and a very large file opened from Changes and from a commit: the placeholder, no raw git text; for a too-large commit diff the header reads "<path> · Commit <short hash>", not a bare hash or an empty path.

- [ ] 4.5 Record the view snapshots of 3.6 (`TEST_RUNNER_WOOLOO_RECORD_SNAPSHOTS=1`) and run `scripts/diff-bench.sh`, noting the unwrapped Split's numbers in `docs/perf/README.md`.

## 5. Docs and archive

- [x] 5.1 `docs/perf/README.md`: the unwrapped Split's benchmark cases and their budgets are described; the numbers are pending the Mac run (4.5).
- [x] 5.2 Archive this change and merge the delta into `openspec/specs/diff-reading/spec.md`.
