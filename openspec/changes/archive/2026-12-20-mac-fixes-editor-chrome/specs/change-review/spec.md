## MODIFIED Requirements

### Requirement: Review Changes has visible entry points
Wooloo SHALL offer Review Changes where changes are listed: a "Review" button in the header of the Changes tab and one in the Git bar, each opening the review of that view's worktree (the Git bar's button SHALL give up its label and show its symbol alone before the branch name shortens at all, and then the sync button SHALL show its icon and chevron alone, each keeping its help and accessibility label), disabled with its reason (no repository, no changes) in its help and its accessibility hint; the key ⇧⌘R for Open Review Changes, in the Review menu and the command palette, available from any view of the window; and opening a file of the Changes list (double click, ⏎ or Open, ⌘↓) SHALL open the review revealed at that file, in a scope that holds it, while a single click and Space keep the preview diff tab and the context menu keeps "Open Diff in Tab". ⇧⌘R SHALL be shared by no other command.
#### Scenario: The button opens the worktree's review
- **WHEN** the Changes tab lists changes and the person chooses Review in its header or in the Git bar
- **THEN** the review tab of that worktree opens, or is shown if it is open.
#### Scenario: Little room in the Git bar
- **WHEN** the Git bar is too narrow for the worktree, the branch, the Review label and Sync
- **THEN** the Review button shows its symbol alone and, if that is not enough, the sync button shows its icon alone; the branch name is shown whole, and truncates only when it does not fit even then.
#### Scenario: Nothing to review
- **WHEN** the worktree is not a Git repository, or has no changes
- **THEN** the buttons are disabled and say "Not a Git repository" or "No changes to review".
#### Scenario: The key works from a terminal
- **WHEN** a terminal pane has the keyboard and the person presses ⇧⌘R
- **THEN** the review of the focused pane's worktree opens, and the terminal receives no key (unless the person bound ⇧⌘R in Herdr's config, which the terminal then takes as it takes any bound key).
#### Scenario: A file is opened from Changes
- **WHEN** the person double-clicks a file of the Changes list, or presses ⏎ on it
- **THEN** the review of the worktree opens with that file at the top (a deleted file: its first hunk, one row below its header), and the preview diff tab is not opened.
#### Scenario: A staged-only file
- **WHEN** the person opens from Changes a file whose changes are all staged, in a review on the Unstaged scope
- **THEN** the review shows the Staged scope and reveals that file.
#### Scenario: A reveal does not wait for a file that is not there
- **WHEN** the review is opened from Changes for a file that the scope it opens in does not list, and the listing has been read
- **THEN** the reveal is dropped and the status line says "a.txt has no changes in Staged"; if the file appears later the review does not move, and a scope change by the person also cancels a pending reveal.
#### Scenario: A single click is unchanged
- **WHEN** the person clicks a file of the Changes list once
- **THEN** its diff opens in the preview tab, as before.
#### Scenario: ⏎ in Changes is not taken by Rename
- **WHEN** a file of the Changes list is selected, the list has the keyboard, and the person presses ⏎ or ⌘↓
- **THEN** the review opens at that file; ⏎ still renames in the Files tab, and a file key that Changes does not offer (Rename, Copy, Trash) is not taken there.
#### Scenario: The first entry after launch lands on the file
- **WHEN** the review tab was restored but not yet shown, and the person opens a file of Changes from it
- **THEN** the review shows that file at the top once the patches being read have arrived, though rows of files above it arrived after the first scroll.
