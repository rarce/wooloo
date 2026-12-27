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
| ⌥⌘V | Mark the file Viewed and go to the next file (the same in the editor, #481: it opens the next file of the worktree's review that is not viewed, at its first change) |
| ⌃⌘→ / ⌃⌘← | Expand / Collapse Context around the selected hunk |
| ⌥⌘N | Add Note… on the selected lines (off with nothing selected, while whitespace is ignored and over revealed context; with the key unhandled it says why). In the editor, a note on the selected lines of the saved file (#448) |
| ⏎ or double click | Open the file at the selected line |
| ⌥↑ / ⌥↓ | Move the selection by hunk |
| ⌘F | Find in the changes (⌘G / ⇧⌘G for the next and previous match, ⎋ closes) |

## Editor keys (#481)

Not review keys: they are `EditorCommand.shortcut`, and the editor answers them only while its text has the keyboard.

| Key | Command |
| --- | --- |
| ⌥⌘P | Show Change: the peek at the change the caret is in, else the next |
| ⌃⌘⌫ | Revert Change: the peek's Revert on the unstaged change the caret is in, a buffer edit that ⌘Z undoes and nothing writes. The peek takes the keyboard, so its Revert button answers the same key there |

The cycle is ⌃⌘↓ (next change), ⌥⌘P (read it), ⌃⌘⌫ (revert it, from the peek).

## Where a key applies

- The keyed commands fire only while the diff table is the first responder of the key window, except four that the
  editor also serves while its text is the first responder (not merely the panel shown: with the explorer or a field
  focused they are off): Next and Previous Change (in a file with uncommitted changes), Add Note… (a saved file) and
  Mark Viewed and Go to Next File (a file Review lists that can be marked or is viewed already; it marks and goes on, as in Review). The editor registers them in
  `EditorReviewCommands` (`WorkspaceDocumentView.reviewCommands`). In a terminal, the explorer or a text field of the
  review (the find bar) the same key does what it always did there: ⌘⌫ deletes the line in a terminal and trashes in
  the explorer, ⌥⌘N is New Folder in the explorer.
- ⌘F belongs to one view at a time: the editor with a file document in focus, a terminal when no document is, and
  the review when it is the focused document. The menu bar shows it on that view's Find, and on none while there is
  nothing to find in: a disabled item with the key would keep it from the others (#573).
- A terminal acts on Herdr's direct ⌘ bindings only while it is the first responder, so a terminal beside the
  review never takes a review key. A prefix typed just before the keyboard leaves the terminal is dropped.
- The command palette lists and runs the commands against what applied when it opened, then gives the table the
  keyboard back. Opened from a terminal, the keyed commands are not listed.
- ⌃⌘P is not Show Change's because the text view takes it as an Emacs alias of Add Cursor Above: every key the text
  view takes is one table, `EditorKeyTable.aliases`, and `EditorKeyClashTests` lists it with the other tables and
  fails on two commands sharing a key (the app's menus included, with a short commented list of overlaps that the focus
  settles: ⌘D, ⌥⌘↑/↓ and ⌘F) or on a key macOS keeps (⌃⌘D, the alias of Add Previous Occurrence, is the one documented
  exemption). ⌃⌘N is not an alias of Add Cursor Below any more: the text view's handler runs before the menu, so it took
  New Untitled File's key.
- No review key is a default of Herdr's or uses ⌃ and ⌥ together (that is Move Space). One is shared with a menu
  of another view: ⌥⌘N is also the explorer's New Folder, which is why the editor serves it only while its text has
  the keyboard.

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
