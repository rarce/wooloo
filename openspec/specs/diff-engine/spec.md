# diff-engine Specification

## Purpose
Parse a patch without losing bytes and build the rows, selection and anchors that a diff view draws and acts on.

## Requirements

### Requirement: Hunks keep their bytes
The diff model SHALL parse a patch from its bytes and keep, for the file header and each hunk, the exact bytes it was read from, so that the hunk's lines can be rebuilt without loss.
#### Scenario: A CRLF file
- **WHEN** a patch's body lines end in CR LF
- **THEN** each line's text has no CR, and the hunk's raw bytes and the line's raw range still contain it.
#### Scenario: A BOM
- **WHEN** a patch line begins with U+FEFF
- **THEN** the raw bytes keep the three BOM bytes and the line's text keeps the character.
#### Scenario: No newline at end of file
- **WHEN** a hunk ends with `\ No newline at end of file`
- **THEN** the previous line is marked as missing its newline and the marker line is part of the hunk's raw bytes, not a diff line.
#### Scenario: Bytes in, bytes out
- **WHEN** a patch of several files and hunks is parsed
- **THEN** concatenating each file's header bytes and its hunks' raw bytes gives the patch's bytes, except for lines between files that belong to neither.

Checks. CI: `DiffModelTests` (CRLF, BOM, no newline, round trip) and the unchanged `ParsedDiffTests` and `DiffHighlighterTests`. Mac: none.

### Requirement: Non-UTF-8 is decided per file
The model SHALL split a patch at each `diff --git` line and judge each file's bytes on their own: a file that is not valid UTF-8 is shown with replacement characters and marked, and the other files of the patch are shown as they are.
#### Scenario: One Latin-1 file in a commit
- **WHEN** a patch holds one file whose lines are Latin-1 and another that is UTF-8
- **THEN** both are shown, the Latin-1 file's header says "Not UTF-8: shown with replacement characters; actions unavailable", the other file has no such note, and `isLossless` is false for the first file and true for the second.
#### Scenario: A single-file diff
- **WHEN** the Changes tab opens a changed file whose patch is not valid UTF-8
- **THEN** its diff is shown with replacement characters and the same note, not an empty diff and not a message in place of it.
#### Scenario: Through the string path
- **WHEN** a patch reaches the model as a `String` produced by `WorkspaceFiles`
- **THEN** a file that was not UTF-8 still carries its mark, which `WorkspaceFiles.patchText` writes as a header line the parser reads and does not show as a diff line.
#### Scenario: Where the mark is read
- **WHEN** the line `wooloo-note: not-utf8` is in a file's extended header, after `diff --git` and before `---`, `+++`, `Binary files` or the first `@@`
- **THEN** the parser reads it as the mark; anywhere else (after a `---` line, inside a hunk, before the first `diff --git`, or in a file that has no `diff --git` line) it is ordinary text.
#### Scenario: Only `patchText` writes it
- **WHEN** a patch is produced from git's bytes
- **THEN** only `WorkspaceFiles.patchText` can add the mark, and only to a file that was not valid UTF-8.
#### Scenario: The mark is not part of the file
- **WHEN** a file carries the mark
- **THEN** it is in neither `headerRaw`, nor `raw`, nor anything built from them for export (Copy Patch, reading F12, the staging core), and it is not a note or a diff line.
#### Scenario: Bytes before the first file
- **WHEN** `patchText` is given output that begins with lines before the first `diff --git` (a commit line from `diff-tree`)
- **THEN** those lines come out unchanged.
#### Scenario: A content line that looks like the mark
- **WHEN** a valid file's hunk has the line `+wooloo-note: not-utf8`
- **THEN** it is shown as a normal added line and the file has no mark.
#### Scenario: A valid patch
- **WHEN** every file of a patch is valid UTF-8
- **THEN** the patch and its text are unchanged and `isLossless` is true.

Checks. CI: `DiffModelTests` (per-file split with two files from `Data`), `WorkspaceFilesDiffTests` (a sandbox repository: a Latin-1 file in the working tree, and a commit of a Latin-1 and a UTF-8 file through `patchText`). Mac: open a Latin-1 file from Changes and from a commit.

