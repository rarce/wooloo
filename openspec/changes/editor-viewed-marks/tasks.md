## 1. Pure rules (Foundation only)

- [x] 1.1 `EditorViewedItem.of(...)`: the table of design 3 with the reasons ("Save first"), what the item shows (title, symbol name, help, accessibility value) and whether ⌥⌘V applies.

## 2. The shared marks

- [x] 2.1 `ReviewViewedMarks` and `ReviewViewedBoard`: the store of a root, `loadFailed`, `mark`/`unmark`/`toggle`/`prune`/`reloadForOpen`/`save`, published only on change; one object per file and root.
- [x] 2.2 `ReviewSession` uses it: `viewed` read-only over `marks.store`, its mutations through the object, an observer that refreshes decorations and the "only not viewed" list for a change it did not make; its `viewedLoadFailed`, recover and adopt logic move into the object.

## 3. The editor

- [x] 3.1 `WorkspaceFiles.reviewViewedKey(path:at:)` in `WorkspaceFiles+Review.swift`: `hashScript`, the two `diff-index` raws parsed by `ReviewReadParsing.raw` and `headBlobSection`, the listing's rules for the HEAD blob and whether the file is listed; nil for an unknown part.
- [x] 3.2 `EditorViewedModel` (main actor): the worktree's marks, the key computed again when the version, the path or the worktree changes (epoch, off the main thread), `isViewed`, the availability, `mark()`, `unmark()`.
- [x] 3.3 The status bar item in its own file (`viewedItem`), a leading item after the counts; `EditorChromeContext` carries the model.
- [x] 3.4 A row in the editor's one registration on the review target for `.markViewedAndNextFile` (only marks; only with the keyboard and a markable file).
- [x] 3.5 Marking, or Review marking the open file, drops #444's baseline (`onDismissChange`).
- [ ] 3.6 `docs/editor-viewed-marks.md`; archive the change, merging its deltas (the editor-chrome block that is in specs by then, keeping the other items).

## 4. Tests (CI, macOS; the pure ones Foundation only)

- [x] 4.1 The item: no worktree, no key, dirty ("Save first"), listed nowhere, staged and undone, viewed (item unmarks, command does not), markable.
- [x] 4.2 The shared object: a mark through one holder is seen by another; a save of one does not drop the other's mark; a mark made in tab A survives tab B opening before the save; an unreadable file keeps the mark in memory and saves it later; other roots' marks survive a save.
- [x] 4.3 The editor's key equals Review's entry key for the same file, including a symlink (link text hashed, target opened), a file added since HEAD (empty blob), a renamed file with and without changes, a file staged and then undone, and one with a clean filter (no filter run).
- [x] 4.4 A mark from the editor appears in a Review session of the worktree and survives that session's save; the mark resets when the content changes.
- [x] 4.5 The model: dirty buffer cannot be marked ("Save first"); a stale key answer is dropped; marking drops the baseline of #444.
- [x] 4.6 Review keeps working: counters, "only not viewed", stage all viewed, prune on a scope change, all unchanged.

## 5. Checks on a Mac (collected in #455)

- [ ] 5.1 Mark in the editor and see it in a Review tab that was already open, and the other way round.
- [ ] 5.2 ⌥⌘V in the editor with and without the keyboard there; the menu item's state follows.
- [ ] 5.3 The item at a narrow width and with VoiceOver.
- [ ] 5.4 A file that is a symbolic link.
