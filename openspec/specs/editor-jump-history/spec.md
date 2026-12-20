# editor-jump-history Specification

## Purpose
Going back and forward through the places the editor jumped from, across the tabs of a Space, with keys that belong to the editor only while it has the keyboard.

## Requirements

### Requirement: Big jumps are recorded and can be undone and redone
The editor SHALL keep, for each Space, a history of the places the person jumped from, a place being a tab and a line and column of it, and SHALL offer **Go Back in Editor** (⌃−) and **Go Forward in Editor** (⌃⇧−) in the File menu and in the command palette, named differently from Herdr's "Back to Previous Context". It SHALL record the place the person is at, just before: Go to File and Go to Workspace Symbol; Go to Symbol; Go to Line; Next and Previous Change; a ⌘-click on a path in the terminal; "open at line" from Review and from its notes tray; and opening a result of the project search. It SHALL NOT record moving the cursor, clicking, scrolling, Find Next, switching tabs by hand, opening a file from the explorer, editing or undoing.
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
#### Scenario: The palette
- **WHEN** the editor has the keyboard, the palette is opened and Go Back in Editor is chosen
- **THEN** it goes back, although the palette's field has the keyboard when it runs.
#### Scenario: No collision
- **WHEN** the menus and the palette are listed by their key labels
- **THEN** ⌃− and ⌃⇧− belong only to Go Back and Go Forward in Editor.
