## 1. Keys and availability

- [ ] 1.1 `ReviewCommand.shortcut` with the table of `design.md`; the palette and the menu take it from there (the comment in `CommandPalette.all` goes). _Tests: ReviewCommandTests.testTheShortcutTableIsTheOneInTheDesign._
- [ ] 1.2 Key-free commands stay key-free (scopes, copy, send/show notes, expand/collapse all, commit, refresh); only the table's commands have one. _Tests: ReviewCommandTests._
- [ ] 1.3 `WoolooCommandAvailability.reviewKeyboard`: the keyed commands apply only while the review has the keyboard; the menu-only ones keep the review-focused rule. _Tests: ContentCommandsTests: each keyed command is available with the review focused and none with a terminal, an editor, the explorer, the palette or a text field of the review focused._
- [ ] 1.4 No two commands available together share a key, over a table of focus states (terminal, editor, explorer tree, review table, review with the find bar). _Tests: ReviewShortcutsTests.testNoTwoCommandsAvailableTogetherShareAKey._
- [ ] 1.5 No review key is a Herdr default direct binding, a macOS shortcut listed in `design.md` or a menu key of another menu; a configured Herdr direct binding with a review key is still refused by `HerdrShortcutRecording` through the menu. _Tests: ReviewShortcutsTests, HerdrShortcutsTests._
- [ ] 1.6 The explorer's `keyDown` monitor does not handle a review key: with the tree not focused it passes every event; with it focused it handles only `ExplorerFileCommand` keys. _Tests: WorkspaceBrowserShortcutTests._

## 2. Movement

- [ ] 2.1 Next/Previous Change select the changed lines of the next or previous hunk, crossing files, and scroll its header to the top; at the ends they beep and keep the selection. _Tests (pure, on the line index): DiffHunkNavigationTests._
- [ ] 2.2 Next/Previous File select the first line of the next or previous file's first hunk, or only scroll when the file has no hunk loaded. _Tests: DiffHunkNavigationTests._
- [ ] 2.3 Line-wise movement exists (↑/↓, ⇧↑/⇧↓); add ⌥↑/⌥↓ to move by hunk when the table has the keys, ⌘A selecting the file stays. _Tests: DiffTableKeyTests (Mac)._
- [ ] 2.4 Open File at Line: ⏎ in the table and a double click open the file at the selection's head line; the menu item has no key. _Tests: ReviewSurfaceTests._

## 3. Actions from the keyboard (carried from #392, 4.2)

- [ ] 3.1 The target of Stage, Unstage and Discard from the keyboard is the line selection; with nothing selected the commands are unavailable and say "Select lines or go to a change first". _Tests: ReviewActionsFlowTests._
- [ ] 3.2 A selection of exactly all changed lines of a hunk is the hunk's action (same patch id as the hunk button). _Tests: ReviewActionsTests._
- [ ] 3.3 "and Next": after the action's refresh lands, the selection moves to the hunk now at the same index of the same file, else the next file's first hunk, else is cleared; a refused or cancelled action leaves the selection. _Tests: ReviewActionsFlowTests (pure position function: ReviewNextTargetTests)._
- [ ] 3.4 Stage File, Unstage File and Discard File Changes act on the file of the selection's head (no key). _Tests: ReviewActionsFlowTests._
- [ ] 3.5 Mark Viewed and Go to Next File marks the selection's file (or the first visible file) and selects the next unviewed file; at the last file it only marks. _Tests: ReviewModelTests._
- [ ] 3.6 Expand and Collapse Context use `DiffExpansion`'s steps for the hunk of the selection's head; they are unavailable with no selection or when the step is exhausted. _Tests: ReviewExpansionCommandTests._
- [ ] 3.7 Add Note… (⌥⌘N) calls `session.canAddNote(for: .lines(selection))` for its availability and `session.beginNote(for:)` to run, both from #393 (design §7); until #393 is in the epic the command is declared, keyed and unavailable. _Tests: ReviewNoteCommandTests, enabled with #393's merge: available with a line selection, unavailable with none, with whitespace ignored (its reason), and over revealed context._

## 4. Find in Review

- [ ] 4.1 A find bar in the review header (query, case option, match count, previous and next) searching the loaded patches; ⌘F opens it with the keyboard in its field, ⎋ closes it and returns the keyboard to the table; ⌘G/⇧⌘G live on its buttons only while shown. _Tests: ReviewFindTests (pure matcher), ReviewSurfaceTests._
- [ ] 4.2 ⌘F is mutually exclusive: editor find only with a file document and the editor focused, terminal find only with a terminal focused and no document, review find only with the review focused. _Tests: ContentCommandsTests.testFindIsAvailableForExactlyOneOfEditorTerminalAndReview._

## 5. Docs

- [ ] 5.1 The shortcut table in `docs/review-shortcuts.md` and one line in `README` keyboard section.

## 6. Mac checks (stay unticked, collected in #397)

- [ ] 6.1 Every key of the table on the user's Spanish keyboard with the review focused, in the editor and in a terminal: the terminal and editor still receive theirs.
- [ ] 6.2 ⌃⌘↑/↓/←/→ and ⌃⌘⇧↑/↓ do not clash with a system or Mission Control shortcut on this Mac (System Settings → Keyboard Shortcuts), with VoiceOver on and off.
- [ ] 6.3 ⌘⌫ in the review discards, in the explorer trashes, in a terminal deletes the line.
- [ ] 6.4 A review with the find bar focused: ⌘Y, ⌘⌫ and ⌥↓ act on the field, not on the diff.
- [ ] 6.5 ⌘F in a terminal, an editor and a review opens that one's find.
- [ ] 6.6 Stage and Go to Next ten times in a row on a real diff, with the agent editing meanwhile.

## 7. Close

- [ ] 7.1 Archive the change and merge the delta into `openspec/specs/change-review/spec.md`.
