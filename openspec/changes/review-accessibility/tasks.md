## 1. Pure rules (Foundation only, also tested on Linux)

- [ ] 1.1 `DiffAccessibility.swift`: `DiffAccessibilityModel.RotorKind` (`files`, `changes`, `changedLines`), `rotorRows(_:items:diff:)` and `step(_:from:forward:)` as in design 1.
- [ ] 1.2 `DiffRowActionSpecs.specs(for:)` and `DiffRowActionSpec` as in design 2, with names that end in the target ("Stage Hunk", "Mark Viewed").
- [ ] 1.3 `DiffRowLabels.hunkLabel`: position, ranges and counts (design 3); the existing tests of the old wording change with it.
- [ ] 1.4 `ReviewFileRowLabel.label(for:viewed:struck:)` (design 5).

## 2. Table and surface (after #394 is on the epic)

- [ ] 2.1 The table registers the three rotors (`accessibilityCustomRotors` on `DiffNSTable`); the search delegate maps the current element to a row index through `rowIdentity`, steps, makes and scrolls to the row and returns it with its label; the filter text narrows by label.
- [ ] 2.2 `DiffTableRowView` takes a closure for its custom actions; the table builds it for file and hunk header rows from the specs, filtered by `actions.availability`, each calling `onAction`.
- [ ] 2.3 The VoiceOver cursor follows a person's move to a hunk or a file (design 4): `select(hunk:byPerson: true)` and the jump commands, only while VoiceOver is enabled.
- [ ] 2.4 `ReviewFileList` rows are one element with the label of 1.4 and the viewed toggle as a named action.

## 3. Tests (CI, macOS; the pure ones also on Linux)

- [ ] 3.1 `DiffAccessibilityTests` (Docker): `rotorRows` for each kind on a diff with several files, hunks, context-only hunks and a split diff (a pair row with one changed side counts); `step` forward and back, with no current row, at both ends and with a current row that is not in the list; the filter.
- [ ] 3.2 `DiffAccessibilityTests` (Docker): `DiffRowActionSpecs` for a file header, a hunk header, a line, a gap; names and targets.
- [ ] 3.3 `DiffRowLabelsTests` (Docker): the hunk label (position, ranges, counts, a one-hunk file, a context-only hunk); `ReviewFileRowLabel` (directory, no directory, rename, struck, unknown counts, viewed).
- [ ] 3.4 `DiffTableViewTests` (CI): the table has the three rotors with their names; the Changes rotor's search from no element returns the first hunk row and from a row the next one, scrolling an off-screen row into view; the Changed Lines filter; a header row's custom actions are the available specs only, and performing one calls `onAction` with the right action and target.
- [ ] 3.5 (CI) A session test: performing a hunk's custom action through the table's `onAction` reaches `ReviewSession.perform` and sets #394's `pendingAnnouncement` (no second announcement path).

## 4. Checks on a Mac (recorded on the epic's list, #397)

- [ ] 4.1 With VoiceOver on, open a review of several files and hunks: the rotor lists Files, Changes and Changed Lines; moving through Changes reads "Hunk 3 of 5 in …, 1 added, 1 removed" and each step scrolls the hunk into view.
- [ ] 4.2 Stage a hunk with only VoiceOver: land on its header, open the actions menu (VO-⌘-Space), choose "Stage Hunk", hear "Staged hunk 2 of 5 in a.txt; ⌘Z to undo"; undo and hear "Undid stage hunk". Do the same with Discard on a file and Mark Viewed.
- [ ] 4.3 With VoiceOver on, press the next-change key: the VoiceOver cursor lands on the hunk header and reads it. With VoiceOver off, nothing changes. A background refresh never moves the cursor.
- [ ] 4.4 The file list reads one thing per file and "Mark as viewed" works from the actions menu.

## 5. Docs and archive

- [ ] 5.1 `docs/` note on VoiceOver in the review (rotors, row actions), brief, in the review's existing doc if there is one.
- [ ] 5.2 Archive this change and merge the delta into `openspec/specs/diff-engine/spec.md`.
