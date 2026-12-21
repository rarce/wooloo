## ADDED Requirements

### Requirement: The app explains changes on disk, Keep Mine, viewed marks and their keys
Wooloo SHALL offer, in its Help menu and the command palette, "Editor and Review Help", which opens a sheet in the window with the topics *Changed on disk*, *Keep Mine*, *Viewed marks* and *Keys*, each a few sentences in the words the app uses. The keys it tells SHALL come from the commands' own shortcuts (`EditorCommand.shortcut`, `ReviewCommand.shortcut`) and never be written in the text, and it SHALL tell at least ⌥⌘V, ⌃⌘↓/↑, ⌥⌘P, ⌃⌘⌫ and ⌥⌘N. The banner of a file that changed on disk under unsaved edits SHALL have a Help button that opens the sheet at *Keep Mine*, and the status bar's "Changed on disk" notice, its "will overwrite the disk version" message and the viewed item SHALL name the Help item in their tooltips.
#### Scenario: From the Help menu
- **WHEN** the person chooses Help › Editor and Review Help
- **THEN** a sheet opens with the four topics, which they can read with the keyboard and close with Esc.
#### Scenario: From the banner
- **WHEN** the person presses Help in the banner of a file that changed on disk under unsaved edits
- **THEN** the sheet opens at Keep Mine, which says what Compare, Discard Mine and Reload and Keep Mine do.
#### Scenario: The keys follow the commands
- **WHEN** a command's shortcut changes
- **THEN** the help shows the new key, and a test fails if the text holds a key of its own or a token that names no command.
#### Scenario: Not at a narrow width
- **WHEN** the status bar is narrow
- **THEN** it has no new control: the notice and the messages only carry a tooltip that names the Help item.
