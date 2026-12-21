## Context

The epic was built as thirteen issues on `epic/editor-ade`, with one PR each. Each PR carried its own change, design and spec delta, archived when it merged, and several added a short document of their own (`docs/editor-disk-changes.md`, `docs/editor-viewed-marks.md`, sections of `docs/review-notes.md` and `docs/review-shortcuts.md`). The designs are accurate for their issue and say little about each other. The risk after the epic is lost reasons and dead pointers, not missing behaviour.

## Decisions

**One map that does not restate requirements.** `docs/editor.md` follows `docs/diff-review.md`: a table of areas with their spec, archived design and issues, then one section per area saying what the person sees, what was decided and why, and which files own it. A requirement lives in `openspec/specs/` and nowhere else; the page links it. Where a first design was overtaken in review, the page says what holds now.

**Every claim is a code claim.** A statement about behaviour names its file at the tip of the epic and was read there, not copied from a design. Where a design and the code disagree, the code is what the page says and the disagreement is a finding below (a spec to fix, or a bug to report to the lead, never a Swift change in this PR).

**Shortcuts have one table.** The editor does not own the keys it answers to: ⌃⌘↓/↑ and ⌥⌘V are `ReviewCommand`'s, ⌥⌘N is Review's Add Note, and the editor serves them while its text view has the keyboard. `docs/editor.md` lists the keys in one table with where each applies and does not repeat `docs/review-shortcuts.md`'s rules. `CLAUDE.md` gets the same fact in one sentence.

**Documents point at archived designs by their archive path.** `openspec/changes/<name>` stops existing at archive. The three documents that still use it are corrected to `openspec/changes/archive/2026-12-20-<name>`.

**CLAUDE.md stays short.** One paragraph in Architecture, the editor shortcuts where the commands are listed, and nothing the page says better.

## Risks

A map goes stale. Each section names its source of truth (a spec, a table in code) so a reader can tell which side to believe, and the closing check of `openspec/` is repeated by whoever archives the next change.

## Verification procedure

