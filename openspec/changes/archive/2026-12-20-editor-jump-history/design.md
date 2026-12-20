## Context

Jumps reach the editor by four doors: `WorkspaceDocumentStore.open(…, reveal:/focus:)` (Go to File, workspace symbols, ⌘-click in the terminal, Review's "open at line", search results), and, inside a tab, `WorkspaceDocumentView` (Go to Line, Go to Symbol, Next/Previous Change). The store knows every tab of the Space, which is active and where each cursor is (`cursorPositions` follows the editor live), so the history belongs there, and the view only has to say "I am about to jump".

## Decisions

### 1. A place is a tab and a line

`EditorJumpPlace { documentID: String, line: Int, column: Int }`, with the tab's `id` (which includes the Space) and 1-based line and column. Two places are the same when they have the same tab and line: a column that moved on the same line is not another place.

### 2. `EditorJumpHistory`, a pure list with a cursor

`entries: [EditorJumpPlace]` and `cursor` in `0...entries.count` (`entries.count` is "at the live position, not in the list").
- `record(origin:)`: drops the entries from `cursor` on (a new jump after going back forgets what was ahead), appends `origin` (or replaces the last entry when it is the same place), keeps the last 100, and puts the cursor at the end.
- `back(from current:, isOpen:)`: forgets the entries whose tab is no longer open; at the live position the current place is added at the end so Forward can return to it; moves to the nearest earlier entry that is not the current place. The entry it leaves takes the current position, so Forward returns to where the person had moved to.
- `forward(from:isOpen:)`: the nearest later entry that is not the current place.
- `canGoBack`/`canGoForward` ask a copy, so they cannot disagree with what the command does.

### 3. What is recorded and where

- `WorkspaceDocumentStore.open(...)` records the origin when it is asked to focus or to reveal (`focus || reveal != nil`) for a file: that covers Go to File and workspace symbols (⌘P, `focus: true`), the terminal's ⌘-click, Review's open at line and the search results (they pass `reveal`). The explorer's opens pass neither and do not record.
- The view records through `actions.onJump` before Go to Line, Go to Symbol and Next/Previous Change.
- The **origin** is the active file tab's cursor; when no tab is active (the terminal is shown), the file tab most recently active in this Space if it is still open, with the cursor it left, so a ⌘-click from the terminal can be undone by going back to where the editing was.
- Nothing else records: the cursor keys, clicks, Find Next, tab switches by hand, scrolling, edits and undo are not jumps.

### 4. Back and Forward navigate through the store

`goBack()`/`goForward()` ask the history for the place, then activate its tab and reveal its line and column with a focus request, like any open with a reveal, **without recording** (it is the history's own move). They are no-ops, and the commands unavailable, when there is nowhere to go.

### 5. Keys: only the editor's, never the terminal's

`EditorCommand.goBack` (⌃−) and `.goForward` (⌃⇧−). The editor registers an availability for them in its command target: the text view has the keyboard (`EditorKeyboardFocus`) and the history can move. The window gives the menu and the palette what that target says (`WoolooCommandAvailability.editorActions`, as for Show Change and the review entries), and a menu item that is disabled does not take its key, which then goes to the terminal as C-_. `keyboard.onChange` already tells the window to ask again. A palette run uses the availability the palette opened with (the palette's field has the keyboard when it runs), as the review commands do.

Collisions: no other command of the palette or the menus uses ⌃− or ⌃⇧− (a test lists the commands by their key label). Herdr's own defaults use the prefix; a direct binding a person gives ⌃− in `config.toml` is reported by the shortcut settings and refused at the keys as taking "Go Back in Editor"'s keys in wooloo's menu (`HerdrShortcutMap.problems` and `HerdrMenuShortcuts` read the menu's key equivalents, which include ⌃ ones), so the two cannot both be live.

## Risks / Trade-offs

- The history is per window and not persisted: it is gone on quit, like a browser tab's.
- Going back to a place whose text changed lands on the same line number; a line past the end goes to the last line (the reveal clamps).
- Recording from `open` also records a ⌘P to the file already shown (a no-op place): the history drops a record equal to the current place when going back, so it costs nothing.