### Requirement: The patch format is pinned
Every repository diff command in `WorkspaceFiles+Diff` SHALL put `-c diff.suppressBlankEmpty=false -c diff.noprefix=false -c diff.mnemonicPrefix=false -c diff.relative=false -c core.quotePath=true` before `diff` or `diff-tree`, and `--no-color --src-prefix=a/ --dst-prefix=b/` and `--unified=<DiffOptions.contextLines>` (3 by default) after it, so that a user's or repository's configuration cannot change the bytes the parser reads. `diff --no-index` of Compare with Disk and the Settings comparison takes the same pins.
#### Scenario: Hostile config
- **WHEN** a sandbox repository sets `diff.suppressBlankEmpty=true`, `diff.noprefix=true`, `diff.mnemonicPrefix=true`, `diff.relative=true`, `core.quotePath=false`, `color.ui=always` and `diff.context=9` in its own config, for a file in a subfolder with a blank context line and a non-ASCII name
- **THEN** the working-tree, staged and unstaged patches and a commit's patch are byte-for-byte those of the same repository without that config.
#### Scenario: Quoted paths
- **WHEN** a path has non-ASCII characters, a tab or a quote, so git writes it in C-style quotes with octal escapes, including a name that is not valid UTF-8 (a Latin-1 `caf\351.txt`)
- **THEN** the parser unquotes it back to the exact name bytes, the file's path and `DiffFileKey` are those bytes, and the file is not made lossy by its name: only its content decides that.
#### Scenario: Over SSH
- **WHEN** the same diffs run on an SSH machine
- **THEN** the remote command carries the same pins.

Checks. CI: `WorkspaceFilesDiffTests` (hostile config, unquoting, command text through the fake `ssh`) and `DiffModelTests` for unquoting. Mac: a file with an accented name opened from Changes shows its real name.

### Requirement: Stable ids and anchors
Rows SHALL have ids that are the same for the same patch in every display mode and that survive a refresh in which other parts of the diff change, and a line SHALL be nameable by an anchor that can be found again in a newer diff.
#### Scenario: Same patch, same ids
- **WHEN** the same patch is parsed and built into rows twice, in unified and in split
- **THEN** every row has the same id both times, and a line has the same `DiffLineID` in both modes.
#### Scenario: A hunk is added above
- **WHEN** a hunk appears above a hunk of the same file and the lower hunk's text is unchanged
- **THEN** the lower hunk and its lines keep their ids.
#### Scenario: Identical hunks
- **WHEN** two hunks of a file have the same function context and the same first changed line, with the same `+` or `-` marker
- **THEN** their ids differ, in file order, and a test names this case.
#### Scenario: What is hashed
- **WHEN** one hunk begins with the removal of `x` and another with the addition of `x`
- **THEN** their ids differ, because the first changed line is hashed with its `+` or `-` marker.
#### Scenario: Kinds of row
- **WHEN** rows are built
- **THEN** a row id is the file key, the kind of row and, when it has one, a hunk id: file headers, end-of-file gaps and placeholders have none; context lines revealed from a gap are named by the file key and their old and new line numbers; a split row is named by its pair of line ids, a context line paired with itself.
#### Scenario: An anchor after an edit
- **WHEN** lines are added above an anchored line and the line's text is unchanged
- **THEN** the anchor resolves to that line at its new number; with the line removed it resolves to nothing; with the text repeated nearby it resolves to the one whose preceding lines match.

Checks. CI: `DiffRowsTests`, `DiffModelTests`. Mac: none.

### Requirement: The row builder takes its inputs explicitly
The rows of a diff SHALL be built from the parsed diff, the display mode and explicit inputs for expansion, options, the hunk-header format and decorations, and with the default inputs SHALL be the rows the view shows today.
#### Scenario: Default inputs
- **WHEN** rows are built with the default `DiffExpansion`, `DiffOptions`, header formatter and decorations
- **THEN** they match the rows `ParsedDiff.rows(_:expanded:)` returned before, for unified and split, with and without the whole files.
#### Scenario: Revealing part of a gap
- **WHEN** the expansion reveals 20 lines from the top of a 50-line gap
- **THEN** those 20 lines appear as context rows and a gap row says 30 remain; revealing all of them leaves no gap row.
#### Scenario: Hunk header formatting
- **WHEN** a formatter returns a title for a hunk
- **THEN** the hunk's row carries that title and the raw header stays on the hunk.
#### Scenario: Whitespace ignored
- **WHEN** `DiffOptions.ignoresWhitespace` is true
- **THEN** `gitArguments` contains `-w` and `allowsHunkActions` is false; `--unified=` is `contextLines` (3 by default), so another context size changes the argument; with the defaults `gitArguments` is only `--unified=3`.

Checks. CI: `DiffRowsTests`. Mac: the diff snapshots do not change.

### Requirement: Rows carry decorations
`DiffRowInputs` SHALL include a Foundation-only `DiffRowDecorations`, and the builder SHALL attach to each row the decoration that matches it, so that the table renders them generically and the issues that produce them only supply values.
#### Scenario: What a decoration holds
- **WHEN** decorations are given
- **THEN** a file may be marked viewed, struck out, or carry a banner text; a hunk is staged none, partial or full; a line has a note count and an outdated flag.
#### Scenario: Matching rows
- **WHEN** rows are built with decorations for a file, a hunk and a line
- **THEN** the file header, the hunk header and the line's row carry them, in unified and in split, and rows without a matching entry carry none.
#### Scenario: The default
- **WHEN** no decorations are given
- **THEN** no row carries one and the rows equal those without the input.

