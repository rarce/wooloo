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
- **THEN** show each role's state (its terminal's, else the board's declared state) and task, roles that need the owner first, and provide access to the full board.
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
