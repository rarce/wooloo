## 1. The walk (pure)

- [ ] 1.1 `EditorChangeStop`, `EditorChangeWalk.next/previous/current`, `status`, `announcement`, `rulerValue`, `markerLabel` (Foundation only), `EditorChangeStop.stops(from:)` in `EditorLineChanges.swift`. _Tests: order and wrap with staged and unstaged changes (from `EditorLineChanges.changes`), from the middle of a change, between changes, deletions (also at the end of the text), one change, none; the texts; the ruler's value with 0, 1, 5, 10, 11 and 38 changes._

## 2. Registration (after #448)

- [ ] 2.1 The editor registers once on `window.review` (the slot holds one registration) with a table of the commands it serves (`.addNote` from #448, and these two), and answers for `.nextChange` and `.previousChange` with `hasKeyboard && !changes.isEmpty`, runs them, and invalidates on the keyboard signal of #448 and on the coordinator's `onChange`. No new `EditorCommand` and no new availability field. _Tests (`ReviewShortcutsTests`, `CommandPaletteTests`): all three commands available at once, none for another command; availability with an editor with changes and the keyboard, the editor panel without the keyboard (explorer or field), an editor without changes, the review's table and a terminal; no key twice at once; the palette lists Next Change once; a run reaches the editor and not another review view; restoring focus does not use a review view's closure._

## 3. The editor

- [ ] 3.1 `EditorLineChangeCoordinator.tracking`; `goToChange(forward:)` in `WorkspaceDocumentView` and the announcement.
- [ ] 3.2 The status bar item (the last leading item, observing the coordinator, with its short form).
- [ ] 3.3 The ruler's value and children; `revealMarker` takes a marker.

## 4. Texts, docs, project

- [ ] 4.1 `ReviewCommand.swift`'s comments, `docs/review-shortcuts.md`, CLAUDE.md.
- [ ] 4.2 New files in `project.pbxproj` (ids with the `C9` prefix).

## 5. Archive

- [ ] 5.1 Archive this change; merge `editor-change-walk` and the modified `change-review` requirement into `openspec/specs`.
- [ ] 5.2 The `editor-chrome` requirement is also modified by #448 and #449 (notes item). Whichever of #445 and #449 is archived second merges the block already in `openspec/specs/editor-chrome/spec.md` (leading order: status, save progress, notes, changes) and does not overwrite it with its delta.
