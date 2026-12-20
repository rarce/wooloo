## MODIFIED Requirements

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
