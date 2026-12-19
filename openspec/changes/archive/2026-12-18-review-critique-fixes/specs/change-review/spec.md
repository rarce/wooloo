## MODIFIED Requirements

### Requirement: Four scopes, two of them read-only
The surface SHALL offer Unstaged (index to working tree, with untracked files), Staged (HEAD to index), All (HEAD to working tree) and Branch (merge base with the base branch to working tree), and SHALL disable Branch, with the reason, when no base resolves. Choosing a disabled Branch by any path SHALL change nothing but the message, and no read of it SHALL end in the full-screen error.
#### Scenario: Branch base order
- **WHEN** the base is resolved
- **THEN** the crew role's base wins over `origin/HEAD`, which wins over `init.defaultBranch`, which wins over `main`, then `master`; each is used only if it exists.
#### Scenario: No base
- **WHEN** none of them exists
- **THEN** the Branch scope is disabled and says why: its reason is the segment's help text, `branchNote`.
#### Scenario: Choosing Branch with no base
- **WHEN** the person chooses Branch by a click the control lets through, by the menu command or by the palette
- **THEN** the scope does not change, the reason is in the message strip, and the review does not show "Could not read changes"; the menu and palette entries are unavailable.
#### Scenario: The base disappears
- **WHEN** Branch is shown and a refresh finds that its base branch no longer exists
- **THEN** the review returns to Unstaged and the strip says why, instead of the full-screen error.
#### Scenario: New file
- **WHEN** an agent created a file and has not added it
- **THEN** it is listed in Unstaged and All as an addition.
#### Scenario: A new directory with files
- **WHEN** an agent created a directory with files and has not added it
- **THEN** each file is listed, not the directory.
#### Scenario: Awkward names
- **WHEN** a changed path contains `[`, `*` or `:` or is read from a subdirectory of the worktree
- **THEN** its patch and counts are those of exactly that file.
#### Scenario: Unborn HEAD
- **WHEN** the repository has no commit
- **THEN** Staged and All compare with the empty tree.

Checks. CI: `ReviewCritiqueFixesTests` (no base: note, refusal, no error, command unavailable; a base that goes), `ReviewScopeTests` for the base order. Mac: the segment looks disabled in a repository with no base.

## ADDED Requirements

### Requirement: The result of an action is seen, with Undo
After a stage, unstage or discard that wrote something, the review SHALL show what it did, with the text it announces to VoiceOver, in its message strip with an Undo button, and SHALL show an undo or redo step's result in the same place. The strip SHALL hold one message at a time, the newest. A result SHALL expire after a few seconds. The announcement to VoiceOver SHALL be unchanged.
#### Scenario: After a discard
- **WHEN** the person discards hunk 2 of 5 with ⌘⌫
- **THEN** the strip says "Discarded hunk 2 of 5 in a.txt; ⌘Z to undo" with an Undo button, and VoiceOver is told the same text once.
#### Scenario: Undo from the strip
- **WHEN** the person presses Undo in the strip
- **THEN** the step ⌘Z takes is taken, the strip says "Undid discard hunk" with no button, and the table has the keyboard again.
#### Scenario: Undo without the table's focus
- **WHEN** the person discards a hunk, moves the keyboard to the find bar and presses Undo in the strip
- **THEN** the discard is undone, though ⌘Z in that bar would not have been the review's.
#### Scenario: Undo that no longer applies
- **WHEN** the file changed after the discard and the person presses Undo in the strip
- **THEN** nothing is written and the strip shows the same reason ⌘Z gives, with no button.
#### Scenario: Expiry
- **WHEN** a result has been shown for its lifetime (6 seconds)
- **THEN** it goes; a result that was replaced earlier is not cleared by its old timer.
#### Scenario: Not while it is being reached for
- **WHEN** the lifetime passes while the pointer is over the strip or its button has the keyboard
- **THEN** the result stays, and goes 1.5 seconds after the pointer and the keyboard have left, unless it is held again or a newer message has replaced it.
#### Scenario: VoiceOver is running
- **WHEN** VoiceOver is running
- **THEN** the result does not expire: it stays until the next message or action.
#### Scenario: A newer message
- **WHEN** a refusal arrives while a result is shown, or a result while a refusal is
- **THEN** only the newer one is shown.
#### Scenario: Another action or an undo step
- **WHEN** another action starts, or an undo or redo step starts
- **THEN** the earlier result is gone at once, so its Undo does not name an action that is no longer the last.
#### Scenario: An action is running
- **WHEN** a result is shown and an action or step is running
- **THEN** the Undo button is disabled, as the Edit menu's Undo is.
#### Scenario: Refusals
- **WHEN** an action is refused or fails
- **THEN** the strip keeps showing the reason until the next action, as before, with no Undo button.

Checks. CI: `ReviewCritiqueFixesTests` (the text, Undo through the manager with and without the table's focus, the refusal, expiry, replacement both ways, the announcer once). Mac: the strip after ⌘⌫, Undo from it, ⌘Z and the keys after pressing it.
