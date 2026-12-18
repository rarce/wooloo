## Why

Issue 7 (#396) of the diff-review epic (#385, decision F11): review changes with VoiceOver. Today a person can read every row (labels, #388) and act on the selected lines (the table's custom actions, #392), and #394 announces what stage, unstage, discard, undo and redo did. What is missing is a way to *move* through a diff by what matters: VoiceOver lands on rows one at a time, so reaching the fifth hunk of the ninth file means hearing everything before it. VS Code answers this with its Accessible Diff Viewer; on the Mac the native answer is the VoiceOver rotor, plus actions on the row you are on.

## What Changes

- **Rotors on the table** (`DiffAccessibility.swift` for the pure part, an extension in `DiffTableView.swift` for the AppKit part): three `NSAccessibilityCustomRotor`s, **Files**, **Changes** (one item per hunk that has an added or removed line) and **Changed Lines** (one item per added or removed line). Each item is the table's row element, so VoiceOver reads the row's own label and the person can act on it. They accept the rotor's text filter. Stepping is a pure function over row indices, tested without a table.
- **Actions on the header rows**: the file header row and the hunk header row offer, as VoiceOver custom actions on the row itself, the actions their buttons have (Stage, Unstage, Discard, Add Note, and Mark Viewed on a file), filtered by the same `DiffActions.availability`, and named for the target ("Stage Hunk"). They go through `onAction`, the path the buttons use, so they announce and undo exactly as a click does (#394, #392).
- **Hunk labels say where they are and what changed**: "Hunk 2 of 5, old lines 9 to 11, new lines 9 to 11, 1 added, 1 removed", so the Changes rotor reads as a list of changes. The other labels stay.
- **The VoiceOver cursor follows the review's own movement**: when a key or a command moves the selection to a hunk or a file (next/previous change or file, Mark Viewed and Next File, the move after a stage) and VoiceOver is running, the table posts `focusedUIElementChanged` for the row, so VoiceOver reads it. Nothing is posted for a move the review makes by itself (a refresh) and nothing when VoiceOver is off.
- **The file list reads as one thing per file** (`ReviewFileList.swift`): "a.txt in src, modified, 3 added, 1 removed, not viewed", with "Mark as viewed" as an action on the row, in place of the status letter, the plus and minus signs and the loose button it reads today.
- Not in this change: announcements of stage, unstage, discard, undo and redo (#394 owns `ReviewAnnouncement` and `ReviewSession.announce`; a VoiceOver action reaches them through `perform`, which a test checks), a separate accessible list view of the changes (the rotor and the file list cover it; see design 1), and Voice Control or Switch Control specifics.

## Capabilities

### Modified Capabilities

- `diff-engine`: the rows' accessibility gains rotors, actions on header rows and the hunk's position and counts in its label.

## Impact

`DiffAccessibility.swift` and `DiffAccessibilityTests.swift` (reserved by the epic, already in the project, so no `project.pbxproj` change), small additions in `DiffTableView.swift` (rotor delegate, row actions, focus notification), `DiffRowViews.swift` (the row view holds a closure for its custom actions), `DiffRowLabels.swift` (the hunk label), `ReviewFileList.swift` (the row's label and action). **Depends on #394**: `select(hunk:byPerson:)`, `DiffNavigation` and `ReviewSession.announce` come from it, and it changes the same table and surface files; the code starts from the epic once #394 has landed.
