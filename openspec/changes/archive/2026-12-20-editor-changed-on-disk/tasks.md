## 1. Pure rules (Foundation only)

- [x] 1.1 `EditorUnseenBaseline.starts(...)`: whether a reload starts a baseline (a file tab, not the first read, the text replaced, no baseline yet, both texts and the path within the limits, not a notebook).
- [x] 1.2 `EditorDiskChangeNotice`: the text "Changed on disk · 12:03" and "Changing…" with a formatter and a clock passed in, `isChanging(changedAt:now:)` with the 5 s window, the VoiceOver text, the tab's label.
- [x] 1.3 `EditorChangeAnnouncer`: at most one announcement in 10 s, none unless the tab is focused, and the first one passes.

## 2. The store

- [x] 2.1 `WorkspaceDocument.unseen: UnseenChange?` (baseline, hunks, changedAt, generation, tint), not persisted.
- [x] 2.2 The reload chokepoint of `load(_:)` starts or keeps the baseline from the previous `savedText`; `changedAt`; the generation; the hunks off the main thread with `EditorLineChanges.unseenHunks(from:to:)` on the coordinator's queue (`queue` becomes internal, nothing else of that file changes); a stale result is dropped; empty hunks drop the baseline.
- [x] 2.3 `clearUnseen(_:)` and its callers: the notice's close, the comparison's close (when `savedText` is still what it showed), a save, a close of the tab; the entry point #450 will call.
- [x] 2.4 `WorkspaceDiskComparison` gets a `.sinceLastSeen` mode (baseline against `savedText`, `comparisonPatch` off the main thread); `compareUnseen(_:)`; its heading, "Before"/"Now" labels, no Refresh.

## 3. The views

- [x] 3.1 The status bar item `EditorChangedOnDiskItem` in its own file, a leading item after the save progress with `layoutPriority(2)` and the short form "Changed · 12:03": text, "View Changes", close, "Changing…" for 5 s, one VoiceOver element with actions; `EditorChromeContext` and `EditorHostActions` carry what it needs (the baseline's state, the two actions).
- [x] 3.2 The tint coordinator: a layer per unseen hunk over the text view, fading in about 2 s, static with Reduce Motion until the cursor moves from the selection recorded when it was drawn, consumed once, only by the editor of the focused tab, not for a dirty buffer, not hit-testable.
- [x] 3.3 The tab row's marker, its accessibility label and its menu title.
- [x] 3.4 The announcements, through the pure announcer, from the focused tab only.
- [x] 3.5 `docs/editor-disk-changes.md`.
- [x] 3.6 Archive the change, merging its deltas, in its own PR. This change's editor-chrome delta restates the block as #445's archive leaves it; whichever of #444, #445 and #449 is archived later merges the block that is in `openspec/specs` by then, keeping the other's items (the changes item and its short forms, the notes hint's icon).

## 4. Tests (CI, macOS; the pure ones also on Linux)

- [x] 4.1 Store lifecycle: no baseline on the first load; one on a clean reload; the first kept over reloads in a row with the hunks recomputed; each event that drops it (close notice, close comparison with and without a newer reload, save, close tab, hunks empty); ⌘Z leaves it; Discard Mine and Reload and Try Again start one; the byte limit and a notebook start none; a preview tab replaced loses it; a stale hunk result is dropped; the hunks of a CRLF file.
- [x] 4.2 "View Changes" compares the baseline with `savedText` and holds none of the unsaved edits.
- [x] 4.3 The notice text, "Changing…" for 5 s and not after, the announcer's pacing (five reloads in 8 s, one announcement; not focused, none).
- [x] 4.4 The tint is made from the unseen hunks and not from `diskReload`: `replaceText` makes none.

## 5. Checks on a Mac (collected in #455)

- [ ] 5.1 An agent writes to the open file: the notice, the tint per hunk and "Changing…" appear.
- [ ] 5.2 A tab in the background: its marker; the notice and the tint when it is shown.
- [ ] 5.3 Resize the window and turn wrap on and off while the tint is on screen (Reduce Motion keeps it): it stays over its lines. If it is still fragile, the fallback is the text view's superview with converted frames.
- [ ] 5.4 VoiceOver announcements, once in 10 s, none in the background.
- [ ] 5.5 Over SSH, with the 3 s poll.
- [ ] 5.6 Reduce Motion: the tint stays until the cursor moves from where it was when the tint was drawn, and a reload's own cursor reset does not end it.
