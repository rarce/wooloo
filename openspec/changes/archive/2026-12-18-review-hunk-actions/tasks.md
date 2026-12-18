## 1. Preparation (after #389 and #390 are in the epic)

- [x] 1.1 Merge `epic/diff-review`. Read #389's `WorkspaceFiles+GitStaging.swift`, #390's session and patch read. Check `openspec/specs/change-review/spec.md` for requirement-name collisions with the ADDED ones.
- [x] 1.2 In #389's file, access level or extraction only (confirm with the lead before anything else): `writeIndex` and the discard write pieces `internal` or one shared lock function; `stagingBase`'s script text as an `internal` helper for the plan read. Its tests stay green and unchanged.
- [x] 1.2b R4 in #389's discard script: `after=$(git hash-object --no-filters -- "$tmp") || exit 5` just before `mv -f "$tmp" "$f"`, `ok $new $after`, the parser accepts the optional third field; a #389 test that the printed hash equals `hash-object --no-filters` of the result; callers unchanged.
- [x] 1.3 Name the seam `ReviewStaging` (protocol over the core, the plan read, the file-level operations and the restores) so model tests use a fake.
- [x] 1.4 Add `WorkspaceFiles+GitRestore.swift`, `ReviewActions.swift` (existing reservation) and `ReviewUndo.swift` (existing reservation) to the project where not yet listed (`C9` ids; new files only).

## 2. Core additions (`WorkspaceFiles+GitRestore.swift`)