1. For each statement of `docs/editor.md` the file and symbol at the tip are recorded in the table below. A statement with no file is not written.
2. For each shortcut, `ReviewCommand.shortcut` (or `CommandPalette.swift` for the editor's own commands) gives the key, and the site that registers it gives where it applies.
3. The number of `ReviewCommand`s the editor serves is the number of rows in `EditorReviewCommands` as `WorkspaceDocumentView.reviewCommands` builds it: four.
4. `docs/editor.md` links `docs/review-shortcuts.md` for where a key applies and does not repeat its rules.
5. The MODIFIED requirement bodies of the epic's archived deltas (`editor-chrome` six times, `change-review` twice, `review-notes` once, as merged into `openspec/specs/`) were compared with the code, not only their headers.
6. The `CLAUDE.md` paragraph "The editor as an ADE" is the intended index to `docs/editor*.md`.

## Findings of the closing check

**Archive and specs.** `openspec/changes/` holds only `archive/`. The thirteen changes of the epic are archived under `2026-12-20-` (E0a `editor-chrome-host-actions`, E0b `editor-change-model`, E1 `editor-changed-on-disk`, E2 `editor-walk-changes`, E3 `editor-hunk-peek`, E4a `review-notes-worktree-anchor`, E4b `editor-notes`, E5 `editor-margin-notes`, E6 `editor-viewed-marks`, E7 `editor-keep-mine`, E8 `editor-review-entry`, E9 `editor-jump-history`, E10 `editor-polish`), and every requirement header of their deltas is in `openspec/specs/`.

**Specs corrected by this change's delta** (the code was read, and the spec was behind it):
- `change-review`, "Review commands have keys that fall through elsewhere": it listed three commands the editor also serves (Add Note…, Next and Previous Change) and omitted Mark Viewed and Go to Next File (⌥⌘V), which `EditorReviewCommands` serves as its fourth row (#450); the palette scenario had the same omission.
- `editor-polish`, "Indentation is detected for each file…": detection needs at least two indented lines, and returns nothing when tabs do not win (a tie goes to spaces) and no step of 2 to 8 was counted (`EditorIndentDetection.minimumIndentedLines`); the spec said "no indented line".
- `editor-git-changes`, "Editor hunks carry the base…": a diff of more than 1,000 inserted and removed lines makes its changed middle one hunk (`EditorLineChanges.maximumEditDistance`); the spec did not say it.

**Documents corrected.** `docs/editor-disk-changes.md` and `docs/editor-viewed-marks.md` pointed at `openspec/changes/editor-*`, which are archived; `docs/editor-disk-changes.md` also said the baseline ends when the file is viewed "in Review" (it also ends from an editor mark or another tab's) and quoted the Keep Mine dialog without its file name; `docs/review-notes.md` said nothing wrote a note on a file (#448 does) and gave the margin pause as "about a quarter of a second" (0.2 s: `EditorLineChangeCoordinator.update(after: 0.2)`); `docs/review-shortcuts.md` and `CLAUDE.md` said the editor serves only Next and Previous Change, and gave the ⌥⌘V row as going on to the next file (in the editor it only marks).

**Not changed, and why.**
- `editor-change-walk` says the position item comes "after the document status and the save progress"; it comes after the Keep Mine, changed-on-disk and notes items too. `editor-chrome` holds the exact order and is the one to believe; the sentence is looser, not wrong.
- The disk-change announcement (`WorkspaceDocumentView.showUnseenTint`) posts with `.medium` priority directly through `NSAccessibility`, while the other editor announcements use `EditorAnnouncement.post` at `.high`. The spec states no priority. Not a spec problem; noted for the lead as a possible inconsistency.
- Stale comments in Swift, not touched here: `ReviewCommand.swift` (the `shortcut` doc, "except that Next and Previous Change are the editor's as well", and `needsTableKeyboard`'s) and the doc comment of `EditorReviewCommands` list fewer commands than the editor serves.
- The order of the leading items was re-checked at the tip (`EditorStatusBar.leadingItems`): document status, save progress, Keep Mine message, changed-on-disk notice, notes, position, viewed, Markdown hint. It matches `editor-chrome`; the first draft of `docs/editor.md` said Keep Mine was the first leading item, which was wrong, and the page now says it is the first of the warnings.
- No custom accessibility rotor exists in the editor; the accessible list of changes is the ruler's value and its buttons (`EditorGitOverviewView`, `EditorChangeMarkerElement`). `docs/editor.md` says that, and does not call it a rotor.

## Statements of `docs/editor.md` and where they are in the code

| Statement | File and symbol at the tip |
| --- | --- |
| Leading items in order; short forms | `EditorStatusBar.swift` (leading list), `EditorKeptEditsItem`, `EditorChangedOnDiskItem`, `EditorNotesChrome` (`EditorNotesItem`), `EditorChangeItem`, `EditorViewedChrome`, `EditorReviewItems` (Markdown hint) |
| `EditorHostActions`, defaults, nil for actions that open Review | `EditorHostActions.swift` |
| Two bases, index and HEAD; unknown file has none | `WorkspaceFiles+Git.swift` `gitBases`; `EditorLineChanges.swift` `analyse`, `setBases`; `EditorHunk.swift` `Base` |
| 0.2 s pause; publishes only when different; 1,000-line bound | `EditorLineChanges.swift` `EditorLineChangeCoordinator.update(after:)`, `differs`, `maximumEditDistance` |
| Gutter strip 12 pt, deletion reach 6 pt, bar wins | `EditorHunkGeometry.swift` `EditorGutterHit` |
| Worktree as Review spells it | `EditorWorktree.swift` `resolve`, `match` |
| Baseline starts and keeps; ends by the person's acts | `EditorDiskChange.swift` `EditorUnseenBaseline.decision`; `EditorUnseenChanges.swift` `recordReload`, `clearUnseen`, `acknowledge`; `WorkspaceDocumentStore.swift` save and `diskComparison` `didSet`; `EditorViewedModel` `onBecameViewed` |
| 5 s "Changing…"; 10 s announcement pacing; this Mac's clock | `EditorDiskChange.swift` `EditorDiskChangeNotice`, `EditorChangeAnnouncer`; `WorkspaceDocumentStore` `clock` |
| View Changes compares baseline and disk text | `EditorUnseenChanges.swift` `compareUnseen`; `WorkspaceDiskComparisonView.swift` |
| Keep Mine record and message; first leading item | `EditorKeepMine.swift`; `WorkspaceDocument.diskState` `didSet`; `WorkspaceDocumentStore` `keepEdits`, `overwrite` |
| ⌃⌘↓/↑, ⌥⌘N, ⌥⌘V keys | `ReviewCommand.swift` `shortcut` |
| Editor serves four commands, only with the keyboard | `EditorReviewCommands.swift`; `WorkspaceDocumentView.swift` `reviewCommands`; `EditorKeyboardFocus.swift` |
| Walk by places, wraps, cursor at line start | `EditorChangeWalk.swift` `normalized`, `next`, `previous`; `WorkspaceDocumentView` `walkChanges` |
| "Change n of m" texts and short forms | `EditorChangeItem.swift` |
| Ruler: label, buttons, ⌥-click, "Review This Change" | `EditorGitOverviewView`, `EditorChangeMarkerElement` |
| Peek contents, whitespace marks, "Whitespace only" | `EditorHunkPeekView.swift`; `EditorHunkPeek.swift` |
| Revert as one undoable edit; unstaged and editable only; refuses on changed text | `EditorHunkPeek.swift` `revertEdit`; `WorkspaceDocumentView` revert handler; status "Unsaved: ⌘S writes the file" |
| Peek opens from the gutter, ruler and palette Show Change | `EditorHunkPeekCoordinator.swift`; `CommandPalette.swift` `showChange` |
| Notes on a file: anchoring, two-step relocation, file version 2 | `ReviewNoteWorkTree.swift` `make`, `locate`, `resolve`; `ReviewNoteModel.swift` `version(of:)`; `ReviewNoteAnchors.swift` |
| Add Note from the editor; Save first; Reload first; Copy as Note | `EditorNotes.swift` `EditorNoteAvailability`, `EditorNoteCopy`; `EditorNoteModel.swift` `begin` |
| Margin marks, popover, projection, "Save to see the notes" | `EditorNoteMarks.swift`, `EditorNoteMarksView.swift`, `EditorNoteProjection.swift`, `EditorNotesChrome.swift` |
| Tray "Go to Line" | `ReviewNoteTray.swift` `goToLine`; `ContentCommands.swift` `openReviewFile` |
| Viewed item, "Save first", ⌥⌘V only marks, shared board | `EditorViewed.swift`, `EditorViewedModel.swift`, `EditorViewedChrome.swift`, `ReviewViewedMarks.swift` `ReviewViewedBoard`, `ReviewViewedKeys.swift` |
| Review File / Change at Cursor, reasons, scope choice | `EditorReviewEntry.swift`, `EditorReviewItems.swift`, `EditorDocumentMenu.swift` |
| Markdown preview hint | `EditorReviewItems.swift`, `EditorReviewEntry.previewHint` |
| Jump history keys, capacity, what records | `CommandPalette.swift` (`goBack`, `goForward`), `WoolooApp.swift` (File menu), `EditorJumpHistory.swift`, `WorkspaceDocumentStore.swift` `recordJump`, `recordWalk` |
| Polish list | `EditorIndentDetection.swift`, `EditorLineComment.swift`, `EditorBracketHighlight.swift`, `EditorPolishText.swift`, `EditorGitBlame.swift`, `EditorSyntaxPicker.swift`, `EditorStatusBar.swift` |

The statements were read by three read-only passes over the code and spot-checked by the author (the keys in `ReviewCommand.swift` and `CommandPalette.swift`, the 1,000,000-byte limits in `EditorDiskChange.swift` and `WorkspaceFiles.swift`, the four rows of `reviewCommands`, the Keep Mine dialog text).

## Open for the lead

Nothing found that needs a Swift change to be right. Two things for the lead's call: the stale comments and the announcement priority above.
