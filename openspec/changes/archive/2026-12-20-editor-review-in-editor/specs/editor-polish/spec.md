## ADDED Requirements

### Requirement: Status bar controls look pressable
The editor's status bar SHALL fill a button or menu with a rounded, low-contrast background while the pointer is over it, a little stronger while it is pressed, and SHALL show the pointing-hand cursor over it; a disabled control SHALL show neither. The cursor SHALL NOT stay changed after the pointer leaves or the control disappears. The fill SHALL NOT change the bar's layout, the order in which it gives items up, or any item's accessibility label.
#### Scenario: Hover
- **WHEN** the pointer is over "Mark Viewed", a note count, the cursor position or the syntax menu
- **THEN** the control has a fill and the pointing-hand cursor.
#### Scenario: Disabled
- **WHEN** the pointer is over a disabled control
- **THEN** there is no fill and the cursor is unchanged.
#### Scenario: The control goes away under the pointer
- **WHEN** the control under the pointer disappears (a notice closes)
- **THEN** the cursor is the arrow again.
#### Scenario: A narrow bar
- **WHEN** the bar is narrow
- **THEN** items give way in the same order as before and none grows because of the fill.
