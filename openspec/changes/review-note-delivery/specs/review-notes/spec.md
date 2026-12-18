## ADDED Requirements

### Requirement: Notes carry no terminal controls
Wooloo SHALL remove every C0 and C1 control character, DEL included, from a review note before it is pasted or copied, except line feed and tab, and SHALL treat carriage return and carriage return plus line feed as one line feed.
#### Scenario: A quotation that tries to end the paste
- **WHEN** a note quotes a line that contains `ESC[201~`
- **THEN** the pasted text has no ESC, so the sequence cannot end the paste, and the characters after it are text.
#### Scenario: A terminator split around its own removal
- **WHEN** a note contains `ESC[2` followed by `ESC[201~` followed by `01~`
- **THEN** no ESC is left and no terminator can form.
#### Scenario: Line breaks and tabs
- **WHEN** a note has line feeds, tabs, carriage returns and CRLF pairs
- **THEN** tabs and line feeds are kept and every carriage return or CRLF becomes one line feed.
#### Scenario: Other controls
- **WHEN** a note has NUL, BEL, DEL or a C1 control such as U+009B
- **THEN** they are removed and the text around them is unchanged.

### Requirement: Notes go only to a live agent
Wooloo SHALL paste a review note only into a pane Herdr reports as a live agent that is not waiting for an answer.
#### Scenario: A live agent
- **WHEN** the target pane has an agent entry in the snapshot and its status is not blocked
- **THEN** wooloo delivers the note to that pane.
#### Scenario: A shell pane
- **WHEN** the target pane has no agent entry
- **THEN** wooloo sends nothing to it and copies the sanitised note to the clipboard.
#### Scenario: An agent waiting for an answer
- **WHEN** the agent's status is blocked
- **THEN** wooloo sends nothing and copies the note, and says the agent is waiting for an answer.
#### Scenario: A pane that is gone
- **WHEN** the target pane is no longer in the snapshot, or there is no target
- **THEN** wooloo sends nothing and copies the note.

### Requirement: Notes are pasted into a pane that is shown
Wooloo SHALL select the target pane's Space, tab and pane, wait until a live terminal surface shows that pane, and then paste through the client endpoint without Enter.
#### Scenario: A pane in another tab or Space
- **WHEN** the agent's pane is not in the selected tab
- **THEN** wooloo selects its Space, tab and pane first, and pastes only once its surface shows the pane.
#### Scenario: The surface does not come
- **WHEN** no live surface shows the pane within three seconds
- **THEN** wooloo sends nothing and copies the note.
#### Scenario: The endpoint is not available
- **WHEN** the client endpoint is down or drops before the paste
- **THEN** wooloo does not send the note as JSON text or typed keys, and copies the note.
#### Scenario: Nothing is submitted
- **WHEN** a note is delivered
- **THEN** exactly one paste event is sent to the pane, with no Enter, key or text event, and the agent's unsent draft is left in place.

### Requirement: The clipboard is only a fallback
Wooloo SHALL write to the clipboard only when it does not paste a note, and SHALL say why.
#### Scenario: A note was pasted
- **WHEN** the paste was accepted
- **THEN** the clipboard keeps what the person had.
#### Scenario: A note was not pasted
- **WHEN** the note is not delivered for any reason above
- **THEN** the clipboard holds the sanitised note and the caller is told the reason.
