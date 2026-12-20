# editor-polish Specification

## Purpose
The closed polish list of the editor (the critique's F10 to F18 and five text behaviours): what each control says, which commands are in the menus, and how text commands behave over several selections and different line endings.

## Requirements

### Requirement: Inline blame says what an uncommitted line is
Inline Git Blame SHALL say "Not committed" for a line that is not committed, and SHALL take its font size from the type scale (`typography`), as the rest of the editor's chrome does.
#### Scenario: An uncommitted line
- **WHEN** the cursor is on a line that is not committed
- **THEN** the annotation reads "Not committed", with the same text as its tooltip and its accessibility label, in the scale's small size.

### Requirement: The editor's toggles and text commands are in the menus and the palette
Show or hide the Outline, Inline Git Blame, Toggle Line Comment (⌘/), Indent (⌘]) and Outdent (⌘[) SHALL be commands of the palette and of the menu bar (the first two in View, the other three in Edit), with the shortcuts they already have, available only while a source editor is shown. Toggle Line Comment SHALL toggle every selection, not only the first, deciding once for all of them: when every selected line is commented the comments are removed, otherwise every one is commented; a line two selections share changes once.
#### Scenario: The palette and the menus
- **WHEN** the palette is opened with a source file shown, and the View and Edit menus are listed
- **THEN** Toggle Outline, Toggle Inline Git Blame, Toggle Line Comment, Indent and Outdent are in them, each once, with ⌘/, ⌘], ⌘[ on the last three, and none has another command's keys.
#### Scenario: Comments with several selections
- **WHEN** three cursors are on lines 2, 5 and 9 of a Swift file and Toggle Line Comment runs
- **THEN** the three lines gain "// " in one undo step, and running it again removes them.
#### Scenario: A mixed selection
- **WHEN** one of two selected lines is already commented
- **THEN** both end up commented.
#### Scenario: Not a source editor
- **WHEN** a diff, a preview or a terminal is shown
- **THEN** the five commands are not available.

### Requirement: Brackets are outlined, with a limit
The editor SHALL outline the bracket at the cursor and its pair (`bracketPairHighlight: .bordered`) in the theme's accent colour at 55 % opacity, and SHALL NOT with more than 8 selections.
#### Scenario: One cursor and nine
- **WHEN** there is one selection, then nine
- **THEN** the pair is outlined with one, and not with nine.
#### Scenario: The colour
- **WHEN** the pair is outlined in a theme
- **THEN** the outline is that theme's accent at 55 % opacity, so it follows the theme.

### Requirement: Indentation is detected for each file and used only for new text
The editor SHALL detect the indentation of a file when it is loaded or reloaded from disk (tabs, or the width of spaces) from its first 200 lines, and use it for the indentation it inserts (Tab, Return's auto-indent, Indent and Outdent) in that file. When the file has no indented line the setting of the status bar applies. It SHALL NOT convert the file's existing text, change the setting, or detect again while the person types. Choosing an indentation in the menu SHALL override the detection for that document (and sets the global setting, as it does today), and a document whose indentation was chosen is not detected again when it reloads.
#### Scenario: A file indented with two spaces
- **WHEN** a file whose indented lines use two spaces is opened while the setting is four spaces
- **THEN** Tab inserts two, the status bar says "Spaces: 2", and the file is not modified.
#### Scenario: A file indented with tabs
- **WHEN** a file whose indented lines begin with tabs is opened
- **THEN** it indents with tabs, and the status bar says "Tabs".
#### Scenario: Choosing overrides the detection
- **WHEN** a file detected as two spaces is open and the person picks "Tabs" in the indentation menu
- **THEN** that document indents with tabs from then on, the setting is Tabs for the other documents, and reloading the file from disk does not detect again.
#### Scenario: How the width is read
- **WHEN** lines are measured
- **THEN** each indented line's step is its distance from the previous non-blank line (a line with no indentation counts as 0), lines that begin with `*` after their indentation are ignored, only steps of 2 to 8 count, the most frequent step wins (the smaller on a tie), and tabs or spaces is the majority of the indented lines.
#### Scenario: Nothing to detect
- **WHEN** a file has no indented line
- **THEN** the person's setting applies.

### Requirement: Return in a CRLF file keeps the line endings
Return, and the commands of the editor that insert a line break, SHALL insert the file's own line ending, and Toggle Line Comment, Indent and Outdent SHALL leave every line ending as it is.
#### Scenario: Return in CRLF
- **WHEN** Return is pressed in a file whose lines end in CRLF
- **THEN** a CRLF is inserted and the file has no bare LF.
#### Scenario: A comment in CRLF
- **WHEN** Toggle Line Comment runs on lines of a CRLF file
- **THEN** only the comment marks change.

### Requirement: Find in a diff says where to search
Find (⌘F, ⌘⌥F, ⌘G, ⇧⌘G) SHALL stay available in a Git or commit diff tab, and its action there SHALL be one path for the menu, the palette and the key: it shows a transient notice in that tab, "Find works in Review", with an "Open in Review" button (absent in a commit tab, which has no Review entry; its notice reads "A commit's diff cannot be searched here"), announced to VoiceOver, that disappears after five seconds, on Esc, or when the tab loses the keyboard. A diff tab SHALL show nothing of the kind otherwise.
#### Scenario: ⌘F in a diff
- **WHEN** a diff tab has the keyboard and the person presses ⌘F, or chooses Find in the menu or the palette
- **THEN** the notice "Find works in Review · Open in Review" appears at the top of the tab and is announced, and it goes away after five seconds or on Esc; "Open in Review" opens the worktree's Review tab on that file.
#### Scenario: A diff that is only read
- **WHEN** a diff tab is shown and no Find command ran
- **THEN** it has no extra line.

### Requirement: The number of matches is announced
When the number of matches of Find changes after the person typed or moved, it SHALL be announced to VoiceOver ("3 of 12 matches", "No matches").
#### Scenario: Typing a query
- **WHEN** the query gets 12 matches, the first current
- **THEN** "1 of 12 matches" is announced, and "No matches" when there are none.

### Requirement: Labels say what the control does
The status bar's wrap toggle SHALL read "Wrap", the syntax picker SHALL read "Swift (detected)" while it follows the file (and the chosen syntax when the person chose one), and the find bar's Select All Matches SHALL use an icon that is not a text cursor.
#### Scenario: Labels
- **WHEN** a Swift file is open
- **THEN** the picker reads "Swift (detected)" and the wrap toggle "Wrap".

### Requirement: Tabs, Quick Open and Go to Line follow the scale
The icons of document tabs SHALL be secondary and accent-colored only on the selected tab, Quick Open SHALL mark matches in semibold, and Go to Line's title SHALL use `typography.heading`.
#### Scenario: Tab icons
- **WHEN** two document tabs are open and one is selected
- **THEN** only the selected one's icon is accent-colored.

### Requirement: No dead ends for a binary file over SSH or a notebook that cannot change
A binary file on an SSH machine SHALL offer Copy Path, and a notebook edit that fails SHALL say why in plain words with the reason, never a bare error description.
#### Scenario: Binary over SSH
- **WHEN** a binary file of an SSH machine is opened
- **THEN** the view offers Copy Path, which copies its absolute path there.
#### Scenario: A notebook that cannot be edited
- **WHEN** a notebook cell edit is refused
- **THEN** the alert reads "The notebook was not changed. <reason>" and not the raw error.

### Requirement: The corner square is gone and Compare is prominent
The editor SHALL show no gray square at the corner of its scroll view, and Compare in the changed-on-disk banner SHALL be the prominent button. Both are checked on a Mac.
#### Scenario: The corner
- **WHEN** a source file is shown
- **THEN** the lower right of the text area has no square.
