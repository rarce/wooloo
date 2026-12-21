## ADDED Requirements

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
