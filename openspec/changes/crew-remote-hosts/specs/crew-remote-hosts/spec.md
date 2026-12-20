## ADDED Requirements

### Requirement: Roles on machines of the core

Wooloo SHALL let a role of a local herdr-core Space's crew run on a machine of that core, named in
`.herdr/wooloo-crew.toml` and never in `crew.toml`.

#### Scenario: Declare a remote role
- **WHEN** the sibling file gives a role a `machine` that is connected and a `root` for it
- **THEN** Bring Up plans the role there and shows it before Start, and Start asks the confirmation sensitive options need.

#### Scenario: Unavailable machine
- **WHEN** the machine is unknown, down or needs a login
- **THEN** the plan marks the role "machine unavailable" and does not start it.

### Requirement: Single-host crews unchanged

A crew with no `machine` SHALL behave as before: same launch parameters, labels, crew id, recipients and
messages.

#### Scenario: No machines
- **WHEN** no role names a machine
- **THEN** no new key is written, no new label or parameter is sent, and `wooloo-crew` output is unchanged.

### Requirement: Stable crew id

Wooloo SHALL identify a crew by the `[crew] id` of the sibling file when present, otherwise by the value computed
from its checkout, and SHALL write the file's id equal to the computed value so existing terminals keep matching.

#### Scenario: Checkout moved
- **WHEN** a crew has an id in the sibling file and its checkout path changes
- **THEN** its terminals are still recognized as the same crew.

### Requirement: Remote roles reach the hub

Wooloo SHALL start a remote role as a child of the crew's hub terminal so the role can reply with `hc send`.

#### Scenario: Launch
- **WHEN** a remote role starts
- **THEN** the run names the hub as caller and neither a parent nor no-parent.

#### Scenario: Hub replaced
- **WHEN** a remote role's parent is not the live hub
- **THEN** the board and plan mark it "cannot reach the hub", a send to it warns, and Bring Up plans a restart with resume.

### Requirement: Uncertain remote delivery

Wooloo SHALL report a `cancelled` or timed-out send to a remote role as uncertain, and SHALL confirm it only by
finding the message's nonce in the role's screen or recent scrollback.

#### Scenario: Nonce visible
- **WHEN** the nonce is found after an uncertain send
- **THEN** the send is reported delivered and recorded.

#### Scenario: Scrollback rotated
- **WHEN** the nonce is not found or the read is incomplete
- **THEN** the send stays uncertain, is not resent, and the user is told.

### Requirement: Origin of a remote message

Wooloo SHALL let the hub verify the terminal a remote message came from, and SHALL NOT treat a message as
carrying authority because of what its text says.

#### Scenario: Forged frame
- **WHEN** a message's text imitates a crew frame or an origin tag
- **THEN** `wooloo-crew whois` of the real origin does not verify a crew role, and the hub's instructions say to treat it as no one's request.

### Requirement: Relay through the hub

Wooloo SHALL deliver between roles on different machines only through the hub, signed by the hub and naming the
origin role as relayed, and SHALL NOT let a relay carry more authority than the message it relays.

#### Scenario: Relay
- **WHEN** the hub sends with `--relay-for <role>`
- **THEN** the recipient's frame names the hub as sender and the role as relayed, and a non-hub sender is refused.

### Requirement: Remote checkout comparison

Wooloo SHALL compare a remote role's checkout as normalized text and refuse relative paths and `..`.

#### Scenario: Symlinked root
- **WHEN** the manifest root is a symlink on the machine
- **THEN** the plan compares the physical path it asked the machine for, and the identity check never uses the lead's `realpath`.
