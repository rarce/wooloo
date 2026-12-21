## Context

The editor learns a file's changes in `EditorLineChangeCoordinator`, which exists only while the source editor is shown: in a Markdown preview there are no changes to read. #443 gave `EditorWorktree.worktree(ofFile:at:)`, the worktree's root and the file's path in it as Review spells them (also for a Space that is a subfolder of its repository, and over SSH, where Git runs through the machine's blocking queue), and #448 resolves it once per document into `EditorNoteModel.resolved`. Review's tab is keyed by the worktree root (`ContentCommands.openReview(root:)`, normalized), as the Changes tab, the Git bar and the notes' tray use it.

## Decisions

### 1. The editor hands Review the resolved worktree

`onReviewChange` becomes `((EditorWorktree.Resolved, _ line: Int, _ scope: ReviewScope) -> Void)?` and the view passes `notes.resolved` (the helper's answer for this document, already read for notes). `ContentView` gives it for every file of an editor, local or not, and it calls `ContentCommands.openReview(from:line:scope:)`: Unstaged reveals the path at the line, Staged enters the file in the Staged scope (`ReviewEntry.Target(stagedOnly: true)`), both through `openReview(root:)`, so the tab is the worktree's one. The old call used `document.location.root` and `document.path`, which for a subfolder Space or a file of another worktree named a path Review does not have.

### 2. Rules in a Foundation-only `EditorReviewEntry`

- `file(hunks:)`: the line of the first **unstaged** change (1-based) in Unstaged; when every change is staged, the first one in Staged (Review's default scope would not list the file); without changes, line 1.
- `change(atCursor:hunks:)`: `EditorHunkPeek.hunk(atCursor:in:)` (the hunk the cursor is in, else the next, else the first); nil without hunks; the scope is that hunk's.
- `availability(...)`: nothing applies, with no reason, while the lookup of the worktree (`EditorNoteModel.placement == .unknown`, which is its "pending" and is set only when the lookup has finished) or the file's Git state is pending, so "Not in a Git repository" is said only once it is true. Review File applies when the file is in some scope: an **untracked** file, which Review lists as added, is, and a tracked file without changes is in none ("No changes"). Review Change at Cursor needs a source, a tracked file ("Not tracked", as #445's item says), at least one change ("No changes") and no unsaved edits ("Save first: Review reads the file on disk"). When the host cannot open a review at all the items are absent, not disabled.

### 3. Where the entries are

- **"…" menu** (`EditorDocumentMenu`, a new `reviewItems` line after the path items): two buttons, disabled with the reason as help.
- **Palette**: `EditorCommand.reviewFile` ("Review File") and `reviewChange` ("Review Change at Cursor"), no shortcut. `showChange` already needs the editor to say it applies (#446, `editorHasChanges`); that becomes one general rule: the window asks the registered editor which of its commands apply now (`window.editor.isAvailable`) and the palette lists as available a command that is in `WoolooCommandAvailability.editorActions` when it is one of those the editor decides (`EditorCommand.editorDecides`: `showChange`, `reviewFile`, `reviewChange`). Review File needs only a file document (it works from the Markdown preview), the others a shown source.
- **Context menu**: `EditorNotesMenuCoordinator` already owns `textView.additionalMenuItems` (one slot), so it also builds the two items after Add Note…, from a list of `(title, enabled, reason, perform)` the view gives it.

### 4. The Markdown hint

An item in `EditorStatusBar.leadingItems`, the last one, because it is the changes count of the Preview mode, where the changes item does not appear (the "warnings" items of #444 come earlier in the list). It has the changes item's `layoutPriority(1)`, so the document status truncates before it does. It reads `context.markdownPreviewChanges`, the number of changes of the file counted for the preview, **places** as the changes item counts them (`EditorChangeStop.stops` over the gutter's changes), so the number is the one that shows when the person switches to Split, and shows only when the file is Markdown (`MarkdownDisplayMode.supports`, not a notebook), the mode is Preview and the count is above zero:

`4 changes · not visible in the preview` (singular: `1 change · …`), as one button whose label ends with "· Split" and whose action sets `document.markdownMode = .split`. At a narrow width it is `4 ± hidden` (`ViewThatFits`, as the changes item), still the same button, and the full text is its help and accessibility label. It truncates, never hides, as the other leading items. Nothing changes the mode but that button.

The count: the source editor, and with it `EditorLineChangeCoordinator`, is not mounted in Preview, so the view runs the same pure `EditorLineChanges.analyse` on the coordinator's queue for the preview: `gitBases` of the file (as `loadGitBases` reads them, off the main thread, over SSH too), then the hunks, keyed by the document's version, its text revision and a counter bumped when the repository changes or the app becomes active (the notification subscription of `sourceEditor` moves up to the document's view so Preview hears it too). The hunks also give Review File's scope and line in a preview. In Split and Source the coordinator's own hunks are the ones used.

## Risks / Trade-offs

- The Markdown count costs one `git` read and one diff per text revision while the preview is shown; it is `.utility` work off the main thread, and it is skipped for other files and modes.
- Review Change at Cursor with unsaved edits is disabled rather than guessed: the buffer's lines would not be the file's. Review File is not affected, since it names no line of the buffer.
- `EditorNotesMenuCoordinator` belongs to #448; the change to it is the list of extra items, small and after its own item.
