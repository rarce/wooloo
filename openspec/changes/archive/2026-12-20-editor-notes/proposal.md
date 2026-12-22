## Why

Issue E4b (#448) of the editor ADE epic (#441), decision D4; it resolves finding F3 of the editor critique. The editor is where a person reads the agent's work with all its context, and a remark there today means finding the hunk in Review. #447 gave a note an anchor in the work-tree file; this change lets the person write one from the editor, see how many are waiting, and open them in Review to send, which stays the one place a send happens.

## What Changes

- **Add Note… from the editor** (`EditorNotes.swift`, `EditorNotesChrome.swift`, `WorkspaceDocumentView.swift`): the Review menu's Add Note… command (⌥⌘N, also in the command palette) applies while an editor has the keyboard, on the selected lines (the caret's line when nothing is selected, the first selection when there are several). It opens Review's own composer, which quotes what will be written, and adds a note anchored to the work tree (#447) to the inbox of the file's worktree, found with the worktree helper of #443 and written as the Space writes it, so it is the inbox the Review tab of that worktree shows. The editor's right-click menu has the same item.
- **Not with unsaved edits**: with a dirty buffer the command is unavailable and says why, "Save first: the agent reads the file on disk". An untitled document or a preview has no lines to note.
- **Outside a Git repository**: the command offers **Copy as Note…**: the same composer, the same quotation, and a button that puts the note's formatted text, as a send would paste it, on the clipboard. Nothing is stored.
- **"3 notes" in the status bar** (`EditorStatusBar.swift`, `EditorChromeContext.swift`, `EditorHostActions.swift`): a leading item shows how many notes wait in the file's worktree and opens Review on that worktree with the tray visible. Nothing is shown with none.
- **Review opens with the tray**: `ReviewSession` can be asked to show its notes tray when its surface is shown (`showsNotesOnAppear`), for a tab that opens and for one that is already open; `ContentCommands.openReview` takes `showingNotes`.
- **Sending is not here**: the tray, its target, `ReviewNoteDelivery` and its rules are Review's, unchanged.
- **The right-click menu** (`Vendor/CodeEditTextView`, `Vendor/PATCHES.md`): `TextView.additionalMenuItems`, a closure appended to the context menu, so the editor can add items without owning the menu; a click outside the selection moves the caret there first; a control-click opens the menu; and the menu's Copy and Paste run `copy(_:)` and `paste(_:)` (they ran `undo(_:)`, an existing bug).
- **A file that changed on disk** makes no note: "Reload first: the file changed on disk".

Not in this change: a note on a dirty buffer or on Review-less hosts, a send from the editor ("Add and send" is a candidate), margin marks and "Go to line" from the tray (E5), and the worktree helper itself (#443).

## Capabilities

### Modified Capabilities

- `review-notes`: a note can be written from the editor and copied outside Git; the tray can open with the review.
- `editor-chrome`: a leading status item for the waiting notes.

## Impact

New `EditorNotes.swift` (selection lines, availability, the model, the copy text) and `EditorNotesChrome.swift` (the status item, the sheet and registration, the context-menu coordinator); `WorkspaceDocumentView.swift` (a few lines: the model, the registration, the sheet), `EditorStatusBar.swift` and `EditorChromeContext.swift` (one item, two fields), `EditorHostActions.swift` (the worktree resolver and `onOpenNotes`), `ContentView.swift` (their wiring), `ContentCommands.swift` (`showingNotes`), `ReviewSurfaceView.swift` and `ReviewNoteTray.swift` (the tray on appear, the composer's button title), the vendored text view's menu, `docs/review-notes.md`, tests (`EditorNotesTests`), `project.pbxproj`. Depends on #442 (merged here as 26e210e: `EditorHostActions`, the status bar's leading items), #443 (`EditorWorktree`, used as it is: the inbox root is spelled as Review spells it) and #447.
