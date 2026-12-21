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
"Needs you" or "Ready to review" sections. A counter "Needs you · N" with a button SHALL go to the first waiting agent
in the list, and a line above the list SHALL say how many waiting and finished agents the Space filter or the Herdr
view hides.

#### Scenario: Waiting agents
- **WHEN** two agents of a list of five ask something
- **THEN** both stay where the tabs put them, with the blocked dot and their question, and the counter says 2.

### Requirement: The keys walk the list order

Next Agent Needing You (⌥⌘J) and Next Finished Agent (⇧⌥⌘J) SHALL go to the agent after the current one among the blocked
(or the finished) agents in the order of the list, wrapping around, and to the first when the current agent is not one.

#### Scenario: Wrapping
- **WHEN** the agents in list order are a (blocked), b (working), c (blocked) and the current pane is c
- **THEN** ⌥⌘J goes to a.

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
