## 1. Pure rules (Foundation only, also tested on Linux)

- [ ] 1.1 `ReviewEntry.availability(hasGit:changeCount:canOpen:)` with the three reasons of design 2, in that order. _Tests: ReviewEntryTests._
- [ ] 1.2 `ReviewEntry.scope(for:current:)` (design 5): staged-only on Unstaged → Staged; unstaged or untracked on Staged → Unstaged; All and Branch stay. _Tests: ReviewEntryTests._
- [ ] 1.3 `ReviewCommand.openReviewChanges.shortcut` = ⇧⌘R, and `needsTableKeyboard` = `shortcut != nil && self != .find && requirement == .reviewView` (design 3); `ReviewCommandTests.testOnlyFindDoesNotNeedTheTablesKeyboard` unchanged. _Tests: ReviewCommandTests (the table gains the row), ReviewShortcutsTests (the keyed-commands-off test leaves the opening commands out, which are available in every state)._
- [ ] 1.4 `ReviewEntry.settleReveal(path:listed:)`: keep while the path is listed or no listing has been read; drop on the first complete listing of the generation without it (design 5b). _Tests: ReviewEntryTests._

## 2. Wiring (CI, macOS)

- [ ] 2.1 `WorkspaceBrowserView`: the Review button in the Changes header (in the Modified filter's slot), `onOpenReview`; Changes rows: double click and Open → review revealed at the file, single click and Space unchanged, the context menu "Open in Review" (⏎) and "Open Diff in Tab". _Tests: the routing of an open (preview or not) is a pure function, tested._
- [ ] 2.2 `WorkspaceGitBar`: the Review button in the status row (symbol alone when narrow), with the same availability. _Tests: WorkspaceGitBarTests._
- [ ] 2.3 `ContentView` wires `onOpenReview` to `commands.openReview(root:)`; `ContentCommands.openReview(root:revealingChange:)` selects `ReviewEntry.scope` and then requests the reveal. _Tests: ContentCommandsTests: opening a file of Changes opens the review of the worktree and reveals that file; **opening a staged-only file into a review that is not open yet** shows one effective listing, in Staged, with the viewed marks loaded, and the reveal lands (if two reads show up, the session gets a not-opened-yet path that only sets `scope`)._
- [ ] 2.3a The reveal's lifetime (design 5b), in `ReviewSurfaceView.swift` and nowhere else there: `resetForScope()` clears `pendingReveal`; a reveal is dropped after the first complete listing of the generation without its path, with "<file> has no changes in <scope>" in `actionMessage`. When the entry does not switch scope it also asks for one ordinary read (`refresh(manual: false)`), and a path-limited refresh does not settle. The message applies to every caller (⌥-click, the notes tray). _Tests (CI, live session): absent after the read → dropped, and no scroll when the file appears later; a person's scope change cancels it; the staged-only happy path still lands; the review already open and listed on Unstaged, then `openReview(revealingChange:)` for a file that is staged-only but reported as unstaged → one read, the reveal dropped with its message, no scroll after a later edit to that file; ReviewNotesTests: revealing a located note never produces the message._
- [ ] 2.4 ⇧⌘R in the Review menu and the palette (no new menu code: it follows `ReviewCommand.shortcut`), available with a terminal, an editor or the explorer focused. _Tests: ReviewShortcutsTests: no other command has it, it is not a Herdr default, the explorer's monitor lets it through, it is available in every focus state; a terminal-routing test in the style of `TerminalShortcutRoutingTests` for the unbound case (the terminal does not handle ⇧⌘R, so the menu does) and a bound one (it does); ContentCommandsTests: the command opens the review._

## 3. Checks on a Mac (recorded on the epic's list, #397)

- [ ] 3.1 Review opens from the Changes header, from the Git bar and with ⇧⌘R (from a terminal, an editor tab and the explorer).
- [ ] 3.2 Double click and ⏎ on a file in Changes open the review at that file; a single click still previews the diff; "Open Diff in Tab" opens the old tab; a staged-only file opens on Staged.
- [ ] 3.3 With no changes and with no repository the buttons are disabled and say why; the header does not clip at the default sidebar width.

## 4. Docs and archive

- [ ] 4.1 `docs/diff-review.md`, surface section: one paragraph on the entry points. `docs/review-shortcuts.md`: ⇧⌘R.
- [ ] 4.2 Archive this change and merge the delta into `openspec/specs/change-review/spec.md`.
