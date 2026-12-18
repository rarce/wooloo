# Review Changes shortcuts

The keys of the Review Changes surface (epic #385, issue #394). The table is `ReviewCommand.shortcut`; the menu,
the command palette and this page all read it from there, and `ReviewCommandTests.testTheShortcutTableIsTheOneInTheDesign`
fails when they drift apart.

| Key | Command |
| --- | --- |
| ⌃⌘↓ / ⌃⌘↑ | Next / Previous Change (selects the changed lines of the hunk, across files) |
| ⌃⌘⇧↓ / ⌃⌘⇧↑ | Next / Previous File (Previous File inside a file goes to that file's first change first) |
| ⌘Y | Stage the selection and go to the next change |
| ⇧⌘Y | Unstage the selection and go to the next change |
| ⌘⌫ | Discard the selection (asks first when it cannot be undone, or for a whole file) |
| ⌥⌘V | Mark the file Viewed and go to the next file |
| ⌃⌘→ / ⌃⌘← | Expand / Collapse Context around the selected hunk |
| ⌥⌘N | Add Note… on the selected lines (off with nothing selected, while whitespace is ignored and over revealed context; with the key unhandled it says why) |
| ⏎ or double click | Open the file at the selected line |
| ⌥↑ / ⌥↓ | Move the selection by hunk |
| ⌘F | Find in the changes (⌘G / ⇧⌘G for the next and previous match, ⎋ closes) |

## Where a key applies

- The keyed commands fire only while the diff table is the first responder of the key window. In a terminal, an
  editor, the explorer or a text field of the review (the find bar) the same key does what it always did there:
  ⌘⌫ deletes the line in a terminal and trashes in the explorer.
- ⌘F belongs to one view at a time: the editor with a file document in focus, a terminal when no document is, and
  the review when it is the focused document.
- A terminal acts on Herdr's direct ⌘ bindings only while it is the first responder, so a terminal beside the
  review never takes a review key. A prefix typed just before the keyboard leaves the terminal is dropped.
- The command palette lists and runs the commands against what applied when it opened, then gives the table the
  keyboard back. Opened from a terminal, the keyed commands are not listed.
- No review key is a default of Herdr's, uses ⌃ and ⌥ together (that is Move Space) or is taken by a menu of
  another view.

## Keyboard and VoiceOver

Stage, unstage and discard act on the selected lines; with nothing selected they say "Select lines or go to a
change first". A selection of all the changed lines of a hunk is the hunk's action. VoiceOver is told what an
action did ("Discarded hunk 2 of 5 in a.txt; ⌘Z to undo"), and what an undo or redo did.
