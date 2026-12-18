## Why

Issue #394 of the diff-review epic (#385, decision D10). The review can be read and acted on with the mouse (#390–#392); the epic's goal is to do it with the keyboard alone. Every review command already exists in the Review menu and the palette, with no key and, for most, no implementation behind it. This change gives them keys that were checked against the app, the editor, Herdr and the Spanish keyboard, makes them available only where the review has the keyboard, and implements the movement and action commands that the earlier issues left for here.

## What Changes

- **A final shortcut table** (`design.md`), checked against every shortcut in the menu, the palette, the explorer and the editor, Herdr's default and configurable direct bindings, and the macOS and VoiceOver shortcuts on the Spanish ISO layout. Three of the epic's proposals change, each with its reason: the ⌃⌥ arrows (VoiceOver's modifier), ⌘'/⌥⌘' (punctuation, layout dependent) and ⌥⌘Z (next to Undo).
- **`ReviewCommand.shortcut`** is the single source of the keys, used by the menu and the palette.
- **A review "has the keyboard"** only while the diff table, or a control of the review that is not a text field, is the first responder. `WoolooCommandAvailability` turns the keyed commands off otherwise, so the key falls through to the editor, a terminal or a text field. The `keyDown` monitor of the explorer keeps acting only while the tree has focus, and a test proves it cannot see these keys.
- **Movement:** Next/Previous Change select the changed lines of the next or previous hunk, across files; Next/Previous File select the file. Today they only scroll.
- **Actions from the keyboard (carried over from #392 task 4.2):** Stage and Go to Next, Unstage and Go to Next and Discard act on the line selection, or on the hunk when the selection is the whole hunk, through #392's availability and `perform`; "and Next" then moves the selection to the next change. File commands act on the selection's file.
- **Mark Viewed and Go to Next File**, **Expand/Collapse Context** (#391's `DiffExpansion` steps for the hunk at the selection), **Open File at Line** (⏎ and double click) and **Add Note…** (#393's `ReviewNoteActions`).
- **Find in Review** (⌘F) with Find Next/Previous (⌘G, ⇧⌘G) while its bar is shown, mutually exclusive with the editor's and the terminal's ⌘F by availability, with a test of the three states.
- A test that no two commands available at the same time share a key.

## Capabilities

### Modified Capabilities

- `change-review`: the keyboard requirements are added to the review surface's spec. They are about the commands of the one review surface, whose requirements #390 and #392 already hold there, so no capability of its own is made; the delta names `review-keyboard` only in the change.

## Impact

`ReviewCommand.swift` (keys, requirement of each command), `CommandPalette.swift` (the keys flow from `ReviewCommand`), `ContentCommands.swift` (availability from the review's focus), `ReviewSurfaceView.swift` (registration and the commands' bodies), `DiffTableView.swift` (hunk and file selection, the keys ⏎ and ⌘A already there, "and Next"), `ReviewSession+Actions.swift` (an action's `afterwards` selection), a find model beside `DocumentFind`, docs (`docs/` shortcut page). New files take `C9` ids in `project.pbxproj`. #393 supplies `ReviewNoteActions`; this change calls it and adds nothing to the notes. The epic's last issue, #397, collects the Mac checks listed in `tasks.md`.
