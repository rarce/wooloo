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
The Review menu and the command palette SHALL list every command the epic plans, all unavailable until the issue that implements them, and the commands SHALL have no shortcut yet.
#### Scenario: The list
- **WHEN** the menu and palette are built
- **THEN** they hold: Open Review Changes and Review Worktree…; the scopes Unstaged, Staged, All and Branch; next and previous change and file; stage and next, unstage and next, discard; stage, unstage and discard file and stage all viewed; mark viewed and next file; add note, send notes and show notes; expand and collapse context, expand and collapse all files; unified or split, wrap lines and ignore whitespace; open at line; the copy commands (lines, old side, new side, patch); find in review; refresh; Commit….
#### Scenario: No review view
- **WHEN** no review view is registered
- **THEN** every Review menu item is disabled and `reviewActions` is empty.
#### Scenario: A registered view
- **WHEN** a view registers a handler and says which commands apply
- **THEN** those items are enabled, and choosing one runs the handler once; unregistering by a view that is not the current owner changes nothing.

Checks. CI: `ReviewCommandTests` (the full list, availability, target ownership, palette entries). Mac: the Review menu is in the menu bar with disabled items; no key behaves differently, including in a terminal.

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