- [x] 2.1 Plan read: `stagingBase` script plus raw hash, size, mode, raw bytes within the cap, symlink target, HEAD entries (and old path's), in one round trip.
- [x] 2.2 Stage a file with `git add` semantics on the locked copy, checked staged entry against the prediction; binary, new, untracked, deleted, mode-only, symlink, intent-to-add replaced; refusals (unmerged, gitlink, special file); failing filter leaves the index untouched.
- [x] 2.3 Unstage a file: restore the HEAD entry or remove it (new file, unborn HEAD); a rename is both paths in one lock, all or nothing.
- [x] 2.4 Discard a tracked file through smudge: deleted file recreated, staged-added (`A.`, `AM`) restored to its index content, symlink recreated; refusals (unmerged, gitlink, read-only, index changed).
- [x] 2.5 Discard of an untracked file (Trash) and of an intent-to-add file (entry removed under the lock, then Trash; entry put back when the Trash move fails).
- [x] 2.6 `ReviewViewedFile.load()` starts with `dispatchPrecondition(condition: .notOnQueue(<the writes queue>))` (m11 of #390).
- [x] 2.7 Restore index entry: write only if the current entry equals X; absent, entry, and intent-to-add (`git add -N` on the locked copy); multi-path, all or nothing; the shared lock.
- [x] 2.9b One shared shell snippet hashes a work-tree path as raw content (n1): a regular file by `hash-object --no-filters`, a symlink by its **link text** (`readlink "$p" | git hash-object --stdin`, keeping readlink's trailing newline, as #390's viewed key does), because `hash-object --no-filters -- <path>` follows the link. The plan read, the printed "after" (on the temporary file or link), and the undo and redo guards all use it, so the convention cannot differ between places; extract it from #390's `hashSection` into one shared constant or function that `hashSection` and the new scripts both call (not a copy; #390's code is ours to change, in this PR).
- [x] 2.9 Our discard and restore scripts print the hash they wrote (computed on the temporary file before `mv`), and undo entries take "after" from it, never from a later read.
- [x] 2.8 Restore bytes: raw, no filters, atomic, the target's mode or the entry's when absent, only if the raw hash equals X; redo re-checks "before".

## 3. Model (Foundation, tested on Linux where Git-free)

- [x] 3.1 `ReviewActions.availability`: the scope table, file refusals with the core's reasons, dirty tab for discard only, busy, stale.
- [x] 3.2 `LineSelection` from the patch on screen; hunk and line ids to chosen lines; one core call per file; `patchWasCut`. _Tests: ReviewActionsFlowTests (runner and session)._
- [x] 3.3 `ReviewDiscardPlan`: ask or not, wording, undoable or not, decided from the plan read's size before writing.
- [x] 3.4 `ReviewUndo`: entry kinds (index, work-tree content, Trash, Trash plus i-t-a), guarded undo and redo, 50 levels, caps counting both byte strings, refusal messages, registration on the main actor in one undo group.
- [x] 3.5 Stage all viewed: file order, stop at the first refusal, one entry for the files done, "Staged 3 of 5: <file> changed". _Tests: ReviewActionsFlowTests.testStageAllViewedStagesOnlyViewedFilesAndOneUndoRestoresExactlyThose._

## 4. Interface

- [x] 4.1 Hunk header buttons and context menu items from `availability`; dimmed with a tooltip when there is a reason; buttons never first responder; focus returns to the table after an action.
- [ ] 4.2 Line selection actions and their keyboard equivalents handed to #391.
- [x] 4.3 `undoManager` on the table, with `undo:`/`redo:` and their validation (no window-delegate fallback: a window that was asked once keeps its own manager); Edit menu titles ("Undo Stage Hunk"); transient message for a refused undo.
- [x] 4.4 Discard confirmation sheet; Trash for untracked and i-t-a files; clean tab reload with its guard.
- [x] 4.5 "Stage all viewed" in the toolbar and the palette (`ContentCommands`, `WoolooCommandAvailability`, `WoolooApp` menu).
- [x] 4.7 Ignore Whitespace (carry-forward from #391): while `session.options.ignoresWhitespace` is on, hunk and line targets are unavailable with `DiffOptions.hunkActionsOffReason`; file-level actions stay. `ReviewActionContext.whitespaceReason` is `DiffOptions.hunkActionsOffReason`. _Tests: ReviewActionsTests.testIgnoringWhitespaceSaysWhyWithTheOptionsOwnReason, testIgnoringWhitespaceTurnsOffHunkAndLineTargetsButNotFileOnes._
- [x] 4.6 Accessibility labels and VoiceOver actions ("Stage hunk 2 of 5").

## 5. Tests (CI, macOS)

- [x] 5.1 A review patch's `index` line has 40-character ids (`--full-index` through `ReviewPatchRead`/`pinnedDiff`); the token is `stagingBase` at action time, never the viewed-key hashes. _Tests: ReviewActionsFlowTests.testAReviewPatchIndexLineHasFullObjectIdsInEveryScope._
- [x] 5.2 Availability matrix (including Ignore Whitespace on: hunk and line targets off with the reason, file targets on): every scope × action × target kind, including untracked (file-level only), refusals, busy, stale, dirty tab (stage allowed, discard refused). _Tests: ReviewActionsTests.testTheWholeMatrixOfScopeActionAndTarget, testEachConditionTurnsOffTheCellsItShouldAndOnlyThose, testAnIntentToAddFileNeedsTheTrashToo._
- [x] 5.3 Sandbox, file-level: stage binary, new, untracked, deleted, mode-only, symlink, executable, filtered (`* text eol=crlf`, a clean filter that fails), intent-to-add; unstage including a rename and an unborn HEAD; discard tracked (deleted, staged-added, symlink), untracked, intent-to-add; `index.lock` held, `index.lock` gone after a failure and after SIGPIPE, race refused. _Tests: GitRestoreTests.testStagingAFileTakesItsCleanFormAndHonoursTheExecBitAndDeletions, testStagingAFileThatChangedSinceTheReadWritesNothing, testStagingStopsAtAnUnmergedPathAndASubmoduleLikeEntry, testUnstagingAFileRestoresTheHeadEntryOrRemovesANewOneAndARenameTogether, testDiscardingRecreatesADeletedFileAndAStagedAddedFileReturnsToItsIndexContent, testAHeldLockEndsInBusyAndStaysTheOtherProcesss. Gaps: binary, filtered (crlf, failing clean filter) and symlink stage are covered by the Docker scripts only._
- [x] 5.4 Sandbox, restore: index entry restore for each state including i-t-a (after "stage a hunk of an i-t-a file, undo": `git diff` shows a new file and `git diff --cached` shows nothing); restore refused when the entry changed; bytes restore with no filters, target absent takes the entry's mode, refused when the raw hash differs; redo guard. _Tests: GitRestoreTests.testRestoringIntentToAddIsNotAStagedEmptyFile, testAnIndexRestoreIsRefusedWhenTheEntryChangedAndWritesAllOrNothing, testRestoringBytesWritesThemRawOnlyIfTheHashHoldsAndRemoveLikewise, testAnAbsentFileIsRecreatedWithTheRecordedMode._
- [x] 5.5 Undo/redo against a fake core: refusal drops the entry; entries survive a refresh; caps (a 1 MB file costs 2 MB); one action is one ⌘Z, also for several files. _Tests: ReviewUndoTests (refusal, caps, partial) and ReviewActionsFlowTests.testStageAllViewed… (one ⌘Z for several files), ReviewUndoManagerTests._
- [x] 5.5b A deleted file recreated by a discard: undo removes it only if its raw hash equals "after" (rm, not Trash); redo recreates it only if still absent; a changed file refuses the undo. Symlink case: a deleted symlink recreated by a discard hashes by its link text everywhere (plan read, printed after, undo and redo guards); a link retargeted after the discard refuses the undo even though the target file's content is unchanged. _Tests: ReviewUndoTests.testAFileRecreatedByADiscardIsRemovedByUndoWithoutTheTrashAndRecreatedByRedo._
- [x] 5.5c The hash a discard prints equals `hash-object --no-filters` of the result, also when an agent writes right after the `mv` (the entry keeps the printed hash and the undo is refused). _Tests: GitStagingTests.testDiscardPrintsTheRawHashOfTheFileItWrote, GitRestoreTests.testDiscardingAFileGoesThroughSmudgeAndPrintsTheHashItWrote._
- [x] 5.6 i-t-a discard and its single undo: the file comes back from the Trash and the i-t-a entry is restored; refused whole when the path is occupied or an entry exists. _Tests: GitRestoreTests.testRestoringIntentToAddIsNotAStagedEmptyFile, ReviewUndoTests.testAnIntentToAddDiscardIsUndoneAsOneStepOrNotAtAll, testAnIntentToAddUndoThatCannotWriteTheEntryPutsTheFileBackInTheTrash._
- [x] 5.7 Confirmation: hunk and line selection do not ask; file and several files do; over the cap asks and registers no entry; decided before any write. _Tests: ReviewActionsTests.testAHunkOrLinesInOneFileDoNotAsk, testAWholeFileOrSeveralFilesAskAndCanBeUndone, testContentOverTheCapAsksAndCannotBeUndoneEvenForOneHunk, testBothStringsOfEveryFileCountTowardsTheEntryCap._
- [x] 5.8 Tabs: dirty tab refuses a discard and allows a stage; clean tab reloads, guarded. _Tests: WorkspaceDocumentStoreTests.testACleanTabReloadsAfterADiscardOnlyIfItShowsWhatWasReplaced, testATabWithEditsIsNotReloadedByADiscard, testATabOpenedThroughAnotherRootOfTheSameWorktreeIsMatchedAndCounted; dirty-tab refusal in ReviewActionsTests._
- [x] 5.9 Stage all viewed stages only viewed files; stops at the first refusal with one entry for those done; undo restores exactly those. _Tests: ReviewActionsFlowTests.testStageAllViewedStagesOnlyViewedFilesAndOneUndoRestoresExactlyThose, testAnActionStopsAtTheFirstRefusalWithOneEntryForTheFilesDone._

## 6. Mac checks (stay unticked, collected in #397)

- [ ] 6.1 Stage, unstage and discard by hunk, line and file, with undo and redo, in a real repository, local and over SSH.
- [ ] 6.2 ⌘Z in the review undoes the review's action only; in the editor and the explorer it does not.
- [ ] 6.2b Click a header button, then ⌘Z: the review's action is undone (the table keeps the keyboard, so Edit > Undo is the review's, titled "Undo Stage Hunk"); with the find bar focused, Edit > Undo is the field's.
- [ ] 6.3 A refused undo after the agent edits the file shows the message and leaves the agent's version.
- [ ] 6.4 A 2 MB file discard asks and cannot be undone; an untracked file goes to the Trash and comes back; an i-t-a file's discard and undo restore both.

## 7. Close

- [x] 7.1 Archive the change and merge the delta into `openspec/specs/change-review/spec.md`.
