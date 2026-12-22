## 1. Keys and availability

- [x] 1.1 `ReviewCommand.shortcut` with the table of `design.md`; the palette and the menu take it from there (the comment in `CommandPalette.all` goes). _Tests: ReviewCommandTests.testTheShortcutTableIsTheOneInTheDesign._
- [x] 1.2 Key-free commands stay key-free (scopes, copy, send/show notes, expand/collapse all, commit, refresh); only the table's commands have one. _Tests: ReviewCommandTests.testOnlyFindDoesNotNeedTheTablesKeyboard, testTheShortcutTableIsTheOneInTheDesign._
- [x] 1.3 `WoolooCommandAvailability.reviewKeyboard`: a menu key fires only while the table has the keyboard in the key window (cleared on `didResignKey` and when the table leaves its window); the menu-only commands keep the review-focused rule. The palette lists, and runs, the commands against the availability it was opened with, then restores the table's focus (`controller.focus()`). _Tests: ContentCommandsTests.testAKeyedReviewCommandAppliesOnlyWhileTheTableHasTheKeyboard, testThePaletteRunsAKeyedCommandAgainstWhatAppliedWhenItOpened; ReviewKeyboardTests.testTheKeyboardIsTheTablesOnlyWhileItIsFirstResponderOfTheKeyWindow, testTheKeyboardIsGoneWhenTheTableLeavesItsWindow._
- [x] 1.4 Every key of the menu, the palette (`WoolooCommandItem.all`), `EditorCommand`, `ExplorerFileCommand` and `DocumentFind` is listed over a table of focus states (terminal, editor, explorer tree, review table, review with the find bar, palette opened from the table, palette opened from a terminal) and no two commands enabled in the same state share a key; in particular ⌘⌫ and ⌥⌘N are never enabled twice at once. _Tests: ReviewShortcutsTests.testNoReviewKeyIsEnabledTwiceAtOnce, testKeyedReviewCommandsAreOffWhereAnotherViewHasTheKeyboard._
- [x] 1.5 No review key is a Herdr default direct binding, a macOS shortcut listed in `design.md` or a menu key of another menu; a configured Herdr direct binding with a review key is still refused by `HerdrShortcutRecording` through the menu. _Tests: ReviewShortcutsTests.testNoReviewKeyIsADirectBindingOrADefaultOfHerdr, ReviewCommandTests.testNoKeyUsesControlAndOptionTogether._
- [x] 1.6 The explorer's `keyDown` monitor does not handle a review key: with the tree not focused it passes every event; with it focused it handles only `ExplorerFileCommand` keys. _Tests: ReviewShortcutsTests.testTheExplorerMonitorLetsEveryReviewKeyThroughWithTheTreeNotFocused._
- [x] 1.7 Terminal fall-through (design 2b): a terminal handles a ⌘ chord in `performKeyEquivalent` only when it is the first responder, and clears a pending prefix on `resignFirstResponder`. _Tests: TerminalShortcutRoutingTests (all five)._

## 2. Movement

- [x] 2.1 Next/Previous Change select the changed lines of the next or previous hunk, crossing files, and scroll its header to the top; at the ends they beep and keep the selection. _Tests (pure, on the line index): DiffHunkNavigationTests._ _Tests: DiffNavigationTests; ReviewKeyboardTests.testNextAndPreviousChangeSelectTheChangedLinesAcrossFiles._
- [x] 2.2 Next/Previous File select the first line of the next or previous file's first hunk, or only scroll when the file has no hunk loaded. _Tests: DiffNavigationTests.testNextAndPreviousFileSelectTheFirstChangeOfTheNeighbour; ReviewKeyboardTests._
- [x] 2.3 Line-wise movement exists (↑/↓, ⇧↑/⇧↓); add ⌥↑/⌥↓ to move by hunk when the table has the keys, ⌘A selecting the file stays. _Tests: ReviewKeyboardTests.testOptionArrowsMoveByHunkAndPlainArrowsByLine._
- [x] 2.4 Open File at Line: ⏎ in the table and a double click open the file at the selection's head line; the menu item has no key. _Tests: ReviewKeyboardTests.testReturnOpensTheFileAtTheSelectedLine._

## 3. Actions from the keyboard (carried from #392, 4.2)

