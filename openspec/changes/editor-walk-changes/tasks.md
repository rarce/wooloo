## 1. The walk (pure)

- [ ] 1.1 `EditorChangeStop`, `EditorChangeWalk.next/previous/current`, `status`, `announcement`, `rulerValue`, `markerLabel` (Foundation only), `EditorChangeStop.stops(from:)` in `EditorLineChanges.swift`. _Tests: order and wrap with staged and unstaged changes (from `EditorLineChanges.changes`), from the middle of a change, between changes, deletions (also at the end of the text), one change, none; the texts; the ruler's value with 0, 1, 5, 10, 11 and 38 changes._

## 2. Availability and commands

- [ ] 2.1 `ReviewCommand.worksInEditor`, `WoolooCommandAvailability.editorChanges`, `EditorCommand.nextChange/previousChange` (not listed), the route in `ContentCommands.perform(.review)` and in the palette's restore of focus. _Tests (`ReviewShortcutsTests`, `CommandPaletteTests`): the keys' availability with the editor (with and without changes), the review's table, the terminal, the explorer and the palette opened from each; no key twice at once; the palette lists Next Change once; the route reaches the editor target and not the review's._

## 3. The editor

- [ ] 3.1 `EditorLineChangeCoordinator.tracking`; the editor target's availability closure and `invalidate` on `onChange`; `goToChange(forward:)` in `WorkspaceDocumentView` and the announcement.
- [ ] 3.2 The status bar item (a leading item, observing the coordinator).
- [ ] 3.3 The ruler's value and children; `revealMarker` takes a marker.

## 4. Texts, docs, project

- [ ] 4.1 `ReviewCommand.swift`'s comments, `docs/review-shortcuts.md`, CLAUDE.md.
- [ ] 4.2 New files in `project.pbxproj` (ids with the `C9` prefix).

## 5. Archive

- [ ] 5.1 Archive this change; merge `editor-change-walk` and the modified `change-review` requirement into `openspec/specs`.
