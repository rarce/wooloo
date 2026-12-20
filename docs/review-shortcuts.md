# Review Changes shortcuts

The keys of the Review Changes surface (epic #385, issue #394). The table is `ReviewCommand.shortcut`; the menu,
the command palette and this page all read it from there, and `ReviewCommandTests.testTheShortcutTableIsTheOneInTheDesign`
fails when they drift apart.

| Key | Command |
| --- | --- |
| ⇧⌘R | Open Review Changes (the focused pane's worktree; works wherever the keyboard is, not only in the review) |
| ⌃⌘↓ / ⌃⌘↑ | Next / Previous Change (selects the changed lines of the hunk, across files; in the editor, goes to the next or previous uncommitted change of the file, wrapping around, while the editor's text has the keyboard) |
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

- The keyed commands fire only while the diff table is the first responder of the key window, except Next and Previous
  Change, which also fire in the editor of a file with uncommitted changes while its text is the first responder (not
  merely the panel shown: with the explorer or a field focused they are off). In a terminal, an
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

## VoiceOver in the diff (issue #396)

- **Rotors.** The diff table has three: **Files**, **Changes** (every hunk with an added or removed line) and
  **Changed Lines**. Each item is read with its file ("a.txt, hunk 2 of 5, old lines 9 to 11, new lines 9 to 11, 1 added,
  1 removed"), and a rotor's search field narrows them by that text. A rotor that reaches a collapsed file or one
  whose changes are not read yet stops on it once ("src/b.txt, collapsed, 3 added, 1 removed" / "…, changes not loaded
  yet, …") and goes on past it; landing on the second one reads its patch. A binary, too large or submodule file has no
  such stop.
- **Landing selects.** A rotor move selects what it lands on (a hunk's changed lines, a changed line, a file's first
  change), so Stage and Discard act on it. It does not move VoiceOver's cursor a second time.
- **Row actions.** A hunk header offers Stage, Unstage, Discard and Add Note; a file header offers Stage, Unstage and
  Discard File, and "Mark as viewed" or "Mark as not viewed" in the review (a note refuses a whole file). They are in
  the actions menu (VO-⌘-Space), only the ones the diff allows at that moment, and they announce and undo like a click.
  Discard on a hunk applies at once and can be undone; on a file it asks first.
- **The cursor follows you.** When VoiceOver is running, your own next or previous change or file, and Mark Viewed and
  Next File, move the VoiceOver cursor to the hunk header. A refresh, the review's own move after a stage, and a move
  VoiceOver made itself never do.
- **File list.** Each row is one element ("a.txt in src, modified, 3 added, 1 removed, not viewed") with the viewed
  toggle as an action; VO-Space still selects the file and scrolls to it.
