## Why

When an agent rewrites a file that is open without edits of yours, the editor reloads it silently (`WorkspaceDocumentStore.load`): the text moves under the cursor while you read, and nothing says what changed or when. In an ADE that is the common case: the agent writes, you read. Epic #441, issue #444, decision D1.

## What Changes

- The store remembers the text you last saw (the **baseline**) when a clean reload replaces the buffer, and keeps the first one across reloads in a row. It does not say who wrote the file, which wooloo cannot know.
- A leading item of the status bar, "Changed on disk · 12:03 · View Changes", with a close button, while a baseline is pending; "Changing…" while a reload happened in the last 5 s.
- A tint that fades over about 2 s on the changed hunks of the visible tab, right after a clean reload.
- "View Changes": the baseline against the file on disk (`savedText`, never the buffer), as "Before" and "Now".
- A tab that is not shown and has a pending baseline carries a marker, distinct from the unsaved dot; showing it shows the notice and the tint.
- VoiceOver is told once, at most every 10 s, only for the focused tab.
- Nothing is persisted, and no baseline is kept for a file over `WorkspaceFiles.maximumFileBytes` or for a notebook.

## Capabilities

### New Capabilities
- `editor-disk-changes`: the baseline, its lifecycle, the notice, the tint, "View Changes" and the announcements.

### Modified Capabilities
- `editor-chrome`: a leading item of the status bar for the notice, ahead of the waiting notes.

## Impact

- `WorkspaceDocumentStore` (the reload chokepoint, save, close, `diskComparison`), `WorkspaceDocument` (in-memory state), `WorkspaceDiskComparisonView` (a mode with "Before"/"Now"), `EditorStatusBar` and a new item file, a tint coordinator, the tab row's marker, `EditorLineChangeCoordinator` (its diff queue becomes shared, nothing else).
- Foundation-only rules in a new file, tested on Linux. #450 (Mark Viewed) and #451 (Keep Mine) call into the same store functions.
