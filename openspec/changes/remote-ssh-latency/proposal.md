## Why
A Herdr session on an SSH host responds much more slowly in wooloo than in Herdr's own client. On a host 170 ms away, each JSON request to Herdr opens a new SSH channel and searches the host for Herdr before it is sent. That takes 0.4–0.5 s per request, and the window takes a full snapshot after every Herdr event. The terminal stream, events and requests also share one uncompressed SSH connection with every file, Git and host-statistics command, so terminal output waits behind them. Herdr's own client uses one dedicated, compressed connection.

## What Changes
- Herdr traffic for an SSH connection gets its own compressed SSH connection, separate from file, Git and statistics commands. This covers the terminal stream, the event stream, JSON requests and the herdr-core stream.
- One-shot JSON requests reuse a few long-lived remote channels, which find Herdr once. In steady state a request costs one round trip instead of a new channel and a discovery.
- A request falls back to its own channel when no reusable channel is idle or one fails before the request is sent. Herdr's answers and errors reach the window unchanged.

## Capabilities
### New Capabilities
- remote-herdr-connection: how wooloo carries a Herdr session's traffic over SSH (connections, request channels, fallback and teardown).

### Modified Capabilities

## Impact
- `wooloo/HerdrRemoteBridge.swift` (the SSH arguments, the API listener and a new pool of request channels), and its tests.
- No change to Herdr, to the local-session path or to file and Git commands, except that they no longer share their connection with Herdr traffic.
- Each SSH host gets one more connection (one more TCP and authentication handshake when the window connects).
