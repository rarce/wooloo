## MODIFIED Requirements

### Requirement: Declared work in the Crew tab
Wooloo SHALL list the crew's roles in the Crew tab, in the order of the manifest, each with its terminal's state in words
beside its name, then the board's current task and, while its terminal asks, the question. The urgent decisions SHALL be
in the Board tab, and above the roles only while there is no Board tab. Neither tab SHALL carry a count.
#### Scenario: Read current work
- **WHEN** the board contains sessions
- **THEN** show each role's terminal state and the board's task, and a role without a terminal as not running with the board's declaration as text.
#### Scenario: Little room
- **WHEN** a role's name, machine, state and time don't fit in the sidebar
- **THEN** drop the time, then the machine's name, before the role's name is cut.
#### Scenario: The board can't be used
- **WHEN** the board can't be read, or is not ready
- **THEN** say so with a retry and a way to open the board, keeping the last valid read, dated.
#### Scenario: Act on what the crew shows
- **WHEN** the user clicks a role or a decision
- **THEN** open the role's terminal, or the board writer's terminal for a decision, and open the board when there is no such terminal.
#### Scenario: Switch Space
- **WHEN** the selected Space changes
- **THEN** discard previous context data and pending results.

### Requirement: Crew commands
Wooloo SHALL offer Manage Crew…, Crew Board… and Bring Crew Up… in the Space menu and the command palette, and in the “⋯” menu of the AGENTS header on the Crew tab, for the selected local herdr-core Space with a folder. None adds a keyboard shortcut.
#### Scenario: No crew Space
- **WHEN** the selection is not a local herdr-core Space with a folder, the connection is down, or a crew sheet or the board is already open
- **THEN** the commands are off, and asking for one anyway is refused out loud.
#### Scenario: Locked layout
- **WHEN** wooloo can't read the herdr-core layout and has locked it
- **THEN** Bring Crew Up…, which opens a terminal tab, is off with the layout's explanation as its tooltip and refuses with a beep, while Manage Crew… and Crew Board…, which only open sheets, stay available.
