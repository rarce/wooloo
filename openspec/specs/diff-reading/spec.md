# diff-reading Specification

## Purpose
Read a diff in steps: reveal the unchanged context 20 lines at a time, give each hunk a title a person can read, and ignore whitespace without ever staging, unstaging or discarding from a patch that hides it.

## Requirements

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
- **THEN** the gap is fully revealed with no gap row, no line is shown twice, and the stored reveal is the whole gap, so it stays open if the gap later grows; one more step up or down changes nothing.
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
- **WHEN** the diff is rebuilt and expansion is pruned from the old diff to the new one
- **THEN** reveals of files and hunks that still exist are kept and the others are dropped; a gap that shrank shows no line twice.
#### Scenario: The gap after the last hunk
- **WHEN** the file's last hunk keeps its id across the refresh
- **THEN** the reveal of the gap after it is kept; when its last hunk has another id, or the file is gone, that reveal is dropped.
#### Scenario: Agreement with the row builder
- **WHEN** rows are built with nothing revealed
- **THEN** the gap rows are exactly the gaps the model lists, with the same sizes, for a single hunk, several hunks, a hunk at the start of the file and a hunk at its end.

Checks. CI: `DiffReadingTests`. Mac: expand and fold in a real diff.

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

Checks. CI: `DiffReadingTests` (the default rows, the raw ones by name, bad counts), `ReviewCritiqueFixesTests` (a hosted table's header view: title and tooltip; the tooltip's staged line). Mac: the titles in a real diff of a language git knows and one it does not, the tooltip, the snapshots re-recorded.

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
#### Scenario: The review shows the notice
- **WHEN** the review has Ignore Whitespace on and a file changed only in indentation, or a file has an indentation change beside a real one
- **THEN** the header next to the toggle says "N whitespace-only change(s) hidden", each such file's header row carries its own count as a banner, and turning Ignore Whitespace off removes both; the counts come from the scope's own plain and `-w` numstat, read together after each refresh only while whitespace is ignored.
#### Scenario: With real git
- **WHEN** a repository has one line changed only in indentation and one line really changed
- **THEN** the counts of both numstat runs give one hidden change, and the `-w` patch has only the real one.
#### Scenario: Line endings only
- **WHEN** a file's only change is its line endings (CRLF to LF, or the reverse)
- **THEN** `-w` shows no change for it, so it is counted as whitespace-only: all its changes are hidden and `onlyWhitespace` is true.
#### Scenario: Actions
- **WHEN** whitespace is ignored
- **THEN** `allowsHunkActions` is false and `hunkActionsNote` is "Hunk and line actions are off while whitespace is ignored"; otherwise it is true and the note is nil.

Checks. CI: `DiffReadingTests`, `WorkspaceFilesDiffTests` (argument lists and a sandbox repository). Mac: the notice and banner on a real reformatting commit.

### Requirement: A patch made with `-w` cannot be staged, unstaged or discarded by hunk or line
A patch made with `-w` SHALL carry a mark in each file's extended header, the parser SHALL expose it as `DiffFile.ignoresWhitespace`, and `stage`, `unstage` and `discard` SHALL refuse a selection from such a file without starting a process or writing anything.
#### Scenario: The mark
- **WHEN** `WorkspaceFiles.diff` runs with `-w`
- **THEN** each file's header has the line `wooloo-note: ignores-whitespace`, `DiffFile.ignoresWhitespace` is true, and with the default options neither is true.
#### Scenario: Where the mark is read
- **WHEN** the line is in a file's extended header, after `diff --git` and before `---`, `+++`, `Binary files` or the first `@@`
- **THEN** the parser reads it; anywhere else (after a `---` line, inside a hunk, before the first `diff --git`, or in a file with no `diff --git` line) it is ordinary text.
#### Scenario: Only `patchText` writes it
- **WHEN** a patch is produced from git's bytes
- **THEN** `patchText` adds the mark only when its caller says the diff ran with `-w`; `commitDiff` and `comparisonPatch` never do.
#### Scenario: The mark is not part of the file
- **WHEN** a file carries the mark
- **THEN** it is in neither `headerRaw` nor `raw` nor anything built from them (Copy Patch, the staging core), and it is not a note or a diff line.
#### Scenario: A content line that looks like the mark
- **WHEN** a hunk has the added line `+wooloo-note: ignores-whitespace`
- **THEN** it is shown as a normal added line and the file does not ignore whitespace.
#### Scenario: Both marks
- **WHEN** a file is not UTF-8 and the diff ran with `-w`
- **THEN** it carries both marks, in either order, and `isLossless` is false and `ignoresWhitespace` true.
#### Scenario: A -w patch is refused by the staging core
- **WHEN** a patch made with `-w` is given to `stage`, `unstage` or `discard`, including the case where `  b` became `b` and `d` became `D`, for which a context line of the patch is not in the base
- **THEN** the call fails with "Hunk and line actions are off while whitespace is ignored", no process is started, and the index, the work tree and the temporary files are as they were.
#### Scenario: The review marks what it reads with -w
- **WHEN** the review reads its patches with Ignore Whitespace on, whether through the header toggle or the command
- **THEN** every patch it decodes is decoded with the options that built its arguments, so every file carries the mark, turning it off reads them again without it, and a reader cannot decode a `-w` patch without marking it.
#### Scenario: A patch made without -w
- **WHEN** the same changes are read with the default options
- **THEN** the actions work as before.

