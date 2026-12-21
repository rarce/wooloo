## Why

The final critique of epic #441 (#455) found that the two warnings that ask the person to act, "will overwrite the disk version" (Keep Mine, #451) and "changed on disk" (#444), were status bar items. At the editor's narrowest width (360 pt, beside a terminal: the real layout) the first read "⚠ Overwrites disk · 10:13 P…" with Compare and Reload… only after scrolling the bar, and the second cut "View Changes" to "View…" and left its close button out of view. The editor-chrome rule is that these items are never hidden; truncated and scrolled away, they were as good as hidden. Also "Unsaved" appeared twice (#479 N1, N2, N3). Issue #479, option B decided by the owner.

## What Changes

- The overwrite message and the changed-on-disk notice leave the status bar and become strips above the text, built with the conflict banner's component (`DocumentBanner`), so they carry their full text and every action at any width.
- The overwrite text no longer says "Unsaved": "Saving will overwrite the version on disk from 12:03".
- The status bar's short forms: with the warnings out, the changes item's short form says "4 changes" instead of "4 ±" (N16/N5); the icon-only viewed and options controls keep their icons, which carry a help text and an accessibility label.
- Their layout priorities, short forms and accessibility label helpers go; the strips are plain banners.

## Capabilities

### Modified Capabilities
- `editor-chrome`: the two warnings are strips above the text, not status bar items.
- `editor-disk-changes`: the notice is a strip.
- `editor-keep-mine`: the message is a strip, with a new text.

## Impact

`EditorKeptEditsItem.swift`, `EditorChangedOnDiskItem.swift` (now strips), `DocumentStatus.swift` (`DocumentBanner` takes a symbol, close texts and whether it announces), `WorkspaceDocumentView.swift` (the column), `EditorStatusBar.swift`, `EditorChromeContext.swift`, `EditorKeepMine.swift`, `EditorDiskChange.swift`, `EditorChangeWalk.swift`; the snapshots `editor-narrow-keep-mine` and `editor-narrow-changed-on-disk`.
