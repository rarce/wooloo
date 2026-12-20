# editor-review-entry Specification

## Purpose
The editor's ways into Review for a file or for a change, on this Mac and over SSH, in the worktree's one review tab, and the hint that a Markdown file shown as its preview has changes the preview does not show.

## Requirements

### Requirement: The editor has entries to Review, also for a file on another machine
The editor SHALL offer **Review File** and **Review Change at Cursor** in its "…" menu, in the command palette and in its context menu. Review File SHALL open Review on the file's worktree at the file; Review Change at Cursor at the change the cursor is in, else the next one, wrapping, in the Staged scope when that change is only staged and in Unstaged otherwise. The worktree's root and the file's path SHALL be those of the worktree helper (the root as the Space spells it, the path from the repository's top level), for a file in this Mac and for a file on an SSH machine. An entry that does not apply SHALL be disabled with its reason as help ("Not in a Git repository", "No changes", "Save first: Review reads the file on disk"), and absent when no Review can open from the window. The entries SHALL have no default shortcut.
#### Scenario: A local file
- **WHEN** a file of a worktree with an unstaged change is open and Review File is chosen
- **THEN** Review opens on that worktree with the file revealed at its first change.
#### Scenario: An SSH file
- **WHEN** a file on an SSH machine is open, in a Space whose checkout is a subfolder of its repository, and Review File is chosen
- **THEN** Review opens on the worktree the helper names, at the file's path from the top level, as for a local file.
#### Scenario: The cursor's change
- **WHEN** the cursor is in a change that is only staged and Review Change at Cursor is chosen
- **THEN** Review opens in the Staged scope at that change.
#### Scenario: No change
- **WHEN** the file has no uncommitted changes
- **THEN** Review File is available, Review Change at Cursor is disabled with "No changes", and the palette does not list it as available.
#### Scenario: Unsaved edits
- **WHEN** the buffer has unsaved edits
- **THEN** Review Change at Cursor is disabled with "Save first: Review reads the file on disk" and Review File is available.
#### Scenario: Outside Git
- **WHEN** the file is in no Git repository
- **THEN** both entries are disabled with "Not in a Git repository".
#### Scenario: From the Markdown preview
- **WHEN** a Markdown file is shown as its preview
- **THEN** Review File is available and Review Change at Cursor is not.

### Requirement: Review opens in the worktree's one tab
Choosing an entry, or the peek's Open in Review or the ruler's ⌥-click, SHALL show the tab of the worktree's review when it is open and open it only when it is not, never a second tab for the same worktree.
#### Scenario: Already open
- **WHEN** Review of the worktree is open from the Changes tab and Review File is chosen for a file of that worktree
- **THEN** that tab is shown and no other is opened.

### Requirement: A Markdown file shown as its preview says that its changes are not visible
When a Markdown file with uncommitted changes is shown in the Preview mode, the editor's status bar SHALL say, on its leading side, "n changes · not visible in the preview" ("1 change" for one) as one button, ending with "· Split", that switches the document to Split; at a narrow width it takes a short form that stays a button, and it has the layout priority of the changes count. It SHALL not appear in Source or Split, for a file without changes, or for a file that is not Markdown, and the display mode SHALL never change except by that button or the person's own choice of mode.
#### Scenario: Preview with changes
- **WHEN** a Markdown file with four changes is shown as its preview
- **THEN** the status bar says "4 changes · not visible in the preview" and offers Split.
#### Scenario: Split
- **WHEN** the person presses the hint (it ends with "· Split")
- **THEN** the document is shown in Split and the hint is gone.
#### Scenario: A narrow window
- **WHEN** the status bar is too narrow for the full hint
- **THEN** the hint takes its short form ("4 ± hidden"), which is still a button that switches to Split, with the full text as its help and accessibility label, and the document status truncates before the hint does.
#### Scenario: No changes or no preview
- **WHEN** the file has no changes, or is shown in Source or Split, or is not Markdown
- **THEN** there is no hint.
#### Scenario: The mode stays
- **WHEN** the file's changes appear or go while it is shown as its preview
- **THEN** the mode stays Preview.