Checks. CI: `DiffModelTests` and `WorkspaceFilesDiffTests` (the mark, where it is read, a real `diff` with `-w`), `GitStagingTests` (the three refusals with a real repository and the reproduction above), `WorkspaceFilesReviewTests` and `ReviewSurfaceTests` (the review's reads are marked, and toggling reads them again). Mac: the header toggle and the command in the review tab.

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

### Requirement: Word emphasis does not hide the text or the syntax colours
Wooloo SHALL draw the emphasis behind the edited words of a line at the highest strength, chosen per theme and kind from 0.35 down to 0.06 in steps of 0.01, at which the plain text colour keeps `max(0.8 × its contrast on the line, the highest of 4.5 and 3.0 it already had there)`, every syntax colour keeps 0.8 of its contrast on the line, and the emphasis is visible against the line (contrast ratio at least 1.1 or OKLab ΔE at least 0.02).
#### Scenario: Every included theme
- **WHEN** each included theme draws an added and a removed line with emphasis
- **THEN** the text colour and each of the keyword, comment, number, string, type and attribute colours meet that rule on the emphasised cells, and the emphasis is visible.
#### Scenario: Plain text that already reads
- **WHEN** the text colour has 4.6:1 on the plain line background
- **THEN** it still has 4.5:1 on the emphasised cell; one at 3.2:1 keeps 3.0:1.
#### Scenario: Syntax colours have no threshold
- **WHEN** a syntax colour has 4.6:1 on the plain line background
- **THEN** it keeps at least 0.8 of that on the emphasised cell, which may be under 4.5:1.
#### Scenario: No strength meets the rule
- **WHEN** no strength in the range meets the rule for a theme
- **THEN** the test fails naming the theme, the kind and the colour, and the code does not lower the bar.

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

Checks. CI: `DiffWrapTests` (pure rules and host), `DiffPlaceholderTests`, `OutputTooLargeTests`, `DiffEmphasisTests`, the over-limit cases in `WorkspaceDocumentStoreTests` and `ReviewSurfaceTests`. Mac: screenshots, a sideways trackpad scroll in an unwrapped Split, crossing 900 pt, word emphasis in each theme, placeholders (the epic's list, #397).

### Requirement: The separator steps and the header folds
A gap row SHALL offer "↑ 20" and "↓ 20" for the directions its place allows when one step does not show the whole gap, beside its own "Show N unchanged lines", and a file header SHALL offer "Fold" while the file has revealed lines, which folds them back.
#### Scenario: A gap between hunks
- **WHEN** a 59-line gap between two hunks is shown
- **THEN** its row offers ↑ 20 and ↓ 20; one before the first hunk offers ↑ 20 only, one after the last ↓ 20 only, and a 20-line gap neither.
#### Scenario: Folding
- **WHEN** the person clicks ↑ 20 in long.txt and then Fold in its header
- **THEN** 20 lines are revealed, Fold appears, and Fold hides them again and goes away.