Checks. CI: `DiffRowsTests`. Mac: none until #388 draws them.

### Requirement: Line selection
A pure selection over built rows SHALL cover lines of one file, extend by range, and report the selected lines and the hunks they touch.
#### Scenario: Click, shift-click and arrows
- **WHEN** a line is selected and another is shift-clicked, or the selection is extended by one line with the arrow keys
- **THEN** every line between them in patch order is selected, hunk and file headers and gaps are skipped, and a range across hunks selects the lines of each.
#### Scenario: Split rows
- **WHEN** the range runs across split rows
- **THEN** it covers the lines of both sides between the anchor and the head in patch order, removed and added; a click on the left side of a row picks that row's old-side line and a click on the right side its new-side line; on a side with no line it picks the row's other line; a context line is both.
#### Scenario: Another file
- **WHEN** a selection is extended onto a line of another file
- **THEN** the selection stays where it was.
#### Scenario: Rows that change
- **WHEN** rows are rebuilt after a refresh
- **THEN** the selection is mapped by line id and anchor, and lines that no longer exist are dropped.

Checks. CI: `DiffSelectionTests`. Mac: none until #388 wires the gestures.

### Requirement: Renames from status
The diff of a change whose status says it was renamed SHALL name both paths, and the whole-file sides SHALL follow the scope.
#### Scenario: A staged rename
- **WHEN** a file was renamed with `git mv` and opened from Changes
- **THEN** the All and Staged patches show a rename from the old path, with the content changes if there are any, not an addition.
#### Scenario: Sides by scope
- **WHEN** the sides of a renamed file are loaded
- **THEN** for All and Staged the old side is `HEAD:./<originalPath>`; for Unstaged the old side is the index at the new path and the patch has no rename; the new side is the working tree, or the index for Staged.
#### Scenario: A move git has not staged
- **WHEN** a file was moved in the working tree without staging
- **THEN** the changes show a deletion and an untracked file, as before.

Checks. CI: `WorkspaceFilesDiffTests` with a sandbox repository (rename with and without edits, staged and unstaged edits on top, an unstaged move; the sides for each scope). Mac: rename a file with `git mv`, edit it, and open it from Changes in each scope.

### Requirement: Diff reads set optional locks off
Every command that reads a diff SHALL run with `GIT_OPTIONAL_LOCKS=0`, locally and on an SSH machine, and a held `index.lock` SHALL NOT make a read fail or wait. This does not promise that the index is never rewritten: `git diff` still refreshes a stale stat cache when it can take `index.lock`, whatever the variable says (checked with git 2.43; `git status` honours it). #390 owns that question (plumbing `diff-files`/`diff-index`, or `GIT_INDEX_FILE` on a copy; the review leans to the copy, since plumbing shows every stat-dirty file as an empty change).
#### Scenario: Local
- **WHEN** a diff, its whole-file sides or its line counts are read
- **THEN** git is started with `GIT_OPTIONAL_LOCKS=0` and a held `index.lock` does not make the read fail or wait.
#### Scenario: SSH
- **WHEN** the same reads run on an SSH machine
- **THEN** the remote command is `env GIT_TERMINAL_PROMPT=0 GIT_OPTIONAL_LOCKS=0 git …`.

Checks. CI: `WorkspaceFilesDiffTests` (local read with `index.lock` present; the command text sent through the fake `ssh`). Mac: none.

### Requirement: Every review command is declared
The Review menu and the command palette SHALL list the review's commands, and each SHALL apply in some state of the review: a listed command that can never be available SHALL NOT exist. A command with no target the review owns SHALL NOT be listed.
#### Scenario: The list
- **WHEN** the menu and palette are built
- **THEN** they hold: Open Review Changes and Review Worktree…; the scopes Unstaged, Staged, All and Branch; next and previous change and file; stage and next, unstage and next, discard; stage, unstage and discard file and stage all viewed; mark viewed and next file; add note, send notes and show notes; expand and collapse context, expand and collapse all files; unified or split, wrap lines and ignore whitespace; open at line; the copy commands (lines, old side, new side, patch); find in review; refresh. There is no Commit… command.
#### Scenario: No review view
- **WHEN** no review view is registered
- **THEN** every Review menu item that needs a review view is disabled and `reviewActions` holds no such command.
#### Scenario: A registered view
- **WHEN** a view registers a handler and says which commands apply
- **THEN** those items are enabled, and choosing one runs the handler once; unregistering by a view that is not the current owner changes nothing.
#### Scenario: Expand and collapse all files
- **WHEN** some file of the review is folded and the person chooses Expand All Files, or some file is open and the person chooses Collapse All Files
- **THEN** every file is unfolded, or folded, and the command is unavailable when every file is already so; unfolding asks only for the patches of the files near the viewport.
#### Scenario: The copy commands
- **WHEN** lines are selected and the person chooses Copy Lines, Copy Old Side, Copy New Side or Copy Patch from the menu or the palette
- **THEN** the same text is put on the pasteboard as ⌘C or the context menu's entry gives; with nothing selected, or nothing on that side, the command is unavailable.
#### Scenario: No dead command
- **WHEN** the review's commands are checked against the states a review can be in
- **THEN** each one applies in at least one of them.
#### Scenario: The name of a global setting
- **WHEN** the Reading group is listed
- **THEN** the command that flips the one wrap setting is "Wrap Lines".

