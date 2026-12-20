## ADDED Requirements

### Requirement: The editor's chrome is composed from items in files of their own
The editor's status bar and the "…" menu of its document header SHALL each be composed from a list of items, each item defined in the file of the feature that owns it, so that adding an item does not edit another item's code. The closures the window passes to the editor SHALL be one value, `EditorHostActions`, so that adding an action adds one field. Splitting the chrome this way SHALL NOT change what is shown: the same items in the same order, the same compaction as the width shrinks, and the same accessibility labels, identifiers, help texts and shortcuts.
#### Scenario: The status bar keeps its items and compaction
- **WHEN** a source file is open in an editor of 900 pt, then of 360 pt
- **THEN** the status bar shows the document status, the cursor position, the file facts, the syntax picker, the indentation menu and the wrap button when there is room, and the compact position, the options menu and the syntax picker when there is not, as before the split.
#### Scenario: The menu keeps its items
- **WHEN** the person opens the "…" menu of a saved local file in a Git repository
- **THEN** it lists the location, the path, Copy Path, Reveal in Finder, Open in the default application, the commit if any, Inline Git Blame, and the file's symbols after a divider, in that order.
#### Scenario: An action is added as a field
- **WHEN** a feature needs a new action from the window
- **THEN** it adds one field to `EditorHostActions`, defaulted so that existing callers and tests do not change.
