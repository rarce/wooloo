## Context

What already exists, and so is not rebuilt here:

- **#388 (epic):** every row is one accessibility element with a label (`DiffRowLabels`), the table reports its role, row count and selected rows (`DiffTableRowView`, `DiffNSTable`), and a file header's press collapses it.
- **#392 (epic):** the table's custom actions are the actions on the *selected lines* (`selectionAccessibilityActions`); the header buttons carry labels such as "Stage hunk 2 of 5 in a.txt".
- **#393 (epic):** "Add Note" in the same places. Notes refuse a whole file as a target.
- **#394 (reviewed, not yet on the epic):** `ReviewAnnouncement.success` ("Staged hunk 2 of 5 in a.txt; ⌘Z to undo"), the "Undid …/Redid …" announcements, `ReviewSession.announce` (`announcementRequested`, high priority), `pendingAnnouncement` set in `perform` so every path announces, next/previous change and file, and `DiffTableController.select(hunk:byPerson:)`.

So the criterion "announce stage, unstage, discard and undo" is met by #394; this change adds the two things that are not there: moving around, and acting from the row you are on.

## Decisions

### 1. Rotors, not a second list view

VS Code's Accessible Diff Viewer is a separate view because a text editor has no rows to land on. Here every change is already a row element, and the VoiceOver rotor is how a person skips through elements of one kind. A separate list would duplicate the diff for one audience and need its own selection, scroll and action wiring. So: three rotors on the table.

- **Files**: the file header rows. Item label: the file's path, status and counts ("File src/a.txt, expanded, modified, 3 added, 1 removed").
- **Changes**: the hunk header rows whose hunk has at least one added or removed line.
- **Changed Lines**: the line rows (unified) or pair rows (split) that contain an added or removed line.

**The item's label names its file** (`customLabel`): "a.txt, hunk 2 of 5, old lines 9 to 11, new lines 9 to 11, 1 added, 1 removed" for a change, "a.txt, line 6 added: text" for a changed line. The row's own label stays short, because VoiceOver reads it in the context of the table, where the file header is the previous heading.

**Stand-ins, so a rotor never ends early.** The table holds the hunks of a file only when the file is expanded and its patch has been read. For a file that is not, Changes and Changed Lines list **one stand-in item** where its changes would be, so a search from the last hunk of file 1 lands on file 2 and not on "no more":

- *Collapsed* (the person folded it): "src/b.txt, collapsed, 3 added, 1 removed". Landing shows its header row (scrolls to it), **clears the line selection** through the `.assistive` origin (the cursor is on a file the table holds no lines of, so ⌘Y and ⌘⌫ must not act on the hunk selected before: the keyed commands turn off and say "Select lines or go to a change first") and does **not** expand it; the person expands it with the existing action (press, or the key). Expanding on a rotor move would change the layout under VoiceOver.
- *Not loaded yet* (its patch has not been read): "src/b.txt, changes not loaded yet, 3 added, 1 removed". Landing shows its header row and asks the review to read its patch (the call "reveal" makes); the next search continues into its hunks once they are in the table.

The counts are the listing's numstat counts, not the patch's: a collapsed file's patch is never read, so its hunk count is unknown. They are left out when unknown (a binary file, or before the numstat has arrived). A file with no text hunks at all (binary, LFS pointer, submodule, too large) is not a change and gets no stand-in; the Files rotor lists it.

`DiffAccessibilityModel.rotorItems(_ kind:, items:, diff:, absent:) -> [RotorItem]` returns the items in order, each `RotorItem(row: Int, standIn: StandIn?)` with `label(in:)` built on demand, where `absent` says, per file, whether it is collapsed or not loaded and its counts (the session knows; the table passes it in). `DiffAccessibilityModel.step(_ items:, from current: Int?, forward:) -> RotorItem?` is the next item after (before) the row `current`, or the first (last) of all when there is no current row; nil at the end, so VoiceOver says there is nothing more. The filter keeps the items whose label contains the text, case- and diacritic-insensitively.

**Moving the cursor and the selection.** The search delegate converts the current element to a row index through the row view's `rowIdentity`, asks `step`, and makes the row: it scrolls the row into view (`scroll(to:align: .nearest)`), runs `layoutSubtreeIfNeeded`, and only then asks `rowView(atRow:makeIfNecessary: true)`, because a row view made before the scroll can be reused for another row once the layout runs. The delegate keeps the last row index it returned per rotor, so when the element it is given has been reused for another row it steps from the remembered index instead. It returns `NSAccessibilityCustomRotor.ItemResult(targetElement: rowView)` with the item's label as `customLabel`.

