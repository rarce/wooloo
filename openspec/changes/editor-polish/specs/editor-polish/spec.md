## ADDED Requirements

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
The editor SHALL outline the bracket at the cursor and its pair (`bracketPairHighlight: .bordered`), and SHALL NOT with more than 8 selections.
#### Scenario: One cursor and nine
- **WHEN** there is one selection, then nine
- **THEN** the pair is outlined with one, and not with nine.

### Requirement: Indentation is detected for each file and used only for new text
The editor SHALL detect the indentation of a file when it is loaded or reloaded from disk (tabs, or the width of spaces) from its first 200 lines, and use it for the indentation it inserts (Tab, Return's auto-indent, Indent and Outdent) in that file. When the file has no indented line the setting of the status bar applies. It SHALL NOT convert the file's existing text, change the setting, or detect again while the person types.
#### Scenario: A file indented with two spaces
- **WHEN** a file whose indented lines use two spaces is opened while the setting is four spaces
- **THEN** Tab inserts two, the status bar says "Spaces: 2", and the file is not modified.
#### Scenario: A file indented with tabs
- **WHEN** a file whose indented lines begin with tabs is opened
- **THEN** it indents with tabs, and the status bar says "Tabs".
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
⌘F, ⌘⌥F, ⌘G and ⇧⌘G SHALL stay enabled in a Git or commit diff tab, and SHALL show a transient notice there, "Find works in Review", with an "Open in Review" button, that disappears after five seconds, on Esc, or when the tab loses the keyboard, and that is announced to VoiceOver. The tab SHALL show nothing of the kind otherwise.
#### Scenario: ⌘F in a diff
- **WHEN** a diff tab has the keyboard and the person presses ⌘F
- **THEN** the notice "Find works in Review · Open in Review" appears at the top of the tab and is announced, and it goes away after five seconds or on Esc; "Open in Review" opens the worktree's Review tab on that file.
#### Scenario: A diff that is only read
- **WHEN** a diff tab is shown and no Find key was pressed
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
