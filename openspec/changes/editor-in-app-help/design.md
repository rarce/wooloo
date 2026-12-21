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
- **The banner gets a "Help" button**, because it is the one notice with room and the one where a wrong guess costs
  edits (Keep Mine and Discard Mine). The sheet opens at the topic of the notice it came from (`EditorHelp.Topic`).
  The status bar's items already shrink at narrow widths; they only get a tooltip.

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
- the names the text uses for buttons and notices ("View Changes", "Keep Mine", "Discard Mine and Reload", "Compare",
  "Mark Viewed", "Changed on disk") are constants of `EditorHelp.Names`, which the test also checks the text for. The
  views' own literals are not refactored; a rename there shows in review of the text, which is short.

### What it says (a few sentences each)

- *Changed on disk.* An agent (or anything) rewrote a file you have open and have not edited: the tab reloads it and
  keeps the text you last saw. The notice shows when wooloo noticed (this Mac's clock; it cannot tell who wrote it).
  **View Changes** shows what moved; the gutter rings mark changes you have not looked at yet. The notice goes when you
  look at the change, close it, save, or mark the file viewed.
- *Keep Mine.* You have unsaved edits and the file changed on disk. The tab does not reload. **Compare** shows both;
  **Discard Mine and Reload** takes the disk's; **Keep Mine** keeps your text: the tab says it will overwrite the disk
  version from that time, and saving asks before overwriting.
- *Viewed marks.* ⌥⌘V (or the status item) marks the file as viewed in its current state and goes to the next file
  that is not; Review shows the same marks. The mark is of what the file holds, so a new change from the agent clears it.
  Only a saved file can be marked.
- *Keys.* ⌃⌘↓/↑ walk the file's changes; ⌥⌘P shows what the change said before; ⌃⌘⌫ puts the old lines back (⌘Z
  undoes it, nothing is saved); ⌥⌘N writes a note for the agent on the lines; ⌥⌘V marks and goes on. They work while
  the editor's text has the keyboard.

## Risks

- A new command needs wiring in four places (menu, availability, `ContentCommands`, palette); the existing
  `WoolooCommandItem` tests list them.
- The sheet's text depends on the labels of commands that a conflict could move; the tests above catch a missing one.
