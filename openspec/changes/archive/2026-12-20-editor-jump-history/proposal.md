## Why

Issue #453 (E9) of the editor epic (#441), decision D9. Reviewing an agent's work is jumping: from the terminal to a file, from Review to a line, through search results, symbols and changes. Afterwards the person needs to get back to where they were, and the editor has no way to.

## What Changes

- **Two commands, "Go Back in Editor" (⌃−) and "Go Forward in Editor" (⌃⇧−)**, in the File menu beside Go to Line and in the command palette. Their names differ from Herdr's "Back to Previous Context" (`HerdrShortcuts`), which is about Spaces and tabs of the terminal side.
- **A jump history per Space**, of places (a tab, a line and a column). The place the person is at is recorded **just before each big jump**: Go to File (⌘P) and Go to Workspace Symbol; Go to Symbol; Go to Line (⌘L); Next and Previous Change; a ⌘-click on a path in the terminal; "open at line" from Review (and from its notes tray); and a result of the project search. Moving the cursor, clicking, scrolling, Find Next, switching tabs by hand and opening a file from the explorer do **not** record anything.
- **A review or change tab is a place too** (with no line): file → Back → Review.
- **A walk of changes is one entry**, from where it began.
- **A terminal that has the keyboard takes its ⌃ keys before the menu**, so an enabled Go Back never takes C-_ from it; a menu item with ⌃ and no ⌘ is no conflict for a Herdr binding.
- **It crosses tabs of the Space:** going back activates the tab of the place and puts the cursor there; a place whose tab was closed is skipped. Going back and then jumping again drops what was ahead, as a browser does.
- **Only while the editor has the keyboard.** The keys apply when the text view is first responder (the keyboard signal of #448) and there is somewhere to go; with the terminal focused ⌃− reaches the terminal as C-_ (readline's undo), and with a sidebar field or the explorer focused it stays theirs. The palette takes the answer it had when it opened, as the review commands do.

## Capabilities

### New Capabilities

- `editor-jump-history`: what is recorded, how Back and Forward move through the places, and when the keys apply.

### Modified Capabilities

None.

## Impact

`EditorCommand` (two cases, with keys, decided by the editor), `WoolooApp` (two menu items), `WorkspaceDocumentStore` (a history per Space, `recordJump`, `goBack`, `goForward`; `open` records), `EditorHostActions` (`onJump`, and the history's answers), `WorkspaceDocumentView` (records before Go to Line, Go to Symbol and Next/Previous Change; serves the two commands), `TerminalPaneView` (a ⌃ key goes to the focused terminal first), `HerdrShortcuts` (⌃ menu items are not conflicts), `ContentCommands` (a palette run of an editor command uses what applied when the palette opened). A new Foundation-only `EditorJumpHistory` holds the rules. No change to `Vendor/`.
