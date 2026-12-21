# editor-hunk-peek Specification

## Purpose
Looking at what an uncommitted change of the editor's file said before, from the gutter's strip, the changes ruler or the palette, and putting it back as an undoable edit of the buffer, without staging anything.

## Requirements

### Requirement: A peek shows what a change said before
Wooloo SHALL show, in a popover anchored to the change, the lines the base had for a hunk of the editor's file: the index's lines for a hunk with unstaged changes, HEAD's for a hunk that is only staged, for the buffer as it is when the peek opens: the published hunks when they are current, else a diff run off the main thread, and nothing opens if the text changed meanwhile. Spaces and tabs in those lines SHALL be visible (`·`, `→`), and the popover SHALL say "Whitespace only" when the old and the new lines differ only in whitespace. The peek SHALL be announced as a group whose actions are buttons, SHALL close on any edit, and SHALL never stage anything.
#### Scenario: An unstaged change
- **WHEN** a line was changed after the last commit and not staged, and the peek opens on it
- **THEN** it shows the index's version of that line and the buttons Revert, Add Note… and Open in Review.
#### Scenario: A staged change
- **WHEN** the peek opens on an outlined (staged) change
- **THEN** it shows HEAD's text and only Open in Review.
#### Scenario: Whitespace only
- **WHEN** the old and the new lines differ only by indentation
- **THEN** the old lines show `·` and `→` for the spaces and tabs and the label "Whitespace only".
#### Scenario: An addition
- **WHEN** the hunk only adds lines
- **THEN** the peek says there were no previous lines.
#### Scenario: Typing closes it
- **WHEN** the person types or any edit happens while the peek is open
- **THEN** the peek closes.
#### Scenario: Typed just before the click
- **WHEN** the person clicks a bar within the pause that the diff waits for after typing, in a large file
- **THEN** the editor does not freeze, and the peek opens on the hunk of the buffer as it is now, so what it reverts is what it shows.
#### Scenario: Typing again meanwhile
- **WHEN** the person types again before that diff finishes
- **THEN** nothing opens, and the next click asks again.
#### Scenario: Add Note… cannot apply
- **WHEN** Add Note… does not apply (for example the file has no worktree to note in)
- **THEN** the button is shown disabled, with the reason as its help text.
#### Scenario: Open in Review keeps the scope
- **WHEN** Open in Review is chosen on a staged hunk and on an unstaged one
- **THEN** the review opens at the change in the Staged scope and in the Unstaged scope respectively.

### Requirement: The peek opens from the gutter strip, the ruler and the palette
Wooloo SHALL open the peek on a click in the gutter's leading 12 pt strip that hits a change, on a click on a marker of the changes ruler or a VoiceOver press on it (which also scrolls to the change), and with the palette command "Show Change", which has no default shortcut, is available only when the file has changes, and shows the change the cursor is in, else the next. A click that lands on a note mark of the margin notes SHALL NOT open the peek, whatever change is under it; the line numbers, which start at 20 pt, SHALL NOT respond to clicks. Opened from the keyboard (the palette command or a VoiceOver press on a marker) the peek SHALL take the focus and Esc SHALL close it and return the focus to the editor; opened with the mouse it SHALL NOT take the keyboard from the editor. No button of the peek SHALL be the default action of Return.
#### Scenario: A click on a bar
- **WHEN** the person clicks the strip next to a modified line
- **THEN** the peek opens on that hunk.
#### Scenario: A click on a note mark
- **WHEN** a note mark is drawn in the strip over a line that is also changed and the person clicks the mark
- **THEN** the mark's own action runs and the peek does not open.
#### Scenario: A click on the line numbers
- **WHEN** the person clicks a line number
- **THEN** nothing opens and the gutter behaves as before.
#### Scenario: The palette
- **WHEN** the person runs "Show Change" with the cursor inside a change, and again with the cursor between two
- **THEN** the peek opens on the first, and on the next change for the second.
#### Scenario: The keyboard
- **WHEN** the peek was opened with the palette and the person presses Esc
- **THEN** it closes and the text has the keyboard again.

### Requirement: An unstaged hunk can be reverted in the editor
Wooloo SHALL offer, for a hunk with unstaged changes in an editable source, Revert, which replaces the hunk's lines in the buffer with the index's lines in one undoable edit, so one ⌘Z undoes it, without writing to disk. The tab SHALL be left with unsaved changes, say "Unsaved: ⌘S writes the file", and saving SHALL go through the existing version check. The range SHALL be computed from the text split at LF only, as the hunks are, so a CRLF line keeps its "\r", and a lone CR or U+2028 stays inside its line; the edit SHALL be right for the first hunk, the last, a deletion, an addition, and a text without a final newline. Revert SHALL NOT be offered for a staged hunk.
#### Scenario: Revert and undo
- **WHEN** the person reverts a modified hunk and presses ⌘Z once
- **THEN** the buffer has the index's lines after the revert, the original text after the undo, and nothing was written to disk.
#### Scenario: The edge hunks
- **WHEN** the first hunk, the last hunk and a deletion are reverted in turn in a text with CRLF line endings and no final newline
- **THEN** each leaves exactly the text the base has for those lines, with every "\r" in place.
#### Scenario: The status tells the buffer is not saved
- **WHEN** a hunk is reverted, then ⌘Z brings the buffer back to the saved text
- **THEN** the document status reads "Unsaved: ⌘S writes the file" after the revert and "Saved" after the undo; it also goes away on save and on reload, and "Saving…", a failed save and a conflict with the disk take its place while they last.
#### Scenario: Saved afterwards
- **WHEN** the file changed on disk after it was opened and the person saves the reverted buffer
- **THEN** the existing check for a newer version applies.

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
