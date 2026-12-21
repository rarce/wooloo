# The editor in an ADE

A map of what the editor does for someone who supervises agents (epic #441, issues #442–#454), for whoever touches it next. It states what the person sees, the decision and the reason for it, and the files that own it. The detail is not repeated here: a requirement lives in `openspec/specs/` and nowhere else, and each issue's reasoning is in its archived design under `openspec/changes/archive/2026-12-20-*/design.md`. When this page and a spec disagree, the spec wins; when a spec and the code disagree, the code has a bug or the spec needs a change.

The editor does not know who wrote a file. It knows that the file on disk changed and when it saw that, so its texts say "Changed on disk · 12:03" and "the disk version from 12:03", never "the agent". It authors nothing for an IDE (no language server, no formatting); it answers the questions of supervision: what changed, where, what was it before, have I read it, and what do I tell the agent.

| Area | Spec (`openspec/specs/`) | Archived design (`openspec/changes/archive/2026-12-20-…`) | Issues |
| --- | --- | --- | --- |
| Status bar, menu and host actions | [`editor-chrome`](../openspec/specs/editor-chrome/spec.md) | [`editor-chrome-host-actions`](../openspec/changes/archive/2026-12-20-editor-chrome-host-actions/design.md) | #442 |
| Changes of the file, with their base | [`editor-git-changes`](../openspec/specs/editor-git-changes/spec.md) | [`editor-change-model`](../openspec/changes/archive/2026-12-20-editor-change-model/design.md) | #443 |
| Changed on disk | [`editor-disk-changes`](../openspec/specs/editor-disk-changes/spec.md), [`editor-disk-changes.md`](editor-disk-changes.md) | [`editor-changed-on-disk`](../openspec/changes/archive/2026-12-20-editor-changed-on-disk/design.md) | #444 |
| Walking the changes | [`editor-change-walk`](../openspec/specs/editor-change-walk/spec.md) | [`editor-walk-changes`](../openspec/changes/archive/2026-12-20-editor-walk-changes/design.md) | #445 |
| Peek and revert | [`editor-hunk-peek`](../openspec/specs/editor-hunk-peek/spec.md) | [`editor-hunk-peek`](../openspec/changes/archive/2026-12-20-editor-hunk-peek/design.md) | #446 |
| Notes on a file, from the editor, in the margin | [`review-notes`](../openspec/specs/review-notes/spec.md), [`review-notes.md`](review-notes.md) | [`review-notes-worktree-anchor`](../openspec/changes/archive/2026-12-20-review-notes-worktree-anchor/design.md), [`editor-notes`](../openspec/changes/archive/2026-12-20-editor-notes/design.md), [`editor-margin-notes`](../openspec/changes/archive/2026-12-20-editor-margin-notes/design.md) | #447, #448, #449 |
| Viewed | [`editor-viewed-marks`](../openspec/specs/editor-viewed-marks/spec.md), [`editor-viewed-marks.md`](editor-viewed-marks.md) | [`editor-viewed-marks`](../openspec/changes/archive/2026-12-20-editor-viewed-marks/design.md) | #450 |
| Keep Mine | [`editor-keep-mine`](../openspec/specs/editor-keep-mine/spec.md) | [`editor-keep-mine`](../openspec/changes/archive/2026-12-20-editor-keep-mine/design.md) | #451 |
| Review from the editor | [`editor-review-entry`](../openspec/specs/editor-review-entry/spec.md) | [`editor-review-entry`](../openspec/changes/archive/2026-12-20-editor-review-entry/design.md) | #452 |
| Jump history | [`editor-jump-history`](../openspec/specs/editor-jump-history/spec.md) | [`editor-jump-history`](../openspec/changes/archive/2026-12-20-editor-jump-history/design.md) | #453 |
| Polish | [`editor-polish`](../openspec/specs/editor-polish/spec.md) | [`editor-polish`](../openspec/changes/archive/2026-12-20-editor-polish/design.md) | #454 |

**In-app help (#482).** Help › Editor and Review Help (`EditorHelp`, `EditorHelpView`) explains changed-on-disk, Keep Mine, viewed marks and the keys to someone using the app. Its text holds `{action}` tokens, never keys; the sheet fills them from `WoolooCommandItem.shortcutLabel`, and `EditorHelpTests` fails on a key typed by hand. The banner has an icon-only Help button (`DocumentBanner.onHelp`) the strips that say a file changed on disk or that saving will overwrite it have the same button (#479), and the viewed item's tooltip names the item.

## The shape of it

```
WorkspaceDocumentView (the editor of one tab, WorkspaceDocumentView.swift)
  ├─ EditorChromeContext → EditorStatusBar / EditorDocumentMenu    leading and trailing items, each in the file of its feature
  ├─ EditorHostActions                                             what the window gives the editor, one defaulted field per action
  ├─ EditorLineChangeCoordinator (EditorLineChanges.swift)         the file's changes against the index and HEAD → EditorHunk, EditorHunkGeometry
  │    ├─ EditorChangeWalk, EditorChangeItem                       "Change n of m", ⌃⌘↓/↑, the ruler
  │    ├─ EditorHunkPeekCoordinator / EditorHunkPeek               the popover and its Revert
  │    └─ EditorReviewEntry                                        Review File, Review Change at Cursor
  ├─ EditorUnseenChanges / EditorDiskChange / EditorUnseenTint / EditorUnseenMarks, EditorUnseenRings     the baseline, the notice, the tint, the gutter rings (WorkspaceDocumentStore holds it)
  ├─ EditorKeepMine / EditorKeptEditsItem (the strip)               Keep Mine and the overwrite strip
  ├─ EditorViewedModel / EditorViewed → ReviewViewedBoard          the viewed mark, shared with Review
  ├─ EditorNoteModel / EditorNotes / EditorNoteMarks               notes from the editor and their margin marks → ReviewNoteInbox
  ├─ EditorJumpHistory (kept by WorkspaceDocumentStore)            ⌃- and ⌃⇧-
  └─ EditorReviewCommands + EditorKeyboardFocus                    the ReviewCommands the editor answers, only with the keyboard
```

Everything that can be written without AppKit or Herdr is Foundation-only and tested without a Mac (`EditorDiskChange`, `EditorKeepMine`, `EditorViewed`, `EditorChangeWalk`, `EditorHunk`, `EditorHunkPeek`, `EditorReviewEntry`, `EditorJumpHistory`, `EditorNoteMarks`, `EditorNoteProjection`, `EditorPolishText`). The tests that need a text view, a window or a real repository run on macOS CI.

### The tab is a binding by id, and a task does not hold a copy across an `await` (#492)

`WorkspaceDocumentView` used to get its tab as an index binding into the store, `$documentStore.documents[index]`. A `.task`, a `Task {}`, a key monitor or a registered command (`registerTargets`) keeps the view value it started with, binding included, so it kept the tab's index as it was: a tab closed earlier in the meantime moved the index, and the closure then read past the end of `documents` (a crash) or read and wrote another tab. The find notice's task (5 s) was the one found.

Now `ContentView.editorView(at:)` gives the view `WorkspaceDocumentStore.binding(for:backupID:hint:fallback:)` (an extension at the end of `WorkspaceDocumentView.swift`): a read finds the tab by its `backupID`, a UUID that is unique among the open tabs and compares without building anything (`id` is a string made on each read), trying the index the view was built with first, so the usual read is one subscript and builds no id. If the tab is closed, a read gives the value known when the view was built; a write goes to the tab and is dropped if it is closed or has become another file (only a write compares `id`, which on SSH costs a hash). Nothing is kept beyond that, so nothing can go stale. This closes the whole class, closures that live beyond the body included.

The rules that remain, since the binding cannot stop a task from using a value it copied:

- **A task does not act on a `document` copied before an `await`.** Read what it needs into locals before the first `await` and, after it, either write only `@State` and the reference models the view owns (`lineChangeCoordinator`, `blameCoordinator`, `notes`), or let the task only say that something happened: set a `@State` tick (`firstChangeDeadlineTick`, `endedFindNotice`) and let an `.onChange` do the work with the binding as it is then.
- **Closures built in `ContentView.editorView(at:)` go through the store by the tab's id** (`EditorHostActions`: `onSaveThen`, `onDismissChange`, `onReplaceText`), never by index.

## The chrome (#442)

- **A list of items, each in the file of its feature.** The status bar has *leading* items (outside any width-dependent hiding) and *trailing* items (which compact as the width shrinks); the "…" menu is a list too. Adding an item adds a file, not an edit in another item (`EditorStatusBar.swift`, `EditorDocumentMenu.swift`, `EditorChromeContext.swift`). *Why:* the epic added eight items to one bar; a single view that knew them all would have been edited by every issue.
- **Order of the leading items:** the document status (which truncates), the save progress, the notes count, the position among the changes, the viewed state, and for a Markdown preview the hint about changes. The two warnings that ask the person to act, the Keep Mine overwrite message and the changed-on-disk notice, are *strips above the text* (`DocumentBanner`, the conflict banner's component), not items: they were items until #479 and at 360 pt were cut and scrolled out of reach, which broke the rule that they never hide. The exact order and short forms are the spec's.
- **`EditorHostActions`** is every closure the window passes to the editor, as one value with a default for each field, so an action is one field and the callers and tests that do not use it do not change. The actions that open Review default to nil.

## The changes of a file (#443)

- **Two bases.** The editor reads the index blob and the HEAD blob of the file (`WorkspaceFiles.gitBases`) and diffs the text against the index; when HEAD differs from the index it also diffs against HEAD, and a change that is only staged becomes a staged hunk (`EditorLineChanges.analyse`, `EditorHunk` with `Base.index` or `.head`). A file the index does not have is untracked. *Why:* "uncommitted" means both, and a hunk that is staged must read differently from one that is not, because only the second can be reverted in the editor.
- **The gutter draws every changed line once; the hunk list is what actions use.** Where an unstaged hunk touches a staged one, the list keeps the unstaged one (documented in `EditorHunk.swift`).
- **One diff, off the main thread.** After a pause of 0.2 s from typing, or at once when the bases change, on a queue of its own; the result is published only when it differs. Over 1,000 inserted and removed lines the changed middle becomes one hunk instead of a search for the smallest edit. The bases are read again when the repository changes (`GitDirectoryWatcher` locally, `WorkspaceFiles.repositoryDidChange` everywhere).
- **A hit on the gutter** is the 12 pt strip at its left; a bar is hit between its top and bottom and a removed-lines wedge within 6 pt of its edge (`EditorHunkGeometry.swift`, `EditorGutterHit`). The gesture is an `NSClickGestureRecognizer` on the gutter, so the vendored editor is not patched for it.
- **The file's worktree** is found as Review spells it (`EditorWorktree.swift`): the deepest known worktree of the Space that holds the file, else Git's top level, with the path relative to it. *Why:* a note, a viewed mark and a Review tab must name the same worktree whichever way the file was opened.

## A file that changed on disk (#444)

The person's side is in [`editor-disk-changes.md`](editor-disk-changes.md). The decisions:

- **A baseline, not a diff against Git.** When a read replaces the text of a clean tab, the store keeps the text the person last saw (`UnseenChange.baseline`, `EditorUnseenChanges.swift`; the rule is `EditorUnseenBaseline.decision` in `EditorDiskChange.swift`). Reloads in a row keep the first one. *Why:* "what moved since I looked" is not "what differs from HEAD"; an agent may have been editing for an hour and the person still needs the last 30 seconds.
- **It goes only by something the person did**: closing the notice, closing View Changes (unless a newer reload came meanwhile), marking the file viewed (in Review or in the editor), saving, the file returning to the text they saw, or closing the tab. Showing the tab or undoing the reload does not end it. The tint is consumed when it is drawn, the baseline is not.
- **View Changes** compares Before (the baseline) with Now (the file as read) through the existing comparison view (`compareUnseen`, `WorkspaceDiskComparisonView`); the person's unsaved edits are never in it.
- **The time is this Mac's clock when the change was detected**, also over SSH, never the file's modification time. For 5 s after each reload the notice says "Changing…".
- **Announcements are paced**: VoiceOver hears "Changed on disk, 3 changes" at most once in 10 s, only for the focused tab of the key window (`EditorChangeAnnouncer`).

## Keep Mine (#451)

A tab with unsaved edits is not reloaded when its file changes. **Keep Mine** hides the banner and records the disk version it kept over (`EditorKeptEdits`: `overVersion`, `keptAt`, `changedAt`, in `EditorKeepMine.swift`), and a strip above the text says "Saving will overwrite the version on disk from 12:03" with Compare and Reload…. *Why:* the old Keep Mine made the tab believe the disk was what it had read, so the next ⌘S overwrote a version the person never saw without saying so. Now the overwrite question that exists still asks, and Overwrite writes only the version it asked about; if the file changes again the message goes and the banner returns (`WorkspaceDocument.diskState`'s `didSet` forgets the record). It is the first of the warning strips, before the changed-on-disk strip (`WorkspaceDocumentView.documentColumn`: someone's work comes first).

## Walking the changes (#445)

- **⌃⌘↓ / ⌃⌘↑ are Review's Next and Previous Change** (`ReviewCommand.shortcut`), extended to the editor: the same command, the same menu item, served by the editor while its text view has the keyboard and the file has changes. The editor registers on the review target through `EditorReviewCommands`, and `EditorKeyboardFocus` tells the menu when the keyboard moves. Walking wraps around.
- **Places, not hunks.** Changes that land on the same line fold into one place (`EditorChangeWalk.normalized`); a removed-lines marker lands on the line after them. The "n of m" of the status item, the announcement and the ruler all count places. The cursor goes to the start of the landing line.
- **The status item** says "Change 2 of 5", "4 uncommitted changes", "No changes" or "Not tracked" (nothing until Git's state is known), in short forms "2/5" and "4 ±" at a narrow width, and pressing it walks forward.
- **An accessible ruler.** `EditorGitOverviewView` (10 pt wide, "Git changes in document") has one button per place, labelled as the announcement ("Change 2 of 5, lines 12–18, modified"); pressing one reveals the change and opens its peek with the focus in it. ⌥-click opens Review at the change, and the context menu has "Review This Change".

## Peek and revert (#446)

- **A popover over the gutter bar**, from a click on the bar, the ruler or the palette's Show Change (⌥⌘P): the lines as they were (from the index, or from HEAD for a staged hunk), the whitespace shown (`·` for a space, `→` for a tab, `␍` for a CR), and "Whitespace only" when the two sides differ only by it.
- **Revert puts the old lines back as one edit of the buffer** that ⌘Z undoes; nothing is saved and the status bar says "Unsaved: ⌘S writes the file". It is offered only for an unstaged hunk of an editable file, and it refuses, with an announcement, when the text changed since the popover opened (`EditorHunkPeek.revertEdit`). *Why:* staging belongs to Review, which has undo and marks; the editor only undoes what it can take back.
- **Add Note… and Open in Review** are in the popover, so reading a change, answering it and handing it to Review are one gesture. Typing closes the popover.

## Notes for the agent (#447, #448, #449)

The person's side and the file format are in [`review-notes.md`](review-notes.md); the rules are in the `review-notes` spec.

- **A note can be anchored to a line of the file in the work tree**, not only to a diff (`ReviewNoteWorkTree.swift`, `anchoring: .workTree`). It has no scope, it is found again in the file as it is on disk by the same two steps as a note of a diff, and it is "Not in the file" only when its text or the file is gone. *Why:* what an agent was told must stay true after it rewrites the file, and a diff's line number does not.
- **The file `review-notes.json` is version 2 only while a note on a file exists** (decided at every save over all worktrees), so a wooloo that predates them shows an empty inbox rather than losing anything.
- **From the editor, ⌥⌘N is Add Note…** (`EditorNotes.swift`, `EditorNoteModel`). It notes the selected lines of the file *as saved*, so with unsaved edits it is **Save and Add Note…**: it saves first, and opens the composer only if the save wrote exactly this buffer (an untitled document still says "Save first: the agent reads the file on disk"); it refuses when the file changed on disk since the editor read it ("Reload first: the file changed on disk"). Outside a Git repository it is **Copy as Note…**, which stores nothing. The note goes to the inbox of the file's worktree; sending stays in Review's tray (`docs/review-notes.md`).
- **Sending from the editor** (`EditorNotesPopover.swift`, #481): the "3 notes" item opens a popover with the count, "Send to <agent>", Copy and Open in Review (the default). It is Review's send, not a second one: the editor asks the window for the review session of the file's worktree (`ContentCommands.reviewNoteSession`, which gives it the send context of the review's worktree location) and calls its `sendNotes` and `copyNotes`. Send Notes to Agent… (no key) opens the popover while the text has the keyboard.
- **In the margin** (`EditorNoteMarks.swift`, `EditorNoteMarksView.swift`): a note icon in the gutter on the line each note ends on, a digit when several end there, and a popover with the first three notes and "Open in Tray". With unsaved edits the saved lines are mapped onto the buffer with the line diff the change bars use (`EditorNoteProjection`); a note whose line the edits removed has no mark and the status bar's notes item adds an icon, "Save to see the notes on their lines". The tray's "Go to Line" opens the editor at the note's line.

## Viewed (#450)

The mark is Review's: one `ReviewViewedMarks` per marks file and worktree in the process (`ReviewViewedBoard`), keyed by `ReviewViewedKey(root, path, headBlob, contentHash)`, so a mark made in the editor shows in every Review tab and the other way round. The details and limits are in [`editor-viewed-marks.md`](editor-viewed-marks.md). In the editor:

- **The status item** says "Mark Viewed" or "Viewed" and exists only for a file Review lists. A buffer with unsaved edits shows it disabled, "Save first": the mark is of the file on disk.
- **⌥⌘V is `ReviewCommand.markViewedAndNextFile`.** In Review it marks and goes to the next file; the editor does the same (#481 N11): it marks (`EditorViewedModel.mark`, never unmarks; the status item does) and opens the next file that is not viewed, from the worktree's one `ReviewSession` (`EditorNextFile`, `docs/editor-viewed-marks.md`), and only while the editor has the keyboard and the file can be marked or is viewed.
- **A mark ends the baseline of "changed on disk"**, in this tab or another; unmarking does not bring it back.

## Review from the editor (#452)

- **Review File and Review Change at Cursor** (no default key) are in the "…" menu after a divider, in the palette and in the right-click menu. They open Review in the file's worktree at the file's first change, or at the change the cursor is in, in the scope that holds it (Unstaged for an unstaged hunk, Staged for one that is only staged). Disabled, they say why: "Not in a Git repository", "No changes", "Not tracked", "Save first: Review reads the file on disk". It works over SSH, and the targets are `EditorReviewEntry.file` and `.change`.
- **A Markdown file shown as its preview** shows its changes nowhere, so the status bar says "4 changes · not visible in the preview · Split", a button that switches to Split. The count is the walk's places.

## The jump history (#453)

⌃- goes back and ⌃⇧- forward (File menu, palette), only while the editor's text has the keyboard and there is somewhere to go, because a terminal reads ⌃- as C-_. A place is a tab and a line (`EditorJumpHistory.swift`); there is one history per Space, of 100 places, in memory. Go to File, Go to Line, Go to Symbol, a path clicked in a terminal, a result of search and an "open at line" from Review or the notes record the place left; opening from the explorer does not. A walk of changes records only where it started, so ⌃- returns to the start of a walk and not to each change. Going back or forward records nothing.

## Polish (#454)

A closed list, in [`editor-polish`](../openspec/specs/editor-polish/spec.md): indentation is detected per file from the first 200 lines (tabs or 2 to 8 spaces, never while typing, a choice in the status bar wins and persists with the tab); ⌘/ decides once for all selections and keeps each line's ending; a matching bracket pair is outlined (off beyond 8 selections); Return inserts the file's detected line ending (`TextView.insertNewline` in the vendored text view); find announces its count after a pause; Find in a diff tab says "Find works in Review" and offers Open in Review; the labels of inline blame, Wrap, the syntax picker and Select All Matches say what the control does; tabs, Quick Open and Go to Line follow the type scale; a binary file over SSH or a notebook that cannot change leaves no dead end; and the corner square is gone (the scroll view hides a scroller with nothing to scroll and, when both legacy scrollers show, the corner they draw, so the theme's background shows there, #480) and Compare is the prominent button of the conflict banner and of the overwrite strip, filled with the accent whether or not the window is key (`DocumentProminentButtonStyle`). The note marks and the change peek use the theme and the type scale, never above semibold, and the current find match is the ground's shade moved away from the text with a peach outline (3:1 on the ground), so comments stay readable on it (`WoolooTheme.activeMatchFill`).

## The keyboard

The editor owns no key of the review: it answers four `ReviewCommand`s (`EditorReviewCommands`, `WorkspaceDocumentView.reviewCommands`), each only while its text view is the first responder of the key window. The rules for where a key applies are in [`review-shortcuts.md`](review-shortcuts.md), not here.

| Key | Command | In the editor |
| --- | --- | --- |
| ⌃⌘↓ / ⌃⌘↑ | Next / Previous Change | Walks the file's uncommitted changes, wrapping around |
| ⌥⌘N | Add Note… | A note on the selected lines of the saved file; Copy as Note… outside Git |
| ⌥⌘V | Mark Viewed and Go to Next File | Marks the file viewed; does not move on |
| ⌃- / ⌃⇧- | Go Back / Go Forward in Editor | The jump history (File menu) |
| ⌘/ ⌘] ⌘[ | Toggle Line Comment, Indent, Outdent | Edit menu |
| ⌥⌘P | Show Change | The peek at the change the caret is in, else the next (Edit menu, palette) |
| ⌃⌘⌫ | Revert Change | The peek's Revert on the change the caret is in: a buffer edit, ⌘Z undoes it, nothing is written (Edit menu, palette) |
| none | Review File, Review Change at Cursor | Palette; both also in the "…" menu |

## Limits

- The editor only marks viewed files that have uncommitted changes (see `editor-viewed-marks.md`).
- A staged hunk that an unstaged one touches in part is partly absent from the hunk list: its gutter bars are drawn, but a click on the uncovered part opens nothing.
- The baseline of changes on disk is in memory only and is not kept for a file over 1,000,000 bytes or a notebook.
- A note is anchored to the file on disk: with unsaved edits it cannot be made, and the margin shows only the notes whose lines the edits kept.
- Nothing in the editor attributes a write to an agent, and nothing stages: that is Review's.
