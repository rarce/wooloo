## MODIFIED Requirements

### Requirement: The changes ruler is accessible
The editor's changes ruler SHALL have an accessibility value that lists the changes when there are at most ten ("5 changes: lines 12–18 modified, line 30 added, …"), says "m changes; the first at line n" when there are more, and "No changes" when there are none, and SHALL have one accessibility child per marker, a button labelled with the change's position and kind, whose press does what clicking the marker does: scrolls the change to the middle of the editor and opens its peek, with the focus when it is a VoiceOver press and without it for a mouse click.
#### Scenario: Few changes
- **WHEN** the ruler has one change, a modified line 12
- **THEN** its value is "1 change: line 12 modified".
#### Scenario: Five changes
- **WHEN** the ruler has five changes
- **THEN** the value lists the five with their lines and kinds.
#### Scenario: Many changes
- **WHEN** the ruler has 38 changes and the first is at line 12
- **THEN** the value is "38 changes; the first at line 12", and there are 38 children.
#### Scenario: Pressing a marker
- **WHEN** VoiceOver presses the child of the third marker
- **THEN** the editor scrolls to that change, as clicking the marker does, and its peek opens.
