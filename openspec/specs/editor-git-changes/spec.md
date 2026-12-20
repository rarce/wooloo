# editor-git-changes Specification

## Purpose
What the editor knows of its file's Git changes and worktree for the features that build on them: hunks with their base, where a click on the gutter lands, and the key of the file's worktree.

## Requirements

### Requirement: Editor hunks carry the base their old side refers to
The editor SHALL describe the Git changes of the text it shows as hunks, each with its first line and line count in the text, its first line and line count in the text of its base, and that base: `head` for a hunk that is only staged, `index` for one with unstaged changes. A hunk SHALL be found by the same walk of the line edits that makes the gutter's change bars, and lines SHALL be those of splitting the text at "\n" (a "\r" stays on its line, and a text without a final newline has no trailing empty line). A file the index does not know (untracked, ignored, outside a repository) SHALL have no hunks. The coordinator that computes them SHALL publish the gutter's changes and the hunks, only when they differ from the last ones published, and call a callback when it does.
#### Scenario: An unstaged edit has the index as its base
- **WHEN** a file's third line is changed in the editor and the index and HEAD agree
- **THEN** there is one hunk at line 2 of the text, one line long, whose old range is line 2 of the index text, with base index.
#### Scenario: A staged change has HEAD as its base
- **WHEN** a change is staged and the editor's text equals the index
- **THEN** there is one hunk with base head, and its old range is relative to HEAD's text.
#### Scenario: Staged and unstaged changes that touch
- **WHEN** a hunk is staged and the text then changes the same lines again
- **THEN** the hunk list has the unstaged hunk, with base index, and not the staged one that it touches, while the gutter still draws one bar.
#### Scenario: Nothing changes, nothing is published
- **WHEN** the diff runs again after a pause in typing and finds the same changes
- **THEN** nothing is published and the callback does not run.

### Requirement: A click on the gutter's change strip finds the change it hit
The editor SHALL decide which change a point of its gutter hits from the point's x and y alone: only the leading 12 pt strip counts, an added or modified change is hit anywhere along the lines it covers, and a deletion is hit within 6 pt of its edge, the edge being the top of the line it precedes or, at the end of the text, the bottom of the last line. When a change and a deletion's reach both contain the point, the change SHALL win; among deletions, the nearest.
#### Scenario: Inside the strip, on a changed line
- **WHEN** the point is 5 pt from the gutter's leading edge on a line an added change covers
- **THEN** that change is hit.
#### Scenario: Outside the strip
- **WHEN** the point is 20 pt from the leading edge, over the line numbers
- **THEN** nothing is hit.
#### Scenario: A deletion's wedge
- **WHEN** the point is 5 pt above the edge a deletion is drawn at
- **THEN** the deletion is hit; 7 pt above it, it is not.

### Requirement: The editor keys a file's worktree as Review does
For a file of a Space, local or on an SSH machine, the editor SHALL determine its worktree root and its path relative to it, such that the root is spelled as Review spells the same worktree (the Space's own spelling of its checkout or of a listed worktree, with no trailing slash), so that the notes inbox, the viewed marks and the opening of Review agree on one key. Local paths SHALL be compared after resolving symbolic links, so that `/tmp` and `/private/tmp`, and a symlinked checkout, are one place. A worktree that no known spelling matches SHALL be given by Git's own top level. A file in no repository SHALL have no worktree. What was read of the Space's worktrees and of each directory SHALL be kept until the repository is reloaded.
#### Scenario: A symlinked checkout
- **WHEN** a Space's root is a symbolic link to a repository and a file of it is resolved
- **THEN** the root is the link's path, as `reviewWorktreeEntries` gives it, and the path is relative to it.
#### Scenario: A nested worktree
- **WHEN** a file of a worktree created inside the Space is resolved
- **THEN** the root is that worktree, not the Space's checkout, and the path is relative to the worktree.
#### Scenario: Outside any repository
- **WHEN** a file whose folder is in no Git repository is resolved
- **THEN** there is no worktree.
#### Scenario: The repository is reloaded
- **WHEN** the repository is refreshed after a worktree was added
- **THEN** the next resolution sees the new worktree.
