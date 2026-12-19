## 1. Header and list

- [x] 1.1 `ReviewPosition` and `DiffTableController.onTopRowChanged`; the header shows it, and the list follows it. _Tests: ReviewModelTests, ReviewKeyboardTests._
- [x] 1.2 The View Options menu (layout with the narrow hint, wrap, whitespace, file list, only not viewed).
- [x] 1.3 `ReviewFileListLayout`: the width is dragged and clamped; the list can be hidden. _Tests: ReviewModelTests._
- [x] 1.4 Theme colours in the list, the composer and `DiffPalette.selection`/`accent`.
- [x] 1.5 The viewed mark as a control in the file header. _Tests: ReviewCritiqueFixesTests._
- [x] 1.6 The "not viewed" filter (`showsOnlyNotViewed`, `listedFiles`), and the empty state. _Tests: ReviewKeyboardTests._

## 2. Notes, link and context

- [x] 2.1 `ReviewNoteAnchors.markers` drawn as a bar in the line's margin; the notes button always shows; Show Notes is always available. _Tests: ReviewNoteAnchorTests._
- [x] 2.2 "Open in Review Changes" in a change tab; `openReview(root:entering:line:)`; a reveal waits for the table. _Tests: ReviewCritiqueFixesTests._
- [x] 2.3 ↑ 20 and ↓ 20 in the separator (`DiffTableView.stepDirections`), and Fold in the file header (`contextRevealed`). _Tests: ParsedDiffTests, ReviewCritiqueFixesTests._

## 3. Checks on a Mac

- [x] 3.1 In the test app:
  - the position and the list follow a scroll;
  - the header's mark marks a file in the list too;
  - ↑ 20 opens 20 lines and Fold closes them;
  - the link from a change tab lands on its file.
- [ ] 3.2 The View Options menu, dragging the divider, and the filter with the window in front. Menus can't be opened from the background; tracked in #435.

## 4. Docs and archive

- [x] 4.1 `docs/diff-review.md`.
- [x] 4.2 Archive with sync.
