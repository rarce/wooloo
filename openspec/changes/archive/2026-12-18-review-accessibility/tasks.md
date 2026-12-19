## 1. Pure rules (Foundation only, also tested on Linux)

- [x] 1.1 `DiffAccessibility.swift`: `DiffAccessibilityModel.RotorKind` (`files`, `changes`, `changedLines`), `RotorItem` (a row, or a stand-in for a collapsed or not-loaded file with the listing's counts), `rotorItems(_:items:diff:absent:)`, `step(_:from:forward:)` and the label filter, as in design 1.
- [x] 1.2 `DiffRowActionSpecs.specs(for:viewed:)` and `DiffRowActionSpec` (kinds `.action(DiffAction, DiffTarget)` and `.markViewed(DiffFileKey)`) as in design 2: no Add Note on a file, the viewed action only with viewed state, named for what it will do.
- [x] 1.3 `DiffRowLabels.hunkLabel`: position, ranges and counts (design 3); the existing tests of the old wording change with it.
- [x] 1.4 `ReviewFileRowLabel.label(...)` and `viewedActionName(viewed:)` (design 5).
- [x] 1.5 `DiffSelectionOrigin` (`person`, `review`, `assistive`) and its rules: posts focus, drops a pending "and Next" (design 4), as a pure table.

## 2. Table and surface (after #394 is on the epic and merged in)

- [x] 2.1 The table registers the three rotors (`accessibilityCustomRotors` on `DiffNSTable`); the search delegate maps the current element to a row index through `rowIdentity` (or its remembered last index), steps, scrolls, runs `layoutSubtreeIfNeeded`, makes the row view and returns it with the item's label; the filter text narrows by label. A result selects its target with the origin `.assistive` (a hunk's changed range, a line, a file's first change; a stand-in only its header, and a not-loaded one asks the review to read its patch).
- [x] 2.2 `DiffTableRowView` takes a closure for its custom actions; the table builds it for file and hunk header rows from the specs, filtered by `actions.availability`, each calling `onAction`; Mark Viewed calls the host's `onToggleViewed`, which only the review passes.
- [x] 2.3 The VoiceOver cursor follows a person's move to a hunk or a file (design 4): `select(hunk:byPerson: true)` and the jump commands post `focusedUIElementChanged` while VoiceOver is enabled, through the injectable `accessibilityPoster` and `isVoiceOverEnabled`; the `review` and `assistive` origins post nothing.
- [x] 2.4 `ReviewFileList` rows are one element with the label of 1.4 and the viewed toggle as an extra named action; the row's default action still selects and scrolls to the file.

## 3. Tests (CI, macOS; the pure ones also on Linux)

- [x] 3.1 `DiffAccessibilityTests` (Docker): `rotorItems` for each kind on a diff with several files, hunks, context-only hunks, a collapsed file and a not-loaded one, and a split diff (a pair row with one changed side counts); a stand-in carries the numstat counts and leaves them out when unknown; `step` forward and back, with no current row, at both ends and with a current row that is not in the list; **the search after file 1's last hunk returns file 2's stand-in, not nil**; the filter; the item labels name their file.
- [x] 3.2 `DiffAccessibilityTests` (Docker): `DiffRowActionSpecs` for a file header with a viewed state (viewed and not viewed: "Mark as not viewed" / "Mark as viewed") and without, a hunk header, a line, a gap: names, kinds and targets; no Add Note and no Mark Viewed in `DiffAction`.
- [x] 3.3 `DiffRowLabelsTests` (Docker): the hunk label (position, ranges, counts, a one-hunk file, a context-only hunk, **"no old lines" for a count of 0 and "old line 9" for one line**); `ReviewFileRowLabel` (directory, no directory, rename, struck, unknown counts, viewed).
- [x] 3.4 `DiffTableViewTests` (CI): the table has the three rotors with their names; the Changes rotor's search from no element returns the first hunk row and from a row the next one, scrolling an off-screen row into view; **a Changes search to hunk 3 leaves the selection on hunk 3's changed lines and posts nothing**; a Changed Lines result selects that line; a collapsed file's stand-in (and one whose patch is not read, and a collapsed file with no patch read) shows its header, clears the selection (⌘Y turns off, nothing is posted) and does not expand it or ask for its patch; two searches in the same turn land only the second and fire one patch request; the Changed Lines filter; a header row's custom actions are the available specs only, and performing one calls `onAction` with the right action and target; the viewed action calls the toggle.
- [x] 3.5 (CI) A session test: performing a hunk's custom action through the table's `onAction` reaches `ReviewSession.perform` and sets #394's `pendingAnnouncement` (no second announcement path).
- [x] 3.6 (CI) Focus posting with the injected poster and VoiceOver check: a person's next change with VoiceOver on posts once, for the new hunk's row; it posts nothing with VoiceOver off, with `byPerson: false`, on a refresh that restores the selection, and for an assistive selection.

## 4. Checks on a Mac (recorded on the epic's list, #397)

- [ ] 4.1 With VoiceOver on, open a review of several files and hunks: the rotor lists Files, Changes and Changed Lines; moving through Changes reads "a.txt, hunk 3 of 5, …, 1 added, 1 removed" and each step scrolls the hunk into view; a collapsed file and a file whose patch is not read yet appear as one stand-in each, and the search goes on past them. Then, in a review of about 50 files:
  1. VO-U on Changes, then Esc. The selection must not move; it is a failure if it moves to the last listed item or if patches are read in a burst (the metrics show the reads).
  2. VO-U, then pick a middle item. The selection must be that item's hunk.
  3. A row that was not scrolled to before VoiceOver is given the element is still found.
- [ ] 4.2 Stage a hunk with only VoiceOver: land on its header with the rotor, open the actions menu (VO-⌘-Space), choose "Stage Hunk", hear "Staged hunk 2 of 5 in a.txt; ⌘Z to undo"; undo and hear "Undid stage hunk". Do the same with Discard on a hunk (no prompt) and on a file (the sheet asks first) and with Mark as viewed (then "Mark as not viewed").
- [ ] 4.3 With VoiceOver on, press the next-change key: the VoiceOver cursor lands on the hunk header and reads it. **Does VoiceOver follow the posted row view?** If it does not, the table's `accessibilityFocusedUIElement` returns the selected row and this is checked again. With VoiceOver off, nothing changes. A background refresh and a rotor move never move the cursor a second time.
- [ ] 4.4 The file list reads one thing per file; VO-Space on a row still selects and scrolls to the file; "Mark as viewed" works from the actions menu.

## 5. Docs and archive

- [x] 5.1 `docs/` note on VoiceOver in the review (rotors, row actions), brief, in the review's existing doc if there is one.
- [x] 5.2 Archive this change and merge the delta into `openspec/specs/diff-engine/spec.md`.
