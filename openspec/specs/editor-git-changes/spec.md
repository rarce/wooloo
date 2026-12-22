# editor-git-changes Specification

## Purpose
What the editor knows of its file's Git changes and worktree for the features that build on them: hunks with their base, where a click on the gutter lands, and the key of the file's worktree.

## Requirements

### Requirement: Editor hunks carry the base their old side refers to
The editor SHALL describe the Git changes of the text it shows as hunks, each with its first line and line count in the text, its first line and line count in the text of its base, and that base: `head` for a hunk that is only staged, `index` for one with unstaged changes. A hunk SHALL be found by the same walk of the line edits that makes the gutter's change bars, and lines SHALL be 0-based (the review's notes count from 1, and what makes a note converts) and those of splitting the text at "\n" (a "\r" stays on its line, and a text without a final newline has no trailing empty line). Where an unstaged hunk touches a staged one, the list SHALL hold the unstaged hunk only, so the other lines of a staged hunk that is touched only in part are not in the list; the gutter's bars, which the same analysis yields from the same pair of diffs, hold every changed line, and the features that need every changed line read those. A file the index does not know (untracked, ignored, outside a repository) SHALL have no hunks. A diff of more than 1,000 inserted and removed lines SHALL NOT search for the smallest edit: its changed middle is one hunk. The coordinator that computes them SHALL publish the gutter's changes and the hunks, only when they differ from the last ones published, and call a callback when it does.
#### Scenario: An unstaged edit has the index as its base
- **WHEN** a file's third line is changed in the editor and the index and HEAD agree
- **THEN** there is one hunk at line 2 of the text, one line long, whose old range is line 2 of the index text, with base index.
#### Scenario: A staged change has HEAD as its base
- **WHEN** a change is staged and the editor's text equals the index
- **THEN** there is one hunk with base head, and its old range is relative to HEAD's text.
#### Scenario: Staged and unstaged changes that touch
- **WHEN** a hunk is staged and the text then changes the same lines again
- **THEN** the hunk list has the unstaged hunk, with base index, and not the staged one that it touches, while the gutter still draws one bar.
#### Scenario: A staged hunk touched only in part
- **WHEN** a staged hunk covers lines 10 to 20 and the text then changes line 20 again
- **THEN** the hunk list has the unstaged hunk at line 20 only, and lines 10 to 19 are in the gutter's bar and not in the list.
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
For a file of a Space, local or on an SSH machine, the editor SHALL determine the root and the path that Review uses for that file, so that the notes inbox, the viewed marks and the opening of Review agree on one key. The root SHALL be spelled as Review spells the worktree: the deepest of the Space's own checkout (which can be a subfolder of its repository, as Review offers it) and the listed worktrees that holds the file and is the repository's top level or inside it, in the Space's own spelling and with no trailing slash. The path SHALL be the file's path from the repository's top level, which is how Review names a file, and so is relative to the root except when the Space's checkout is a subfolder of its repository. Local paths SHALL be compared after resolving symbolic links, so that `/tmp` and `/private/tmp`, and a symlinked checkout, are one place; over SSH they are compared as they are, so a Space whose root is a symbolic link there matches only when Git reports the link's own spelling. A worktree that no known place matches SHALL be given by Git's own top level, after the list of worktrees has been read once more without the cache, because a worktree an agent adds from a terminal does not announce itself. A file in no repository SHALL have no worktree. What was read of the Space's worktrees and of each directory SHALL be kept until the repository is reloaded.
#### Scenario: A symlinked checkout
- **WHEN** a Space's root is a symbolic link to a repository and a file of it is resolved
- **THEN** the root is the link's path, as `reviewWorktreeEntries` gives it, and the path is relative to it.
#### Scenario: A nested worktree
- **WHEN** a file of a worktree created inside the Space is resolved
- **THEN** the root is that worktree, not the Space's checkout, and the path is relative to the worktree.
#### Scenario: A Space that is a subfolder of its repository
- **WHEN** a Space's root is the folder `app` of a repository and its file `x.txt` is resolved
- **THEN** the root is the Space's folder, as Review offers its checkout, and the path is `app/x.txt`, as the review lists that file.
#### Scenario: A worktree added from a terminal
- **WHEN** an agent adds a worktree with Git in a terminal and a file of it is resolved before the repository reloaded
- **THEN** the root is that worktree.
#### Scenario: Outside any repository
- **WHEN** a file whose folder is in no Git repository is resolved
- **THEN** there is no worktree.
#### Scenario: The repository is reloaded
- **WHEN** the repository is refreshed after a worktree was added
- **THEN** the next resolution sees the new worktree.
