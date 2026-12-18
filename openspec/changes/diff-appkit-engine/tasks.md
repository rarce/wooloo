## 1. Pure model (Foundation-only, Docker-checked)

- [ ] 1.1 `DiffRowHeights.swift`: `DiffRowMetrics`, cell counting (reusing `DisplayColumns`' rules), the greedy fill and its ASCII fast path, split-row heights, prefix-sum offsets, the per-columns cache; `DiffRowHeightsTests`
- [ ] 1.2 `DiffCopy.swift`: lines, old side, new side and patch from a `ParsedDiff` and `[DiffLineID]`; `DiffCopyTests` (unified and split, CRLF, BOM, no newline, lossy file)
- [ ] 1.3 `DiffRowLabels.swift` and `DiffRowLabelsTests.swift` (new files, ids in the design)
- [ ] 1.4 `DiffRowInputs.collapsedFiles` and the collapsed-file rule in `DiffRows.build`; `DiffRowsTests`
- [ ] 1.5 `ParsedDiff.attachSides` per file (`withSides(file:old:new:…)`); `ParsedDiffTests`, `DiffHighlighterTests`, `EditorSyntaxTests` unchanged and passing

## 2. The table

- [ ] 2.1 `DiffTableView.swift`: scroll view and table, row reuse, heights and offsets from 1.1, the scroll anchor, no native selection
- [ ] 2.2 `DiffRowViews.swift`: header, gap and line row views; the drawing with full-width backgrounds and per-cluster cell placement; accessibility labels from 1.3
- [ ] 2.3 Selection: click, shift-click, drag with auto-scroll, split sides, keyboard; ⌘C and the row context menu; `DiffTableEffects` for the pasteboard
- [ ] 2.4 `DiffFileSection.swift`: collapsed state, lazy side loading through the `DiffSideProvider`
- [ ] 2.5 `DiffTableHost.swift` and `DiffTableController`: the inputs, the operations #390 binds to
- [ ] 2.6 `DiffTableViewTests` (new file with the project entry; offscreen table, controller, labels, read-only actions)

## 3. Hosts

- [ ] 3.1 `WorkspaceDiffView` draws through the host; same initializer, loading, syntax detection and `actions`; the SwiftUI row code is removed
- [ ] 3.2 Compare with Disk and the Settings comparison need no code change beyond 3.1; check their minimums and the resize grip
- [ ] 3.3 Snapshots: re-record `diff-*` and `compare-disk-*`, add `settings-compare`; keep the old and new images side by side in the PR description

## 4. Harness and docs

- [ ] 4.1 `DiffEngineBenchmarks.swift`, `scripts/diff-bench.sh`, `docs/perf/diff-baseline.jsonl`, a section in `docs/perf/README.md`
- [ ] 4.2 Scratch check in `swift:6.2` Docker of the Foundation-only files and their tests
- [ ] 4.3 CLAUDE.md: one line under UI on the diff engine and its files, only if #390 has not already added the review paragraph; otherwise the design is the record

## 5. Archive

- [ ] 5.1 Last commit: move this change to `openspec/changes/archive/<the day CI is green and the review is approved>-diff-appkit-engine/` and merge its deltas into `openspec/specs/diff-engine/spec.md` and `openspec/specs/settings-conflict-comparison/spec.md`

## Mac checks (the reviewer's list for the delivery)

1. The four re-recorded snapshots and the new `settings-compare` one against the old images: same rows, gutter, marker, padding and colours.
2. `scripts/diff-bench.sh`: model ≤ 30 ms, first paint ≤ 100 ms, no scroll frame > 16 ms, resize ≤ 50 ms for 10,000 wrapped rows; numbers in the report.
3. A paragraph of Japanese and one of Latin text at several widths: drawn rows equal computed rows; no cluster drawn off its cell.
4. Click, shift-click, drag across hunks and files, ⌘A, ⎋ and the arrows, in unified and split.
5. Copy each of the four kinds; paste the patch into a terminal and run `git apply --check` on it.
6. Narrow and widen the window while reading the middle of a large diff: the same row stays at the top.
7. VoiceOver reads rows as "Line 4 added: …", headers and gaps.
8. A long line in unified mode scrolled right: backgrounds reach both edges.
9. Settings conflict: open Compare, resize with the grip, change the text size.
10. A diff from Changes, from a commit, Compare with Disk, a Latin-1 file (header note) and a staged rename.
