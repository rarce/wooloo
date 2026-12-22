## ADDED Requirements

### Requirement: The agent list keeps the order of the tabs

The sidebar's agent list SHALL be one list in the order of the tabs: the Spaces in their order, within a Space its tabs in
their order, within a tab its panes in their order. A change of an agent's state SHALL NOT move its row.

#### Scenario: A state changes
- **WHEN** an agent goes from working to blocked, to done, to idle or back
- **THEN** its row stays between the same neighbours.

#### Scenario: Unknown place
- **WHEN** an agent's Space or tab is not in the session
- **THEN** it is listed after the agents whose place is known, in the order it came.

### Requirement: The state is shown, not sorted

A blocked or finished agent SHALL still show its dot, its detail and its request or done mark. The list SHALL have no
"Needs you" or "Ready to review" sections.

#### Scenario: Waiting agents
- **WHEN** two agents of a list of five ask something
- **THEN** both stay where the tabs put them, with the blocked dot and their question.

### Requirement: Counters stand for the sections

A counter "Needs you · N" SHALL show when the list is hidden by Crew or Board, or when any waiting row of the list is not
fully in view (not only the first); its button SHALL go to the first waiting row that is not in view, or to the first
waiting row when the list is hidden. N SHALL be the waiting agents of the list, after the filters. A counter "Ready · N"
SHALL do the same for the finished agents (with ⇧⌥⌘J), less prominent. A counter SHALL NOT show for agents the Space
filter or the Herdr view hides: a line above the list SHALL say "N waiting hidden" (and "N ready hidden"), and SHALL NOT
show when nothing is hidden.

#### Scenario: A waiting row out of view
- **WHEN** the list has two waiting rows, the first in view and the second scrolled out
- **THEN** "Needs you · 2" shows and its button goes to the second.

#### Scenario: The list is hidden
- **WHEN** Crew or Board takes the place of the list and an agent waits
- **THEN** "Needs you · N" shows, and its button goes to the first waiting agent.

#### Scenario: Every waiting agent is filtered out
- **WHEN** the Space filter or the Herdr view hides every waiting agent
- **THEN** no counter shows, the line says "N waiting hidden", and ⌥⌘J still reaches them.

#### Scenario: A finished row out of view
- **WHEN** a finished row is scrolled out of view
- **THEN** "Ready · N" shows and its button goes to the first finished row that is not in view.

#### Scenario: Nothing is hidden
- **WHEN** no agent is hidden by a filter
- **THEN** the hidden line does not show.

### Requirement: The keys walk the tab order

Next Agent Needing You (⌥⌘J) and Next Finished Agent (⇧⌥⌘J) SHALL walk the blocked (or the finished) agents in tab order,
pins first, over every agent of the connection, whatever the Space filter, the Herdr view's filter, its `sort` or
`ui.agent_panel_sort`; they go to the agent after the current one, wrapping around, and to the first when the current agent is
not one.

#### Scenario: Wrapping
- **WHEN** the agents in tab order are a (blocked), b (working), c (blocked) and the current pane is c
- **THEN** ⌥⌘J goes to a.

#### Scenario: A view sorted by state
- **WHEN** a Herdr view sorts by `state_change_seq` and hides an agent that is blocked
- **THEN** ⌥⌘J still walks in tab order and reaches the hidden agent.

### Requirement: What the person chose stays

Pinned agents SHALL be listed first, each group in the order of the tabs. A Herdr agent view that has a `sort` SHALL sort
as it says, and its filter SHALL apply. A person who set `ui.agent_panel_sort = "priority"` in their Herdr config SHALL
keep that order for a view without a `sort`.

#### Scenario: A pin
- **WHEN** the third agent is pinned
- **THEN** it is first, and the others follow in the order of the tabs.

#### Scenario: A view's sort
- **WHEN** a Herdr view sorts by `state_change_seq` descending
- **THEN** the list follows it, not the tabs.

### Requirement: The Crew roster follows the manifest

The Crew roster SHALL list the roles in the order of the manifest, whatever their states.

#### Scenario: A role asks
- **WHEN** the second role of the manifest is blocked
- **THEN** it stays second, with its blocked dot.
