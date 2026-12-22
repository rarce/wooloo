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
Show or hide the Outline, Inline Git Blame, Toggle Line Comment (⌘/), Indent (⌘]) and Outdent (⌘[) SHALL be commands of the palette and of the menu bar (the first two in View, the other three in Edit), with the shortcuts they already have. The two toggles are available while a source editor is shown; Toggle Line Comment, Indent and Outdent only while the editor's text view has the keyboard (the editor decides, as for Go Back), and Toggle Line Comment only in a language that has comments: otherwise it is disabled in the Edit menu and not listed in the palette. Toggle Line Comment SHALL toggle every selection, not only the first, deciding once for all of them: when every selected line is commented the comments are removed, otherwise every one is commented; a line two selections share changes once.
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
#### Scenario: The keyboard is elsewhere
- **WHEN** the editor is shown but a terminal pane, the explorer or a field has the keyboard
- **THEN** Toggle Line Comment, Indent and Outdent are disabled in the menu and the palette lists them as unavailable, so their keys go to what has the focus.
#### Scenario: A language without comments
- **WHEN** the file's syntax has no comment syntax (JSON)
- **THEN** Toggle Line Comment is disabled in the Edit menu and the palette does not list it, and the "…" menu has nothing for it.
#### Scenario: A blank line with range comments
- **WHEN** Toggle Line Comment runs with range marks (`<!-- -->`) on a blank line, and on a selection of lines where only some are blank
- **THEN** the blank line alone becomes one insertion, `<!--  -->`, with the cursor between the marks; and in the mixed selection the blank line is skipped and the others are wrapped, as with line marks.
#### Scenario: Whitespace is one set
- **WHEN** a line begins or ends with a no-break space
- **THEN** it counts as whitespace on both sides: the mark goes after the leading one and the closing mark before the trailing one.

### Requirement: Brackets are outlined, with a limit
The editor SHALL outline the bracket at the cursor and its pair (`bracketPairHighlight: .bordered`) in the theme's accent colour at 55 % opacity, and SHALL NOT with more than 8 selections.
#### Scenario: One cursor and nine
- **WHEN** there is one selection, then nine
- **THEN** the pair is outlined with one, and not with nine.
#### Scenario: The colour
- **WHEN** the pair is outlined in a theme
- **THEN** the outline is that theme's accent at 55 % opacity, so it follows the theme.

### Requirement: Indentation is detected for each file and used only for new text
The editor SHALL detect the indentation of a file when it is loaded or reloaded from disk (tabs, or the width of spaces) from its first 200 lines or 64 Ki UTF-16 units, whichever comes first (a file of one huge line is not scanned), and use it for the indentation it inserts (Tab, Return's auto-indent, Indent and Outdent) in that file. When the file has fewer than two indented lines, or tabs do not win and none of its space-indented lines gives a step of 2 to 8, the setting of the status bar applies. It SHALL NOT convert the file's existing text, change the setting, or detect again while the person types. Choosing an indentation in the menu SHALL be a choice for that document only: it wins over the detection and the setting, changes no setting, and a document with a choice is not detected again when it reloads. "Use as Default for Other Files" in the same menu sets the setting, which the documents with neither a detection nor a choice follow, and is how the setting is changed.
#### Scenario: A file indented with two spaces
- **WHEN** a file whose indented lines use two spaces is opened while the setting is four spaces
- **THEN** Tab inserts two, the status bar says "Spaces: 2", and the file is not modified.
#### Scenario: A file indented with tabs
- **WHEN** a file whose indented lines begin with tabs is opened
- **THEN** it indents with tabs, and the status bar says "Tabs".
#### Scenario: Choosing overrides the detection
- **WHEN** a file detected as two spaces is open and the person picks "Tabs" in the indentation menu
- **THEN** that document indents with tabs from then on and reloading the file from disk does not detect again, while other documents and the setting are unchanged; "Use as Default for Other Files" would make Tabs the setting.
#### Scenario: How the width is read
- **WHEN** lines are measured
- **THEN** each indented line's step is its distance from the previous non-blank line (a line with no indentation counts as 0), lines that begin with `*` after their indentation are ignored, only steps of 2 to 8 count, the most frequent step wins (the smaller on a tie), and tabs or spaces is the majority of the indented lines.
#### Scenario: Nothing to detect
- **WHEN** a file has fewer than two indented lines (or tabs do not win and no step of 2 to 8 was counted)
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
Find (⌘F, ⌘⌥F, ⌘G, ⇧⌘G) SHALL stay available in a Git or commit diff tab, and its action there SHALL be one path for the menu, the palette and the key: it shows a transient notice in that tab, "Find works in Review", with an "Open in Review" button (absent in a commit tab, which has no Review entry; its notice reads "A commit's diff cannot be searched here"), announced to VoiceOver, that disappears after five seconds, on Esc (caught with a key monitor while the notice is shown, since the diff table has the keyboard), or when the tab loses the keyboard. A diff tab SHALL show nothing of the kind otherwise.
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
The editor's scroll view SHALL hide a scroller that has nothing to scroll (`autohidesScrollers`), and when both legacy scrollers show it SHALL hide the square the system draws where they meet (`CornerlessScrollView`), so the theme's background shows there and no gray corner square is drawn in the editor snapshots (#480 N6). It SHALL NOT change the scroller style, which is the person's setting ("Always show scroll bars"). Compare in the changed-on-disk banner and in the overwrite strip SHALL be the prominent button, drawn as the theme's accent fill with a black or white label that reads on it at 4.5:1 (`DocumentProminentButtonStyle`), so that it stands out whether or not its window is the key window: the system's `.borderedProminent` turns gray in an inactive window (#480 N7).
#### Scenario: The corner
- **WHEN** a source file is shown with both scrollers visible
- **THEN** the lower right of the text area has no square, the theme's background shows there.
#### Scenario: Compare in an inactive window
- **WHEN** the changed-on-disk banner is shown in a window that is not the key window
- **THEN** Compare is filled with the theme's accent and the other buttons are not.

### Requirement: The marks and the peek follow the design rules
The note marks of the margin and the popover of a change SHALL be drawn with the theme's colours and the type scale (`typography.caption`, `typography.tiny`, `typography.emphasis`, `typography.body`), never with a system accent or a system text style, and never in a weight above semibold: the title of the peek is semibold (the system's `.headline` is bold on macOS). The popovers of the editor (the peek, the notes popover, the syntax picker) SHALL follow the same rule. A popover's own window does not inherit the editor's environment, so the editor SHALL hand the peek its theme and scale.
#### Scenario: A note mark
- **WHEN** a line has several notes
- **THEN** its mark is the theme's accent, its glyph is `typography.caption` and its digit `typography.tiny` in semibold.

### Requirement: The current find match reads in every theme
The current match of a find in the editor SHALL be drawn with the ground's own shade moved away from the text (darker in a dark theme, lighter in a light one) and an outline in the theme's peach, so that every token colour of the theme, the comments included, keeps at least the contrast it has on the plain ground, and the text and the comments at least 4.5:1, in every bundled theme (#480 N14). The other matches keep their translucent yellow.
#### Scenario: A match in a comment
- **WHEN** the current match is inside a comment
- **THEN** the comment text reads at 4.5:1 or more against the match's fill, and the outline tells it from the other matches.

### Requirement: The replace chevron and the page style toggle say what they do
The replace chevron of the find bar SHALL have an accessibility label ("Show or hide replace", its help without the shortcut) and a value ("Expanded" or "Collapsed"); the Markdown preview's page style toggle SHALL have the label "Document Page Style", a help text and a value ("On" or "Off").

### Requirement: Status bar controls look pressable
The editor's status bar SHALL fill a button or menu with a rounded, low-contrast background while the pointer is over it, a little stronger while it is pressed, and SHALL show the pointing-hand cursor over it; a disabled control SHALL show neither. The cursor SHALL NOT stay changed after the pointer leaves or the control disappears. The fill SHALL NOT change the bar's layout, the order in which it gives items up, or any item's accessibility label.
#### Scenario: Hover
- **WHEN** the pointer is over "Mark Viewed", a note count, the cursor position or the syntax menu
- **THEN** the control has a fill and the pointing-hand cursor.
#### Scenario: Disabled
- **WHEN** the pointer is over a disabled control
- **THEN** there is no fill and the cursor is unchanged.
#### Scenario: The control goes away under the pointer
- **WHEN** the control under the pointer disappears (a notice closes)
- **THEN** the cursor is the arrow again.
#### Scenario: A narrow bar
- **WHEN** the bar is narrow
- **THEN** items give way in the same order as before and none grows because of the fill.

### Requirement: The app explains changes on disk, Keep Mine, viewed marks and their keys
Wooloo SHALL offer, in its Help menu and the command palette, "Editor and Review Help", which opens a sheet in the window with the topics *Changed on disk*, *Keep Mine*, *Viewed marks* and *Keys*, each a few sentences in the words the app uses. The keys it tells SHALL come from the commands' own shortcuts (`EditorCommand.shortcut`, `ReviewCommand.shortcut`) and never be written in the text, and it SHALL tell at least ⌥⌘V, ⌃⌘↓/↑, ⌥⌘P, ⌃⌘⌫ and ⌥⌘N. The banner of a file that changed on disk under unsaved edits SHALL have an icon-only Help button (tooltip "Editor and Review Help", accessibility label "Help") on the message's own line and not among its actions, which opens the sheet at *Keep Mine*, and the sheet SHALL close with a Done button and Esc, and the strips above the text that say a file changed on disk and that saving will overwrite the disk version (#479) SHALL each have the same icon-only Help button, which opens the sheet at *Changed on disk* and at *Keep Mine*, while the viewed item SHALL name the Help item in its tooltip.
#### Scenario: From the Help menu
- **WHEN** the person chooses Help › Editor and Review Help
- **THEN** a sheet opens with the four topics, which they can read with the keyboard and close with Esc.
#### Scenario: From the banner
- **WHEN** the person presses Help in the banner of a file that changed on disk under unsaved edits
- **THEN** the sheet opens at Keep Mine, which says what Compare, Discard Mine and Reload and Keep Mine do, that the banner comes back if the file changes again, and that the message's Reload… discards their edits.
#### Scenario: A deleted file
- **WHEN** the banner says the file was deleted on disk
- **THEN** it has no Help button, because the help it opens explains a file that changed under unsaved edits.
#### Scenario: Another sheet is shown
- **WHEN** Settings or Connections is shown
- **THEN** Editor and Review Help is unavailable in the menu and the palette, and choosing it by any other way does nothing, so its flag is never left set behind another sheet.
#### Scenario: The banner at 360 pt
- **WHEN** the banner is shown in an editor 360 pt wide
- **THEN** it has the same number of rows as it has without the Help button, because the button sits on the message's line and not among the actions; between about 387 and 415 pt it keeps its one row of buttons, and at most the side-by-side layout gives way to the one below slightly wider.
#### Scenario: What the text says matches the rules
- **WHEN** the topics are read
- **THEN** the notice goes away on close, on closing View Changes (unless a newer reload came meanwhile), on marking the file viewed, on a save, on the file returning to the text seen, or on closing the tab; a ring stays until the caret is put in the change and scrolling past does not count; the status item toggles the mark and goes nowhere while ⌥⌘V only marks and goes to the next file that is not viewed; and any change to the file after it was marked clears the mark, the person's own once saved included.
#### Scenario: The keys follow the commands
- **WHEN** a command's shortcut changes
- **THEN** the help shows the new key, and a test fails if the text holds a key of its own or a token that names no command.
#### Scenario: Not at a narrow width
- **WHEN** the status bar is narrow
- **THEN** it has no new control: only the viewed item carries a tooltip that names the Help item, since the notices are strips with a Help button of their own.
#### Scenario: One name for each button
- **WHEN** the banner, the status items and the help text name "View Changes", "Keep Mine", "Discard Mine and Reload", "Compare" or "Mark Viewed"
- **THEN** all take it from `EditorHelp.Names`, so a rename changes both sides.
