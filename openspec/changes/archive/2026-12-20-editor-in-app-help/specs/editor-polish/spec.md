## ADDED Requirements

### Requirement: The app explains changes on disk, Keep Mine, viewed marks and their keys
Wooloo SHALL offer, in its Help menu and the command palette, "Editor and Review Help", which opens a sheet in the window with the topics *Changed on disk*, *Keep Mine*, *Viewed marks* and *Keys*, each a few sentences in the words the app uses. The keys it tells SHALL come from the commands' own shortcuts (`EditorCommand.shortcut`, `ReviewCommand.shortcut`) and never be written in the text, and it SHALL tell at least ⌥⌘V, ⌃⌘↓/↑, ⌥⌘P, ⌃⌘⌫ and ⌥⌘N. The banner of a file that changed on disk under unsaved edits SHALL have an icon-only Help button (tooltip "Editor and Review Help", accessibility label "Help") on the message's own line and not among its actions, which opens the sheet at *Keep Mine*, and the sheet SHALL close with a Done button and Esc, and the status bar's "Changed on disk" notice, its "will overwrite the disk version" message and the viewed item SHALL name the Help item in their tooltips.
#### Scenario: From the Help menu
- **WHEN** the person chooses Help › Editor and Review Help
- **THEN** a sheet opens with the four topics, which they can read with the keyboard and close with Esc.
#### Scenario: From the banner
- **WHEN** the person presses Help in the banner of a file that changed on disk under unsaved edits
- **THEN** the sheet opens at Keep Mine, which says what Compare, Discard Mine and Reload and Keep Mine do, that the banner comes back if the file changes again, and that the message's Reload… discards their edits.
#### Scenario: A deleted file
- **WHEN** the banner says the file was deleted on disk
- **THEN** it has no Help button, because the help it opens explains a file that changed under unsaved edits.
#### Scenario: Another sheet is shown
- **WHEN** Settings or Connections is shown
- **THEN** Editor and Review Help is unavailable in the menu and the palette, and choosing it by any other way does nothing, so its flag is never left set behind another sheet.
#### Scenario: The banner at 360 pt
- **WHEN** the banner is shown in an editor 360 pt wide
- **THEN** it has the same number of rows as it has without the Help button, because the button sits on the message's line and not among the actions; between about 387 and 415 pt it keeps its one row of buttons, and at most the side-by-side layout gives way to the one below slightly wider.
#### Scenario: What the text says matches the rules
- **WHEN** the topics are read
- **THEN** the notice goes away on close, on closing View Changes (unless a newer reload came meanwhile), on marking the file viewed, on a save, on the file returning to the text seen, or on closing the tab; a ring stays until the caret is put in the change and scrolling past does not count; the status item toggles the mark and goes nowhere while ⌥⌘V only marks and goes to the next file that is not viewed; and any change to the file after it was marked clears the mark, the person's own once saved included.
#### Scenario: The keys follow the commands
- **WHEN** a command's shortcut changes
- **THEN** the help shows the new key, and a test fails if the text holds a key of its own or a token that names no command.
#### Scenario: Not at a narrow width
- **WHEN** the status bar is narrow
- **THEN** it has no new control: the notice and the messages only carry a tooltip that names the Help item.
#### Scenario: One name for each button
- **WHEN** the banner, the status items and the help text name "View Changes", "Keep Mine", "Discard Mine and Reload", "Compare" or "Mark Viewed"
- **THEN** all take it from `EditorHelp.Names`, so a rename changes both sides.
