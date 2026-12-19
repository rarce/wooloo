## MODIFIED Requirements

### Requirement: Actions follow the scope
Wooloo SHALL offer stage and discard on the Unstaged scope and unstage on the Staged scope, for a file, a hunk or a line selection, and SHALL offer no change action on the All and Branch scopes. An action that is not offered SHALL say why when there is a reason, naming the scope that allows it. An untracked file SHALL offer file-level actions only.
#### Scenario: Staging in Unstaged
- **WHEN** the person stages a hunk in the Unstaged scope
- **THEN** only that hunk is added to the index and the diff refreshes with the hunk gone from Unstaged and present in Staged.
#### Scenario: A read-only scope
- **WHEN** the person looks at a hunk in the Branch scope
- **THEN** stage, unstage and discard are unavailable and the reason says to switch to Unstaged or Staged.
#### Scenario: No buttons for what a scope never does
- **WHEN** the review shows the All or Branch scope
- **THEN** file and hunk headers show no Stage, Unstage or Discard button, only Add Note; the menu items and keys of those actions still say why they are unavailable.
#### Scenario: An action is running
- **WHEN** an action runs in the Unstaged scope
- **THEN** the headers show Stage and Discard disabled with "Working…", and no Unstage.
#### Scenario: A file the core refuses at hunk level
- **WHEN** a hunk belongs to a binary file, a symlink or an untracked file
- **THEN** the hunk actions are unavailable with the core's reason and the file-level action stays available when it is allowed.
#### Scenario: Whitespace is ignored
- **WHEN** Ignore Whitespace is on and the person looks at a hunk or selects lines
- **THEN** the hunk and line actions are unavailable with "Hunk and line actions are off while whitespace is ignored", and the file-level actions stay available.

## ADDED Requirements

### Requirement: File headers count only what there is to count
A file header SHALL show the file's added and removed line counts from its hunks, or, while its patch is not read, the counts of the listing. It SHALL show no counts for a file with no lines to count (binary, too large, a submodule, a rename or mode change alone) rather than "+0 −0".
#### Scenario: A binary file
- **WHEN** the review lists a binary file
- **THEN** its header says "Binary file" and shows no counts.
#### Scenario: A file not read yet
- **WHEN** a file's patch is not read yet and the listing counted 3 added and 1 removed lines
- **THEN** its header shows "+3 −1".

### Requirement: Collapse Context without a selection
Collapse Context SHALL fold the reveals of the selected file, and, when nothing is selected, every reveal of the review, so that context revealed with the mouse, which selects nothing, can be folded.
#### Scenario: Revealed with the mouse
- **WHEN** the person clicks "Show 596 unchanged lines" and then chooses Collapse Context with nothing selected
- **THEN** the revealed lines are folded again.
#### Scenario: A selection
- **WHEN** lines of a.txt are selected and context is revealed in a.txt and b.txt
- **THEN** Collapse Context folds a.txt's reveals only.

