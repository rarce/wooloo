# editor-keep-mine Specification

## Purpose
What Keep Mine does when a file with unsaved edits changed on disk: it keeps the edits, remembers the disk version it kept them over, says that saving will overwrite it, and offers Compare and Reload.

## Requirements

### Requirement: Keep Mine keeps the edits and remembers the version it kept them over
Choosing Keep Mine on a tab with unsaved edits whose file changed on disk SHALL hide the banner, SHALL leave the tab marked as changed on disk and SHALL record the disk version it was chosen over, when it was chosen and when that change was detected. It SHALL NOT make the tab believe the disk is what it read. A tab without edits SHALL reload the file instead. The banner SHALL be hidden only while the disk version is the one kept over: when the file changes again the banner SHALL return, and the status and the next save SHALL refer to the newer version.
#### Scenario: Keep Mine
- **WHEN** a tab with edits shows "This file changed on disk" and the person chooses Keep Mine
- **THEN** the banner is gone, the tab still counts as changed on disk, and the version kept over is the one on disk.
#### Scenario: The file changes again
- **WHEN** after Keep Mine the file is written again
- **THEN** the banner returns, the strip is gone, and the tab refers to the newer version.
#### Scenario: Nothing to keep
- **WHEN** Keep Mine is chosen for a tab whose edits were undone
- **THEN** the file is read again.

### Requirement: Saving after Keep Mine asks before overwriting
Saving a tab that kept its edits SHALL go through the existing overwrite question, with no new dialog, and overwriting SHALL write only the disk version the question was about: if the file changed again while it was shown, nothing SHALL be written, the person SHALL be told, and the next save SHALL ask about the newer version.
#### Scenario: Save after Keep Mine
- **WHEN** the person chooses Keep Mine and then saves
- **THEN** the overwrite question is shown, and the file is written only after the person agrees.
#### Scenario: Saved over another version
- **WHEN** the question is shown for one version and the file changes again before the person answers
- **THEN** nothing is written, the person is told it changed again, and the next save asks about the newer version.

### Requirement: A strip says the save will overwrite the disk version
While a tab keeps its edits over a version on disk and still has edits, a strip above the text SHALL say "Saving will overwrite the version on disk from 12:03", with a Compare button that opens the comparison of the buffer with the disk. The time SHALL be this Mac's clock when the change was detected, not the file's modification time, and the message SHALL NOT name who wrote the file or repeat "Unsaved", which the status bar already says (#479 N2). The strip is the conflict banner's own component (`DocumentBanner`), so at any width, 360 pt included, its text is whole and its buttons are reachable without scrolling. It SHALL be the first of the warning strips: it SHALL come before the changed-on-disk strip and SHALL never be hidden while its condition holds.
While the banner is hidden, the strip SHALL also offer Reload…, which asks whether to discard the edits and, if confirmed, reads the file again; it SHALL be a second accessibility action of the same element, since the comparison is read-only and is no way back to the file on disk.
#### Scenario: Reload from the strip
- **WHEN** the person keeps their edits, presses Reload… and confirms
- **THEN** the file is read again, the edits are discarded and the strip is gone; if they cancel, nothing changes.
#### Scenario: The message
- **WHEN** the person keeps their edits over a version detected at 12:03
- **THEN** a strip above the text says "Saving will overwrite the version on disk from 12:03" with Compare and Reload….
#### Scenario: Both strips
- **WHEN** the tab also has the changed-on-disk notice of an earlier reload
- **THEN** the overwrite strip is first.
#### Scenario: Narrow window
- **WHEN** the editor is 360 pt wide
- **THEN** the strip's text is whole, over Compare and Reload…, and nothing is cut or scrolled.

### Requirement: Undoing the edits ends it
When the edits of a tab that kept them are all undone, the tab SHALL reload the file as a tab without edits does, and the kept version SHALL be forgotten, as it SHALL be by a save, a reload and the file going back to what the tab read.
#### Scenario: Undo all
- **WHEN** after Keep Mine every edit is undone
- **THEN** the tab reads the file again and the message is gone.
