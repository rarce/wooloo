# crew-panels Specification

## Purpose
Help people configure the selected local Space’s crew and follow its reported work alongside the terminal.

## Requirements

### Requirement: Space crew navigation
Wooloo SHALL provide Agents and Crew tabs and preserve the existing Agents controls.
#### Scenario: Set up a Space
- **WHEN** a local Core Space has no manifest
- **THEN** Crew offers an editable preset, writing only on explicit creation.

### Requirement: Declared work in the Crew tab
Wooloo SHALL present the selected crew's urgent decisions above its roles in the Crew tab, each role with its status mark and the board's current task.
#### Scenario: Read current work
- **WHEN** the board contains sessions
- **THEN** show each role's terminal state and the board's task, roles whose live terminal needs the owner first, a role without a terminal as not running with the board's declaration as text, and provide access to the full board.
#### Scenario: The board can't be used
- **WHEN** the board can't be read, or is not ready
- **THEN** say so in one line with a retry and a way to open the board, keeping the last valid read, dated.
#### Scenario: Act on what the crew shows
- **WHEN** the user clicks a role or a decision
- **THEN** open the role's terminal, or the board writer's terminal for a decision, and open the board when there is no such terminal.
#### Scenario: Switch Space
- **WHEN** the selected Space changes
- **THEN** discard previous context data and pending results.

### Requirement: Review startup
Wooloo SHALL present the team startup plan separately from role editing and require a current plan before execution.
#### Scenario: Preview a saved configuration
- **WHEN** the user requests a startup preview
- **THEN** present the planned role actions before enabling Start.

### Requirement: Crew commands
Wooloo SHALL offer Manage Crew…, Crew Board… and Bring Crew Up… in the Space menu and the command palette, and in the roster's “⋯” menu, for the selected local herdr-core Space with a folder. None adds a keyboard shortcut.
#### Scenario: No crew Space
- **WHEN** the selection is not a local herdr-core Space with a folder, the connection is down, or a crew sheet or the board is already open
- **THEN** the commands are off, and asking for one anyway is refused out loud.
#### Scenario: Locked layout
- **WHEN** wooloo can't read the herdr-core layout and has locked it
- **THEN** Bring Crew Up…, which opens a terminal tab, is off with the layout's explanation as its tooltip and refuses with a beep, while Manage Crew… and Crew Board…, which only open sheets, stay available.

### Requirement: Role names and saving
Wooloo SHALL require every role to have a name no other role has, and keep Save off until the definition can be saved.
#### Scenario: A name is empty or taken
- **WHEN** a role's name is empty, or another role already has it, ignoring case and surrounding spaces
- **THEN** the role's row is marked, with the reason as its tooltip and its VoiceOver label, the reason shows under the name field, and Save Changes or Create Crew is disabled with the reason beside it.
#### Scenario: Save with the keyboard
- **WHEN** the crew sheet can be edited and ⌘S is pressed
- **THEN** the key is taken by the sheet: it saves when there is something to save and nothing blocks it, and otherwise only beeps, never reaching the document behind the sheet.

### Requirement: Read-only crews
Wooloo SHALL say why it can't edit or start a crew it does not support.
#### Scenario: A crew wooloo can't edit
- **WHEN** the manifest has roles of another agent than Claude, a tree topology, or memory that is not JSON
- **THEN** the sheet names those roles, that topology or that memory as the reason, shows the definition read only, offers no way to start it, and points to the herdr-crew command-line tool, installed separately.

### Requirement: Terminals named by role
Wooloo SHALL name a crew's terminals by the role they run, never by core address.
#### Scenario: Open a role's terminal
- **WHEN** a menu or the Start plan offers to open a role's terminal
- **THEN** it reads “Open dev Terminal”, numbered only when the role has several, and messages about a new terminal say it is in this Space without giving its address.

### Requirement: Terminals from the board
Wooloo SHALL open a role's terminal from the full board.
#### Scenario: Act on the board
- **WHEN** the user chooses a role's heading, or a decision, in the board
- **THEN** wooloo focuses the role's terminal, or the board writer's terminal for a decision, and the board closes; when no such terminal runs it says so instead.

### Requirement: Crew sheets follow window appearance
The Crew management sheet and the Crew Board SHALL use the window's active theme and interface text size.

#### Scenario: Open Crew with a light theme and large text
- **WHEN** the window uses a light theme and the interface text size is 17 pt
- **THEN** both Crew sheets use that text size and the light theme's readable warning and error colors.

### Requirement: Resizable Crew management sheet

The Crew management sheet SHALL offer a visible drag control that resizes the sheet without reducing its content below 700 × 480 points. The Instructions editor SHALL grow vertically with the sheet and retain the draft instructions.

#### Scenario: Resize while editing role instructions

- **WHEN** a user enters instructions in a Crew role and drags the sheet control outward
- **THEN** the sheet and Instructions editor grow together
- **AND** an inward drag is clamped to the minimum sheet dimensions
- **AND** the draft instructions stay in the editor

### Requirement: Accessible Crew startup cancellation
While Crew is starting, wooloo SHALL expose the progress status and an independent Cancel button to accessibility clients.

#### Scenario: Cancel while the helper is running
- **WHEN** the user activates Cancel during a Crew start
- **THEN** wooloo cancels the running start and reports its stopped state in the Crew sidebar.

### Requirement: One Crew engine
Wooloo SHALL read, edit, plan and start crews with its own engine only, and SHALL NOT bundle or run the herdr-crew helper.
#### Scenario: Bring a crew up
- **WHEN** the user chooses Bring Crew Up… for a crew wooloo can edit
- **THEN** wooloo shows the same startup plan as Start Crew…, and for a Space without a crew it shows its setup assistant, never a terminal running herdr-crew.
#### Scenario: Copies from earlier versions
- **WHEN** Application Support holds helper copies an earlier version installed
- **THEN** wooloo leaves them in place.
