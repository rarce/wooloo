## ADDED Requirements

### Requirement: Context opens in steps and folds back
The diff model SHALL let the unchanged lines between hunks be revealed 20 at a time from either end of a gap, a whole file be revealed, and any of it be folded back to the default rows, and SHALL say which of these a file or gap offers and why not.
#### Scenario: A step up
- **WHEN** a 50-line gap between two hunks is expanded up once
- **THEN** the 20 lines directly above the later hunk are revealed and the gap row says 30 remain; a second step reveals 40 and a third leaves no gap row.
#### Scenario: A step down
- **WHEN** the same gap is expanded down once
- **THEN** the 20 lines directly below the earlier hunk are revealed and the gap row says 30 remain.
#### Scenario: Both ends meet
- **WHEN** a 30-line gap is expanded down once and up twice
- **THEN** the gap is fully revealed with no gap row, no line is shown twice, and the stored reveal is the whole gap, so it stays open if the gap later grows.
#### Scenario: A short gap
- **WHEN** a 25-line gap is expanded up twice
- **THEN** the second step reveals only the remaining 5 lines.
#### Scenario: Directions offered
- **WHEN** the gap before the first hunk, one between hunks and the one after the last hunk are asked for their directions
- **THEN** they offer up only, up and down, and down only; a fully revealed gap offers none.
#### Scenario: The whole file
- **WHEN** a file is expanded whole
- **THEN** every gap of the file, including those before the first and after the last hunk, is revealed, the rows are every line of the new file in order, and the file reports it is fully expanded.
#### Scenario: Folding back
- **WHEN** a gap, a file or everything is collapsed after being expanded
- **THEN** the rows are exactly those built with the default expansion.
#### Scenario: Nothing to expand
- **WHEN** a file's new lines are not loaded, or it has no hunks
- **THEN** it has no gaps, expanding it changes no row, and the reason is "The whole file is not loaded" or "Nothing to expand".
#### Scenario: A refresh
- **WHEN** the diff is rebuilt and expansion is pruned to it
- **THEN** reveals of files and hunks that still exist are kept and the others are dropped; a gap that shrank shows no line twice.
#### Scenario: Agreement with the row builder
- **WHEN** rows are built with nothing revealed
- **THEN** the gap rows are exactly the gaps the model lists, with the same sizes, for a single hunk, several hunks, a hunk at the start of the file and a hunk at its end.

Checks. CI: `DiffReadingTests`. Mac: expand and fold in a real diff.

### Requirement: Hunk headers read as text
`HunkHeaderFormatter` SHALL title a hunk by the lines it covers and the function git named, and SHALL give git's raw header as the tooltip without changing the hunk's bytes.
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
- **WHEN** the function context has tabs, repeated spaces or more than 60 characters
- **THEN** whitespace runs and control characters are one space, the text is trimmed, and it ends with `…` at 60 characters.
#### Scenario: Nothing to say
- **WHEN** a hunk has no lines on either side, or counts that cannot be right
- **THEN** the title is git's raw header.
#### Scenario: The raw text
- **WHEN** a title is produced
- **THEN** the tooltip is the hunk's header exactly as git printed it, and the hunk's `header` and `raw` are unchanged.
#### Scenario: In the rows
- **WHEN** rows are built with the formatter
- **THEN** each hunk row carries its title and the default builder still produces git's raw header.

Checks. CI: `DiffReadingTests`. Mac: the titles in a real diff of a language git knows and one it does not.

### Requirement: Whitespace can be ignored, and what that hides is said
Ignoring whitespace SHALL be off by default; when it is on, `-w` SHALL reach both the patch and the line counts, the number of changes it hides SHALL be reported in total and per file, and hunk and line actions SHALL be unavailable with a note.
#### Scenario: The default
- **WHEN** no option is set
- **THEN** no command has `-w` and `gitArguments` is `--unified=3`.
#### Scenario: The arguments
- **WHEN** whitespace is ignored
- **THEN** the patch command and the tracked numstat command have `-w`, in the same position relative to the pins, and untracked files' numstat has none.
#### Scenario: Counting what is hidden
- **WHEN** the plain numstat of a file adds 5 lines and its `-w` numstat adds 2
- **THEN** 3 changes are hidden in that file, and the total is the sum over files.
#### Scenario: A file that changed only in whitespace
- **WHEN** a path is in the plain numstat but not in the `-w` one
- **THEN** all its additions are hidden and `onlyWhitespace` is true for it.
#### Scenario: Never negative
- **WHEN** the `-w` count is larger than the plain count, or a path is only in the `-w` result
- **THEN** it hides nothing.
#### Scenario: The notice
- **WHEN** 3 changes are hidden, then 1, then none
- **THEN** the summary is "3 whitespace-only changes hidden", "1 whitespace-only change hidden" and none; a file's banner uses the same words for its own count and is set on its header row in unified and in split.
#### Scenario: With real git
- **WHEN** a repository has one line changed only in indentation and one line really changed
- **THEN** the counts of both numstat runs give one hidden change, and the `-w` patch has only the real one.
#### Scenario: Actions
- **WHEN** whitespace is ignored
- **THEN** `allowsHunkActions` is false and `hunkActionsNote` is "Hunk and line actions are off while whitespace is ignored. Whole-file actions still work."; otherwise it is true and the note is nil.

Checks. CI: `DiffReadingTests`, `WorkspaceFilesDiffTests` (argument lists and a sandbox repository). Mac: the notice and banner on a real reformatting commit.
