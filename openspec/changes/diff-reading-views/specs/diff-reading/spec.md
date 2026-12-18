## ADDED Requirements

### Requirement: Line wrapping is one option for Unified and Split
Wooloo SHALL decide whether a diff's long lines wrap from one setting, View > Wrap Lines, in the review, a file tab, a commit, Compare with Disk and the Settings preview, in both display modes. An unwrapped Split SHALL scroll sideways with both sides moving together.
#### Scenario: Wrap on
- **WHEN** Wrap Lines is on
- **THEN** a long line wraps in Unified and in Split at the width of its side.
#### Scenario: Wrap off in Split
- **WHEN** Wrap Lines is off and the display mode is Split
- **THEN** each row is one line, the separator stays in the middle of the visible width, each side shows its line from the same horizontal offset, and the line numbers and markers stay where they are.
#### Scenario: One very long line
- **WHEN** Wrap Lines is off in Split and one file has a line far wider than the view
- **THEN** every file still shows both of its sides, and the horizontal scroll range is how far that line overflows one side, not twice it.
#### Scenario: The same setting everywhere
- **WHEN** the person turns Wrap Lines off in the review
- **THEN** a file tab opened afterwards does not wrap either, with no per-view setting.

### Requirement: A narrow view of a Split preference reads as Unified
Wooloo SHALL show a diff whose display mode is Split as Unified while the width of its table is below 900 points, and as Split when it is 900 or wider, without changing the stored display mode. It SHALL say so while the two differ.
#### Scenario: Narrowing the window
- **WHEN** the table becomes narrower than 900 points
- **THEN** its rows are Unified, the display picker still shows Split, a hint says the view is narrow, and the scroll position and selection are kept.
#### Scenario: Widening again
- **WHEN** the table becomes 900 points wide or more
- **THEN** its rows are Split again.
#### Scenario: A width not known yet
- **WHEN** the table has not been laid out
- **THEN** the display mode is the stored one.
#### Scenario: A scroller appearing
- **WHEN** a mode change makes the content tall enough to need a vertical scroller, or short enough not to
- **THEN** the width that decides the mode is unchanged, so the mode does not change back by itself.
#### Scenario: Unified is never changed
- **WHEN** the display mode is Unified
- **THEN** it stays Unified at every width.

### Requirement: Compare with Disk shows the file once
Wooloo SHALL NOT draw a file header row in the diff of Compare with Disk: the sheet's heading and caption say which file is compared.
#### Scenario: One header
- **WHEN** Compare with Disk shows a difference
- **THEN** the file's path appears in the sheet's heading area and the table starts with the first hunk.
#### Scenario: Other diffs keep their headers
- **WHEN** a file tab, a commit or the review shows a diff
- **THEN** each file still has its header row.

### Requirement: Word emphasis does not hide the syntax colours
Wooloo SHALL draw the emphasis behind the edited words of a line at a strength chosen per theme so that the text colour and every syntax colour have at least 3:1 contrast on it, and at least 4.5:1 where they have 4.5:1 on the line's own background.
#### Scenario: Every included theme
- **WHEN** each included theme draws an added and a removed line with emphasis
- **THEN** the text colour and each of the keyword, comment, number, string, type and attribute colours meet that contrast on the emphasised cells.
#### Scenario: A colour that already reads
- **WHEN** a syntax colour has 4.5:1 on the plain line background
- **THEN** it still has 4.5:1 on the emphasised cell.

### Requirement: A file that has no text diff shows a placeholder in a file tab
Wooloo SHALL show, for a single-file diff of a binary file, a Git LFS pointer, a submodule or a file whose diff is too large, the same placeholder text as the review ("Binary file", "Git LFS pointer", "Submodule changed (old → new)", "Too large to show (N MB)") in file tabs, commits, Compare with Disk and the Settings preview, with no raw git text for it.
#### Scenario: A binary file in a tab
- **WHEN** a file tab shows the diff of a binary file
- **THEN** its header carries "Binary file" and no `Binary files … differ` line or hunk rows.
#### Scenario: A submodule bump
- **WHEN** a commit changes a submodule's commit
- **THEN** the file's header says "Submodule changed" with the abbreviated old and new commits, and no `Subproject commit` lines.
#### Scenario: A diff over the limit
- **WHEN** a file tab or a commit's diff of a file is larger than the read limit
- **THEN** it shows "Too large to show (N MB)" for that file and no error banner, and the review shows the same text for the file.
#### Scenario: Another failure is still an error
- **WHEN** reading a diff fails for any other reason, including a message that contains the words "too large"
- **THEN** it is shown as an error, not as a placeholder.
#### Scenario: A text file is unchanged by this
- **WHEN** a file has text hunks
- **THEN** no placeholder is shown.
