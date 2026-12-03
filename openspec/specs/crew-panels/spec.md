# crew-panels Specification

## Purpose
Help people configure the selected local Space’s crew and follow its reported work alongside the terminal.

## Requirements

### Requirement: Space crew navigation
Wooloo SHALL provide Agents and Crew tabs and preserve the existing Agents controls.
#### Scenario: Set up a Space
- **WHEN** a local Core Space has no manifest
- **THEN** Crew offers an editable preset, writing only on explicit creation.

### Requirement: Declared work in the inspector
Wooloo SHALL present a collapsible Crew Status section between Explorer and GitHub with urgent decisions and current tasks from the selected crew.
#### Scenario: Read current work
- **WHEN** the board contains sessions
- **THEN** show up to three declared states and tasks and provide access to the full board.
#### Scenario: Switch Space
- **WHEN** the selected Space changes
- **THEN** discard previous context data and pending results.

### Requirement: Review startup
Wooloo SHALL present the team startup plan separately from role editing and require a current plan before execution.
#### Scenario: Preview a saved configuration
- **WHEN** the user requests a startup preview
- **THEN** present the planned role actions before enabling Start or Recover.
