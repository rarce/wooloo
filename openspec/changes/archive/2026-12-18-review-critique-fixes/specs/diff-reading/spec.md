## MODIFIED Requirements

### Requirement: Hunk headers read as text
`HunkHeaderFormatter` SHALL title a hunk by the lines it covers and the function git named, and SHALL give git's raw header as the tooltip without changing the hunk's bytes. Every host of the diff table (the review, a file tab, a commit, Compare with Disk and the Settings preview) SHALL show those titles, and the header view's tooltip SHALL be git's raw header.
#### Scenario: A hunk with context
- **WHEN** a hunk `@@ -1,7 +1,7 @@ func greet(name: String) {` is titled
- **THEN** the title is `Lines 1–7 · func greet(name: String) {`.
#### Scenario: One line, and no context
- **WHEN** a hunk covers one new line and git printed nothing after `@@`
- **THEN** the title is `Line 4`, with no separator.
#### Scenario: A deletion
- **WHEN** a hunk's new side is empty
- **THEN** the title is `Deleted lines 4–6` (or `Deleted line 4`) numbered on the old side.
#### Scenario: A new file
- **WHEN** a hunk is `@@ -0,0 +1,7 @@`
- **THEN** the title is `Lines 1–7`.
#### Scenario: Long and odd context
- **WHEN** the function context has tabs, repeated spaces, C0, DEL or C1 controls, or more than 60 characters
- **THEN** each control and each run of whitespace is one space, the text is trimmed, and a text longer than 60 Characters ends with `…` at 60; one of exactly 60 is not cut.
#### Scenario: Characters, not scalars
- **WHEN** the 60th Character of the context is an emoji with a skin tone or a letter with a combining accent
- **THEN** the cluster is kept or cut whole, never split.
#### Scenario: A function line that tries to reorder the title
- **WHEN** the function context has U+202E, another bidirectional control (U+202A–202E, U+2066–2069) or a zero-width character
- **THEN** the title shows it as the text `\u{202E}`, and no format character reaches the title as itself.
#### Scenario: Nothing to say
- **WHEN** a hunk has no lines on either side
- **THEN** the title is git's raw header.
#### Scenario: Counts that cannot be right
- **WHEN** a hunk has `newCount > 0` with `newStart == 0`, `oldCount > 0` with `oldStart == 0`, a negative count or start, or parsed lines that do not add up to its counts (`context + removed != oldCount` or `context + added != newCount`)
- **THEN** the title is git's raw header, for each of those cases.
#### Scenario: The raw text
- **WHEN** a title is produced
- **THEN** the tooltip is the hunk's header exactly as git printed it, and the hunk's `header` and `raw` are unchanged.
#### Scenario: In the rows
- **WHEN** rows are built with the default inputs
- **THEN** each hunk row carries its readable title, and git's raw header only when a caller asks for it by name (`RawDiffHunkHeader`).
#### Scenario: In every host
- **WHEN** a hunk header is shown in the review, a file tab, a commit diff or Compare with Disk
- **THEN** its text is the readable title and its tooltip is git's raw header; in the All scope a hunk that is also in the index adds a second tooltip line, "Partly staged" when only some of it is and "Also staged" when all of it is.

Checks. CI: `DiffReadingTests` (the default rows, the raw ones by name, bad counts), `DiffTableViewTests` (a hosted table's header view: title and tooltip). Mac: the titles in a real diff of a language git knows and one it does not, the tooltip, the snapshots re-recorded.
