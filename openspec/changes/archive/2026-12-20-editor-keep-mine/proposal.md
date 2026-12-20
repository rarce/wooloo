## Why

A tab with unsaved edits whose file changed on disk shows a banner with "Keep Mine". Today `keepEdits` sets the tab's version to the new disk version and the state to "current": the next ⌘S replaces, without a question, the newer file an agent wrote. The person said "keep my edits", not "overwrite whatever the agent writes next, unseen". Epic #441, issue #451, decision D7 (resolves F8).

## What Changes

- **Keep Mine** hides the banner but leaves the tab in the "changed on disk" state. The store records which disk version was kept over (`keptOverVersion`), when (`keptAt`) and when that change was detected (`changedAt`, the field #444 introduced; here also for a dirty tab).
- The banner is hidden only while the disk version is the one kept over. If the file changes again, the banner returns, and the state and ⌘S refer to that newer version.
- The status bar says "Unsaved · will overwrite the disk version from 12:03", with Compare. It is the highest-priority warning of the leading items: it never hides and goes ahead of #444's notice.
- ⌘S goes through the existing overwrite flow (`asksToOverwrite`, `overwrite`), with no new dialog. Overwrite writes only the version it asked about.
- Undoing all the edits still reloads the file, and forgets the kept version.

## Capabilities

### New Capabilities
- `editor-keep-mine`: what Keep Mine records, hides and asks.

### Modified Capabilities
- `editor-chrome`: the status bar's leading items gain the kept-edits message, first among the warnings.

## Impact

- `WorkspaceDocumentStore` (`keepEdits`, where a change on disk is detected, a clock for `changedAt`), `WorkspaceDocument` (kept edits; a `didSet` on `diskState` forgets them when the disk state moves on), `WorkspaceDocumentView` (`diskNotice`), a status bar item in its own file, `EditorChromeContext`/`EditorStatusBar`.
- The hooks are not touched: nothing assigns `EditorLineChangeCoordinator.onChange` or `onText`.
