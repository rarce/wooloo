## Context

`EditorLineChangeCoordinator` (#443) publishes `changes` (the gutter's bars, each changed line once, sorted by line) and `hunks`. `ReviewCommand.nextChange`/`previousChange` have their keys, menu items and palette entries (#394), and are available only while a review view has registered and says they apply. The editor registers an `EditorCommandTarget` with the commands it can run, on focus.

## Decisions

### 1. One command, routed

The menu and the palette list `ReviewCommand`s. A second pair of items for the editor would show the same key twice, and the key table must have no two commands available at once with a key (`ReviewShortcutsTests`). So the command stays one, and `WoolooCommandAvailability` gets `editorChanges`: the editor that has the keyboard (the one registered on the window's editor target) has changes to walk. `WoolooCommandItem.isAvailable` for a review command is `reviewActions.contains(action)`, or `editorChanges` for the two that `ReviewCommand.worksInEditor` names. They are never both true: a review is a document of its own kind, and the editor target is registered only by a file document's editor.

`ContentCommands.perform(.review(command))` sends the command to the editor when it does not apply to a review but `editorChanges` does: it calls `window.editor.perform(.nextChange)`. `EditorCommand` gets those two cases because that is the type the editor's target takes; they are not in the palette (`EditorCommand.listed`) and not in the menu, so the review's entries are the only ones. After a palette run the review's table is not given the keyboard back (it is not where the keyboard was).

The editor target already supports an availability closure (`register(_:available:_:)`); the editor passes one that answers for the two commands from the coordinator's `changes`, and the coordinator's `onChange` calls `commandTarget.invalidate()` so the menu re-evaluates when changes appear or go. The menu's availability is a snapshot taken then, as for the review's.

### 2. What the walk is (pure)

`EditorChangeStop` (`line` 0-based, `count`, `kind`) is one change of the gutter; `EditorChangeStop.stops(from:)` in `EditorLineChanges.swift` maps `GutterView.LineChange` to it and, where two share a first line (a deletion and a change that starts on the line after it), keeps the one that has lines, so starts increase strictly.

A stop **contains** the cursor's line when `start <= line < start + max(count, 1)`; a deletion has no lines of its own, and its anchor is the line after the removed ones (the last line, at the end of the text). The current stop is the last stop that starts at or before the line and contains it. Going to a stop puts the cursor on its first line, so the stop that the cursor is then on is that stop: the walk cannot stay in place or loop between two.

- Next: from a current stop, the following one; from between stops, the first that starts after the cursor's line. After the last, the first.
- Previous: from a current stop, the one before it, even if the cursor is in the middle of the current one; from between stops, the last that starts before the line. Before the first, the last.

A file with one change goes to it again. Staged and unstaged changes are walked in line order alike: the walk reads `changes`, which has every changed line, not `hunks` (see the note in #443's design: `hunks` leaves out the lines of a staged hunk that an unstaged one touches in part).

### 3. The status item

`EditorChangeWalk.status(line:stops:tracking:)` gives the text, and the item is one more leading item in the list that #442 made (after the status text and the save progress; it does not compact away, it truncates with them). The coordinator learns whether the file is tracked from `setBases` (the index version is nil for untracked, ignored and files outside a repository), and publishes `tracking` (`unknown` until the bases are read, so a file that is loading shows nothing). A click calls the same function as the command. The item is a button with an accessibility label that reads the position and says what it does, and with no changes it is plain text.

The text is in English like the rest of the app, and "Change 2 of 5" is what the review's header already says (`ReviewPosition`).

### 4. Moving

Going to a change sets `document.reveal` with the range of the change's first line, as Go to Line does, and asks for focus; the existing reveal scrolls the selection into view. The move is announced through `NSAccessibility` (`announcementRequested`, high priority), as the review does. The announcement is "Change 2 of 5, lines 12–18, modified" (added: "line 30, added"; a deletion: "lines removed above line 40", or "at the end of the file").

### 5. The ruler

`EditorGitOverviewView` is one group today. It gets an accessibility value from `EditorChangeWalk.rulerValue(stops:)`, capped: up to 10 changes are listed ("5 changes: lines 12–18 modified, line 30 added, …"), beyond that "38 changes; the first at line 12"; "No changes" for none. It also has one child per marker: an `NSAccessibilityElement` subclass with the marker's frame in the ruler, role button, the marker's label ("Change 2 of 5, lines 12–18, modified") and a press that calls `revealMarker`, the function a click calls (it takes the marker, not a point, now). Children are made when asked from `markers()`, so they follow the ruler's changes and layout; a change in `changes` posts `valueChanged`.

### 6. Texts and docs

`ReviewCommand.shortcut`'s comment, `docs/review-shortcuts.md` and CLAUDE.md say where the keys apply; they now say that Next and Previous Change apply in the editor too, and the rest still only with the diff table focused. `needsTableKeyboard` stays true for them (the review's own path, and what the palette does after), since the editor route is decided before it is asked.

## Risks

- ⌃⌘↓/↑ may be taken by the text view or the system before the menu: a Mac check for #455 (⌃⌘↓ in the editor, in the review and in a terminal).
- `window.editor.isAvailable` is a snapshot when the window re-evaluates; a change that appears while the menu is open shows at the next evaluation, as the review's commands do.
