## Why

Issue #445 (E2) of the editor epic (#441), decision D2 (F2, F5, F9). The gutter shows the changes that are not committed, but the keyboard cannot walk them, the status bar says nothing about Git, and VoiceOver does not perceive the changes ruler (`EditorGitOverviewView` is one group with a label). The review already has the commands: Next and Previous Change, ⌃⌘↓/↑. The editor should answer the same keys for the same thing.

## What Changes

- **Next and Previous Change work in the editor.** They are the same `ReviewCommand.nextChange`/`previousChange`, in the Review menu and in the command palette, with their availability extended to "the editor has the keyboard and its file has at least one change". They go to the next (previous) change after (before) the cursor and wrap around at the ends. No second menu item, no second key and no `EditorCommand` are added: as #448 does for Add Note, the editor registers on the review's command target (`window.review`) while it has the keyboard, and answers for these two commands.
- **What is walked**: the gutter's changes (`EditorLineChangeCoordinator.changes`: the text against the index, and the staged ones against HEAD), each changed line once. They include the person's own edits, so they are called "uncommitted changes" and never "the agent's".
- **Status bar item** (a leading item, after the document status and the save progress; it observes the coordinator): "Change 2 of 5" while the cursor is on a change, "4 uncommitted changes" when it is not, "No changes" and "Not tracked" (the index has no version of the file: untracked, ignored or outside a repository). Clicking it goes to the next change. Nothing is shown until the bases of the file are known. At a narrow width it takes a short form ("2/5") instead of disappearing.
- **Announcement**: VoiceOver is told "Change 2 of 5, lines 12–18, modified" after each move.
- **The ruler is accessible**: it has a value, capped ("5 changes: lines 12–18 modified, …", "38 changes; the first at line 12"), and one accessibility child per marker, which pressed does what clicking the marker does.
- **Texts and docs**: the comment of `ReviewCommand.shortcut`, `docs/review-shortcuts.md` and CLAUDE.md said that none of these keys is the editor's or that the keyed commands apply only with the diff table focused; they say what is now true.

## Capabilities

### New Capabilities

- `editor-change-walk`: walking the uncommitted changes of the editor's file by keyboard, the status bar's position, the announcement and the ruler's accessibility.

### Modified Capabilities

- `change-review`: Next and Previous Change, a keyed command, are also enabled while the editor has the keyboard and its file has changes.
- `editor-chrome`: the changes item is the last of the leading items, and a leading count takes a short form at a narrow width.

## Impact

- Code: new `EditorChangeWalk.swift` (pure, Foundation only: stops, the walk, the texts), `EditorStatusBar.swift` (the item), `EditorLineChanges.swift` (tracking state, the ruler's value and children), `WorkspaceDocumentView.swift` (the move and the registration), `ReviewCommand.swift` (texts), docs, `project.pbxproj`, tests.
- No change to `Vendor/` and to the review's own behaviour: with the review's table focused the commands do what they did.