Checks. CI: `ReviewCommandTests` (the list, no Commit…, the title), `ReviewCritiqueFixesTests` (Expand All, Collapse All, the copy commands; Commit… is not a command), and a recent id that is gone. Mac: the Review menu and a copy through it.

### Requirement: An unknown document kind does not lose the session
Decoding a saved editor session SHALL skip a document whose kind the build does not know and restore the others.
#### Scenario: A session saved with `review`
- **WHEN** a build without the `review` kind reads a session that lists a document of that kind among others
- **THEN** the others restore, the unknown one is skipped, and the session index is not treated as corrupt and moved aside.
#### Scenario: The kind itself
- **WHEN** a document of kind `review` is encoded and decoded
- **THEN** it round-trips, and nothing in the app opens one yet.
#### Scenario: The active tab
- **WHEN** a skipped document is among the others
- **THEN** the order of the remaining documents is unchanged, the saved active document (kept by id, not by position) is still the same tab, and when the skipped document was the active one no tab is active, as when its backup is missing.
#### Scenario: A document that is damaged
- **WHEN** a listed document has a known kind but other fields that do not decode
- **THEN** the session is still reported as unreadable, as before.

Checks. CI: `WorkspaceSessionPersistenceTests`. Mac: none.

### Requirement: The model has no UI dependencies
The diff model, row builder, anchors, selection, actions, options, decorations and review command files SHALL import only Foundation.
#### Scenario: Compiled without AppKit
- **WHEN** those files and their tests are built in a Swift package that has only Foundation
- **THEN** they compile and the tests pass.

Checks. CI: macOS CI builds everything; a scratch check in `swift:6.2` Docker builds the Foundation-only files before the PR is opened. Mac: none.

### Requirement: No visible change
The diff views SHALL look and behave as before, except that a file that is not UTF-8 shows its note and its diff.
#### Scenario: Snapshots
- **WHEN** the `diff-unified`, `diff-split`, `compare-disk-unified`, `compare-disk-split` and `explorer-changes` snapshots are compared
- **THEN** they match the saved images.
#### Scenario: Settings comparison and Compare with Disk
- **WHEN** Compare with Disk or the Settings conflict comparison is opened
- **THEN** it shows the same diff, in both display modes.

Checks. CI: the snapshot tests run locally only, so the lead's Mac run covers them; `ParsedDiffTests`, `DiffHighlighterTests` and `WorkspaceDocumentStoreTests` run in CI. Mac: open a changed file, a commit's file, Compare with Disk and Settings' comparison in unified and split, and compare them with a build of the epic's base.