- [x] 3.1 The target of Stage, Unstage and Discard from the keyboard is the line selection; with nothing selected the commands are unavailable and say "Select lines or go to a change first". _Tests: ReviewNextFlowTests.testWithNothingSelectedTheActionKeysAreOffAndSayWhatToSelect, testStageAndNextStagesTheSelectedLinesAndMovesToTheNextFile._
- [x] 3.2 A selection of exactly all changed lines of a hunk is the hunk's action (same patch id as the hunk button). _Tests: ReviewNextFlowTests.testSelectingAllTheChangedLinesOfAHunkStagesTheSamePatchAsTheHunk._
- [x] 3.3a Implementation notes for 3.3: the resolver's own programmatic selection of a file header or hunk is not "the person moved the selection" (it sets the selection through a path that does not cancel the pending target); the ten-second limit uses a monotonic clock (`ContinuousClock` / `DispatchTime`), not wall time. _Tests: ReviewNextTargetTests, ReviewKeyboardTests.testASelectionTheReviewMakesIsNotAPersonMovingTheSelection._
- [x] 3.3 "and Next" with a pending target (design 4): resolved when the touched file's patch has loaded, or when the file left the list, never at `isActing`'s release; dropped by a manual selection, a scope change, another action or ten seconds. A refused or undone action keeps the selection. _Tests: ReviewNextTargetTests (pure resolve), ReviewNextFlowTests.testStageAndNext…, testThePendingTargetWaitsWhileTheActionIsStillRunning, testADiscardThatAsksRecordsItsTargetOnlyWhenItStarts._
- [x] 3.3b VoiceOver announces the result of an action, undo and redo ("Discarded hunk 2 of 5; ⌘Z to undo"). _Tests: ReviewAnnouncementTests (the text); Mac check 6.7._
- [x] 3.4 Stage File, Unstage File and Discard File Changes act on the file of the selection's head (no key). _Tests: ReviewNextFlowTests.testStageFileActsOnTheFileOfTheSelectionAndNeedsOne._
- [x] 3.5 Mark Viewed and Go to Next File marks the selection's file (or the first visible file) and selects the next unviewed file; at the last file it only marks. _Tests: ReviewModelTests.testTheNextFileCanSkipTheOnesThatAreViewed, ReviewNextFlowTests.testMarkViewedMarksTheSelectedFileAndSelectsTheNextUnviewedOne._
- [x] 3.6 Expand Context (⌃⌘→) expands the gap after the selected hunk by one `DiffExpansion` step (the trailing gap for the last hunk); Collapse Context (⌃⌘←) folds every reveal of the selected file. Unavailable with no selection, and Expand when nothing is hidden there. _Tests: ReviewExpansionCommandTests._
- [x] 3.7 Add Note… (⌥⌘N) calls `session.canAddNote(for: .lines(selection))` for its availability and `session.beginNote(for:)` to run, both from #393 (design §7); it is keyed and available only while the table has the keyboard (`computeKeyedCommands`), and a key the menu left unhandled says why (`explainActionKey(.addNote)`). _Tests: ReviewCommandTests.testAddNoteIsDeclaredWithItsKeyInTheNotesGroup; ReviewNoteCommandTests: available with a line selection and not without one or without the keyboard, opens the composer, refused while whitespace is ignored, refused over revealed context._

## 4. Find in Review

- [x] 4.1 A find bar in the review header (query, case option, match count, previous and next) searching the loaded patches, skipping collapsed files (the bar says "Collapsed files are not searched"; expanding one includes it) and loading others only through the normal patch batches, cancelled when Find closes, one batch in flight at a time; ⌘F opens it with the keyboard in its field, ⎋ closes it and returns the keyboard to the table; ⌘G/⇧⌘G live on its buttons only while shown. _Tests: ReviewFindTests, ReviewModelTests.testABatchThatWasNotReadGoesBackToBeingWanted, ReviewFindLoadingTests, ReviewNextFlowTests.testFindSelectsMatchesAndEscapeReturnsTheKeyboardToTheTable._
- [x] 4.2 ⌘F is mutually exclusive: editor find only with a file document and the editor focused, terminal find only with a terminal focused and no document, review find only with the review focused. _Tests: ContentCommandsTests.testFindIsAvailableForExactlyOneOfTheEditorTheTerminalAndTheReview._

## 5. Docs

- [x] 5.1 The shortcut table in `docs/review-shortcuts.md` and one line in `README` keyboard section.

## 6. Mac checks (stay unticked, collected in #397)

- [ ] 6.1 Every key of the table on the user's Spanish keyboard with the review focused, in the editor and in a terminal: the terminal and editor still receive theirs.
- [ ] 6.1b With a terminal focused, ⌘Y, ⌘⌫, ⌥⌘V and ⌃⌘↓ reach the terminal: `cat -v` shows ⌥⌘V and ⌘⌫ arrive, a real Herdr direct binding on another key still fires, and the prefix then a key still works; with the review table focused none of them fires a terminal binding, including one configured on a review key by hand, and a prefix typed just before clicking into the review, then clicking back, does not swallow the next key in the terminal (prefix plus key, click into the review, click back, prefix plus key again).
- [ ] 6.2 ⌃⌘↑/↓/←/→ and ⌃⌘⇧↑/↓ do not clash with a system or Mission Control shortcut on this Mac (System Settings → Keyboard Shortcuts), with VoiceOver on and off; Move Space (⌃⌥⌘↑/↓) still works and a slip of ⌥ is understood.
- [ ] 6.3 ⌘⌫ in the review discards, in the explorer trashes, in a terminal deletes the line.
- [ ] 6.4 A review with the find bar focused: ⌘Y, ⌘⌫ and ⌥↓ act on the field, not on the diff.
- [ ] 6.5 ⌘F in a terminal, an editor and a review opens that one's find.
- [ ] 6.6 Stage and Go to Next ten times in a row on a real diff, with the agent editing meanwhile.
- [ ] 6.6b Open the palette from the table, run Stage and Go to Next: it stages and the table has the keyboard afterwards; open it from a terminal: the keyed commands are not listed.
- [ ] 6.7 VoiceOver speaks the result of a stage, a discard and an undo.

## 7. Close

- [x] 7.1 Archive the change and merge the delta into `openspec/specs/change-review/spec.md`.
