## REMOVED Requirements

### Requirement: The status bar says the save will overwrite the disk version

## ADDED Requirements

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
