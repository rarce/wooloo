# Diff review

A map of the diff engine and the Review Changes surface (epic #385, issues #386–#397, #415 and #416), for whoever touches them next. It states the decisions and the reason for each, the files that own them and where the detail lives. The detail is not repeated here: a requirement lives in `openspec/specs/` and nowhere else, and each issue's reasoning is in its archived design under `openspec/changes/archive/2026-12-1[89]-*/design.md` (the epic's archives are `2026-12-18-*` and `2026-12-19-*`). When this page and a spec disagree, the spec wins; when a spec and the code disagree, the code has a bug or the spec needs a change.

| Area | Spec (`openspec/specs/`) | Archived design | Issues |
| --- | --- | --- | --- |
| Diff model and table | [`diff-engine`](../openspec/specs/diff-engine/spec.md) | [`diff-engine-model`](../openspec/changes/archive/2026-12-18-diff-engine-model/design.md), [`diff-appkit-engine`](../openspec/changes/archive/2026-12-18-diff-appkit-engine/design.md) | #386, #388 |
| Staging core | [`git-hunk-staging`](../openspec/specs/git-hunk-staging/spec.md) | [`hunk-staging-core`](../openspec/changes/archive/2026-12-18-hunk-staging-core/design.md) | #389 |
| Review surface | [`change-review`](../openspec/specs/change-review/spec.md) | [`review-changes-surface`](../openspec/changes/archive/2026-12-18-review-changes-surface/design.md) | #390 |
| Reading model | [`diff-reading`](../openspec/specs/diff-reading/spec.md) | [`diff-reading-model`](../openspec/changes/archive/2026-12-18-diff-reading-model/design.md), [`diff-reading-views`](../openspec/changes/archive/2026-12-18-diff-reading-views/design.md) | #391, #395 |
| Actions and undo | `change-review` | [`review-hunk-actions`](../openspec/changes/archive/2026-12-18-review-hunk-actions/design.md) | #392 |
| Notes and delivery | [`review-notes`](../openspec/specs/review-notes/spec.md), [`review-notes.md`](review-notes.md) | [`review-notes-inbox`](../openspec/changes/archive/2026-12-18-review-notes-inbox/design.md), [`review-note-delivery`](../openspec/changes/archive/2026-12-18-review-note-delivery/design.md) | #387, #393 |
| Keyboard | `change-review`, [`review-shortcuts.md`](review-shortcuts.md) | [`review-keyboard`](../openspec/changes/archive/2026-12-18-review-keyboard/design.md) | #394 |
| Accessibility | [`diff-engine`](../openspec/specs/diff-engine/spec.md), [`review-shortcuts.md`](review-shortcuts.md) | [`review-accessibility`](../openspec/changes/archive/2026-12-18-review-accessibility/design.md) | #396 |

## The shape of it

```
ReviewSession (@MainActor, ReviewSurfaceView.swift + extensions: Actions, Keyboard, Find, notes in ReviewNoteTray)
  ├─ ReviewState (pure)            the file list, load states, struck-out files, collapsed folds
  ├─ ReviewPatchRead (WorkspaceFiles+Review) / WorkspaceFiles+Diff   read patches as bytes with one DiffOptions
  ├─ ReviewLiveUpdates             file events or a signature poll, paced by ReviewThrottle / ReviewPoll
  ├─ ReviewActions / ReviewActionRunner / ReviewUndo   actions on the index and work tree, and their undo
  ├─ ReviewNoteInbox               notes per worktree, delivered to an agent pane
  └─ DiffTableHost → DiffTableView (AppKit table) → DiffNSTable, DiffRows, DiffRowHeights, DiffRowViews
```

Everything that can be written without AppKit or Herdr is Foundation-only and is tested without a Mac (`ReviewModel`, `ReviewCommand`, `ReviewUpdates`, `ReviewViewedKeys`, `ReviewActions`, `ReviewUndo`, `DiffNavigation`, `ReviewFind`, `ReviewNextTarget`, `DiffExpansion`, the diff model). The tests that need a table, a window or a real repository run on macOS CI.

## The diff engine and model (#386, #388)

- **The model reads bytes.** `ParsedDiff` is built from `Data`, split on LF only; each hunk keeps its raw bytes and each line its byte range. *Why:* staging rebuilds a patch from the lines a person selected, and a CR, a BOM or a missing final newline must survive exactly or `git apply` refuses. UTF-8 is judged per file, never per patch, so one binary-ish file does not spoil the others; such a file is shown with replacement characters and offers no line actions.
- **Stable ids, not row numbers.** `DiffFileKey` (the exact path bytes), `DiffHunkID` (a hash of the function context and first changed line, plus an occurrence number) and `DiffLineID` (hunk and ordinal, or file and line numbers for revealed context) are the same in Unified and Split and survive a hunk appearing above. Selection, decorations, notes and "go to next" are all keyed by them. `DiffAnchor` finds a line again by number and text.
- **The patch format is pinned.** Every repository diff is built by one helper that fixes prefixes, quoting and `--full-index`. *Why:* the user's git config (`diff.noprefix`, `diff.mnemonicPrefix`, a pager, colours) changes the output, and the staging core compares the patch's `index` line with the index.
- **The table is AppKit with arithmetic heights.** `DiffTableView` draws rows itself and `DiffRowHeights` computes every height from one cell rule (`DiffCellRule`), never by measuring text. *Why:* a 10,000-row wrapped diff must resize in tens of milliseconds, and measuring text per row cannot. The same rule decides the heights and the drawing, so they cannot disagree.
- **Our own selection and copy.** `DiffSelection` selects lines (not text), and Copy Lines/Old Side/New Side/Patch are commands of the table. Copy Patch is bytes of `headerRaw` and `raw`, so it is a valid git patch.
- **Hosts share one engine.** `WorkspaceDiffView` (commit and file diffs), the Compare with Disk view and the review all go through `DiffTableHost`, so a fix in the engine reaches all of them.

## Staging and the lock protocol (#389)

- **One pure function per action.** Stage, unstage and discard turn a `LineSelection` plus a `StagingBase` (the index entry, its blob, the work tree hash, the mode) into the exact bytes to write, or a refusal. *Why:* the dangerous part is deciding what to write, and a pure function can be tested exhaustively against real `git`.
- **The patch is checked against its base by its `index` line**, which is why every patch carries `--full-index`. A patch made before the file changed is refused even when its lines happen to match.
- **Writes follow one lock protocol**: create `index.lock` with `set -C` (an exclusive create); re-check the entry under the lock; copy the index into the lock file, update the copy, `mv` it over the index; release the lock *before* printing; trap hang-ups so a dropped SSH connection leaves no lock behind. #392 reuses this code and does not copy it. Anything that writes the index goes through it.
- **Discard is clean → selected → smudge** and prints the hash of what it wrote, so undo can later tell whether the file is still as the discard left it.
- **Refusals are values** (`GitStagingRefusal`: unmerged, symlink, gitlink, skip-worktree, too large, `baseDiffers`, busy…), shown as the reason of a disabled button instead of an error after the fact.

## The review surface (#390, #391)

- **One `.review` document per worktree.** Its `location` is the worktree root and its `path` is `.`; only that is persisted. The scope (Unstaged, Staged, All, Branch) is never persisted. Which worktrees a Space offers is `ReviewWorktrees`.
- **The review never writes the index.** It reads with plumbing (`diff-files`, `diff-index`, `cat-file`, `hash-object`) and `status` with `GIT_OPTIONAL_LOCKS=0`. *Why:* `git diff` and `git status` refresh a stale index, which takes the lock and collides with an agent's own `git add`; the plumbing measured byte-for-byte and mtime-for-mtime unchanged, and works while `index.lock` is held. No copy of the index is made: it costs a file copy per poll and does not follow `core.splitIndex`.
- **One decoder and one set of arguments.** Every patch read goes through `ReviewPatchRead`, so the arguments and the decoding share a `DiffOptions` (context lines, `-w`). Change one place or the review and its copy diverge.
- **The model keeps the list across refreshes.** `ReviewState` sorts in byte order (git's), keeps struck-out files (files whose changes ended) until a manual refresh, and invalidates a patch only when the entry's signature, content hash or kind changed. A struck-out file that comes back is read again (#394's fix: its patch had been dropped but its load state kept). The table keeps its top-row anchor, folds, viewed marks and selection across a refresh.
- **Patches load on demand**, for the files about to be seen, in batches of 20. Find may read the rest, one batch at a time, so a long scope never takes more than a batch of the machine's process slots (over SSH they are shared). Collapsed files are not searched.
- **Live updates.** A local worktree watches files through `WorkspaceFileWatcher` and `WorkspaceEventFilter` (the explorer's filter), throttled by `ReviewThrottle` (300 ms, at most 2 s). An SSH worktree polls one remote `cksum` of the scope's patch, every 2 s then 10 s after a minute without a change, never while hidden or inactive and never faster than three times the last poll's duration. *Why:* an SSH connection has about ten sessions and a slow poll must slow itself down. Status and counts alone cannot see an edit inside an already-modified file; the digest can.
- **Viewed marks are keyed by raw bytes** (`ReviewViewedKeys`: worktree, path, HEAD blob, `hash-object --no-filters` of the work tree file). *Why:* the clean hash runs filters (git-lfs) and writes objects on every refresh, and the key's job is "the agent edited it", which the bytes answer. Staging a hunk leaves the key alone, so the file stays viewed. A mark is dropped when its path's key changed; an unreadable `review-viewed.json` is not treated as "no marks" (marks made meanwhile are kept in memory and saved once it can be read).
- **Reading in steps (#391).** Context opens in steps of 20 from either end of a gap and folds back (`DiffExpansion`); hunk headers read as text with the raw header behind them (`DiffHunkHeader`); ignoring whitespace sends `-w` through the patch *and* the counts, and the hidden changes are counted and said. A `-w` patch carries a mark in its header and **cannot be staged, unstaged or discarded by hunk or line**, because its context is not the file's; this is enforced in the core and asked of availability, not only hidden in the UI.
- **Ways in (#415).** A Review button in the Changes header and in the Git bar's status row (`ReviewEntryButton`), both reading `ReviewEntry.availability` so they say the same thing and why they are off (no repository, no changes); ⇧⌘R for Open Review Changes, which needs no review view and so works from a terminal, an editor or the explorer; and a double click or ⏎ on a file of Changes opens the review at that file, while a click and Space keep the preview diff tab and the menu keeps "Open Diff in Tab". The entry opens in the scope that holds the file (`ReviewEntry.scope`: a staged-only file switches Unstaged to Staged, which resets the review as a person's scope change does). *Why a reveal has a lifetime:* a guess about the scope can be wrong (an agent unstaged the file, the explorer was stale), and a reveal that waited would jump minutes later; it is dropped after the first complete listing without its file, with a message in the status line, and a scope change cancels it (`ReviewSession.enter`, `settleReveal`). Requirements: [`change-review`](../openspec/specs/change-review/spec.md); design: [`review-entry-points`](../openspec/changes/archive/2026-12-19-review-entry-points/design.md).

## Actions and undo (#392)

- **Availability is a pure function** of scope, target and file (`ReviewActions`), so the same answer disables a button, greys a menu item, explains a refused key and decides what the palette lists. A refusal carries its reason.
- **The race token is the core's.** At action time the session reads the base again and builds the selection from the patch *on screen*; the core refuses when the `index` line, the index entry or the work tree no longer match. Nothing is applied against a diff the person did not see. The session's own "stale" mark only saves a round trip with a clearer message.
- **Undo records states, not recipes.** Each entry holds, per path, the state before and after (an index entry, work-tree bytes and mode, or a Trash item); an undo applies only if the file is still as the action left it, otherwise it changes nothing and says why. There are 50 levels, and the cap is 1 MB per file and 4 MB per entry, counting the "before" and the "after" bytes (a 1 MB file costs 2 MB). A discard over the cap asks first and registers no undo; any other entry over the cap drops its "after" bytes, so its undo still works but its redo is refused. One action, even over several files, is one ⌘Z. Entries survive a refresh and end with the session; kept bytes stay in memory and are never written to disk.
- **Undo goes through the responder chain, not the window.** `DiffNSTable` is the first responder: it answers `undoManager`, `undo:` and `redo:` with the review's manager and sets the menu titles ("Undo Stage Hunk"), and answers `responds(to:)` only while the review is the focused document. *Why:* a window that has been asked for its `undoManager` once keeps the one it made, and the Edit menu asks early, so a window-delegate answer (`windowWillReturnUndoManager`, the first design) never took effect; CI on a Mac found it. A text field of the review keeps its field editor's undo. Known limit: if focus sits on the file list rather than the table, Undo is the window's.
- **Discards confirm by scope and by cap.** A discard asks first when it cannot be undone (over the cap), when it is a whole file, or when it covers several files, and the sheet says whether it can be undone; a hunk or line discard within the cap applies at once (`ReviewDiscardPlan.asks`). New untracked files go to the Trash so they can come back. An open editor tab with unsaved changes in the file refuses a **discard** (stage and unstage stay available, because they do not touch the work tree), and a clean tab reloads after a discard.
- **"Stage all viewed" is partial-failure aware**: it stops at the first refusal and says how far it got; one Undo restores exactly what it did.

## Notes and delivery (#387, #393)

- **A note is a quotation plus anchors.** `ReviewNote` holds the text, the file's path, the scope it was written in, the kind (line, range, hunk), two `Anchor`s (side, line, text, up to two lines before) and the quoted lines. A line number means what the scope's two sides are (Unstaged: index vs work tree; Staged: HEAD vs index; All: HEAD vs work tree; Branch: merge base vs work tree), so the scope is stored and the message names the version.
- **Finding the lines again has two tiers only**: same side, number and text; else the nearest line with the same text *and* the same lines before. Anything else is "outdated". A note is resolved only against a diff of its own scope, and again at send time against its own scope, never against what happens to be shown. Under `-w` notes are not resolved and Add Note is off, because the context is not the file's.
- **One inbox per worktree per process**, shared by every window, saved in `review-notes.json` beside the viewed marks; an unreadable file is moved aside, never overwritten, and a newer version is never written over.
- **Delivery is a paste, never a keystroke.** The target must be a live agent pane that is not blocked (a blocked agent may be showing a question a paste could answer); the text is sanitised (controls and ESC removed, bidirectional controls shown as visible escapes, so a quotation cannot hide code or end a bracketed paste); a multi-line note goes only where the paste is known to be bracketed; and what is sent is exactly one paste event, no Enter. When any rule fails the note goes to the clipboard with the reason. The interface says "Pasted into …; check it before sending", never "delivered". See [`review-notes.md`](review-notes.md) for the person's side.
- **The tray owns no policy.** Eligibility lives in `ReviewNoteDelivery` (Foundation-only, tested with a fake destination and clock), so ordering, the wait for the pane and the timeout are tested without a Mac.

## The keyboard (#394)

The table of keys is `ReviewCommand.shortcut`, and the menu, the palette and [`review-shortcuts.md`](review-shortcuts.md) read it from there.

- **A key is the review's only while the diff table has the keyboard.** Availability, not routing, decides this: `WoolooCommandAvailability` turns the keyed commands off otherwise, so the same key reaches a text field, the editor or a terminal. ⌘F is exclusive by availability among the editor, a terminal and the review, with a test of the three states.
- **A terminal never sees a review key**, and the review never swallows a terminal's: a terminal acts on Herdr's direct ⌘ bindings only while it is first responder, and a prefix typed just before the keyboard leaves it is dropped.
- **The final table differs from the epic's proposals in three places**, each for a reason: ⌃⌥ arrows are VoiceOver's modifier; ⌘' and ⌥⌘' are punctuation that moves on other layouts; ⌥⌘Z is next to Undo. The table is arrows and letters only, so it reads the same on every layout.
- **Movement selects.** Next/Previous Change select the changed lines of a hunk, across files; Previous File from inside a file goes to that file's first change before the previous file. A selection of every changed line of a hunk is the hunk for the core (same patch), so Stage on it equals the hunk button.
- **"And Next" waits for the read.** Stage/Unstage/Discard "and Go to Next" decide the next target only once the touched file's patch has been read again or the file has left the list (the target is dropped after ten seconds, or when the person moves the selection); a refused or undone action keeps the selection. Mark Viewed and Go to Next File skips viewed files.
- **Find in Review** is a pure matcher (`ReviewFind`) over loaded lines. Add Note (⌥⌘N) is keyed like the others and, when the key is unhandled, says why (nothing selected, whitespace ignored, revealed context).
- **Announcements.** What an action did, or why it did not, is announced to VoiceOver (`ReviewAnnouncement`), since a key says nothing by itself.

## Reading views and the emphasis rule (#395)

- **One wrap option** for Unified and Split. An unwrapped Split draws its gutters and separator at the visible rect, so a sideways scroll redraws every visible row and the clip view must not blit (`copiesOnScroll` is off for it).
- **Narrow reads as Unified.** The effective mode is Unified when the preference is Split and the table's own width is under 900 pt; the preference is never written, and a hint ("Narrow: shown as Unified") says so. The width is the scroll view's frame, which the mode cannot change, so it cannot oscillate.
- **Compare with Disk shows the file once**, with one header, and files with no text diff (binary, LFS pointer, too large, submodule) show a placeholder in a file tab, as in the review.
- **The emphasis rule (F15).** The fill behind edited words is the highest α from 0.35 down to 0.06, per theme and kind, at which (1) the plain text keeps `max(0.8 × its contrast on the line, the highest of 4.5/3.0 it already had)`, (2) every syntax colour keeps 0.8 of its contrast on the line, and (3) the fill is visible against the line (contrast ≥ 1.1 or OKLab ΔE ≥ 0.02). Every step is tried, highest first, because contrast is not monotonic in α. *Why proportional:* an absolute 3:1 for syntax colours failed in every theme (Nord's comments are 1.34:1 on the plain line, so no emphasis can give them 3:1); 0.9 fails 17 of 36 theme × kind cells and 0.8 passes all 36. No theme falls back to an underline: when none passes, the theme test fails and names the theme, kind and colour. `DiffEmphasisTests` prints the table per run.

## Accessibility (#396)

Requirements: [`diff-engine`](../openspec/specs/diff-engine/spec.md) (the VoiceOver requirements). Design and reasons: [`review-accessibility`](../openspec/changes/archive/2026-12-18-review-accessibility/design.md). What a person hears: [`review-shortcuts.md`](review-shortcuts.md), "VoiceOver in the diff".

Already in place from earlier issues: a row's label, role and selected state live on the `NSTableRowView` (`DiffRowLabels`), so VoiceOver never meets a row inside a row; the table implements `accessibilitySelectedRows` and posts `selectedRowsChanged`; labels truncate at 200 characters; actions announce their result (#394); the narrow-mode hint is a `Text` read as the picker's neighbour. #396 adds the rest:

- **Rotors, not a second list.** Every change is already a row element, so the table registers three `NSAccessibilityCustomRotor`s (`DiffRotors.swift`): Files (file headers), Changes (hunks with an added or removed line) and Changed Lines. The items, their order, their labels and the stepping are pure (`DiffAccessibilityModel.rotorItems`, `step`, in `DiffAccessibility.swift`) and tested without a Mac. An item's label names its file, because VoiceOver reads it out of context.
- **Stand-ins, so a rotor never ends early.** The table holds a file's hunks only when it is expanded and its patch is read. For a collapsed file, and for one whose patch is not read yet, Changes and Changed Lines list one stand-in where its changes would be ("src/b.txt, collapsed, 3 added, 1 removed", "…, changes not loaded yet, …"; the counts are the listing's numstat, which is all that is known). Landing on a stand-in shows its header and **clears the selection** (⌘Y and ⌘⌫ must not act on the hunk selected before; the keyed commands turn off). **A rotor never expands a file**: expanding would change the layout under VoiceOver. A not-loaded file **asks for its patch** (`ReviewSession.needsPatch`, which adds the path to the visible set so the normal batch reads it; `reveal` only scrolls), and the next search goes on into its hunks. A file with no text hunks (binary, LFS pointer, submodule, too large) is not a change and gets no stand-in; Files lists it.
- **Landing is deferred to the end of the turn and coalesced.** The Rotor menu (VO-U) may call the search delegate once per item to list them. A search only builds and returns the row's element; selecting, scrolling and asking for a patch happen on the next run-loop turn, and a newer search in the same turn replaces the pending one (`scheduleLanding`). The scroll is deferred too, because scrolling is what makes the table report its visible files and so read their patches, which listing 50 items must not do. If Mac check 4.1 fails, landing moves from the search to the moment VoiceOver brings the element into view or focus.
- **A rotor move selects.** Otherwise VoiceOver is on hunk 4 while the selection stays on hunk 1 and ⌘⌫ discards hunk 1. The target is a hunk's changed range, a line, or a file's first change (the header alone when nothing is loaded).
- **`DiffSelectionOrigin`** says who moved the selection, and the rules are a pure table:

  | Origin | Examples | Posts focus | Drops a pending "and Next" |
  |---|---|---|---|
  | `person` | next/previous change or file, Mark Viewed and Next onto a loaded hunk, a click, the line keys | yes for the jump commands (`select(hunk:)`), while VoiceOver runs; a click, the line keys and the `reveal` path do not post | yes |
  | `review` | the next target after a refresh, a restored selection, the move after a stage | no | no |
  | `assistive` | a rotor result, a custom action's own selection | no | no |

  *Why three:* a person's move must pull the VoiceOver cursor along (otherwise keyboard selection and the cursor drift apart); VoiceOver's own moves must not echo it back; a refresh or a stage must never steal the cursor.
- **Focus posting.** For a person's move the table posts `focusedUIElementChanged` for the row, after the scroll and the layout have made its view. The poster and `isVoiceOverEnabled` are injectable, so tests check one post, and none with VoiceOver off, for the review's own move (`.review`), on a refresh or for an assistive selection. Whether VoiceOver follows a row view the table's `accessibilityFocusedUIElement` does not return is Mac check 4.3; if it does not, the focused child becomes the selected row.
- **Header custom actions go through `perform`.** A hunk header offers Stage, Unstage, Discard and Add Note; a file header Stage, Unstage, Discard File and, with viewed state, "Mark as viewed" or "Mark as not viewed" (`DiffRowActionSpecs`). The table asks for them when VoiceOver does, drops the ones `actions.availability` refuses at that moment, and each calls `onAction`, the call the header buttons make, so announcements, undo and the discard rules (a hunk at once, a file after the sheet) are the same and nothing announces twice. Add Note is not on a file; Mark Viewed is not a `DiffAction` (it is not Git and not undoable) and reaches the review through `onToggleViewed`, which only the review passes.
- **The file-list element.** Each row of `ReviewFileList` is one element (`ReviewFileRowLabel`: "a.txt in src, modified, 3 added, 1 removed, not viewed") with the viewed toggle as an extra named action; the row's default action still selects the file and scrolls to it.
- **Not testable in CI:** that VoiceOver speaks the items, follows the focus post, lists 50 items without moving or reading anything, and finds a row that was not scrolled to. These are Mac checks 4.1–4.4 on #397.

## Performance and the Mac pass

The budgets are the epic's, not gates; they are a final check on a Mac (`docs/perf/README.md`, "Diff engine" and "Review Changes").

**Run:** `scripts/diff-bench.sh` (Release, offscreen 1200×800 window, a synthetic 10,000-row wrapped Split diff of 200 files, `WOOLOO_BENCH_REPEAT` repetitions, default 5). It prints each case's median, min and max against its budget and writes `build/perf/diff-<stamp>.jsonl`.

| Case | Budget (median) | Baseline file |
| --- | --- | --- |
| `model` (patch bytes → `ParsedDiff` → `DiffRows.build` → heights) | ≤ 30 ms | `docs/perf/diff-baseline.jsonl` (not recorded yet) |
| `first-paint` (`apply` to first completed draw) | ≤ 100 ms | same |
| `scroll-worst-frame` (120 steps) | ≤ 16 ms | same |
| `resize` (1200 → 900 with wrapping on, to the visible rows redrawn) | ≤ 50 ms | same |
| `split-unwrapped-first-paint` | ≤ 100 ms | same |
| `split-unwrapped-hscroll-worst-frame` (120 steps over a 10,000-cell line) | ≤ 16 ms | same |

There is no recorded baseline yet: `docs/perf/diff-baseline.jsonl` does not exist, and the script compares each median with the budget above, not with a file. A regression is a case over its budget; once the first Mac run is judged good, `scripts/diff-bench.sh --save-baseline` writes the file for later comparison. The numbers for the unwrapped Split cases are not in `docs/perf/README.md` yet (it says so); record them there. Other `docs/perf/` files (`bench-baseline.jsonl`, `editor-baseline.jsonl`, `markdown-baseline.jsonl`) belong to the terminal, editor and Markdown benchmarks and are not affected by the review.

**Review Changes on a large worktree** has no script: its checks (#390's 2, 3 and 6) are measured by hand on a large worktree. With `WOOLOO_METRICS_FILE` set, every git command of `WorkspaceFiles.run` becomes a `proc` event with its label and whether it ran over SSH, so a refresh's and a poll's cost is the sum of the `proc` events after a file save. Expect: a first load of two batches (the list, then the changed paths' details); a refresh of one saved file that touches only that file's patch; no `index.lock` taken and `.git/index` unchanged in bytes and mtime; an SSH worktree polling one remote `cksum` every 2 s and backing off to 10 s.

## Where to start when changing something

- A new action: availability in `ReviewActions` (pure), the write through the staging core's lock protocol, an undo entry that records states, a command in `ReviewCommand` (menu, palette, availability), an announcement.
- A new key: `ReviewCommand.shortcut`, then `ReviewShortcutsTests`, which checks it against every other menu and the editor; keep it to arrows and letters.
- A new read: through `ReviewPatchRead`/`WorkspaceFiles` with plumbing and `GIT_OPTIONAL_LOCKS=0`, never `git diff` or `git status` without it.
- A change to emphasis colours or themes: `DiffEmphasisTests` must still pass in every theme.
- Mac-only behaviour (undo through the Edit menu, key routing, VoiceOver) is covered by the epic's Mac checklist on #397, not by CI.
