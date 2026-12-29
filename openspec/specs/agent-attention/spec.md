# agent-attention Specification

## Purpose

What makes an agent need the person, on both backends, and how the sidebar, the Space's bell, the keys and the alerts say it.

## Requirements

### Requirement: An agent needs you when any of its status records is blocked
wooloo SHALL show an agent as needing the person (`blocked`) when the root OSC 7501 record of its herdr-core terminal is
`blocked`, or when a child record is `blocked` and there is no root or the root is `working`. A child record that is
`blocked` while the root is `idle` or `done` SHALL NOT count. A root `error` SHALL stay `error`. A terminal with a blocked child and no root SHALL have an agent
row.

#### Scenario: A question on the root record
- **WHEN** the root record says `blocked`
- **THEN** the agent needs you, whatever `herdr.seen` and the turn say.

#### Scenario: A question on a child record
- **WHEN** the root says `working` and a child record says `blocked`
- **THEN** the agent needs you, with that record's message and kind.

#### Scenario: A startup dialog
- **WHEN** a terminal has no root record and a blocked child record
- **THEN** it has an agent row that needs you.

#### Scenario: A leftover record
- **WHEN** the root says `idle` or `done` and a child record still says `blocked`
- **THEN** the agent does not need you.

#### Scenario: An error is not a question
- **WHEN** the root says `error` and a child record is blocked
- **THEN** the agent shows `error`.

### Requirement: A status wooloo does not know is not read as finished
Only `idle` and `done` SHALL be read through `herdr.seen` and the turn. A state word wooloo does not know SHALL be kept as it
came, and `blocked`, `working` and `error` SHALL never become `idle` or `done`.

#### Scenario: Every combination of seen and turn
- **WHEN** a report is `blocked`, `working` or `error`, with any turn and any `herdr.seen`
- **THEN** the state is the report's.

### Requirement: A malformed record does not lose the terminal
A status or a child record of a core terminal that cannot be decoded SHALL be dropped, and the terminal, its pane and its
other records SHALL remain.

#### Scenario: A bad record
- **WHEN** one record of `records` has a state that is not a string
- **THEN** the terminal is listed, the other records count, the bad one does not, and a trace in the log names the terminal and the record (at most once a minute for each).

### Requirement: A blocked agent's row says what it waits for
The detail of a blocked agent SHALL be its program's message; without one, "Waiting for your answer" for a `question`,
"Waiting for permission" for a `permission` and "Waiting for you to sign in" for an `auth` kind.

#### Scenario: A message wins
- **WHEN** a blocked record has a message and a kind
- **THEN** the row shows the message.

### Requirement: One rule says who needs you
The Space's bell, the "needs you" counter of the AGENTS header and the next-waiting key SHALL count the same agents: those that are
`blocked`, root or child. `error` SHALL keep its urgent dot and SHALL NOT be counted.

#### Scenario: The counts agree
- **WHEN** a Space has one blocked agent, one agent with an error and one that is working
- **THEN** its bell counts one, the counter of the AGENTS header says one, and the next-waiting key goes to it.

### Requirement: A question that was waiting when the connection started is marked
When the first snapshot of a connection shows an agent already `blocked`, wooloo SHALL mark it as needing you without a
sound, toast or Dock bounce, unless the pane is the one being watched in the active app.

#### Scenario: Reconnecting during a question
- **WHEN** a connection starts while an agent is blocked
- **THEN** its Space shows the request mark and no alert is raised; answering or viewing it clears the mark as an alert's is.

#### Scenario: A stale finished mark
- **WHEN** a finished mark nobody saw is on an agent that is blocked when the connection comes back
- **THEN** the mark becomes the request mark.

#### Scenario: Reconnecting after viewing it
- **WHEN** the person viewed the blocked agent, the connection was lost and came back, and the agent is still blocked
- **THEN** it is not marked again; once it stops being blocked it is forgotten, and a new question marks as usual.

### Requirement: Nothing is typed into a question

The crew's messages and its launch check SHALL treat an agent as asking the person by the one needs-you rule, so text is never typed into a dialog a subagent holds open; herdr-core sessions SHALL reach the alert path (sound, toast, badge) as TUI sessions do.

#### Scenario: A subagent asks
- **WHEN** a role's root works and a child record is blocked
- **THEN** a crew message to it is refused as blocked and its launch reports it as waiting.

#### Scenario: A core session's question
- **WHEN** an agent on a herdr-core session starts to ask
- **THEN** it marks its Space and plays the alert as a TUI agent's question does.
