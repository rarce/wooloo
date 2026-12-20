# editor-change-walk Specification

## Purpose
Walking the uncommitted changes of the editor's file by keyboard with the review's Next and Previous Change, where the cursor is among them in the status bar, the announcement of a move, and the accessible changes ruler.

## Requirements

### Requirement: Next and Previous Change walk the editor's uncommitted changes
Wooloo SHALL make the review's Next Change and Previous Change commands (⌃⌘↓ and ⌃⌘↑, in the Review menu and in the command palette, each listed once) available while the editor's text has the keyboard (it is the first responder of the key window, not merely the panel the window shows) and its file has at least one change in the gutter, and SHALL make them move the cursor to the first line of the next or previous change, scrolling it into view and wrapping around at the ends. The changes SHALL be those of the gutter, the text against the index and what is staged against HEAD, each changed line once, in line order, whether staged or not. A deletion's place SHALL be the line after the removed lines, the last line at the end of the text; when a deletion and another change land on the same line there, they are one place, represented by the change with lines, and "m" in "Change n of m", the announcement and the ruler count places, so no place that nobody can reach is counted. Lines SHALL be counted from 1 in what the person reads (the code counts from 0). From a change, next SHALL go to the following change and previous to the one before it, whatever line of the change the cursor is on; from between changes, to the first that starts after the cursor and to the last that starts before it. They SHALL be unavailable in the editor of a file with no changes. These changes include the person's own edits and SHALL be called "uncommitted changes", never the agent's.
#### Scenario: Next from between changes
- **WHEN** the cursor is on line 5 and one-line changes are at lines 2, 10 and 20 (1, 9 and 19 in the code, which counts from 0)
- **THEN** next goes to line 10, and previous goes to line 2.
#### Scenario: Wrapping around
- **WHEN** the cursor is on the first line of the last change and the person goes to the next change, and then to the previous one
- **THEN** the cursor is on the first line of the first change, and then on the first line of the last.
#### Scenario: From the middle of a change
- **WHEN** the cursor is on the third line of a change that covers lines 10 to 15
- **THEN** next goes to the change after it, and previous to the one before it, not to line 10.
#### Scenario: Staged and unstaged
- **WHEN** one change is staged and another is not
- **THEN** both are stops, in line order, and the count is of both.
#### Scenario: A deletion
- **WHEN** lines were removed after line 7
- **THEN** the change is at line 8, one stop, and going to it puts the cursor on line 8 and not twice in a row on the same stop.
#### Scenario: A deletion and a change on the last line
- **WHEN** lines were removed at the end of the file and the last line is also changed
- **THEN** they are one place, the total counts it once, the current change on the last line is the one with lines, and when there is another place next and previous go to it, never to the same line; if it is the only place, they stay on it, as with one change only.
#### Scenario: One change only
- **WHEN** the file has one change and the cursor is on it
- **THEN** next and previous stay on it.
#### Scenario: No changes
- **WHEN** the file has no changes, or is not tracked
- **THEN** the two commands are unavailable in the menu and the palette.
#### Scenario: The explorer or a field has the keyboard
- **WHEN** an editor with changes is the focused panel but the explorer, a sidebar field, Go to Line or Find has the keyboard
- **THEN** ⌃⌘↓ and ⌃⌘↑ are unavailable and the editor's cursor does not move.
#### Scenario: The keyboard returns to the editor
- **WHEN** the person clicks into the text after typing in a sidebar field
- **THEN** the commands become available again without any other action.

### Requirement: The status bar says where the cursor is among the changes
The editor's status bar SHALL have a leading item, after the document status and the save progress, that reads "Change n of m" while the cursor is on a change, "m uncommitted changes" (or "1 uncommitted change") while it is not, "No changes" when the file is tracked and has none, and "Not tracked" when Git has no version of the file in the index (untracked, ignored, outside a repository). It SHALL show nothing while the file's Git bases are not known (loading, untitled), SHALL redraw when the changes or the cursor change, and SHALL go to the next change when clicked, except when there are none.
#### Scenario: On a change
- **WHEN** the cursor is on the second of five changes
- **THEN** the item reads "Change 2 of 5".
#### Scenario: At rest
- **WHEN** the cursor is between changes of a file with four
- **THEN** the item reads "4 uncommitted changes", and clicking it goes to the next change.
#### Scenario: Not in Git
- **WHEN** the file is untracked
- **THEN** the item reads "Not tracked" and does nothing when clicked.
#### Scenario: A narrow window
- **WHEN** the editor is 360 pt wide and the cursor is on the second of five changes
- **THEN** the item is still there, reading "2/5", the document status truncates before it does, and it never leaves the bar.
#### Scenario: Typing makes a change
- **WHEN** a tracked file has no changes and the person types
- **THEN** the item changes from "No changes" to "Change 1 of 1" once the gutter's changes are recomputed.

### Requirement: Going to a change is announced
After the editor goes to a change, Wooloo SHALL tell assistive technology its position and what it is: "Change 2 of 5, lines 12–18, modified", "Change 3 of 5, line 30, added", and for a deletion "Change 4 of 5, lines removed above line 40" or "…, lines removed at the end of the file".
#### Scenario: A modified range
- **WHEN** the person goes to the second of five changes, which modifies lines 12 to 18
- **THEN** VoiceOver hears "Change 2 of 5, lines 12–18, modified".

### Requirement: The changes ruler is accessible
The editor's changes ruler SHALL have an accessibility value that lists the changes when there are at most ten ("5 changes: lines 12–18 modified, line 30 added, …"), says "m changes; the first at line n" when there are more, and "No changes" when there are none, and SHALL have one accessibility child per marker, a button labelled with the change's position and kind, whose press does what clicking the marker does: scrolls the change to the middle of the editor and opens its peek, with the focus when it is a VoiceOver press and without it for a mouse click.
#### Scenario: Few changes
- **WHEN** the ruler has one change, a modified line 12
- **THEN** its value is "1 change: line 12 modified".
#### Scenario: Five changes
- **WHEN** the ruler has five changes
- **THEN** the value lists the five with their lines and kinds.
#### Scenario: Many changes
- **WHEN** the ruler has 38 changes and the first is at line 12
- **THEN** the value is "38 changes; the first at line 12", and there are 38 children.
#### Scenario: Pressing a marker
- **WHEN** VoiceOver presses the child of the third marker
- **THEN** the editor scrolls to that change, as clicking the marker does, and its peek opens.
