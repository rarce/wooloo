## Why

Issue E5 (#449) of the editor ADE epic (#441), decision D5. A note written in Review or in the editor (#447, #448) lives in the tray; the editor, where the person reads the code, shows nothing of it, so the same line gets a second note. And a note on a file has no way back to its lines: the tray offers "Show in the diff" only for notes of a diff.

## What Changes

- **A mark in the margin** (`EditorNoteMarks.swift`, `EditorNoteMarksView.swift`): the lines that have a note that can be found in the work-tree file carry a note icon in the 20 pt the gutter keeps to the left of the line numbers. Marked are notes written on the file (`.workTree`) and notes of a diff whose new side is the work tree (Unstaged, All, Branch) and whose last line is a new-side line found in the file's text; a note on a removed line (`.old`), an outdated note and a note of the Staged scope are not.
- **Clicking a mark** shows the text of the notes on that line and "Open in Tray", which opens Review on the file's worktree with the tray visible (#448's `onOpenNotes`). The click is the mark's own: it never reaches the gutter's click handling (the change peek of #446).
- **Unsaved edits**: the notes are found in the saved text, and their lines are projected onto the buffer with the line edits the change bars use (`EditorLineChanges.lineEdits`). A line that falls in an edited stretch, or in a stretch the diff gave up on, is not marked, and the notes item of the status bar adds an icon, with "Save to see the notes on their lines" as its help and label, while a note is hidden for that reason.
- **Kept current** with a debounce after edits and at once when the inbox, the saved text or the file changes; the work runs off the main thread.
- **Go to Line in the tray** (`ReviewNoteTray.swift`): a note on a file has a button that opens the editor at the line the note is at now. Notes of a diff keep "Show in the diff".

No change to `GutterView.swift` or to the vendored packages: the marks are views of wooloo's own, subviews of the gutter.

## Capabilities

### Modified Capabilities

- `review-notes`: notes are marked in the editor's margin, and the tray goes to the line of a note on a file.
- `editor-chrome`: the notes item shows an icon while the margin hides notes for unsaved edits.

## Impact

New `EditorNoteMarks.swift` (the pure rules: which notes, which lines, the projection), `EditorNoteMarksView.swift` (the mark view, the gutter coordinator, the popover), `ReviewNoteTray.swift` (`fileLine`, the button, `goToLine`), `EditorNoteModel.swift` (the marks and the hint), `EditorNotesChrome.swift`, `EditorChromeContext.swift`, `WorkspaceDocumentView.swift` (a few lines: the coordinator and the updates), `docs/review-notes.md`, `project.pbxproj`, tests. Depends on #447 (work-tree notes and `ReviewNoteWorkTree`), #448 (the inbox the editor observes, `onOpenNotes`, `EditorNoteModel`) and #442.
