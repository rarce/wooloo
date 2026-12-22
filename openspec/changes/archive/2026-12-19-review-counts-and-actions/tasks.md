## 1. Actions

- [x] 1.1 `DiffActions.offersButton(_:for:)`, false for stage, unstage and discard in All and Branch; `DiffTableView.actionItems` leaves those buttons out. _Tests: ReviewActionsTests: no button but a reason in the read-only scopes, buttons in Unstaged and Staged, Add Note everywhere._
- [x] 1.2 The scope check comes before `isBusy`. _Tests: ReviewActionsTests: a busy review in Unstaged has no Unstage and says "Working…" for Stage._

## 2. Headers and context

- [x] 2.1 `DiffFileDecoration.listedAdditions`/`listedDeletions`, filled from `fileCounts` for a file without hunks; `shownCounts`; the header draws no counts when both are 0 and there are no hunks. _Tests: ParsedDiffTests._
- [x] 2.2 `DiffTableView.rawHeaders(of:)` built with `lineIndex`; `rawHeader(of:)` is a lookup. _Tests: ParsedDiffTests._
- [x] 2.3 `DiffExpansionControl.canCollapseAll`/`collapseAll`, used by `DiffTableController` when nothing is selected. _Tests: ReviewKeyboardTests._

## 3. Checks on a Mac

- [x] 3.1 In the test app: the binary file's header has no counts; the LFS pointer and the 10 MB file show the listing's counts; in All the headers show Add Note alone; after a discard the list and the header agree with `git diff --numstat`.
- [ ] 3.2 Collapse Context (⌃⌘←) after "Show N unchanged lines" with the window in front. It is a keyed command and needs the table's keyboard, which background clicks do not give; tracked in #435.

## 4. Docs and archive

- [x] 4.1 `docs/diff-review.md`: the buttons in read-only scopes and the header counts.
- [x] 4.2 Archive this change and merge the delta into `openspec/specs/change-review/spec.md`.
