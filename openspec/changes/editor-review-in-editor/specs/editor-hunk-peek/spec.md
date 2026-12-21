## ADDED Requirements

### Requirement: Show Change and Revert Change have keys
Wooloo SHALL give Show Change the key ⌥⌘P and a new command, Revert Change, the key ⌃⌘⌫, both served only while an editor's text view has the keyboard and the file has a change they apply to, listed in the editor's menu and the command palette and written in `docs/review-shortcuts.md`. Show Change SHALL open the change peek at the change the caret is in, else the next. Revert Change SHALL do what the peek's Revert does for the change the caret is in: an unstaged hunk of an editable source, applied to the buffer, undone by ⌘Z, never written to the file. Neither key SHALL equal a key of `ReviewCommand`, of another `EditorCommand`, of the app's menus, of `HerdrKeyChord.editorOwned`, of macOS's own, or of the text view, whose own aliases (the Emacs keys that stand for Add Cursor Above and Below) SHALL be one table that both the text view's handler and the clash test read.
#### Scenario: The cycle
- **WHEN** the person presses ⌃⌘↓, ⌥⌘P and ⌃⌘⌫ with the editor's text focused on a file with an unstaged change
- **THEN** the caret goes to the change, its peek opens, and the hunk is reverted in the buffer, which then shows "Unsaved: ⌘S writes the file".
#### Scenario: Undo
- **WHEN** the person presses ⌘Z after Revert Change
- **THEN** the hunk is back and the file on disk was never touched.
#### Scenario: Nothing to revert
- **WHEN** the caret's change is staged, or the file is a preview or read-only, or there are no changes
- **THEN** Revert Change is off in the menu and the palette and the key does nothing.
#### Scenario: Another view has the keyboard
- **WHEN** a terminal, the explorer or Review has the keyboard
- **THEN** the key does what it does there, and the editor does not answer.
#### Scenario: No clash
- **WHEN** the shortcut tables of `EditorCommand` and `ReviewCommand` and the text view's alias table are listed
- **THEN** no two commands share a key and none is a macOS key the test knows.
#### Scenario: The Emacs alias keeps its key
- **WHEN** the person presses ⌃⌘P in the text view
- **THEN** a cursor is added above, as before, and Show Change is not run. ⌃⌘N is not an alias any more: it is New Untitled File, which the text view's handler used to take first.
