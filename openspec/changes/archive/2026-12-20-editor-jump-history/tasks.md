## 1. The rules (pure)

- [x] 1.1 `EditorJumpHistory` and `EditorJumpPlace` (Foundation only): `record`, `back`, `forward`, `canGoBack`, `canGoForward`, closed tabs, the cap. _Tests: jumps, back, forward, a new branch after going back, a closed tab, the same place twice, the entry that was left takes the current position, the cap._

## 2. The store

- [x] 2.1 `WorkspaceDocumentStore`: a history per Space, the current place (the active file tab, else the last active one), `recordJump()`, `goBack()`, `goForward()`, `canGoBack`/`canGoForward`; `open` records for a file with `focus` or `reveal`. _Tests (Mac): ⌘P-style open and a revealed open record the origin; back activates the tab and puts the cursor; a closed tab is skipped; the explorer's open records nothing; another Space has its own history._

## 3. The commands

- [x] 3.1 `EditorCommand.goBack` and `.goForward` with ⌃− and ⌃⇧−, decided by the editor; the menu items beside Go to Line; `ContentCommands` runs an editor command with what applied when the palette opened. _Tests (Mac): the palette lists both once with those keys, they are available only as the editor says, no other command has the key labels._
- [x] 3.2 `EditorHostActions.onJump` and the history's answers; the view records before Go to Line, Go to Symbol and Next/Previous Change, serves the commands, and asks the window again when the history changes and when the keyboard moves.

## 4. Project

- [x] 4.1 New files in `project.pbxproj` (ids with the `C9` prefix).

## 5. Review fixes

- [x] 5.1 Non-file tabs are places (`line: nil`), Next/Previous Change walks are one entry, a Markdown tab in its preview is activated without changing its mode. _Tests: the pure list with no-line places; Mac store tests for a review tab, a walk and a preview._
- [x] 5.2 A focused terminal takes ⌃ keys itself in `performKeyEquivalent`; `HerdrMenuShortcuts` skips the editor's own ⌃ items (computed from the commands, so ⌃Tab is not taken). _Tests (Mac): ⌃− reaches the focused terminal and its Herdr binding; an unfocused terminal does not take it; Settings reports no conflict for `ctrl+minus`._

- [x] 5.3 The terminal's origin is per Space; a place is revealed by absolute range; closing the current entry's tab inserts the current place. _Tests: the pure list; Mac store tests with a Space switch and a reveal by range._

## 6. Archive

- [x] 6.1 Archive this change; merge `editor-jump-history` into `openspec/specs`.
