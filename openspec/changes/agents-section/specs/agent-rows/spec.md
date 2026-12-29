## ADDED Requirements

### Requirement: A row says the task, the state and the question
An agent's row SHALL lead with the name someone gave the agent followed by its task, else with its task, else with its
program. Its second line SHALL say the state in words, then the program and the tab when the Space has several. The words
SHALL be Working, Needs you, Done, Idle and Error, unless the backend has its own label for the state.

#### Scenario: An agent asks
- **WHEN** an agent with a known task is blocked
- **THEN** its row keeps the task, says "Needs you" and shows the question on up to two lines.

#### Scenario: Nothing is known but the program
- **WHEN** an agent has neither a name nor a task
- **THEN** the program is its title, and is not repeated.

### Requirement: The time in a state is the one that was seen
A row SHALL say how long its agent has been in its state, from the first minute, only when wooloo saw the change. A
finished agent SHALL keep its time once seen.

#### Scenario: Already so
- **WHEN** a connection opens with an agent already working, or an agent changed while the connection was lost
- **THEN** its row shows the state without a time.
