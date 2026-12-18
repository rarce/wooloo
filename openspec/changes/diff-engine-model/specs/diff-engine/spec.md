## ADDED Requirements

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
#### Scenario: Not UTF-8
- **WHEN** a patch contains bytes that are not valid UTF-8
- **THEN** the model parses it with replacement characters in the text and reports `isLossless == false`.

Checks. CI: `DiffModelTests` (CRLF, BOM, no newline, round trip, lossy flag) and the unchanged `ParsedDiffTests` and `DiffHighlighterTests`. Mac: none.

### Requirement: Stable ids and anchors
Rows SHALL have ids that are the same for the same patch and that survive a refresh in which other parts of the diff change, and a line SHALL be nameable by an anchor that can be found again in a newer diff.
#### Scenario: Same patch, same ids
- **WHEN** the same patch is parsed and built into rows twice
- **THEN** every row has the same id both times, in any display mode.
#### Scenario: A hunk is added above
- **WHEN** a hunk appears above a hunk of the same file and the lower hunk's text is unchanged
- **THEN** the lower hunk and its lines keep their ids.
#### Scenario: Two hunks that begin alike
- **WHEN** two hunks of a file have the same function context and the same first changed line
- **THEN** their ids differ, in file order.
#### Scenario: An anchor after an edit
- **WHEN** lines are added above an anchored line and the line's text is unchanged
- **THEN** the anchor resolves to that line at its new number; with the line removed it resolves to nothing; with the text repeated nearby it resolves to the one whose preceding lines match.

Checks. CI: `DiffRowsTests` and `DiffModelTests`. Mac: none.

### Requirement: The row builder takes its inputs explicitly
The rows of a diff SHALL be built from the parsed diff, the display mode and explicit inputs for expansion, options and the hunk-header format, and with the default inputs SHALL be the rows the view shows today.
#### Scenario: Default inputs
- **WHEN** rows are built with the default `DiffExpansion`, `DiffOptions` and header formatter
- **THEN** they match the rows `ParsedDiff.rows(_:expanded:)` returned before, for unified and split, with and without the whole files.
#### Scenario: Revealing part of a gap
- **WHEN** the expansion reveals 20 lines from the top of a 50-line gap
- **THEN** those 20 lines appear as context rows and a gap row says 30 remain; revealing all of them leaves no gap row.
#### Scenario: Hunk header formatting
- **WHEN** a formatter returns a title for a hunk
- **THEN** the hunk's row carries that title and the raw header stays on the hunk.
#### Scenario: Whitespace ignored
- **WHEN** `DiffOptions.ignoresWhitespace` is true
- **THEN** `gitArguments` contains `-w` and `allowsHunkActions` is false; with the defaults `gitArguments` is empty and the diff commands are the ones used before.

Checks. CI: `DiffRowsTests`. Mac: the diff snapshots do not change.

### Requirement: Line selection
A pure selection over built rows SHALL cover lines of one file, extend by range, and report the selected lines and the hunks they touch.
#### Scenario: Click, shift-click and arrows
- **WHEN** a line is selected and another is shift-clicked, or the selection is extended by one line with the arrow keys
- **THEN** every line between them is selected, hunk and file headers and gaps are skipped, and a range across hunks selects the lines of each.
#### Scenario: Another file
- **WHEN** a selection is extended onto a line of another file
- **THEN** the selection stays where it was.
#### Scenario: Rows that change
- **WHEN** rows are rebuilt after a refresh
- **THEN** the selection is mapped by line id and anchor, and lines that no longer exist are dropped.

Checks. CI: `DiffSelectionTests`. Mac: none until #388 wires the gestures.

### Requirement: A diff that can't be shown says why
Wooloo SHALL NOT show an empty diff for a file whose patch is not valid UTF-8.
#### Scenario: A Latin-1 file
- **WHEN** a changed file's patch contains invalid UTF-8
- **THEN** its Changes tab shows a message naming the file and saying it isn't UTF-8 text, not "No text diff available", and the same holds for the file in a commit.
#### Scenario: A valid patch
- **WHEN** a patch is valid UTF-8
- **THEN** it is shown unchanged.

