## 1. Pure rules (Foundation only, also tested on Linux)

- [x] 1.1 `DiffRowInputs.headers` defaults to `HunkHeaderFormatter()`; the tests that need git's raw header ask for `RawDiffHunkHeader()`.
- [x] 1.2 `ReviewResultMessage` (id, text, canUndo) in `ReviewAnnouncement.swift`; the rules of design 4 are the session's (`showResult`, `actionMessage`'s `didSet`, `isStripHeld`), tested through it.
- [x] 1.3 `ReviewCommand`: `commit` removed (case, title, group entry); `toggleWrap`'s title is "Wrap Lines".
- [x] 1.4 `ReviewBranchBase`: nothing to change; `ReviewSession.branchNote` reads the resolved base (task 2.3).

## 2. Table and surface

- [x] 2.1 `DiffHunkHeaderView.configure`: the tooltip is git's raw header (looked up from the hunk the row names), plus "Partly staged" or "Also staged" on a second line for a hunk in the index (N13).
- [x] 2.2 `DiffTableController` gets a file-folding control (`canSetAllFiles(collapsed:)`, `setAllFiles(collapsed:)`) that the coordinator fills in; the coordinator folds or unfolds every file, reports it through `onCollapsedFiles`, refreshes and asks for the sides it needs.
- [x] 2.3 `ReviewSession`: `branchBase`, `branchNote` from it, resolved with `initial` and `manual` reads and by a Branch read; `select(.branch)` refuses with the reason; a Branch read whose base is gone returns to Unstaged with the reason.
- [x] 2.4 `ReviewSurfaceView`: Branch disabled with help text; availability and handlers for Expand All, Collapse All and the four copy commands; the strip shows `resultMessage` with an Undo button, and `actionMessage` as before.
- [x] 2.5 `ReviewSession+Actions` and `+Keyboard`: results go to the strip with the text that is announced; undo and redo steps show theirs; a new action or an undo step clears the result; the expiry task.

## 3. Tests (CI, macOS; the pure ones also on Linux)

- [x] 3.1 `DiffReadingTests` / `DiffRowsTests`: the default `DiffRowInputs` titles hunks "Lines 3–7 · func greet"; `RawDiffHunkHeader()` still gives `@@ …`; a hunk with bad counts shows git's header.
- [x] 3.2 `DiffTableViewTests` (CI): a table hosted with default inputs shows the readable title in its hunk header view; the tooltip is the raw header; a partly staged hunk's tooltip is the raw header and "Partly staged", a fully staged one's "Also staged".
- [x] 3.3 `ReviewCommandTests`: `commit` is not a command, the palette and menu groups have no "Commit…", Wrap Lines' title; the rest of the table unchanged (`ReviewShortcutsTests` needs no change: no shortcut changes, and it checks the table again).
- [x] 3.3b `ReviewCritiqueFixesTests`: a recent id that is no command any more (`review_commit`, left in `CommandPaletteRecent`) is ignored by the palette.
- [x] 3.4 `ReviewCritiqueFixesTests` (CI), through `ReviewSurfaceView`'s availability and handlers: Expand All and Collapse All are unavailable with every file in one state and available otherwise, and running them folds and unfolds every file in the table and in `session.collapsed`; each copy command is unavailable with no selection and, with lines selected, puts the same text on the pasteboard as ⌘C (`copyLines`) and the other three kinds; **no listed command is permanently unavailable** (every `ReviewCommand` has at least one state of the session where `isAvailable` is true, or is `openReview`).
- [x] 3.5 `ReviewCritiqueFixesTests`: Branch with no base (a repository with no `origin/HEAD`, no `main` or `master`): after opening, `branchNote` is the no-base reason, `select(.branch)` leaves the scope and sets the message, the menu command is unavailable, `session.error` stays nil; the list is applied before the base is looked at (a resolver that waits); a base that is deleted while Branch is shown returns to Unstaged with the message and no error.
- [x] 3.6 `ReviewCritiqueFixesTests`: a discard leaves a result message with the announcement's text and `canUndo`; pressing its Undo restores the hunk and shows "Undid discard hunk", also while the find bar has the keyboard (nothing in the responder chain is the table); an Undo after the file was edited writes nothing and shows the manager's refusal; the message expires (short lifetime), **but not while `isStripHeld` (it goes after a 1.5 s grace once released, which holding again or a newer result cancels) and not while VoiceOver is on (`isVoiceOverEnabled` injected)**; a refusal replaces a result and a result replaces a refusal; a second action replaces the first's result; an undo step clears it; the announcer still hears the same text once.

## 4. Checks on a Mac (recorded on the epic's list, #397)

- [ ] 4.1 Open a review: the hunk headers read "Lines 1–7 · func greet"; the tooltip shows git's `@@` line; in All, a partly staged hunk's tooltip adds "Partly staged". The same in a file tab, a commit diff and Compare with Disk; re-record `diff-unified`, `diff-split` and `compare-disk-*`.
- [ ] 4.2 In a repository with no `origin/HEAD`, `main` or `master`: the Branch segment looks disabled and its help says why; clicking it or choosing the menu item does not leave the review (if the segment is still clickable, note it).
- [ ] 4.3 ⌘⌫ on a hunk: the strip says "Discarded hunk 2 of 5 in a.txt; ⌘Z to undo" with Undo; Undo brings the hunk back and the strip says so; the strip goes after a few seconds; ⌘Z and the keys keep working after pressing Undo.
- [ ] 4.4 Review menu: Expand All Files and Collapse All Files fold and unfold every file of a 50-file review without a burst of patch reads; Copy Lines, Old Side, New Side and Patch copy what the context menu copies; no Commit… entry.
