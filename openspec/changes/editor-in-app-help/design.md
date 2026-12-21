## Context

The pure rules of these features have docs for developers (`docs/editor-disk-changes.md`, `docs/editor-viewed-marks.md`,
`docs/review-shortcuts.md`). The app has a Help menu with one item, "Keyboard Shortcuts" (Herdr's settings page), which
does not know the editor's keys.

## Decisions

### A sheet from the Help menu, not a web page or a tooltip

- **A sheet** (like Settings and the session picker, `window.show…` flag, `.sheet` in `ContentView`) keeps the person in
  the window and works over SSH and offline; a link to the repository's docs would not, and would explain the
  developer's map instead of the user's rules. A `.help` tooltip cannot hold several rules or a link, so the tooltips
  only *name* the Help item.
- **The banner gets an icon-only Help button**, because it is the one notice with room and the one where a wrong guess
  costs edits (Keep Mine and Discard Mine). It is `questionmark.circle` with the tooltip "Editor and Review Help" and the
  accessibility label "Help", on the message's own line **inside each layout** of `ViewThatFits` (side by side, then
  stacked, then each action on its own row), not among the actions and not outside it: a fourth action would add a
  row at 360 pt, where it already stacks, and an icon outside would take ~28 pt from every layout's measure, so
  between ~387 and ~415 pt the banner would fall from one row of buttons to three. Inside, at most the "beside" layout
  gives way to "below" slightly wider. The sheet opens at the topic of the notice (`EditorHelp.Topic`). The status
  bar's items already shrink at narrow widths; they only get a tooltip. #479 reworks those warnings: whichever of the
  two merges second re-checks where the button and the tooltips sit.

### The text is data with tokens, the keys come from the commands

`EditorHelp.topics` is a list of `Topic(id, title, paragraphs)`. A paragraph is plain text with `{action}` tokens,
`action` being the id of a `WoolooCommandItem` (`review_mark_viewed_next`, `editor_show_change`…). `rendered(label:)`
replaces each with that command's `shortcutLabel`; a command with no key renders as its title, so a rebinding to none
still reads. The view calls it with `WoolooCommandItem.named($0)?.shortcutLabel`.

Tests (Foundation-only where they can, the label lookup on the Mac):
- every token names a command that exists in `WoolooCommandItem.all`, and has a key;
- no paragraph holds a modifier symbol (⌃⌥⇧⌘), so a key can only come from a token;
- the keys the issue names are all told: ⌥⌘V (`review_mark_viewed_next`), ⌃⌘↓/↑ (`review_next_change`,
  `review_previous_change`), ⌥⌘P (`editor_show_change`), ⌃⌘⌫ (`editor_revert_change`), ⌥⌘N (`review_add_note`);
- every topic has a title and at least one paragraph; the banner's topic is `keepMine`, the notice's `changedOnDisk`;
- the five names the text uses ("View Changes", "Keep Mine", "Discard Mine and Reload", "Compare", "Mark Viewed", and the
  notice's "Changed on disk") are constants of `EditorHelp.Names`, used by the banner and the status items **and** by the
  text, so the test guards both sides: a rename in a view is a rename of the constant. The text names Undo as
  "Edit › Undo", never by its key, so the no-key-symbol rule holds without system tokens.

### What it says (a few sentences each; rules as in `docs/editor-disk-changes.md`, `docs/editor-viewed-marks.md`)

- *Changed on disk.* An agent (or anything) rewrote a file you have open and have not edited: the tab reloads it and
  remembers the text you last saw. The notice shows when wooloo noticed (this Mac's clock; it cannot tell who wrote it).
  **View Changes** shows what moved. Until you put the caret in a change you have not seen, a small ring marks its first
  line in the gutter; scrolling past it does not count. The notice goes when you close it, close View Changes (unless a
  newer reload came meanwhile), mark the file viewed, save, the file goes back to the text you saw, or the tab closes.
- *Keep Mine.* You have unsaved edits and the file changed on disk. The tab does not reload. **Compare** shows both;
  **Discard Mine and Reload** takes the disk's; **Keep Mine** keeps your text: the tab says it will overwrite the disk
  version from that time (its Reload… discards your edits, after asking), and saving asks before overwriting. If the
  file changes again the banner comes back.
- *Viewed marks.* The status item toggles: it marks the file as viewed or takes the mark back, and goes nowhere. ⌥⌘V
  only marks (never unmarks) and goes to the next file that is not viewed; Review shows the same marks. The mark is of
  what the file holds, so any later change to the file clears it, yours once saved as well. Only a saved file can be marked.
- *Keys.* While the editor's text has the keyboard: ⌃⌘↓/↑ walk the file's changes; ⌥⌘P shows what the change said before;
  ⌃⌘⌫ puts the old lines back (Edit › Undo takes them away again, nothing is saved); ⌥⌘N writes a note for the agent on
  the lines (with unsaved edits it is "Save and Add Note…", and outside a repository it copies the note); ⌥⌘V marks and
  goes on. In Review, ⌃⌘↓/↑, ⌥⌘N and ⌥⌘V work the same while its list of changes has the keyboard (⌥⌘P and ⌃⌘⌫ are the editor's alone).

### Details

- The deleted-file banner has no Help button (`onHelp` only for `.changed`, like the actions).
- The sheet gets the window's theme and text size where it is attached, as the other sheets do.
- A command with no key reads as its title (`EditorHelpView.keyLabel`), so neither a brace nor an id shows.
- "Reload…", "Viewed", the note commands' titles ("Save and Add Note…", "Copy as Note…", "Save and Copy as Note…") and "Mark Viewed"
  come from `EditorHelp.Names` and `EditorNoteAvailability`, not typed twice. The viewed item's tooltip no longer names ⌥⌘V:
  the item toggles, and ⌥⌘V is another command.
- One sheet at a time: the command is unavailable while Settings or Connections is shown (`hasOtherSheet`); a Crew sheet
  (state of the content view) is left to the Mac check.

## Risks

- A new command needs wiring in four places (menu, availability, `ContentCommands`, palette); the existing
  `WoolooCommandItem` tests list them.
- The sheet's text depends on the labels of commands that a conflict could move; the tests above catch a missing one.
- #479 reworks the warnings of the editor; whichever merges second re-checks the banner's button and the tooltips.

## The sheet

A "Done" button (`.keyboardShortcut(.cancelAction)`: a sheet does not close on Esc by itself); the topics are a focusable list
and the text is selectable.
