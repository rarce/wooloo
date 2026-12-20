## Context

`EditorLineChangeCoordinator` (#443) publishes `changes` (the gutter's bars, each changed line once, sorted by line) and `hunks`. `ReviewCommand.nextChange`/`previousChange` have their keys, menu items and palette entries (#394), and are available only while a review view has registered and says they apply. The editor registers an `EditorCommandTarget` with the commands it can run, on focus.

## Decisions

### 1. One command: the editor registers it on the review target

The menu and the palette list `ReviewCommand`s, and the key table must have no two commands available at once with a key (`ReviewShortcutsTests`). So the command stays one, and the editor carries it out the way #448 carries out Add Note: while the editor has the keyboard it registers on `window.review` (`ReviewCommandTarget`), answers true for `.nextChange` and `.previousChange` when its file has changes (and for `.addNote` when #448 says so), and runs them. `reviewActions`, `ContentCommands.perform`, the menu and the palette need no change; no `EditorCommand` and no `WoolooCommandAvailability` field are added. The target has one owner: when an editor has the keyboard no review view does.

**The keyboard, not the panel.** `focusedDocumentID` says which document the main panel shows, not who has the keyboard: with the explorer, a sidebar field, Go to Line or Find focused, the editor would still answer, and ⌃⌘↓ would move its cursor. So the editor answers only while its text view is the first responder of the key window, as the review's `tableHasKeyboard` does for its table. #448 has the same need (⌥⌘N is also the explorer's New Folder), and its signal is the one used here: the editor's registration answers `hasKeyboard && …`, and the same signal calls `invalidate()` when it changes, because availability is a snapshot. Nothing second is built. Until #448 is on the epic, this change uses #448's through a local merge.

**One registration, a table.** `PaletteCommandTarget.register` is one slot: a second `register` from the same owner replaces the first handler and availability, so #448's registration for `.addNote` and this one for `.nextChange`/`.previousChange` cannot be two calls. The editor registers once, and what it serves is a small table, `EditorReviewCommands` (a pure function of the editor's state): `available(command, state)` and the handler are a `switch` over the commands it serves, `.addNote` (answered by #448's `EditorNoteAvailability`) and the two walks (`hasKeyboard && !changes.isEmpty`), and false for every other command. #448 owns the registration and #445 adds its two cases to it, so the shape is agreed with wooloo-dev-2 and the `switch` is the one place a later issue adds a command. A test has the keyboard, notes and changes true together and asserts that all three commands are available at once, and that none is for a command the editor does not serve.

The availability closure also reads the coordinator's `changes`, and the coordinator's `onChange` calls `invalidate()` so the menu re-evaluates when changes appear or go.

**Focus after a palette run.** The editor's registration sets `restoreFocus` to its own (give the keyboard back to the text view); it does not leave the review's, which belongs to a review tab that may not be shown. A walk never calls `window.review.restoreFocus` of another view.

### 2. What the walk is (pure)

`EditorChangeStop` (`line` 0-based, `count`, `kind`) is one change of the gutter; `EditorChangeStop.stops(from:)` in `EditorLineChanges.swift` maps `GutterView.LineChange` to it, in line order. Lines in the code are 0-based; the scenarios and everything the person reads count from 1.

A deletion has no lines of its own: its anchor is the line after the removed ones, and at the end of the text that is past the last line, so the **landing line** of a stop is its `line` clamped to the last line. Stops that land on the same line (a deletion at the end of the file and a change on the last line, or a deletion and the change that starts where it is) are **one place**, represented by the one with lines, so a place that nobody can reach is never counted. "m" in "Change n of m", the announcement and the ruler count places, and the ruler has one child per place (a change folded into another has none). A place **covers** a line when `landing <= line <= landing + max(count, 1) - 1`, and the **current** place is the last that lands at or before the cursor's line and covers it.

A move puts the cursor on the place's landing line, so the place the cursor is then on is the one walked to: the walk cannot stay in place or loop between two (the clamp of a deletion at the end of the file is what made that possible before places were counted).

- Next: from a current place, the following one; from between places, the first that lands after the cursor's line. After the last, the first.
- Previous: from a current place, the one before it, even if the cursor is in the middle of the current one; from between places, the last that lands before the line. Before the first, the last.

A file with one change goes to it again. The functions take the text's line count for the clamp. Staged and unstaged changes are walked in line order alike: the walk reads `changes`, which has every changed line, not `hunks` (see the note in #443's design: `hunks` leaves out the lines of a staged hunk that an unstaged one touches in part).

### 3. The status item

`EditorChangeWalk.status(line:stops:tracking:)` gives the text, and the item is one more leading item in the list that #442 made (after the status text and the save progress; it does not compact away, it truncates with them). The coordinator learns whether the file is tracked from `setBases` (the index version is nil for untracked, ignored and files outside a repository), and publishes `tracking` (`unknown` until the bases are read, so a file that is loading shows nothing). A click calls the same function as the command. The item is a button with an accessibility label that reads the position and says what it does, and with no changes it is plain text.

The text is in English like the rest of the app, and "Change 2 of 5" is what the review's header already says (`ReviewPosition`).

**Narrow widths.** The leading items sit outside `ViewThatFits`, so none disappears for lack of room, and this one has a higher layout priority than the status text, so the status text truncates first. When even the full text does not fit, the counts take a short form instead of going away: "Change 2 of 5" becomes "2/5" and "4 uncommitted changes" "4 ±" (the notes item's "3 notes" takes its own short form, as #448 decides). It is a `ViewThatFits` of the long and the short text inside the item, so its width is the item's. The save-failure or safety message that #451 will add to the leading list must never be hidden by any of this: it goes before the counts and has the highest priority; this change leaves that note for it.

### 4. Moving

Going to a change sets `document.reveal` with the range of the change's first line, as Go to Line does, and asks for focus; the existing reveal scrolls the selection into view. The move is announced through `NSAccessibility` (`announcementRequested`, high priority), as the review does. The announcement is "Change 2 of 5, lines 12–18, modified" (added: "line 30, added"; a deletion: "lines removed above line 40", or "at the end of the file").

### 5. The ruler

`EditorGitOverviewView` is one group today. It gets an accessibility value from `EditorChangeWalk.rulerValue(stops:)`, capped: up to 10 changes are listed ("5 changes: lines 12–18 modified, line 30 added, …"), beyond that "38 changes; the first at line 12"; "No changes" for none. It also has one child per marker: an `NSAccessibilityElement` subclass with the marker's frame in the ruler, role button, the marker's label ("Change 2 of 5, lines 12–18, modified") and a press that calls `revealMarker`, the function a click calls (it takes the marker, not a point, now). Children are built in `accessibilityChildren()` from `markers()`, each with its frame converted to screen coordinates at that moment, so they follow the ruler's changes and layout; a change in `changes` posts `valueChanged`. A marker folded into another (equal first line) has no child of its own.

### 6. Texts and docs

`ReviewCommand.shortcut`'s comment, `docs/review-shortcuts.md` and CLAUDE.md say where the keys apply; they now say that Next and Previous Change apply in the editor too, and the rest still only with the diff table focused. `needsTableKeyboard` stays true for them: it is about the review's table, and the editor's registration replaces `restoreFocus` (see 1).

## Risks

- ⌃⌘↓/↑ may be taken by the text view or the system before the menu: a Mac check for #455 (⌃⌘↓ in the editor, in the review and in a terminal).
- The target's availability is a snapshot when the window re-evaluates; a change that appears while the menu is open shows at the next evaluation, as the review's commands do, which is why the keyboard signal and the coordinator call `invalidate()`.
