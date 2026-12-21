# editor-review-entry Specification

## Purpose
The editor's ways into Review for a file or for a change, on this Mac and over SSH, in the worktree's one review tab, and the hint that a Markdown file shown as its preview has changes the preview does not show.

## Requirements

### Requirement: The editor has entries to Review, also for a file on another machine
The editor SHALL offer **Review File** and **Review Change at Cursor** in its "…" menu, in the command palette and in its context menu. Review File SHALL open Review on the file's worktree at the file; Review Change at Cursor at the change the cursor is in, else the next one, wrapping, in the Staged scope when that change is only staged and in Unstaged otherwise (Review File: at the file's first unstaged change in Unstaged, else at its first change in Staged). The worktree's root and the file's path SHALL be those of the worktree helper (the root as the Space spells it, the path from the repository's top level), for a file in this Mac and for a file on an SSH machine. An entry that does not apply SHALL be disabled with its reason as help ("Not in a Git repository", "No changes", "Not tracked", "Save first: Review reads the file on disk"), and absent when no Review can open from the window. The entries SHALL have no default shortcut.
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
- **WHEN** a tracked file has no uncommitted changes
- **THEN** Review File and Review Change at Cursor are both disabled with "No changes", because the file is in no scope of the review, and the palette does not list them as available.
#### Scenario: An untracked file
- **WHEN** the file is in a worktree but untracked
- **THEN** Review File is available (Review lists it as added) and Review Change at Cursor is disabled with "Not tracked".
#### Scenario: Mixed staged and unstaged changes
- **WHEN** a file has a staged change at line 4 and an unstaged one at line 9, and Review File is chosen
- **THEN** Review opens in Unstaged at line 9; when every change is staged it opens in Staged at the first.
#### Scenario: Still looking the worktree up
- **WHEN** the file was just opened and its worktree has not been found yet
- **THEN** the entries are disabled with no reason, and "Not in a Git repository" appears only once the lookup has finished and found none.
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
When a Markdown file with uncommitted changes is shown in the Preview mode, the editor's status bar SHALL say, on its leading side, "n changes · not visible in the preview" ("1 change" for one; the number counts changes as the status bar's changes item does, so it is the one that shows after switching to Split) as one button, ending with "· Split", that switches the document to Split; at a narrow width it takes a short form that stays a button, and it has the layout priority of the changes count. It SHALL not appear in Source or Split, for a file without changes, or for a file that is not Markdown, and the display mode SHALL never change except by that button or the person's own choice of mode.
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

### Requirement: A file outside the Space's folder, opened from its Review, belongs to that Review
In a Space whose root is a folder of its repository, a file of the repository outside that folder that is opened in an editor tab **from the Space's Review** (a row, a note, Open File at a line, or ⌥⌘V's next file) SHALL have, for the editor, the Review's own worktree: the root SHALL be the Review's root as `reviewLocation(root:)` spells it, and the path SHALL be the one Review lists, from the repository's top level. So the file's viewed mark (the editor's item and ⌥⌘V), its notes inbox, Review File, Review Change at Cursor and Open in Review SHALL be those of that Review, and Open in Review SHALL show the Review's one tab, never a second one for the repository's top level. A tab opened any other way, a file inside the folder, and a file of another worktree SHALL resolve as they do without this requirement. The root SHALL apply only while Git says that the root's folder and the file are in the same repository top level (a nested repository, a submodule, another linked worktree, and a folder that is gone are not), whatever way the paths are spelled; otherwise the tab resolves as if it had none.
#### Scenario: A viewed mark made in the editor
- **WHEN** the Space is `<repo>/app`, Review lists `lib/y.swift`, the file is opened from Review and marked viewed in the editor
- **THEN** the file is viewed in the Space's Review at once, and stays viewed when that Review saves its marks.
#### Scenario: A viewed mark made in Review
- **WHEN** the file is marked viewed in the Space's Review
- **THEN** the editor's item for that tab shows it viewed.
#### Scenario: ⌥⌘V marks
- **WHEN** the person presses ⌥⌘V in that tab
- **THEN** the file is marked in the Space's Review.
#### Scenario: ⌥⌘V opens the next file
- **WHEN** the walk of ⌥⌘V opens a file outside the folder
- **THEN** the tab it opens has the Space's Review's root.
#### Scenario: A note
- **WHEN** a note is added in that tab
- **THEN** it is in the inbox of the Space's Review, with the path `lib/y.swift`, and that Review's tray shows it.
#### Scenario: Open in Review
- **WHEN** Review File or the peek's Open in Review is chosen in that tab while the Space's Review is open
- **THEN** that tab is shown at the file and no other Review is opened.
#### Scenario: A file inside the folder
- **WHEN** a file of `app/` is opened from Review
- **THEN** it is the Space's own tab with no root of its own, as the explorer would open it.
#### Scenario: The same file from two Reviews
- **WHEN** the file is opened from the Space's Review and then from a Review of `<repo>` itself
- **THEN** there are two tabs, each with its Review's marks and notes, and their titles say which Review.
#### Scenario: A root that does not hold the file
- **WHEN** Git answers that a tab's root is not in the file's repository (the file is in another worktree, a nested repository), or the local folder is gone
- **THEN** the tab resolves as a tab with no root does.
#### Scenario: Git does not answer for the root
- **WHEN** the root's folder may be there but Git does not answer for it (a dropped connection, a timeout, no repository any more)
- **THEN** the worktree of the file is unknown, as when Git does not answer for the file, and not the top level's.
#### Scenario: A root spelled through a symbolic link
- **WHEN** the Space's root is spelled through a symbolic link, so Git's top level is another spelling of the same place
- **THEN** the tab has the root as the Review spells it.

### Requirement: Saving one tab of a file brings its clean twin along
When a save succeeds, the other tabs of the same file at the same location (the Space's Review's tab with a root, and one without) that have no unsaved edits SHALL take what was saved, with no notice of a change on disk, since the person made the write. A twin with unsaved edits SHALL be treated as it is when another program changes the file: marked changed, with Keep Mine.
#### Scenario: Saving one of the two tabs
- **WHEN** the same file is open in a tab with a root and in one without, and the person edits and saves one
- **THEN** the other, which had no edits, shows the saved text and no "changed on disk" notice.
#### Scenario: A twin with edits
- **WHEN** the other tab has unsaved edits of its own
- **THEN** it is marked as changed on disk and offers Keep Mine.
#### Scenario: A second tab after edits
- **WHEN** a tab without a root has unsaved edits and the file is opened from the Space's Review
- **THEN** the new tab is clean and shows the text on disk; its notes quote and place lines by its own text.

### Requirement: A tab keeps the Review it was opened from
The Review a tab was opened from SHALL be part of the tab's identity, SHALL NOT change while the tab is open, and SHALL be saved with the session and restored with it. A session saved without it SHALL restore tabs that have none. A saved root SHALL be dropped when it is not an absolute normalized path without `.` or `..` components or a NUL byte, when it is the tab's own location root, and when the tab is not a file or is a draft.
#### Scenario: Relaunch
- **WHEN** wooloo is restarted with such a tab open
- **THEN** the tab comes back with the same root, and its mark, inbox and Open in Review are the Space's Review's again.
#### Scenario: A root that cannot be one
- **WHEN** a saved tab's root is relative, has a `..` component or a trailing slash, equals the tab's location, or is on a tab that is not a file
- **THEN** the tab comes back without it.
#### Scenario: An older session
- **WHEN** a session saved before this change is restored
- **THEN** its tabs have no root and resolve as they did.
