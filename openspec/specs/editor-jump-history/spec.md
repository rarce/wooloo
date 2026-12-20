# editor-jump-history Specification

## Purpose
Going back and forward through the places the editor jumped from, across the tabs of a Space, with keys that belong to the editor only while it has the keyboard.

## Requirements

### Requirement: Big jumps are recorded and can be undone and redone
The editor SHALL keep, for each Space of a window, a history of the places the person jumped from, a place being a tab and, for a file, a line and column of it (a review, change or commit tab is a place with no line), and SHALL offer **Go Back in Editor** (⌃−) and **Go Forward in Editor** (⌃⇧−) in the File menu and in the command palette, named differently from Herdr's "Back to Previous Context". It SHALL record the place the person is at, just before: Go to File and Go to Workspace Symbol; Go to Symbol; Go to Line; Next and Previous Change; a ⌘-click on a path in the terminal; "open at line" from Review and from its notes tray; and opening a result of the project search. Consecutive steps of Next and Previous Change SHALL be one entry, the place the walk began at. It SHALL NOT record moving the cursor, clicking, scrolling, Find Next, switching tabs by hand, opening a file from the explorer, editing or undoing.
#### Scenario: Back and forward
- **WHEN** the person is at line 40 of a.txt, goes to line 200 with Go to Line, then to b.txt line 7 with Go to File, and presses ⌃− twice and ⌃⇧− once
- **THEN** the first ⌃− shows a.txt at line 200, the second a.txt at line 40, and ⌃⇧− a.txt at line 200 again.
#### Scenario: A new jump after going back
- **WHEN** the person goes back once and then jumps somewhere else
- **THEN** Go Forward is no longer available for the places that were ahead.
#### Scenario: From the terminal
- **WHEN** the person ⌘-clicks `src/x.swift:12` in the terminal while a file tab was the one they last edited
- **THEN** that file is opened at line 12, and Go Back returns to the place in that tab.
#### Scenario: Not a jump
- **WHEN** the person moves the cursor, clicks, scrolls, finds the next match or opens a file from the explorer
- **THEN** nothing is recorded.
#### Scenario: A walk of changes is one entry
- **WHEN** the person is at line 5 and steps through Next Change three times, landing on lines 10, 20 and 30
- **THEN** one place is recorded, line 5, and ⌃− returns to it; a step after the cursor was moved elsewhere starts a new entry.
#### Scenario: A review is a place
- **WHEN** the person opens a file at a line from Review, and presses ⌃− with the editor focused
- **THEN** the Review tab is shown (it has no line to place), and ⌃⇧− is not available from it, because the editor does not have the keyboard there.
#### Scenario: A Markdown tab in its preview
- **WHEN** Go Back's place is a Markdown file shown as a preview
- **THEN** its tab is activated with its mode unchanged, and the cursor is placed only where the source is visible.
#### Scenario: Across tabs
- **WHEN** the history's previous place is in another tab of the same Space
- **THEN** Go Back activates that tab and puts its cursor at the place.
#### Scenario: A closed tab
- **WHEN** the tab of a place was closed
- **THEN** Go Back skips that place.
#### Scenario: Nowhere to go
- **WHEN** the history has no earlier place that is not where the person already is
- **THEN** Go Back is not available, and the same holds for Go Forward.

### Requirement: The keys belong to the editor only while it has the keyboard
Go Back and Go Forward SHALL be available, and their keys SHALL take effect, only while the editor's text view has the keyboard and there is a place to go to; with a terminal, the explorer or a field focused the keys SHALL go to what has the focus. From the command palette they SHALL be available when the editor had the keyboard when the palette opened.
#### Scenario: The terminal has the keyboard
- **WHEN** a terminal pane has the keyboard
- **THEN** ⌃− is not taken by wooloo and reaches the terminal as C-_.
#### Scenario: The terminal keeps its ⌃ keys even when Go Back is enabled
- **WHEN** an editor in another pane has history, so Go Back in Editor is enabled, and a terminal has the keyboard
- **THEN** ⌃− still reaches the terminal, because a terminal that has the keyboard takes the chords of the editor's own ⌃ commands itself (Herdr's direct binding if there is one, else its input) before any menu item sees them.
#### Scenario: Other ⌃ chords stay AppKit's
- **WHEN** a terminal has the keyboard and ⌃Tab or ⌃⇧Tab is pressed in a window with merged tabs
- **THEN** the terminal does not take it, and AppKit shows the next or previous window tab.
#### Scenario: A direct binding on the same keys
- **WHEN** `config.toml` binds `ctrl+minus`
- **THEN** in the terminal that binding runs, in the editor Go Back runs, and Settings reports no conflict, because the editor's own ⌃ items are not a place where the terminal's keys are taken; another ⌃ item (⌃Tab) would still be reported.
#### Scenario: The palette
- **WHEN** the editor has the keyboard, the palette is opened and Go Back in Editor is chosen
- **THEN** it goes back, although the palette's field has the keyboard when it runs.
#### Scenario: No collision
- **WHEN** the menus and the palette are listed by their key labels
- **THEN** ⌃− and ⌃⇧− belong only to Go Back and Go Forward in Editor.
