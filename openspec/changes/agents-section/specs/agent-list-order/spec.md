## ADDED Requirements

### Requirement: A group per Space
The list SHALL show the Space's name once above its agents, and pinned agents in a "Pinned" group whose rows name their
Space. Groups SHALL NOT change the order. A list that a sort reorders SHALL have no groups, and its rows SHALL name their
Space; a list filtered to one Space SHALL have none either.

#### Scenario: A view sorts by state
- **WHEN** a Herdr view with a `sort` is followed
- **THEN** the list is flat, in that order, and each row names its Space.

## MODIFIED Requirements

### Requirement: Counters stand for the sections
The header of the AGENTS section SHALL count, in each of its tabs, the agents of the connection that wait for the person
and those that finished and were not seen. A counter SHALL NOT show at zero. Its button SHALL do what ⌥⌘J (or ⇧⌥⌘J) does.
When the Space filter or the Herdr view hides some of them, a line above the list SHALL say "N waiting hidden" (and "N
done hidden"), and SHALL NOT show when nothing is hidden.

#### Scenario: Crew or Board is shown
- **WHEN** Crew or Board takes the place of the list and an agent waits
- **THEN** the counter shows, and its button opens the next waiting agent.

#### Scenario: Every waiting agent is filtered out
- **WHEN** the Space filter hides every waiting agent
- **THEN** the counter still counts them, the line says "N waiting hidden", and the button and ⌥⌘J reach them.
