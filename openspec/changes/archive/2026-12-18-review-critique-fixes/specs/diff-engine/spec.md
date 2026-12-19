## MODIFIED Requirements

### Requirement: Every review command is declared
The Review menu and the command palette SHALL list the review's commands, and each SHALL apply in some state of the review: a listed command that can never be available SHALL NOT exist. A command with no target the review owns SHALL NOT be listed.
#### Scenario: The list
- **WHEN** the menu and palette are built
- **THEN** they hold: Open Review Changes and Review Worktree…; the scopes Unstaged, Staged, All and Branch; next and previous change and file; stage and next, unstage and next, discard; stage, unstage and discard file and stage all viewed; mark viewed and next file; add note, send notes and show notes; expand and collapse context, expand and collapse all files; unified or split, wrap lines and ignore whitespace; open at line; the copy commands (lines, old side, new side, patch); find in review; refresh. There is no Commit… command.
#### Scenario: No review view
- **WHEN** no review view is registered
- **THEN** every Review menu item that needs a review view is disabled and `reviewActions` holds no such command.
#### Scenario: A registered view
- **WHEN** a view registers a handler and says which commands apply
- **THEN** those items are enabled, and choosing one runs the handler once; unregistering by a view that is not the current owner changes nothing.
#### Scenario: Expand and collapse all files
- **WHEN** some file of the review is folded and the person chooses Expand All Files, or some file is open and the person chooses Collapse All Files
- **THEN** every file is unfolded, or folded, and the command is unavailable when every file is already so; unfolding asks only for the patches of the files near the viewport.
#### Scenario: The copy commands
- **WHEN** lines are selected and the person chooses Copy Lines, Copy Old Side, Copy New Side or Copy Patch from the menu or the palette
- **THEN** the same text is put on the pasteboard as ⌘C or the context menu's entry gives; with nothing selected, or nothing on that side, the command is unavailable.
#### Scenario: No dead command
- **WHEN** the review's commands are checked against the states a review can be in
- **THEN** each one applies in at least one of them.
#### Scenario: The name of a global setting
- **WHEN** the Reading group is listed
- **THEN** the command that flips the one wrap setting is "Wrap Lines".

Checks. CI: `ReviewCommandTests` (the list, no Commit…, the title), `ReviewCritiqueFixesTests` (Expand All, Collapse All, the copy commands, no dead command). Mac: the Review menu and a copy through it.
