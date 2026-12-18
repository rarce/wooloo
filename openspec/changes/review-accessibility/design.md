## Context

What already exists, and so is not rebuilt here:

- **#388 (epic):** every row is one accessibility element with a label (`DiffRowLabels`), the table reports its role, row count and selected rows (`DiffTableRowView`, `DiffNSTable`), and a file header's press collapses it.
- **#392 (epic):** the table's custom actions are the actions on the *selected lines* (`selectionAccessibilityActions`); the header buttons carry labels such as "Stage hunk 2 of 5 in a.txt".
- **#393 (epic):** "Add Note" in the same places.
- **#394 (reviewed, not yet on the epic):** `ReviewAnnouncement.success` ("Staged hunk 2 of 5 in a.txt; ⌘Z to undo"), the "Undid …/Redid …" announcements, `ReviewSession.announce` (`announcementRequested`, high priority), `pendingAnnouncement` set in `perform` so every path announces, next/previous change and file, and `DiffTableController.select(hunk:byPerson:)`.

So the criterion "announce stage, unstage, discard and undo" is met by #394; this change adds the two things that are not there: moving around, and acting from the row you are on.

## Decisions

### 1. Rotors, not a second list view

VS Code's Accessible Diff Viewer is a separate view because a text editor has no rows to land on. Here every change is already a row element, and the VoiceOver rotor is how a person skips through elements of one kind. A separate list would duplicate the diff for one audience and need its own selection, scroll and action wiring. So: three rotors on the table.

- **Files**: the file header rows. Item label: the row's own label ("File src/a.txt, expanded, modified, 3 added, 1 removed").
- **Changes**: the hunk header rows whose hunk has at least one added or removed line. Item label: the hunk's label (design 3).
- **Changed Lines**: the line rows (unified) or pair rows (split) that contain an added or removed line. Item label: the row's label.

`DiffAccessibilityModel.rotorRows(_ kind:, items:, diff:) -> [Int]` returns the row indices for a rotor and `DiffAccessibilityModel.step(_ rows: [Int], from current: Int?, forward: Bool) -> Int?` the next one: the first row after (before) `current`, or the first (last) of all when there is no current row; `nil` at the end, so VoiceOver says there is no more. The search delegate converts the current item's element to a row index through the row view's `rowIdentity`, asks `step`, makes sure the row exists (`rowView(atRow:makeIfNecessary: true)`) and scrolls it to the nearest visible position (`scroll(to:align: .nearest)`), then returns `NSAccessibilityCustomRotor.ItemResult(targetElement: rowView)` with its label as `customLabel`. The filter text, when given, keeps the rows whose label contains it (case-insensitive), which gives "go to the change that mentions `retry`" for free. Rows are virtualised: the row view for an off-screen row is made on demand, which is cheap (a label and a closure).

A rotor is registered once per table and reads the current rows through the owner each time, so a refresh needs no re-registration.

### 2. Actions on the header rows

`DiffRowActionSpecs.specs(for item: DiffRowItem) -> [DiffRowActionSpec]` (pure) lists, for a file header: Stage, Unstage, Discard, Add Note, Mark Viewed; for a hunk header: Stage, Unstage, Discard, Add Note; none for any other row (lines keep the table's selection actions, gaps are buttons). A spec is `(action, target, name)` with names "Stage File", "Unstage Hunk", "Add Note", "Mark Viewed". The row view asks the table for the actions when VoiceOver asks (`accessibilityCustomActions`), the table drops those `actions.availability` refuses at that moment, and each remaining one calls `onAction(action, target)`, the call the header buttons make. There is no second path to Git, to undo or to announcements.

The header buttons stay as they are: a sighted keyboard or mouse person uses them, and whether VoiceOver reaches them as children of a row element is not something the design relies on. The actions are the guaranteed way.

### 3. The hunk's label

`DiffRowLabels.hunkLabel` becomes "Hunk 2 of 5, old lines 9 to 11, new lines 9 to 11, 1 added, 1 removed": the position among the file's hunks, the ranges it already says, and the counts of added and removed lines. A hunk with no added or removed line (context only, possible with expansion) says "0 added, 0 removed". The file label already carries its counts and its status.

### 4. Following the review's own movement

`select(hunk:byPerson:)` and the jump commands scroll and select but VoiceOver's cursor stays where it was, so a person who presses "next change" hears nothing. When the move is the person's (`byPerson` true, or the jump commands) and `NSWorkspace.shared.isVoiceOverEnabled`, the table posts `NSAccessibility.post(element: rowView, notification: .focusedUIElementChanged)` for the row the move ended on, after the scroll has made its view. A move the review makes on its own (`byPerson` false: the next target after a refresh, a restored selection) posts nothing, so a refresh never steals the cursor. With VoiceOver off nothing is posted.

The notification is the part to check on a Mac first: it is the documented way to move VoiceOver's cursor to an element, but not one that can be asserted on from a unit test (see Tests).

### 5. The file list

`ReviewFileRowLabel.label(for:viewed:struck:)` (pure) gives "a.txt in src, modified, 3 added, 1 removed, not viewed" (a file with no directory has no "in"; a rename names its old path; "no changes left" for a struck-out file; counts left out when unknown). The row is one element with that label and an action "Mark as viewed" / "Mark as not viewed" (`.accessibilityAction(named:)`), replacing the loose letter, signs and button. The sighted row is unchanged.

### 6. Announcements are not duplicated

A VoiceOver custom action calls `onAction`, which calls `ReviewSession.perform`, which sets #394's `pendingAnnouncement`; a click, a key and the menu take the same route. A test calls the table's custom action for a hunk with a recording `onAction` and checks the target, and a session test (from #394's own announcement tests) already checks the text. Nothing here posts a second announcement for the same action.

## Risks

- **#394 lands first or this is rebased onto nothing.** This change reads `select(hunk:byPerson:)`, `DiffNavigation` and `ReviewSession.announce`; it edits the same table and surface files as #394. The code starts after #394 is on the epic (the first commit is only this change).
- **Rotor behaviour is only seen on a Mac.** The unit tests check the rows, the labels, the stepping, the registered rotors' names and the search delegate's results on a live table; that VoiceOver speaks them and moves its cursor is Mac check 4.1–4.4.
- **A very large diff.** `rotorRows` walks the items once per search (10,000 rows: well under a millisecond); no per-search allocation of labels beyond the returned item.