Checks. CI: `WorkspaceFilesDiffTests` with a sandbox repository holding a file of Latin-1 bytes (working tree and a commit). Mac: open such a file from Changes.

### Requirement: Renames from status
The diff of a change whose status says it was renamed SHALL name both paths.
#### Scenario: A staged rename
- **WHEN** a file was renamed with `git mv` and opened from Changes
- **THEN** the diff shows a rename from the old path, with the content changes if there are any, not an addition.
#### Scenario: A move git has not staged
- **WHEN** a file was moved in the working tree without staging
- **THEN** the changes show a deletion and an untracked file, as before.

Checks. CI: `WorkspaceFilesDiffTests` with a sandbox repository (rename with and without edits; an unstaged move). Mac: rename a file with `git mv` and open it from Changes.

### Requirement: Diff reads take no optional locks
Every command that reads a diff SHALL run with `GIT_OPTIONAL_LOCKS=0`, locally and on an SSH machine.
#### Scenario: Local
- **WHEN** a diff, its whole-file sides or its line counts are read
- **THEN** git is started with `GIT_OPTIONAL_LOCKS=0` and a held `index.lock` does not make the read fail or wait.
#### Scenario: SSH
- **WHEN** the same reads run on an SSH machine
- **THEN** the remote command is `env GIT_TERMINAL_PROMPT=0 GIT_OPTIONAL_LOCKS=0 git …`.

Checks. CI: `WorkspaceFilesDiffTests` (local read with `index.lock` present; the command text sent through the fake `ssh`). Mac: none.

### Requirement: Review commands exist and stay out of the way
The Review menu and the command palette SHALL list the review commands, all unavailable unless a review view has the keyboard, and the commands SHALL have no shortcut yet.
#### Scenario: No review view
- **WHEN** no review view is registered
- **THEN** every Review menu item is disabled and `reviewActions` is empty.
#### Scenario: A registered view
- **WHEN** a view registers a handler and says which commands apply
- **THEN** those items are enabled, and choosing one runs the handler once; unregistering by a view that is not the current owner changes nothing.
#### Scenario: The document kind
- **WHEN** a session lists a document of kind `review`
- **THEN** it round-trips through the session's encoding, and nothing in the app opens one.

Checks. CI: `ReviewCommandTests` (availability, target ownership, palette entries, kind coding). Mac: the Review menu is in the menu bar with disabled items; no key behaves differently, including in a terminal.

### Requirement: The model has no UI dependencies
The diff model, row builder, anchors, selection, actions, options and review command files SHALL import only Foundation.
#### Scenario: Compiled without AppKit
- **WHEN** those files and their tests are built in a Swift package that has only Foundation
- **THEN** they compile and the tests pass.

Checks. CI: macOS CI builds everything; a scratch check in `swift:6.2` Docker builds the Foundation-only files before the PR is opened. Mac: none.

### Requirement: No visible change
The diff views SHALL look and behave as before.
#### Scenario: Snapshots
- **WHEN** the `diff-unified`, `diff-split`, `compare-disk-unified`, `compare-disk-split` and `explorer-changes` snapshots are compared
- **THEN** they match the saved images.
#### Scenario: Settings comparison and Compare with Disk
- **WHEN** Compare with Disk or the Settings conflict comparison is opened
- **THEN** it shows the same diff, in both display modes.

Checks. CI: the snapshot tests run locally only, so the lead's Mac run covers them; `ParsedDiffTests`, `DiffHighlighterTests` and `WorkspaceDocumentStoreTests` run in CI. Mac: open a changed file, a commit's file, Compare with Disk and Settings' comparison in unified and split, and compare them with a build of the epic's base.
