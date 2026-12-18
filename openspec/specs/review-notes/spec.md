# review-notes Specification

## Purpose
Turn the person's remarks on a diff into text an agent can read, and deliver it to a running agent pane without sending anything the person has not checked.

## Requirements

### Requirement: Notes carry no terminal controls
Wooloo SHALL remove every C0 and C1 control character, DEL included, from a review note before it is pasted or copied, except line feed and tab, SHALL treat carriage return, carriage return plus line feed and NEL as one line feed, and SHALL show bidirectional control characters as visible escapes.
#### Scenario: A quotation that tries to end the paste
- **WHEN** a note quotes a line that contains `ESC[201~`
- **THEN** the pasted text has no ESC, so the sequence cannot end the paste, and the characters after it are text.
#### Scenario: A terminator split around its own removal
- **WHEN** a note contains `ESC[2` followed by `ESC[201~` followed by `01~`
- **THEN** no ESC is left and no terminator can form.
#### Scenario: Line breaks and tabs
- **WHEN** a note has line feeds, tabs, carriage returns, CRLF pairs and NEL
- **THEN** tabs and line feeds are kept and every carriage return, CRLF or NEL becomes one line feed.
#### Scenario: Other controls
- **WHEN** a note has NUL, BEL, DEL or a C1 control such as U+009B
- **THEN** they are removed and the text around them is unchanged.
#### Scenario: Bidirectional controls
- **WHEN** a note quotes a line with U+202E or another bidirectional control
- **THEN** it appears as the text `\u{202E}`, so the quotation cannot hide what it says.

### Requirement: Notes go only to a live agent
Wooloo SHALL paste a review note only into a pane Herdr reports as a live agent that is not waiting for an answer, and only if the note is not larger than 64 KiB.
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
#### Scenario: A note that is too large
- **WHEN** the sanitised note is larger than 64 KiB
- **THEN** wooloo sends nothing, selects nothing and copies the note, and says it is too long to paste.
#### Scenario: The agent changes while waiting
- **WHEN** after the wait the pane is no longer a live agent, is blocked, or is no longer the pane shown
- **THEN** wooloo sends nothing and copies the note.

### Requirement: A line break needs a bracketed paste
Wooloo SHALL deliver a note with a line break only when the paste will be bracketed, and a single-line note whenever it is delivered at all.
#### Scenario: A single line
- **WHEN** the note has no line break
- **THEN** it is delivered on classic Herdr and on herdr-core.
#### Scenario: Multiple lines on herdr-core
- **WHEN** the pane's terminal mode 2004 is on
- **THEN** the note is delivered as one bracketed paste.
- **WHEN** the mode is off or not yet known
- **THEN** wooloo sends nothing and copies the note, and says "Multi-line notes need bracketed paste".
#### Scenario: Multiple lines on classic Herdr
- **WHEN** Herdr reports the pane's agent as claude, codex or pi
- **THEN** the note is delivered.
- **WHEN** it reports any other agent, or none
- **THEN** wooloo sends nothing and copies the note, and says "Multi-line notes need bracketed paste".

### Requirement: Notes are pasted into a pane that is shown, in the call that accepts them
Wooloo SHALL select the target pane's Space, tab and pane, wait until a live terminal surface shows that pane, and then paste through the client endpoint without Enter, only if the paste can be written in that call.
#### Scenario: A pane in another tab or Space
- **WHEN** the agent's pane is not in the selected tab
- **THEN** wooloo selects its Space, tab and pane first, and pastes only once its surface shows the pane.
#### Scenario: The surface does not come
- **WHEN** no live surface shows the pane within three seconds
- **THEN** wooloo sends nothing and copies the note.
#### Scenario: The endpoint is not available
- **WHEN** the client endpoint is down or drops before the paste
- **THEN** wooloo does not send the note as JSON text or typed keys, and copies the note.
#### Scenario: The window loses focus between the wait and the paste
- **WHEN** the window is inactive or the terminal panel is hidden when the paste would be written
- **THEN** wooloo sends nothing, queues nothing for later, and copies the note.
#### Scenario: Typed input is still waiting
- **WHEN** keys the person typed are still waiting to be sent to the pane
- **THEN** wooloo does not send the note ahead of them: it waits for them within the same three seconds, pastes after them if they go, and copies the note if they are still waiting when the time runs out.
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

### Requirement: The result is worded as a paste, not a delivery
Wooloo SHALL tell the person that a note was pasted, not that it was delivered, because it knows the connection took the paste and not that the program drew it.
#### Scenario: A note was pasted
- **WHEN** the paste was accepted
- **THEN** the message reads "Pasted into <agent>'s input; check it before sending", with the agent's name, and says nothing about delivery or sending.
#### Scenario: A note was not pasted
- **WHEN** the note went to the clipboard
- **THEN** the message gives the reason and says the note was copied to the clipboard.
