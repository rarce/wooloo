## ADDED Requirements

### Requirement: A question of Claude that Herdr does not notice still needs you
On the Herdr TUI, when Herdr reports a Claude agent `idle` or `done` while Claude's question form is open on its pane, wooloo
SHALL show the agent, its pane, tab and Space as blocked, everywhere they are shown and counted, until the form closes. It
SHALL NOT change Herdr's configuration or detection rules, and SHALL NOT read the screen of an agent that works or that Herdr
already reports as blocked.

#### Scenario: A multiple-choice question
- **WHEN** Claude asks a multiple-choice question and Herdr says `done`
- **THEN** the agent needs you, with one alert that says it needs input and none that says it finished.

#### Scenario: A session with a name
- **WHEN** a session started with `claude -n` asks anything with the question form
- **THEN** the agent needs you.

#### Scenario: Closed without an answer
- **WHEN** the person closes the form with Esc, which Herdr does not report
- **THEN** the agent stops needing you within about two seconds.

#### Scenario: Something that looks like a question
- **WHEN** a finished turn quotes the form, a draft contains its text, or a menu the person opened ends with the same keys
- **THEN** wooloo leaves the agent as Herdr reports it.

#### Scenario: The screen cannot be read
- **WHEN** a read fails
- **THEN** the agent stays as it was last known, and the pane is read again some seconds later.

### Requirement: Another question alerts again
When a blocked agent goes on being blocked with a question that is known to be another one, because its words or its kind are
not the same, wooloo SHALL alert as for a new question. A repeated snapshot, a report that says less, and a reconnection
SHALL NOT alert.

#### Scenario: Two questions in one turn
- **WHEN** the person answers a question and the next one comes with no other state between them
- **THEN** the second one alerts too.

#### Scenario: The same question again
- **WHEN** the same question is reported again, or without its words
- **THEN** nothing alerts.

#### Scenario: Another question during a lost connection
- **WHEN** the connection comes back, the agent is blocked in the same turn, and its question is not the one the person saw
- **THEN** it is marked, silently.
