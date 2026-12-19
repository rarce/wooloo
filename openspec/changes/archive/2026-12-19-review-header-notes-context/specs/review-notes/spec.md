## ADDED Requirements

### Requirement: Notes are marked in the diff
A note of the scope shown SHALL be marked by a bar in the margin of its last line, in the accent colour; an outdated note whose file is still in the diff SHALL be marked on the line of its side nearest where it was, in the warning colour. The review's notes button SHALL always be in the header, with the count.
#### Scenario: Two notes on a line
- **WHEN** two notes are located on the same line
- **THEN** that line has one bar and counts two notes.
#### Scenario: An outdated note
- **WHEN** a note's old line 10 no longer has its text and old line 10 is still in the diff
- **THEN** that line has the warning-coloured bar.
#### Scenario: No notes yet
- **WHEN** the review has no notes
- **THEN** the header shows the notes button with 0, and Show Notes opens the empty tray.
