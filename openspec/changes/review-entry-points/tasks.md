## 1. Pure rules (Foundation only, also tested on Linux)

- [ ] 1.1 `ReviewEntry.availability(hasGit:changeCount:canOpen:)` with the three reasons of design 2, in that order. _Tests: ReviewEntryTests._
- [ ] 1.2 `ReviewEntry.scope(for:current:)` (design 5): staged-only on Unstaged → Staged; unstaged or untracked on Staged → Unstaged; All and Branch stay. _Tests: ReviewEntryTests._
- [ ] 1.3 `ReviewCommand.openReviewChanges.shortcut` = ⇧⌘R, and `needsTableKeyboard` only for the commands that need a review view. _Tests: ReviewCommandTests (the table, only Find among the keyed commands needs no table), ReviewShortcutsTests._

## 2. Wiring (CI, macOS)

- [ ] 2.1 `WorkspaceBrowserView`: the Review button in the Changes header (in the Modified filter's slot), `onOpenReview`; Changes rows: double click and Open → review revealed at the file, single click and Space unchanged, the context menu "Open in Review" (⏎) and "Open Diff in Tab". _Tests: the routing of an open (preview or not) is a pure function, tested._
- [ ] 2.2 `WorkspaceGitBar`: the Review button in the commit editor's row, with the same availability. _Tests: WorkspaceGitBarTests._
- [ ] 2.3 `ContentView` wires `onOpenReview` to `commands.openReview(root:)`; `ContentCommands.openReview(root:revealingChange:)` selects `ReviewEntry.scope` and requests the reveal. _Tests: ContentCommandsTests: opening a file of Changes opens the review of the worktree, reveals that file, selects Staged for a staged-only file._
- [ ] 2.4 ⇧⌘R in the Review menu and the palette (no new menu code: it follows `ReviewCommand.shortcut`), available with a terminal, an editor or the explorer focused. _Tests: ReviewShortcutsTests: no other command has it, it is not a Herdr default, the explorer's monitor lets it through, it is available in every focus state; ContentCommandsTests: the command opens the review._

## 3. Checks on a Mac (recorded on the epic's list, #397)

- [ ] 3.1 Review opens from the Changes header, from the Git bar and with ⇧⌘R (from a terminal, an editor tab and the explorer).
- [ ] 3.2 Double click and ⏎ on a file in Changes open the review at that file; a single click still previews the diff; "Open Diff in Tab" opens the old tab; a staged-only file opens on Staged.
- [ ] 3.3 With no changes and with no repository the buttons are disabled and say why; the header does not clip at the default sidebar width.

## 4. Docs and archive

- [ ] 4.1 `docs/diff-review.md`, surface section: one paragraph on the entry points. `docs/review-shortcuts.md`: ⇧⌘R.
- [ ] 4.2 Archive this change and merge the delta into `openspec/specs/change-review/spec.md`.
