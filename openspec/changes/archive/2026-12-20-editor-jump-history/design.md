## Context

Jumps reach the editor by four doors: `WorkspaceDocumentStore.open(…, reveal:/focus:)` (Go to File, workspace symbols, ⌘-click in the terminal, Review's "open at line", search results), and, inside a tab, `WorkspaceDocumentView` (Go to Line, Go to Symbol, Next/Previous Change). The store knows every tab of the Space, which is active and where each cursor is (`cursorPositions` follows the editor live), so the history belongs there, and the view only has to say "I am about to jump".

## Decisions

### 1. A place is a tab and a line

`EditorJumpPlace { documentID: String, line: Int?, column: Int? }`, with the tab's `id` (which includes the Space) and 1-based line and column. A review, change or commit tab is a place with no line, so that review → file → Back returns to the Review tab. Two places are the same when they have the same tab and line (both nil for such a tab): a column that moved on the same line is not another place.

### 2. `EditorJumpHistory`, a pure list with a cursor

`entries: [EditorJumpPlace]` and `cursor` in `0...entries.count` (`entries.count` is "at the live position, not in the list").
- `record(origin:)`: drops the entries from `cursor` on (a new jump after going back forgets what was ahead), appends `origin` (or replaces the last entry when it is the same place), keeps the last 100, and puts the cursor at the end.
- `back(from current:, isOpen:)`: forgets the entries whose tab is no longer open; at the live position the current place is added at the end so Forward can return to it; moves to the nearest earlier entry that is not the current place. The entry it leaves takes the current position, so Forward returns to where the person had moved to.
- `forward(from:isOpen:)`: the nearest later entry that is not the current place.
- When the tab of the entry the person was "at" has closed, the current place is inserted at the cursor instead of overwriting the entry that follows, so Forward does not lose it.
- `canGoBack`/`canGoForward` ask a copy, so they cannot disagree with what the command does.

### 3. What is recorded and where

- `WorkspaceDocumentStore.open(...)` records the origin when it is asked to focus or to reveal (`focus || reveal != nil`) for a file: that covers Go to File and workspace symbols (⌘P, `focus: true`), the terminal's ⌘-click, Review's open at line and the search results (they pass `reveal`). The explorer's opens pass neither and do not record.
- The view records through `actions.onJump` before Go to Line, Go to Symbol and Next/Previous Change.
- The **origin** is the active tab: a file's cursor, or a review, change or commit tab as a place with no line. When no tab is active (the terminal is shown), it is the tab most recently active *in this Space* (one per Space, so a Space switch does not borrow another's) if it is still open, with the cursor it left, so a ⌘-click from the terminal can be undone by going back to where the editing was. Opening a Review itself is not a jump and records nothing; it is the jump *from* Review to a file that records Review.
- **Walks.** Next/Previous Change steps go through `recordWalk(landingOn:)`: the first step records the origin and remembers the line it landed on; a step taken from exactly where the last one landed adds nothing, so a walk is one entry, from where it began. Any other jump, and any move of the history, forgets the landing.
- Nothing else records: the cursor keys, clicks, Find Next, tab switches by hand, scrolling, edits and undo are not jumps.

### 4. Back and Forward navigate through the store

`goBack()`/`goForward()` ask the history for the place, then activate its tab and reveal its line and column with a focus request, like any open with a reveal, **without recording** (it is the history's own move). The place is revealed by absolute range, from the editor's own line starts (`contentRange(ofLine:)` plus the column, clamped), as Go to Line does, and not by `WorkspaceDocumentReveal.line`, which counts LF lines only. A tab with no line is only activated. A Markdown (or notebook) tab in its preview is activated with its mode unchanged and without a reveal, which would otherwise move its cursor later, out of the blue: the cursor is placed only where the source is visible. They are no-ops, and the commands unavailable, when there is nowhere to go. Forward from a Review is not available, because the editor does not have the keyboard there.

### 5. Keys: only the editor's, never the terminal's

`EditorCommand.goBack` (⌃−) and `.goForward` (⌃⇧−). The editor registers an availability for them in its command target: the text view has the keyboard (`EditorKeyboardFocus`) and the history can move. The window gives the menu and the palette what that target says (`WoolooCommandAvailability.editorActions`, as for Show Change and the review entries), and a menu item that is disabled does not take its key, which then goes to the terminal as C-_. `keyboard.onChange` already tells the window to ask again. A palette run uses the availability the palette opened with (the palette's field has the keyboard when it runs), as the review commands do.

**The terminal never loses a ⌃ key to a menu item.** wooloo has no other menu item with ⌃ and no ⌘, and ⌃− is C-_ in readline, emacs and zsh (undo). A disabled menu item lets its key through, but an enabled one (Go Back, with an editor in another pane that has history) would take it from a focused terminal. So `HerdrTerminalTextView.performKeyEquivalent`, when it is the first responder and the event is one of the chords of the editor's own ⌃ commands (`HerdrKeyChord.editorOwned`, computed from the `EditorCommand`s with `editorDecides` and a ⌃ shortcut, not listed by hand: today ⌃− and ⌃⇧−), handles the key itself: `keyDown`, which tries Herdr's direct bindings (`handleShortcut`) and otherwise sends the input, and returns true. Every other ⌃ chord stays AppKit's: ⌃Tab and ⌃⇧Tab are "Show Next/Previous Tab" of window tabs, which AppKit adds when windows are merged. A terminal that does not have the keyboard returns false as before.

Collisions: no other command of the palette or the menus uses ⌃− or ⌃⇧− (a test lists the commands by their key label). A direct binding a person gives `ctrl+minus` in `config.toml` does not collide: in the terminal it runs (the terminal takes ⌃ keys first), in the editor Go Back runs, and the two never apply to the same focus. So `HerdrMenuShortcuts` skips only those two items (`editorOwned`), and `HerdrShortcutMap.problems` reports nothing against them; ⌘ items and other ⌃ items (a direct `ctrl+tab` against "Show Next Tab") still collide.

## Risks / Trade-offs

- There is one history per Space inside each window's `WorkspaceDocumentStore` (the store is per window; its histories are keyed by the Space, like its tabs), so two windows on the same Space have their own. It is not persisted: it is gone on quit, like a browser tab's.
- ⌃⇧− is the shifted ⌃ with the minus key: on layouts where minus is itself a shifted key it may not arrive as `-`. If the Mac check fails, the key becomes ⌃ with `_`.
- Going back to a place whose text changed lands on the same line number; a line past the end goes to the last line (the reveal clamps).
- Recording from `open` also records a ⌘P to the file already shown (a no-op place): the history drops a record equal to the current place when going back, so it costs nothing.