**A rotor move selects** (the reviewer's M1: otherwise VoiceOver is on hunk 4 while the selection stays on hunk 1, and ⌘⌫ discards hunk 1). The delegate selects the item's target with the origin `.assistive`:

- a hunk: its changed range, as `select(hunk:)` does;
- a changed line: that line;
- a file, or a stand-in: its header row's first change when it has loaded hunks, else the header alone (no line selected).

`.assistive` is a third origin beside `byPerson` true and false (design 4): it scrolls and selects like a person's move, but it does **not** post a focus notification (VoiceOver is already there) and it does **not** drop a pending "and Next" (a rotor move is not the person choosing something else).

**Landing waits for the end of the turn.** VoiceOver's Rotor menu (VO-U) may call the search delegate once per item to list them. A search therefore only builds and returns the element (the row's view is made so the element exists); its side effects (selecting or clearing the selection, scrolling, asking for a patch) are deferred to the next run-loop turn, and a newer search in the same turn replaces the pending one. The scroll is deferred too, not only the selection and the patch request: scrolling is what makes the table report its visible files, and so read their patches, which a listing of 50 items must not do; VoiceOver brings the element it was given into view itself (checked on a Mac, 4.1). If 4.1 fails, landing moves from the search to the moment VoiceOver brings the element into view or focus (the row view's scroll-to-visible or focus callback, to be identified on the Mac). **A stand-in, and a file with no changed lines loaded, clear the line selection** (origin `.assistive`): the cursor is on a file the table holds no lines of, so ⌘Y and ⌘⌫ must not act on the hunk selected before; the keyed commands turn off and say "Select lines or go to a change first".

A rotor is registered once per table and reads the current rows through the owner each time, so a refresh needs no re-registration.

### 2. Actions on the header rows

`DiffRowActionSpecs.specs(for item: DiffRowItem, viewed: Bool?) -> [DiffRowActionSpec]` (`viewed` is the file's mark; nil means the host has no viewed state) (pure) lists, for a hunk header: Stage Hunk, Unstage Hunk, Discard Hunk, Add Note; for a file header: Stage File, Unstage File, Discard File and, only when `viewed` is not nil, the viewed action, named by `ReviewFileRowLabel.viewedActionName(viewed:)` ("Mark as viewed" or "Mark as not viewed", so it says what the toggle will do); none for any other row (lines keep the table's selection actions, gaps are buttons). **Add Note is not on a file** (notes refuse a file target) and **Mark Viewed is not a `DiffAction`**: a spec has a kind, `.action(DiffAction, DiffTarget)` or `.markViewed(DiffFileKey)`. A viewed mark is not a Git action and not undoable, so keeping it out of `DiffAction` leaves availability, the action bar and the undo manager as they are. The review gives its host a `onToggleViewed: (DiffFileKey) -> Void`, the closure the file list's button calls; a host without viewed state (a file tab, a commit, Compare with Disk) passes none and the file header offers no viewed action.

The row view asks the table for its actions when VoiceOver asks (`accessibilityCustomActions`); the table drops the `.action` ones `actions.availability` refuses at that moment, and each remaining one calls `onAction(action, target)`, the call the header buttons make. There is no second path to Git, to undo or to announcements.

**Discard follows the button's rules.** Discard Hunk from the actions menu applies at once and is undoable (⌘Z), exactly as the button does; Discard File shows the confirmation sheet first, as the button does (`ReviewSession.run` decides this, not the caller). VoiceOver therefore reads the sheet when a file is discarded and nothing extra for a hunk.

The header buttons stay as they are: a sighted keyboard or mouse person uses them, and whether VoiceOver reaches them as children of a row element is not something the design relies on. The actions are the guaranteed way.

### 3. The hunk's label

`DiffRowLabels.hunkLabel` becomes "Hunk 2 of 5, old lines 9 to 11, new lines 9 to 11, 1 added, 1 removed": the position among the file's hunks, the ranges it already says ("no old lines" when the old count is 0, "old line 9" for a single line, "old lines 9 to 11" otherwise, and the same for new), and the counts of added and removed lines. A hunk with no added or removed line (context only, possible with expansion) says "0 added, 0 removed". The file label already carries its counts and its status.

### 4. Following the review's own movement

`select(hunk:byPerson:)` and the jump commands scroll and select but VoiceOver's cursor stays where it was, so a person who presses "next change" hears nothing, and keyboard selection and VoiceOver's cursor drift apart. A selection now has one of three origins:

| Origin | Examples | Selects | Posts focus | Drops a pending "and Next" |
|---|---|---|---|---|
| person | next/previous change or file, Mark Viewed and Next File, a click | yes | **yes, when VoiceOver is running** | yes (as today) |
| review | the next target after a refresh, a restored selection, the move after a stage | yes | no | no |
| assistive | a rotor result, a VoiceOver custom action's own selection | yes | no | no |

A move through `reveal` (Mark Viewed and Next onto a file whose patch is not read, the `.file` pending next) selects nothing and posts nothing: VoiceOver's cursor is not moved. The next Changes search lands on the file's first hunk once its patch is in the table.

The table posts `NSAccessibility.post(element: rowView, notification: .focusedUIElementChanged)` for the row a *person's* move ended on, after the scroll and the layout have made its view. It cannot echo: VoiceOver's own moves (rotor results, actions) take the `assistive` origin, which never posts, and the review's own moves never post, so a refresh or a stage never steals the cursor. With VoiceOver off nothing is posted.

**Testable.** The table has `accessibilityPoster: (NSAccessibilityElement…, NSAccessibility.Notification) -> Void` (the default calls `NSAccessibility.post`) and `isVoiceOverEnabled: () -> Bool` (the default reads `NSWorkspace.shared.isVoiceOverEnabled`); a test sets both. It checks that a person's next change with VoiceOver on posts once, and that each of these posts nothing: VoiceOver off, `byPerson: false`, a refresh, an assistive selection.

Whether VoiceOver *follows* a row view that the table's `accessibilityFocusedUIElement` does not return is not something a unit test can see: it is Mac check 4.3. If VoiceOver ignores the notification, the table's focused child is made the selected row (`accessibilityFocusedUIElement` returns the selected row's view), the documented way for a container.

### 5. The file list

`ReviewFileRowLabel.label(...)` (pure) gives "a.txt in src, modified, 3 added, 1 removed, not viewed" (a file with no directory has no "in"; a rename says "from <old path>"; "no changes left" for a struck-out file; counts left out when unknown). The row is one element with that label and an action "Mark as viewed" / "Mark as not viewed" (`.accessibilityAction(named:)`), replacing the loose letter, signs and button. The sighted row is unchanged. **The row keeps its selection behaviour**: VoiceOver's default action on the row (VO-Space) still selects the file and scrolls to it, as a click does; "Mark as viewed" is an *extra* named action and does not replace it.

### 6. Announcements are not duplicated

A VoiceOver custom action calls `onAction`, which calls `ReviewSession.perform`, which sets #394's `pendingAnnouncement`; a click, a key and the menu take the same route. A test calls the table's custom action for a hunk with a recording `onAction` and checks the target, and a session test (from #394's own announcement tests) already checks the text. Nothing here posts a second announcement for the same action. Mark Viewed has no announcement of its own: the row's label ("viewed") changes and VoiceOver reads it when the cursor is on the row.

## Risks

- **#394 lands first or this is rebased onto nothing.** This change reads `select(hunk:byPerson:)`, `DiffNavigation` and `ReviewSession.announce`; it edits the same table and surface files as #394. The table and surface code starts after #394 is on the epic and merged in (the first commit is only this change; the pure model does not depend on #394).
- **Rotor behaviour is only seen on a Mac.** The unit tests check the rows, the labels, the stepping, the registered rotors' names, the search delegate's results and the selection on a live table; that VoiceOver speaks them and moves its cursor is Mac check 4.1–4.4.
- **A very large diff.** A search walks the items once and builds the labels of the rotor asked, only when it has a filter text or returns the item (10,000 rows: a few milliseconds at most); the table keeps no list between searches.
- **A very large diff, continued.** The Changed Lines rotor of a 10,000-line diff is 10,000 items; a search steps by position over row indices and builds only the one label it returns unless a filter is given.
