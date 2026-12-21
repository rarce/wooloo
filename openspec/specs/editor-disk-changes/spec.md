# editor-disk-changes Specification

## Purpose
What the editor tells the person when a file open in a tab changed on disk under them: the baseline of what they last saw, the notice with its time, the tint of the changed lines, View Changes, the marker of a background tab, and how it is announced and ended.

## Requirements

### Requirement: A reload that replaces what you were reading starts a baseline
When a read of a file replaces the text of an editor tab whose buffer was the text last read, the store SHALL keep the text that was replaced (the `savedText` before the read) as the tab's baseline, the text the person last saw. It SHALL keep no baseline for the first read of a tab (including one after a restart), for a read that finds the same text, for a file or a baseline over `WorkspaceFiles.maximumFileBytes`, for a notebook, or for anything but a file tab. "Discard Mine and Reload" and "Try Again" SHALL start a baseline as any other reload does. A reload that finds a baseline already pending SHALL keep the first one and recompute the changes from it. The baseline SHALL live in memory only: it is not written to the session backup and is dropped with the tab, including a preview tab that another file replaces. The changes since the baseline (the unseen hunks) SHALL be found off the main thread, with the line edits the gutter's change bars use, over lines split at LF only; a result for a text that is no longer the tab's SHALL be dropped.
#### Scenario: A clean reload
- **WHEN** an agent rewrites a file that is open with no edits of yours and the editor reloads it
- **THEN** the tab has a baseline equal to the text before the reload, and the unseen hunks are those of the baseline against the new text.
#### Scenario: The first read
- **WHEN** a file is opened
- **THEN** it has no baseline.
#### Scenario: Reloads in a row
- **WHEN** the file is rewritten twice before you do anything
- **THEN** the baseline is still the text before the first rewrite and the unseen hunks cover both.
#### Scenario: Discard Mine and Reload
- **WHEN** a tab with edits reads the file again after "Discard Mine and Reload" and the file's text is not the saved one
- **THEN** the tab has a baseline equal to its previous saved text.
#### Scenario: Too large, or a notebook
- **WHEN** a reload replaces the text of a file over `WorkspaceFiles.maximumFileBytes`, or of a `.ipynb`
- **THEN** no baseline is kept.
#### Scenario: A CRLF file
- **WHEN** a CRLF file is rewritten with one line changed
- **THEN** the unseen hunks are that line, not the whole file.

