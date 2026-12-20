## Why

Issue #446 (E3) of the editor epic (#441), decision D3 (F7). To know "what did this say before?" or to undo a hunk an agent wrote, today a person has to go to Review. The peek shows it in place: the old lines of the hunk, with a way to put them back in the buffer, to note it for the agent, or to open it in Review. It never stages: Stage stays in Review.

## What Changes

- **A peek at a change**, an `NSPopover` anchored to the hunk's rect (`EditorHunkGeometry` of #443). It opens from:
  - a click on the leading strip of the gutter (an `NSClickGestureRecognizer` on `controller.gutterView`, `EditorGutterHit` deciding what it hit; no change to `Vendor/`). The line numbers still do not respond to clicks: they start at 20 pt, outside the 12 pt strip. A note mark of #449 (a subview of the gutter inside the strip) takes the click first: the recognizer declines through `EditorNoteMarkView.isMark(at:in:)`;
  - a click on a marker of the changes ruler (which also scrolls to the change as before), or a VoiceOver press on its accessibility button (#445), which opens it with the focus;
  - the palette command "Show Change" (`EditorCommand.showChange`), with no default shortcut: the editor shows the change the cursor is in, else the next one (available only with changes).
- **An unstaged hunk** shows the lines the index had, recomputed from the index text, with spaces and tabs visible (`·`, `→`) and the label "Whitespace only" when the old and new lines differ only in whitespace. Its actions: **Revert in the editor** (replaces the hunk's range of the buffer with the index's lines, in one undoable edit, nothing written to disk; the tab is left with unsaved changes and its document status says "Unsaved: ⌘S writes the file"; saving goes through the existing version check), **Add Note…** (the composer of #448; disabled with the reason as help when it does not apply), and **Open in Review** (in the scope of the hunk: staged or unstaged).
- **A staged hunk** (outlined in the gutter) shows the text of HEAD and offers only **Open in Review**. There is no Stage.
- **Accessibility and keyboard:** the popover is announced as a group and its actions are buttons. Opened from the keyboard it takes the focus and Esc returns it to the editor. Any edit closes it.
- **Always the buffer as it is now, without a freeze:** the popover uses the published hunks when they are current and otherwise a diff on the coordinator's own queue (dropped if the text changed meanwhile), so a click shortly after typing never reverts the wrong lines and never blocks the editor.

## Capabilities

### New Capabilities

- `editor-hunk-peek`: the peek, its ways of opening, revert, and what it shows for unstaged and staged hunks.

### Modified Capabilities

- `editor-change-walk`: pressing a ruler marker (a click, or VoiceOver) also opens the peek.

## Impact

- Code: new `EditorHunkPeek.swift` (pure: old lines, visible whitespace, whitespace-only, the revert edit), `EditorHunkPeekView.swift` (the popover's SwiftUI view), `EditorHunkPeekCoordinator.swift` (the popover and the gutter recognizer), `EditorLineChanges.swift` (the ruler's click and press, `bases` readable), `CommandPalette.swift` and `WorkspaceDocumentView.swift` (`showChange`, revert through the existing undoable replace), `project.pbxproj`, tests.
- Depends on #443 (hunks, geometry, hit test), #445 (ruler) and #448 (the composer, and the keyboard signal); #449's `isMark(at:in:)` is wired when it is on the epic. No change to `Vendor/` and to `Review*`.
