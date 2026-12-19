## MODIFIED Requirements

### Requirement: Undo belongs to the review
Wooloo SHALL keep an undo manager for the review surface that answers Undo and Redo only while that surface has focus, SHALL treat one action, even across several files, as one undo step, and an undo SHALL apply only if the file is still as the action left it, and otherwise change nothing and say why.
#### Scenario: Undo of a discard
- **WHEN** the person discards a hunk and then presses Undo with the review focused and the file unchanged since
- **THEN** the hunk's content is back in the working tree, with the file's mode and line endings as before.
#### Scenario: The file changed since
- **WHEN** the file was edited after the discard and the person presses Undo
- **THEN** the file is not touched and the person is told the file changed after the discard.
#### Scenario: Redo of a discard
- **WHEN** the person undoes a discard and presses Redo
- **THEN** the discarded content is removed again only if the file still holds what the undo wrote.
#### Scenario: A file recreated by a discard
- **WHEN** a discard recreates a file that was deleted from the working tree and the person presses Undo
- **THEN** the file is removed, not moved to the Trash, only if it still holds what the discard wrote; otherwise it is left and the undo is refused. Redo recreates it only if the path is still absent.
#### Scenario: An agent writes right after the discard
- **WHEN** an agent writes the file immediately after the discard and the person presses Undo
- **THEN** the agent's content is not overwritten and the person is told the file changed.
#### Scenario: Another view has focus
- **WHEN** an editor or the explorer has focus and the person presses Undo
- **THEN** nothing the review did is undone.
#### Scenario: After clicking a header button
- **WHEN** the person clicks a hunk header button and then presses Undo
- **THEN** the review's action is undone.
#### Scenario: From the file list
- **WHEN** the person stages a hunk, clicks a file in the review's file list and chooses Edit > Undo
- **THEN** the stage is undone, and the menu item named the step ("Undo Stage Hunk") while the list had the keyboard.

### Requirement: The result of an action is seen, with Undo
After a stage, unstage or discard that wrote something, the review SHALL show what it did, with the text it announces to VoiceOver, in its message strip with an Undo button, and SHALL show an undo or redo step's result in the same place. The strip SHALL float over the top of the diff, so that showing or hiding a message never moves the diff. The strip SHALL hold one message at a time, the newest. A result SHALL expire after a few seconds and a refusal after ten. The announcement to VoiceOver SHALL be unchanged.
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
- **THEN** the message stays, and goes 1.5 seconds after the pointer and the keyboard have left, unless it is held again or a newer message has replaced it.
#### Scenario: Let go twice
- **WHEN** the person lets go of a due message, holds the strip again and lets go again within the grace
- **THEN** the message goes 1.5 seconds after the last release; the first grace does not end it sooner.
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
- **THEN** the strip shows the reason, with no Undo button, for ten seconds or until the next message, under the same rules as a result while held and while VoiceOver runs.
#### Scenario: The diff does not move
- **WHEN** a message appears or goes while the person reads a line
- **THEN** the line stays where it was on screen; the strip covers the top of the diff and does not push it.
#### Scenario: A refusal for a file that is being reread
- **WHEN** an action is refused because the file changed after the diff was read
- **THEN** the reason says the review is reading the file's new version, not that the person must refresh.

Checks. CI: `ReviewCritiqueFixesTests` (the text, Undo through the manager with and without the table's focus, the refusal, expiry of results and refusals, one grace at a time, replacement both ways, the announcer once, the file list's responder). Mac: the strip after ⌘⌫, Undo from it, ⌘Z and the keys after pressing it.