### Requirement: Rows are drawn by a reusable-row table
The diff view SHALL draw its rows in an `NSTableView` with reused row views, from the rows `DiffRows.build` returns, in both display modes, and SHALL NOT hold a view per row of the diff.
#### Scenario: A long diff
- **WHEN** a diff of 10,000 rows is shown
- **THEN** the number of live row views is bounded by the rows that fit the viewport (plus the table's reuse margin), not by the number of rows.
#### Scenario: Same rows as before
- **WHEN** a patch is shown in unified or split mode with the default inputs
- **THEN** the table lists the same rows, in the same order, as `DiffRows.build` returns for it, including gap rows and their counts.

Checks. CI: `DiffTableViewTests` (an offscreen table; row count and reuse). Mac: scroll a large diff and watch memory.

### Requirement: Row heights are computed, not measured
The height of a row SHALL be computed from its cell count and the number of columns that fit, with no text measurement, and cached per column count. The rows a line takes SHALL be the result of a greedy fill by grapheme cluster: a cluster that does not fit in the rest of a row starts the next row, a cluster wider than the row takes a row of its own, and an empty line takes one row.
#### Scenario: Narrow text
- **WHEN** a line has only one-cell clusters and no tabs
- **THEN** it takes `max(1, ceil(cells / columns))` rows.
#### Scenario: A wide cluster at the edge
- **WHEN** a two-cell cluster would start in the last column
- **THEN** it starts the next row and the first row is one cell short.
#### Scenario: Tabs and marker
- **WHEN** a line has a tab, or shows the "no newline at end of file" marker
- **THEN** the tab counts as 4 cells wherever it is (a tab at column 1 takes 4 cells, not 3) and the marker's cells count as part of the line.
#### Scenario: Split rows
- **WHEN** a split row's two sides need different numbers of rows
- **THEN** the row is as tall as the taller side.
#### Scenario: Offsets
- **WHEN** heights are known
- **THEN** a row's top is a lookup in a prefix sum and the row at a y position is a binary search, and moving to the next or previous hunk or file header does not measure anything.
#### Scenario: A width that fits the same columns
- **WHEN** the table's width changes but the number of columns does not
- **THEN** no height is recomputed.

Checks. CI: `DiffRowHeightsTests` (Docker, Foundation-only: ASCII, wide at the edge, columns of 1, a tab at column 1, empty line, prefix sums, cache), and a test that draws lines and compares each glyph's position with `column × cellWidth`. Mac: a paragraph of Japanese and one of Latin text at several widths, drawn rows against computed rows.

### Requirement: One cell rule decides widths and drawing, and hidden characters are shown
The widths used for row heights and the positions used for drawing SHALL come from one rule. A printable ASCII character (0x20–0x7E) is one cell, a tab is four cells, other grapheme clusters have `DisplayColumns`' width, and every glyph SHALL be drawn at `column × cellWidth` with ligatures and contextual alternates off. Lines SHALL be drawn in logical order, without bidi reordering. Characters that would be invisible SHALL be drawn as visible symbols so a review cannot miss them.
#### Scenario: Control characters
- **WHEN** a line has a C0 control other than tab, DEL, or a C1 control
- **THEN** it is drawn as a one-cell symbol (U+2400 plus the code for C0, `␡` for DEL, `⍰` for C1), and copying the line copies the original characters.
#### Scenario: Format characters
- **WHEN** a line has a General_Category Cf scalar that is not part of an emoji cluster, U+2028 or U+2029 (a bidi control such as U+202E or U+2066, a zero-width space, a word joiner, a soft hyphen, a byte order mark anywhere in the line including the start of line 1, or a Unicode tag character U+E0000–E007F that is not part of a flag sequence)
- **THEN** it is drawn as its escape text (`\u{202E}`, `\u{AD}`, `\u{E0041}`) in the warning colour, as many cells wide as the escape text is long (U+202E is 8, U+00AD is 6), and the text around it stays in logical order.
#### Scenario: Variation selectors
- **WHEN** a variation selector (U+FE00–FE0F or U+E0100–E01EF) is not part of an emoji or ideographic-variation cluster
- **THEN** it is drawn as its escape text; after an ideograph or a pictograph it is kept.
#### Scenario: An emoji sequence
- **WHEN** a zero-width joiner joins two pictographs, a variation selector follows a pictograph, or the tag characters follow a black flag (a flag sequence)
- **THEN** they are part of the cluster and are not marked; a ZWJ after a letter or at the end of a line is.
#### Scenario: Fixed advances
- **WHEN** a line has bold and italic runs, or the text `->`, `!=` and `===`
- **THEN** each glyph is at `column × cellWidth`, as is a glyph after a wide cluster or a tab.

Checks. CI: `DiffRowHeightsTests` (Docker: the cell list and widths for each case above) and `DiffTableViewTests` (a drawn line's glyph positions, and a right-to-left override drawn as its escape). Mac: a file with a U+202E in a string literal, one with tag characters hidden in a comment, and one with a stray control character.

### Requirement: The place in the diff survives a resize and a refresh
When the width changes the table SHALL compute the rows around the viewport at once and the rest off the main thread, a newer width cancelling an older pass; it SHALL restore the row that was at the top before a live resize began, at the same offset, after every apply of that resize, and SHALL capture a new anchor when the user scrolls or the rows are replaced. When the anchor row no longer exists it SHALL use the nearest row after it.
#### Scenario: Narrowing the window
- **WHEN** the table is narrowed so lines above the viewport wrap more
- **THEN** the visible rows have their new heights at once and the row that was at the top is still at the top.
#### Scenario: Two widths in a row
- **WHEN** a second width arrives before the first width's background pass has finished
- **THEN** the first pass is discarded, only the second pass's heights are applied, and the row at the top is the one that was there before the first change.
#### Scenario: Scrolling during a pass
- **WHEN** the user scrolls while a pass is pending
- **THEN** the anchor is taken from the new scroll position and the pass's apply keeps that position.
#### Scenario: A row replaced
- **WHEN** rows are applied that no longer contain the top row
- **THEN** the table shows the next row that still exists at the top.

Checks. CI: `DiffTableViewTests` (including two width changes with the second arriving before the first pass finishes, and a scroll during a pass). Mac: narrow and widen the window while reading the middle of a large diff.

### Requirement: Lines are selected by line, not by text
The diff view SHALL NOT offer the system's text selection, and SHALL provide a line selection over `DiffSelection`: a click selects a line, shift-click extends to the clicked line, dragging extends to the line under the pointer, and the keyboard moves and extends it.
#### Scenario: Click and shift-click
- **WHEN** a line is clicked and another line of the same file is shift-clicked
- **THEN** every line between them in patch order is selected and drawn as selected over the whole row width.
#### Scenario: Another file
- **WHEN** a line of a different file is shift-clicked
- **THEN** the selection does not change.
#### Scenario: Split sides
- **WHEN** the right half of a split row is clicked
- **THEN** the row's new-side line is selected, and clicking the left half selects the old-side line; on a side with no line the row's other line is selected.
#### Scenario: Other clicks
- **WHEN** a line is double-clicked, triple-clicked or ⌘-clicked
- **THEN** it acts as a single click: the line is selected and nothing toggles.
#### Scenario: Right-click
- **WHEN** a line outside the selection is right-clicked
- **THEN** that line becomes the selection and then the context menu shows; a right-click on a selected line keeps the selection.
#### Scenario: Headers and gaps
- **WHEN** a hunk header, a file header or empty space is clicked
- **THEN** the selection is cleared; clicking a gap's button reveals the lines and leaves the selection as it is.
#### Scenario: Keys
- **WHEN** the table has focus and ↓, ⇧↓, ⌘A or ⎋ is pressed
- **THEN** the selection moves by a line, extends by a line, takes every line of the head's file, or is cleared, and the head is kept visible; a key with a modifier the table does not handle goes on along the responder chain.
#### Scenario: After a refresh
- **WHEN** rows are applied from a new diff of the same files
- **THEN** the selection is the lines `DiffSelection.remapped(from:to:)` gives, and is empty when none of its lines remain.

Checks. CI: `DiffTableViewTests` (the controller's selection and key handling; synthesized mouse events for click, shift-click and drag), `DiffSelectionTests` from #386. Mac: click, shift-click, drag across hunks and files, and the keys, in both modes.

### Requirement: Four copy commands
The diff view SHALL copy the selection as lines, as the old side, as the new side, or as a patch, from ⌘C (lines), the row context menu and the controller.
#### Scenario: Lines
- **WHEN** an added, a removed and a context line are selected and copied as lines
- **THEN** the pasteboard holds their text in patch order, without markers or numbers, joined by LF.
#### Scenario: Old and new side
- **WHEN** the same selection is copied as the old side, and as the new side
- **THEN** the old side has the removed and context lines and the new side the added and context lines; with nothing on that side the command is disabled.
#### Scenario: Patch
- **WHEN** a selection of a file that is valid UTF-8 is copied as a patch
- **THEN** the pasteboard holds the file's header bytes and each touched hunk's raw bytes, verbatim, so CRLF, a BOM and "\ No newline at end of file" are kept; a selection of part of a hunk copies the whole hunk and the item reads "Copy Hunk Patch". This scenario is temporary: #392 MODIFIES this requirement when `HunkSelection.apply` lands.
#### Scenario: A file that is not UTF-8
- **WHEN** the selection is in a file whose `isLossless` is false
- **THEN** Copy Patch is unavailable with the reason "Not UTF-8: the patch can't be copied exactly", while Lines, Old side and New side copy the lossy text.
#### Scenario: Nothing selected
- **WHEN** no line is selected
- **THEN** every copy command is disabled.

Checks. CI: `DiffCopyTests` (Docker: unified and split selections, CRLF, BOM, no-newline marker, old and new side of a rename, and a lossy file whose Copy Patch is unavailable with the reason while the three text kinds work) and `DiffTableViewTests` (the pasteboard through the injected effects). Mac: copy each kind and paste it into the editor and into a terminal running `git apply --check`.

### Requirement: Backgrounds cover the row
The backgrounds of added, removed, emphasised and selected lines SHALL cover the full width of the row in both modes, including when unified mode scrolls sideways.
#### Scenario: Scrolled sideways
- **WHEN** a unified diff has a line longer than the viewport and is scrolled right
- **THEN** every added or removed row's background reaches both edges of the viewport.
#### Scenario: Short lines
- **WHEN** a line is shorter than the viewport
- **THEN** its background still reaches the right edge.

Checks. CI: none (pixels). Mac: `diff-unified` and `diff-split` snapshots, and a long line scrolled sideways.

### Requirement: Every row has an accessibility label
Each row SHALL report a label that names what it is, on the table's row element and not on a view inside it, and the table SHALL report its role, its row count and its selected rows.
#### Scenario: Lines
- **WHEN** a line is an added line numbered 4
- **THEN** its label starts "Line 4 added:" followed by its text; removed lines say "removed", and context lines say "Line N:" with their new number.
#### Scenario: Other rows
- **WHEN** a file header, a hunk header or a gap is read
- **THEN** the labels say the file with its status and counts, the hunk's position among its file's hunks with its old and new line ranges ("no old lines", "old line 9" or "old lines 9 to 11") and its counts of added and removed lines ("Hunk 2 of 5, old lines 9 to 11, new lines 9 to 11, 1 added, 1 removed"), and "Show N unchanged lines" (a button).
#### Scenario: Split rows and long text
- **WHEN** a split row has a removed and an added line, or a line is longer than 200 characters
- **THEN** the label has both lines ("no line" for an empty side), and text over 200 characters is cut with "…".
#### Scenario: One element per row
- **WHEN** VoiceOver walks a diff
- **THEN** each row is one element, and the only element inside a row is a gap's button.
#### Scenario: Selected rows
- **WHEN** the line selection changes, or assistive technology sets the table's selected rows
- **THEN** the table's selected rows follow the selection (a split row counts when either side is selected), the matching selection change is applied, and `selectedRowsChanged` is posted.

Checks. CI: `DiffRowLabelsTests` (Docker) and `DiffTableViewTests` (labels on the live row views). Mac: VoiceOver reads a diff row by row.

### Requirement: A collapsed file costs nothing
A file the owner marks collapsed SHALL show only its header row, and SHALL NOT load its whole-file sides or its syntax. Whole-file sides SHALL be loaded for a file when its rows are first shown and it is not collapsed, one file at a time, and attaching them SHALL change only that file.
#### Scenario: Collapsed
- **WHEN** a file is collapsed
- **THEN** the table has its header row and no more of its rows, and the sides provider is not called for it.
#### Scenario: Expanded later
- **WHEN** a collapsed file is expanded
- **THEN** its rows appear, its sides are requested once, and its syntax colours are added when they arrive without moving the other files' rows.
#### Scenario: One file
- **WHEN** a diff has a single file
- **THEN** it behaves as before: the patch is shown first and the colours and expandable gaps follow once its sides load.

Checks. CI: `DiffTableViewTests` and a `DiffRowsTests` case for `collapsedFiles`; `ParsedDiffTests` unchanged. Mac: collapse and expand files of a large diff and watch the process log for git calls.

### Requirement: The engine meets its budgets
For a diff of 10,000 wrapped rows the engine SHALL, on the maintainer's Mac in a Release build, build its model off the main thread in at most 30 ms, show the first rows in at most 100 ms, scroll with no frame over 16 ms, and show the visible rows after a width change in at most 50 ms. CI runners report the numbers and do not fail on them.
#### Scenario: The harness
- **WHEN** `scripts/diff-bench.sh` runs
- **THEN** it writes one JSON line per scenario (model, first paint, scroll, resize with wrapping on) to `build/perf/`, compares them with `docs/perf/diff-baseline.jsonl`, and the delivery report carries the numbers. It is a final check on the maintainer's Mac and does not gate the merge.

Checks. CI: `DiffEngineBenchmarks` runs a small workload and asserts the answers (row count, heights sum equals the table's document height). Mac: `scripts/diff-bench.sh` against the budgets.

### Requirement: The three diff views use the engine without changing what they offer
A file's diff tab, Compare with Disk and the Settings comparison SHALL draw through the engine, keep their controls, their initializer and their display-mode choice, and show the same content, colours, line numbers, status text and "no newline" marker as before.
#### Scenario: Same content
- **WHEN** the `diff-unified`, `diff-split`, `compare-disk-unified` and `compare-disk-split` fixtures are drawn
- **THEN** the re-recorded images show the same rows with the same gutter, marker, padding and colours as the old images, differing only in text anti-aliasing and in backgrounds that now reach the row's right edge. Wrapped split lines break at cluster boundaries instead of word boundaries, so a long split line can break in a different place.
#### Scenario: Messages
- **WHEN** the patch has no files, or the first parse is still running
- **THEN** the view shows the patch text as a message, or a progress indicator, as before.
#### Scenario: Syntax and emphasis
- **WHEN** the whole files arrive
- **THEN** syntax colours and word emphasis appear on the rows already shown, with the same colours as before.

Checks. CI: `ViewSnapshotTests` (re-recorded), `ParsedDiffTests`, `DiffHighlighterTests`, `EditorSyntaxTests`. Mac: compare the old and new snapshot images, and open a diff from Changes, a commit, Compare with Disk and the Settings comparison.

### Requirement: VoiceOver can move through a diff by file, change and changed line
The table SHALL offer three VoiceOver rotors, Files, Changes and Changed Lines, whose items are the table's own row elements: the file headers, the hunk headers of hunks with an added or removed line, and the rows that contain an added or removed line. Each item's label SHALL name its file ("a.txt, hunk 2 of 5, …"). A rotor SHALL step from the current row to the next or previous of its kind, from the first or last when no row is current, and SHALL report nothing only at its real end: a file whose changes the table does not hold (collapsed, or its patch not read yet) SHALL be one stand-in item with the file's line counts, when known. Landing on an item SHALL select its target (a hunk's changed lines, a changed line, a file's first change; a stand-in shows its header and clears the selection) without moving VoiceOver's cursor a second time. The rotor's filter text SHALL keep the items whose label contains it.
#### Scenario: Next change
- **WHEN** VoiceOver is on a line of the first hunk and asks the Changes rotor for the next item
- **THEN** it gets the second hunk's header row, scrolled into view, with that hunk's label.
#### Scenario: Off-screen rows
- **WHEN** the next item is a row that is not on screen
- **THEN** its row is made and scrolled into view and is the item.
#### Scenario: The end
- **WHEN** the current row is the last of its kind in the last file and the search goes forward
- **THEN** there is no item.
#### Scenario: A rotor move selects
- **WHEN** VoiceOver moves to the third hunk with the Changes rotor
- **THEN** the selection is that hunk's changed lines, so Stage and Discard act on it, and no focus notification is posted.
#### Scenario: A collapsed file
- **WHEN** the next file is collapsed and the Changes rotor steps into it
- **THEN** the item reads "src/b.txt, collapsed, 3 added, 1 removed", landing on it shows its header and clears the line selection (so stage and discard keys act on nothing), and the file stays collapsed, and the next search continues past it.
#### Scenario: A file not read yet
- **WHEN** the next file's patch has not been read
- **THEN** the item reads "src/b.txt, changes not loaded yet, 3 added, 1 removed" (without the counts when unknown), landing on it asks for the patch, and the next search continues into its hunks once they are in the table.
#### Scenario: Listing the rotor
- **WHEN** VoiceOver searches a rotor once per item to list them
- **THEN** the diff is not scrolled, the selection does not change and no patch is read until the turn ends, and only the last search of a turn lands.
#### Scenario: Context-only hunks
- **WHEN** a hunk has only context lines (after context was expanded)
- **THEN** it is not an item of the Changes rotor.
#### Scenario: Split
- **WHEN** a split row has an added line on one side and nothing on the other
- **THEN** it is an item of the Changed Lines rotor.
#### Scenario: A filter
- **WHEN** the Changed Lines rotor is searched with the text "retry"
- **THEN** only the changed rows whose label contains it are items.

### Requirement: A header row offers its actions to assistive technology
The file header row and the hunk header row SHALL offer as VoiceOver custom actions the actions their buttons have, named for the target ("Stage Hunk", "Unstage File", "Discard Hunk", "Add Note" on a hunk), omitting those the diff's actions refuse at that moment, and performing one SHALL be the same call as pressing its button. A file header in the review SHALL also offer a viewed action, named for what it will do ("Mark as viewed" or "Mark as not viewed"), which is not a Git action and is offered only where the host has viewed state.
#### Scenario: A hunk
- **WHEN** VoiceOver asks the actions of a hunk header in a review of the unstaged scope
- **THEN** the actions are the available ones of Stage Hunk, Unstage Hunk, Discard Hunk and Add Note, and performing Stage Hunk stages that hunk, announces it and can be undone, as a click does.
#### Scenario: A file
- **WHEN** VoiceOver asks the actions of a file header in the review
- **THEN** they are the available ones of Stage File, Unstage File and Discard File, and "Mark as viewed" ("Mark as not viewed" on a viewed file); there is no Add Note, as a note refuses a whole file.
#### Scenario: Discard
- **WHEN** Discard Hunk is chosen from the actions menu
- **THEN** it applies at once and can be undone; Discard File asks first, as the button does.
#### Scenario: No actions on other rows
- **WHEN** VoiceOver asks the actions of a line or a gap
- **THEN** a line has the table's actions on the selected lines and a gap has none beyond its button.
#### Scenario: A view with no actions
- **WHEN** the diff is a file tab or a commit
- **THEN** its header rows have no custom actions, and no viewed action.

### Requirement: The VoiceOver cursor follows the review's own movement
When a person moves the review's selection to a hunk or a file, by a key or a command, and VoiceOver is running, the table SHALL tell VoiceOver the row is the focused element. It SHALL NOT do so for a move the review makes by itself, for a move VoiceOver made through a rotor or an action, nor when VoiceOver is off.
#### Scenario: Next change
- **WHEN** VoiceOver is on and the next-change key is pressed
- **THEN** VoiceOver's cursor is on the next hunk's header and reads it.
#### Scenario: A refresh
- **WHEN** the diff refreshes and the review restores its selection
- **THEN** VoiceOver's cursor is not moved.
#### Scenario: VoiceOver's own move
- **WHEN** VoiceOver moves with a rotor or runs an action
- **THEN** nothing is posted, so the move does not echo.
#### Scenario: VoiceOver off
- **WHEN** VoiceOver is not running
- **THEN** nothing is posted.

### Requirement: The review's file list reads as one thing per file
Each row of the review's file list SHALL be one accessibility element that says the file's name, its directory, its state, its counts and whether it is viewed, with an extra action to mark it viewed or not; its default action still selects the file and scrolls to it.
#### Scenario: A modified file
- **WHEN** VoiceOver reads the row of src/a.txt, modified, with 3 added and 1 removed lines, not viewed
- **THEN** it reads "a.txt in src, modified, 3 added, 1 removed, not viewed" and offers "Mark as viewed".
