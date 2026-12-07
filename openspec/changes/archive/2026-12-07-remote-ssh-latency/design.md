## Context
`HerdrRemoteBridge` serves two local sockets for a remote session. Every connection accepted on them starts `ssh … /bin/sh -c '<discovery>; exec herdr --session S remote-api-bridge|remote-client-bridge'` on the shared ControlMaster (`/tmp/wooloo-ssh-<uid>/%C`), the same one `WorkspaceFiles.ssh` uses for files and Git. `HerdrSocket.request` opens one such connection per request. Herdr's API socket answers a single request and then closes the connection, which was checked against Herdr 0.9.5, so the channel cannot be kept open on Herdr's side.

Measured against a host 170 ms away:
- Opening a channel on the existing master took 0.40 s.
- A full per-request channel, including discovery and `--check`, took 0.40–0.50 s.
- A request written to an already-open remote loop took 0.17–0.28 s.

## Goals / Non-Goals
**Goals:** one round trip per request in steady state, and terminal and event traffic that never waits behind file or Git output.

**Non-Goals:**
- Changing Herdr's protocol, or sending snapshots less often.
- Changing how the client stream or herdr-core multiplex terminals.
- Polling files and Git less often.

## Decisions
1. **A separate ControlMaster for Herdr traffic.** Its control path is `/tmp/wooloo-ssh-<uid>/h-%C`, created by the first Herdr channel with `ControlMaster=auto`, `ControlPersist=60` and `Compression=yes`.
   - Alternative: a plain connection per stream without a master. Rejected: each request channel would pay a full TCP and authentication handshake.
   - Alternative: compress the shared master. Rejected: Git and file traffic would still sit ahead of terminal frames on the same TCP connection.
   - The herdr-core stream (`coreArguments`) moves to this master too. It previously stayed off the shared master's ownership so closing it would not cut file sessions; with a dedicated master that no longer matters, so it uses `ControlMaster=auto` like the others.
2. **A remote request loop.** A channel runs the discovery once, prints a ready banner, and then for each request line runs `printf '%s\n' "$line" | herdr --session S remote-api-bridge`. If the bridge prints nothing, the loop prints a JSON error line, so the reader never waits for an answer that will not come. Lines are JSON without newlines, as `HerdrSocket.send` writes them.
   - Alternative: an `id`-multiplexed proxy on the host. Rejected: it needs a program on the host, and wooloo installs nothing there.
3. **A pool of two channels, started lazily, with fallback rather than a queue.** On the API socket, the bridge looks at the first line without consuming it (`recv(MSG_PEEK)`).
   - An `events.subscribe` connection, or one whose first line does not arrive within a short wait, keeps today's dedicated channel.
   - Any other request takes an idle pooled channel. If none is idle, it gets today's per-connection channel, so a slow request never delays another.
   - Two channels keep sshd's per-connection session limit (`MaxSessions`, 10 by default) free for the event and terminal streams and the fallbacks.
4. **Failure handling.**
   - A pooled channel that fails before the request is written: the request goes to a dedicated channel.
   - A channel that fails after the write, or gives no answer within 10 s: it is stopped and replaced on next use, and the local connection is closed. The caller sees the same "socket closed" error as today. A request may have run, so it is never resent.

## Risks / Trade-offs
- [A login script on the host prints to stdout] → the loop prints a banner, and the reader drops everything before it.
- [Large requests, such as a pasted file, are read byte by byte by `read`] → acceptable for typical sizes (100 KB takes tens of milliseconds); anything over 1 MiB uses a dedicated channel.
- [One more SSH connection per host] → one extra handshake when the window connects. `ControlPersist` keeps it across reconnects.

## Migration Plan
No stored state changes. Rollback is reverting the change; masters already running expire after 60 s.
