## MODIFIED Requirements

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
