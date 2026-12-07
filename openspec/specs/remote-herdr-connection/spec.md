# remote-herdr-connection Specification

## Purpose
TBD - created by archiving change remote-ssh-latency. Update Purpose after archive.

## Requirements

### Requirement: Herdr traffic has its own SSH connection
For a Herdr session on an SSH host, wooloo SHALL carry the terminal stream, the event stream, JSON requests and the herdr-core stream over one compressed SSH connection. That connection SHALL be separate from the connection used for file, Git and host-statistics commands.

#### Scenario: File work does not delay terminal output
- **WHEN** a large Git or file command is running on the host
- **THEN** terminal output and events of that host's Herdr session do not travel on the same SSH connection as that command

#### Scenario: Closing file work keeps Herdr connected
- **WHEN** the connection used for files and Git closes
- **THEN** the Herdr session's streams stay connected

### Requirement: Requests reuse long-lived remote channels
A one-shot JSON request to a remote Herdr session SHALL be answered over an already-open remote channel when one is idle. The request SHALL NOT open a new SSH channel or search the host for Herdr again.

#### Scenario: Steady-state request
- **WHEN** a reusable channel is idle and the window requests a snapshot
- **THEN** the request is answered over that channel in about one network round trip, without a new SSH channel

#### Scenario: Concurrent requests
- **WHEN** more requests are in flight than there are idle reusable channels
- **THEN** each extra request is sent over a channel of its own and does not wait for another request to finish

### Requirement: Answers and failures are preserved
wooloo SHALL deliver Herdr's answer to each request unchanged, including error answers. A request that has been sent SHALL NOT be sent again.

#### Scenario: Herdr reports an error
- **WHEN** Herdr answers a request with an error
- **THEN** the window receives that error answer as Herdr sent it

#### Scenario: Channel fails before sending
- **WHEN** a reusable channel has stopped before a request is written to it
- **THEN** the request is sent over a channel of its own and answered

#### Scenario: Channel fails after sending
- **WHEN** a reusable channel stops, or gives no answer within 10 seconds, after a request was written to it
- **THEN** the request fails as a closed connection, is not resent, and the channel is replaced for later requests

### Requirement: Streams keep dedicated channels
An event subscription and the terminal stream SHALL each keep a channel of their own for as long as they are open.

#### Scenario: Event subscription
- **WHEN** the window subscribes to Herdr's events
- **THEN** the subscription uses a channel that no request shares

### Requirement: Disconnecting stops every channel
When the window leaves a remote session, wooloo SHALL stop every channel it opened for that session, including idle reusable ones. Herdr's server and its terminals on the host SHALL keep running.

#### Scenario: Switching away from a host
- **WHEN** the window switches from a remote session to another session
- **THEN** no request channel for the old session remains, and the remote Herdr server keeps running