### Requirement: The baseline goes only when the change has been seen
A tab's baseline SHALL be dropped when, and only when: the person closes the notice; the person closes "View Changes" while the tab's saved text is still the one it showed; the review marks the file viewed (#450), through the store's one entry point for it; the tab is saved; the unseen hunks come out empty because the file is back to the baseline's text; the tab closes. Showing the tab, typing and undoing the reload with ⌘Z SHALL NOT drop it.
#### Scenario: Closing the notice
- **WHEN** the person closes the notice
- **THEN** the baseline, the notice and the tab's marker are gone.
#### Scenario: Looking at the tab is not seeing the change
- **WHEN** a tab with a baseline is shown, scrolled and edited
- **THEN** the baseline is still there.
#### Scenario: Undo
- **WHEN** the person presses ⌘Z after the reload
- **THEN** the buffer returns to the text before it and the baseline stays: the change on disk is still unseen.
#### Scenario: The file goes back
- **WHEN** the file is rewritten to the text of the baseline
- **THEN** the unseen hunks are empty and the baseline is dropped.
#### Scenario: A reload while "View Changes" is open
- **WHEN** the file is rewritten again while "View Changes" is shown and the person closes it
- **THEN** the baseline stays, because the new text was not shown.
#### Scenario: Save
- **WHEN** the tab is saved
- **THEN** the baseline is dropped.

### Requirement: The notice says what changed and when
While a tab has a baseline its status bar SHALL show one notice, "Changed on disk · 12:03", with a "View Changes" button and a close button, updated in place by each reload. The time SHALL be this Mac's clock when wooloo detected the change, not the file's modification time. While the last reload was less than 5 s ago the notice SHALL say "Changing…" in place of the time. The notice SHALL NOT say who wrote the file. It SHALL be a leading item, after the save progress and before the waiting notes, with a higher layout priority than the counts, so the document status truncates first, then the counts take their short forms, then the notice takes its own ("Changed · 12:03", with the full text in its help and its accessibility label); it is never hidden. It SHALL be one element for VoiceOver with the buttons as its actions. A later, more serious message (a file with edits that was overwritten, #451) SHALL have a higher priority still.
#### Scenario: A rewrite
- **WHEN** an agent rewrites the open file at 12:03
- **THEN** the status bar says "Changing…" for 5 s and then "Changed on disk · 12:03" with "View Changes".
#### Scenario: Still writing
- **WHEN** the file is rewritten again 3 s after the first rewrite
- **THEN** "Changing…" stays, because each reload moves the time the 5 s start from, and the time shown is that of the latest.
#### Scenario: Narrow window
- **WHEN** the window is narrow
- **THEN** the document status truncates first and the counts take their short forms, and then the notice reads "Changed · 12:03" with the full text in its help; the notice is still there.
#### Scenario: Over SSH
- **WHEN** the file changes on a remote machine
- **THEN** the notice shows this Mac's time of the poll that saw it.

### Requirement: The changed hunks are tinted right after a reload
Right after a reload that started or updated a baseline, an editor showing the tab with a clean buffer SHALL tint the unseen hunks, one layer per hunk, fading over about 2 s; with Reduce Motion the tint SHALL stay until the cursor moves from where it was when the tint was drawn (the selection recorded then; the movement a reload makes itself does not count). Only the editor of the focused tab SHALL tint: another pane that shows the same tab does not. The tint SHALL follow the unseen hunks and not the reload counter, so it is not drawn for an undo made outside the editor or any other replacement of the text, and not for a buffer with edits. A tab that was not shown SHALL be tinted once, when it is shown. The tint SHALL NOT take clicks.
#### Scenario: A visible tab
- **WHEN** the open file is rewritten while its tab is shown
- **THEN** the changed lines are tinted and the tint fades.
#### Scenario: A tab in the background
- **WHEN** the file is rewritten while another tab is shown, and the tab is then shown
- **THEN** the notice is there and the changed lines are tinted once.
#### Scenario: Reduce Motion
- **WHEN** Reduce Motion is on
- **THEN** the tint does not fade until the cursor moves from the place it had when the tint was drawn.
#### Scenario: Two panes
- **WHEN** the same file is shown in two panes and is rewritten
- **THEN** only the pane of the focused tab is tinted.
#### Scenario: Not a reload
- **WHEN** an undo made outside the editor replaces text
- **THEN** nothing is tinted.

### Requirement: "View Changes" compares the baseline with the file on disk
"View Changes" SHALL open a read-only comparison of the baseline ("Before") with the tab's saved text, the file as read from disk ("Now"), made with the same patch as "Compare with Disk" and computed off the main thread. It SHALL NOT include the tab's unsaved edits. Its heading SHALL say "Changes since you last looked", it SHALL have no Refresh, and closing it SHALL end the baseline as the requirement above says.
#### Scenario: With unsaved edits
- **WHEN** a tab has a baseline and unsaved edits, and the person chooses "View Changes"
- **THEN** the comparison shows the baseline against the disk, and none of the edits.

### Requirement: Announcements are paced and only for the focused tab
Wooloo SHALL tell VoiceOver "Changed on disk" with the number of changes at most once in 10 s, and only for the focused tab of the key window. A tab in the background, or the app inactive, SHALL announce nothing; the notice and the marker update silently.
#### Scenario: Several rewrites in a row
- **WHEN** the focused file is rewritten five times in 8 s
- **THEN** VoiceOver is told once.
#### Scenario: A background tab
- **WHEN** a tab that is not shown is rewritten
- **THEN** nothing is announced.

### Requirement: A tab that is not shown says it changed on disk
A tab that is not the active one and has a baseline SHALL show a marker in its row, a ring in the accent colour, distinct from the filled dot of unsaved changes, and SHALL say "Changed on disk" in its accessibility label and its menu title.
#### Scenario: Two tabs
- **WHEN** the file of a tab in the background is rewritten
- **THEN** its row has the ring, and a tab with unsaved edits and no baseline has the dot.

### Requirement: An unseen change on disk leaves a mark in the gutter
While a tab has a baseline and a clean buffer, the editor SHALL mark each unseen hunk with a small ring in the accent colour in the gutter, on the hunk's first line, 6 pt wide at x 10-16 (clear of git's change bars at 0-6 and of the line numbers from 20). A line that carries a note mark SHALL keep it and the ring SHALL move to the hunk's next line without one, and with none there SHALL be no ring. A hunk's ring SHALL go when a selection change after the ring appeared puts the caret in the hunk, by any means; a caret that was already inside at the reload, or a selection restored when the tab is shown, SHALL NOT count. All rings SHALL go with the baseline. The viewport passing over a hunk SHALL NOT remove its ring, and a ring going SHALL NOT change the baseline or what "View Changes" shows. A hunk is identified by the hash of its new-side text and the number of identical hunks before it (a pure deletion by the hash of its old side, with its ring on the line after the deletion wedge), so moving it does not bring its ring back and a reload that changes it makes it unseen again. While the buffer has unsaved edits the rings SHALL be hidden and come back when it is clean. A ring SHALL take no click (its view returns nil from `hitTest` and is not a note mark, so the peek of the gutter's change strip is unaffected), and SHALL be an accessibility element that says "Changed on disk, not seen yet" with its line.
#### Scenario: A change in a tab that was in the background
- **WHEN** an agent rewrites lines 40-44 of a file whose tab is shown after the tint has faded
- **THEN** line 40 has a ring.
#### Scenario: Seen by the caret
- **WHEN** the person puts the caret in line 42, or goes there with Next Change
- **THEN** that hunk's ring is gone, the other hunks' rings stay, and "View Changes" still shows all the hunks.
#### Scenario: A caret already there
- **WHEN** the caret was inside a hunk when the file was rewritten, or the tab is shown with a restored selection in it
- **THEN** its ring is drawn and stays until the caret moves into it afresh.
#### Scenario: A deleted hunk
- **WHEN** an agent removed lines 10-12
- **THEN** the ring is on the line after the deletion wedge, and it goes when the caret is placed there.
#### Scenario: The peek is unaffected
- **WHEN** the person clicks the gutter's change strip on a line that has a ring
- **THEN** the peek of that change opens as it did, and the ring took no click.
#### Scenario: Scrolling is not seeing
- **WHEN** the person scrolls the hunk into view and away without placing the caret in it
- **THEN** its ring is still there.
#### Scenario: Yielding to a note
- **WHEN** a note mark is on the hunk's first line
- **THEN** the note mark is unchanged and the ring is on the next line of the hunk without one.
#### Scenario: Git's marks
- **WHEN** the same lines carry git's change bar
- **THEN** the bar is unchanged and the ring is to its right.
#### Scenario: The baseline goes
- **WHEN** the notice is closed, the file is marked viewed, saved or returns to the baseline's text
- **THEN** every ring is gone.
#### Scenario: Unsaved edits
- **WHEN** the person types in the tab
- **THEN** the rings are hidden, and are back if the edits are undone while the baseline remains; saving drops the baseline and with it the rings.
