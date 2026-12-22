## ADDED Requirements

### Requirement: The header says where the reader is
The review's header SHALL say which listed file and which of its changes the reader is at ("File 3 of 22 · Change 2 of 4"), from the selection, else from the row at the top of the diff, and the file list SHALL select that file and scroll to it without moving the diff.
#### Scenario: Scrolling
- **WHEN** the person scrolls the diff until long.txt, the 6th listed file, is at the top
- **THEN** the header says "File 6 of 22" and the list selects long.txt.
#### Scenario: A selected change
- **WHEN** a line of the first hunk of b.txt, the second of two files, is selected
- **THEN** the header says "File 2 of 2 · Change 1 of N", N being b.txt's hunks.
#### Scenario: A narrow header
- **WHEN** the header has no room for the whole text
- **THEN** it says "2/2 · 1/N", and the whole text is its tooltip.

### Requirement: The reading options are in one menu
The review's header SHALL hold the layout, wrap lines, ignore whitespace, the file list and the "not viewed" filter in one View Options menu, whose icon shows when an option hides something, and the narrow hint SHALL be in that menu next to the layout.

#### Scenario: Ignoring whitespace from the menu
- **WHEN** the person chooses Ignore Whitespace in View Options
- **THEN** whitespace is ignored as with the command, and the menu's icon is filled.

### Requirement: The file list can be resized and hidden
The file list SHALL be resized by dragging its divider, between 160 and 520 points, and hidden from View Options; both SHALL be kept for every review and across launches.
#### Scenario: Dragging
- **WHEN** the divider is dragged 100 points to the right of a 240-point list
- **THEN** the list is 340 points wide, and a drag past 520 stops there.

### Requirement: The review uses the theme's colours
The file list, the note composer and the diff's selection SHALL use the theme's colours (accent, subtext, added, removed, error), not the system's.
#### Scenario: Another accent
- **WHEN** the theme's accent differs from the system accent
- **THEN** selected diff lines and viewed marks are in the theme's accent.

### Requirement: One viewed mark, in the list and the header
The viewed mark SHALL be the same symbol in the file list and in a file's header (a circle, filled when viewed), and in the header it SHALL be a control that marks or unmarks the file. A host without viewed state, or a file that cannot be marked, SHALL show no mark.
#### Scenario: Marking from the header
- **WHEN** the person clicks the empty circle in latin1.txt's header
- **THEN** the file is viewed in the header, the list and the counter.

### Requirement: Only the files not viewed can be shown
View Options SHALL offer "Only Files Not Viewed", which leaves viewed files out of the list and the diff, a file marked while it is on leaving at once; the counter still counts every file. When every file is viewed the review SHALL say so and offer to show all files. The filter is not kept.
#### Scenario: Marking while filtered
- **WHEN** the filter is on and the person marks a.txt viewed
- **THEN** a.txt leaves the list and the diff, and the counter says one more is viewed.
#### Scenario: Nothing left
- **WHEN** the last file shown is marked viewed
- **THEN** the review says "Every file is viewed" with "Show All Files".

### Requirement: A change tab links to the review
A file's change tab (not a commit's) SHALL show "Open in Review Changes", which opens the review of its worktree in the scope that holds the file (Staged for the tab's Staged changes) at the selected change's first new line, else at the file. A reveal asked of a review whose table does not exist yet SHALL wait for the table.
#### Scenario: From a tab
- **WHEN** the person clicks "Open in Review Changes" in latin1.txt's change tab, the review tab being in the background
- **THEN** the review shows with latin1.txt at the top.
