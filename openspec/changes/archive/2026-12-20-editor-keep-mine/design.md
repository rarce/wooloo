## Context

`keepEdits` today, for a dirty tab, sets `version = current` and `diskState = .current`. The tab then believes the disk is what it read, so ⌘S writes (the version check passes) over the agent's newer file with no question. The check also stops marking the file as changed, so a later change on disk is a new "changed" only by accident of the version.

## Decisions

### 1. Keep Mine does not move the version or the state

`diskState` stays `.changed(version: current)` and `version` stays what the tab read. The store adds to the document one value, `kept: EditorKeptEdits?` with `overVersion` (the disk version kept over: `keptOverVersion`), `keptAt` (this Mac's clock when the person pressed it) and `changedAt` (when that disk version was detected). A tab with no edits still reloads instead, as today.

`kept` is only meaningful while `diskState == .changed(version: kept.overVersion)`. A `didSet` on `diskState` drops it when the state is anything else: `.current` (a reload, a save, the file going back to what was read), `.deleted`, or a `.changed` of another version (the file changed again). So the view and the tests read `kept != nil` and nothing can show a stale message.

### 2. `changedAt` for a dirty tab

#444 sets `changedAt` on a clean reload. A tab with edits is not reloaded, so the store records it where the change is detected (the periodic check, a read that finishes while typing, a save that finds another version): `diskChangedAt`, set from the same clock when the disk state becomes `.changed` of a version it was not already, and kept while the same version is still the disk's. Keep Mine copies it into `kept.changedAt`. The time shown is this Mac's, never the file's modification time; the agent is not named.

### 3. The banner and the message

`diskNotice` returns nil for a changed, dirty tab while `kept != nil`. A status bar leading item shows, while `kept != nil` and the buffer has edits: "Unsaved · will overwrite the disk version from 12:03" and a Compare button (the banner's: a snapshot of the buffer against the disk). Its layout priority is higher than the notice's and the counts' and it has a short form ("Overwrites disk · 12:03"); it never hides. One accessibility element with the Compare action.

### 3b. Compare is not a way out, so the message has Reload…

The comparison view (`WorkspaceDiskComparisonView`) only reads: it has Refresh and Done, not "Discard Mine and Reload". Once Keep Mine hides the banner, its Reload and Discard buttons are gone, so the message carries a "Reload…" next to Compare. It asks the banner's question ("Discard your edits to <file>?", "The file is read again from disk, replacing your unsaved edits.") and then reads the file again (`revert`), which drops the kept version. It is a second accessibility action on the same element, "Discard Mine and Reload", which asks the same question.

### 4. ⌘S asks, through the flow that exists

`save` with `.changed` already sets `asksToOverwrite` and `overwriteVersion = current`; the alert is the one that exists, and `overwrite` replaces only the version it was asked about (a later change shows "changed again" and asks about the newer one). Keep Mine changes nothing there: it only stops pretending the disk is current.

### 5. Undoing all the edits reloads

When the buffer is clean again the periodic check reloads the file because its disk state is `.changed`, as it does for any clean tab; the successful read sets `.current`, which drops `kept`. No new action is added to the window for it.

### 6. What does not change

The overwrite alert, Reload, Discard Mine and Reload, Compare, the save version check, and the unseen baseline of #444 (a tab can have both: the kept message goes first).

## Risks and limits

- The kept message is not persisted with the session: after a restart the tab's own restore decides what it shows.
- The time is of detection, so a change that happened while wooloo was not looking shows the time wooloo saw it.
