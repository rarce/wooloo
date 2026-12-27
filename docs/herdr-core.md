# herdr-core in wooloo and Herdroid

## Migration status

Last checked on 2026-11-30 against wooloo through [PR #202](https://github.com/rarce/wooloo/pull/202), [Herdroid `main` at `2f3a093`](https://github.com/rarce/wooloo-android/tree/2f3a093acce55cc09b4f973ae0f9bafa09283063), and the [official Core release manifest](https://releases.herdr.dev/core/latest.json).

- **wooloo on macOS.** Core is available as an opt-in preview for local and SSH sessions, including on a Mac without the TUI binary. The TUI is still the default. Core's minimum supported version is **0.1.21**. The installer pins **0.1.23** (#507), with the SHA-256 of each build taken from the release's manifest and checked against the download. The protocol probe has run against 0.1.22 on Linux and macOS; the 0.1.23 checks of crew remote hosts ran in Docker (`docs/crew-remote-hosts.md`). wooloo never replaces a core that is already installed, and nothing in the app offers to update an older one: Core's own updater (`hc update`) does that.
- **Herdroid (wooloo mobile).** Direct SSH, Cloudflare, QR import, SSH reuse across pane switches, and watch-only viewing are already in place. The API still gets `session.snapshot` and events through `remote-api-bridge`, and the terminal still uses `herdr terminal session control/observe`. Herdroid cannot connect to a host that runs only `hc` yet. [Herdroid transport](https://github.com/rarce/wooloo-android/blob/2f3a093acce55cc09b4f973ae0f9bafa09283063/README.md#how-it-talks-to-herdr)
- **Agent recovery.** Core merged [OSC 7577](https://github.com/herdrdev/herdr-core/pull/429) after the 0.1.22 release. wooloo already starts kept terminals. Resuming the original agent after a reboot still requires a release containing the change and an agent that reports how to resume. Core 0.1.23 contains it, and wooloo's installer installs that version. Without that report, a kept terminal recovers a shell.
- **Existing sessions.** The TUI and Core run separate servers. Switching a connection to Core does not transfer running TUI terminals or their layout. Agent views, popups, and editing and reloading the TUI's `config.toml` remain TUI features in wooloo.

**Readiness.** Core can already run new desktop sessions. Before making it the default for new desktop connections, finish the [desktop validation](#desktop-validation) and decide which gaps warrant keeping the TUI as a fallback. Retiring the TUI also requires a path for existing sessions and a decision on Herdroid, wooloo Remote Access, agent recovery, and TUI-only features.

### Desktop validation

Use the [manual test runbook](herdr-core-manual-tests.md) and record results there.

- Clean install on a macOS account without Core (case 7.5). The protocol probe on an existing install did not exercise the setup wizard or launchd installation.
- Claude Code and Codex in a live terminal, including the physical Control-C behavior and OSC 7501 status in the Agents list (2.4), plus a real system notification (6.3).
- Visual scrollback indicator and edge autoscroll (3.11), physical tab drop between Spaces (6.1), and terminal behavior over SSH (8.2). PR #202 verified compact thumb geometry with an automated regression test. The automated tab drag started the operation, but the tab stayed in its source Space. Git bar worktree reuse (6.6) passed in the isolated macOS session and a real checkout was reopened over SSH in Docker.
- Two Macs on the same Core, including concurrent layout changes (§9).

#### Window attachment gaps

- A background wooloo window can take the terminal size from a viewer in another process if it resizes before Core reports a different size. When another window in the same wooloo process already shows that terminal in front, the background window switches to observing before resizing.
- Background windows attach new panes as observers. A pane with no active viewer keeps its current size until its window comes to the front. Both cases need Core to expose whether another viewer is attached.
- Changing focus reattaches each pane, replays its attach history and loses its scrollback position and Find highlight. Preserving these needs an in-place switch between active and observing.
- A deeper Find history lasts until the pane is attached again: a new ⌘F reaches back to [what Core keeps](#how-far-find-reaches), and a focus change, a resize or a reconnect brings back the usual 2,000 lines. On a slow SSH line those also come only when someone asks (see below).
- Without `resize_notifications`, observers can receive a size event after the corresponding output and briefly wrap at the previous width. Cores that send RESIZE frames deliver size and output in order.

### Mobile migration

1. Add a Core backend in Herdroid over the existing SSH transport. First prove that a host running only `hc` can list terminals, open one in watch-only mode and take control for input. The new backend needs to handle Core framing, events and the live VT stream.
2. Read the `wooloo` document and reconcile it with live terminals so Herdroid can show the same Spaces, tabs and splits as desktop.
3. Add the backend to saved hosts and the `herdroid://add-host` QR contract on both sides. Existing profiles and links should continue to select TUI. Verify the complete flow over direct SSH and Cloudflare.

Herdr's [official mobile app](https://herdr.dev/mobile/) already connects directly to Core over SSH. It is a separate client, and its published Spaces support refers to layouts from the official Herdr desktop app.

## Turning it on

1. Install herdr-core on this Mac with its [official installer](https://herdr.dev/core), or let the first-run wizard do it (**Install herdr-core 0.1.23…**, step 3). Either way, Core's own updater keeps it current; wooloo does not bundle a core.
2. In **Settings → herdr-core** (under Connection), turn on **Offer herdr-core sessions**.
3. Open a session:
   - **First run:** choose **Use herdr-core (preview)**.
   - **Later:** in **Manage Connections**, add a connection with **herdr-core session (preview)** turned on. It can be on this Mac or on an SSH host.

**On an SSH host,** wooloo runs `hc connect` over its own SSH connection. If the host has no herdr-core:
- The host's entry in **Manage Connections** offers **Install herdr-core 0.1.23 on This Host…**. It asks first.
- It downloads the build for the host's platform from `releases.herdr.dev`.
- It checks the download against a SHA-256 built into wooloo.
- It installs it in `~/.local/bin`. On a Mac, it installs the archive's `Herdr Core.app` as the official installer does, after checking that Herdr signed it.
- It never replaces a herdr-core that is already there.

**On this Mac,** the first-run wizard's herdr-core option offers the same install when no `hc` is found. It asks first.

## How a herdr-core session looks

herdr-core keeps terminals, not layout. By default, wooloo shares Spaces, tabs and splits with the official Herdr app through the core's `herdr-app` document (and keeps wooloo-only metadata such as Git worktree associations and Crew ownership in `wooloo-shared`). A change to the arrangement is only written if no one else changed it since it was read; when they did, wooloo reads it again and applies the change on top.

- **Separate wooloo Spaces (Advanced):** in **Settings → herdr-core → Advanced**, you can switch **herdr-core Spaces** to **Separate wooloo Spaces**, which stores wooloo's arrangement in its own `wooloo` document and reads `herdr-app` read-only.
- **Terminals no tab holds,** such as ones started from `hc run` or before a client files them:
  - with shared Spaces, one labelled `herdr.space` (and `herdr.tab`) is adopted much as the official app adopts it: the Space and tab are made if needed, and a second terminal for the same tab splits it. (If the labelled tab can’t be split, wooloo gives the new tab an id of its own.) wooloo saves this, and keeps the terminal, on its next change. If the core refuses to keep it, it stays in Unfiled, your change goes ahead and the sidebar says why; a change made a minute later asks again;
  - otherwise it appears in the Space its `wooloo.space` label names, or in an **Unfiled** Space. Unfiled is wooloo's alone: its arrangement is kept in `wooloo-shared`, never in `herdr-app`. An Unfiled Space that an earlier build already wrote to `herdr-app` stays there, as an ordinary Space of the official app's.
- **Names** follow the official app. A Space you haven't named is named after the Git checkout of its first terminal, else that terminal's folder (`~` at home). An unnamed tab shows its program, or an agent's title when it says something. Renaming to nothing goes back to the automatic name. With shared Spaces, new worktree Spaces, **Open as Space** and a tab dragged into a Space of its own start unnamed.
- **Agent names (shared Spaces):** **Rename Agent…** sets the pane title the official app shows, and names given there show in wooloo. Panes in Unfiled and floating panes keep a name only wooloo sees.
- **Closing and hidden panes (shared Spaces):** a pane the app marks as not closable stays open, and a pane the app hides is not shown unless an agent runs in it. Closing a tab or Space also ends its hidden terminals.
- **Unread and pinned agents** use the labels every Herdr client shares, so marking an agent read, unread or pinned shows in the official app too.
- **Zoom** belongs to each window.

## What works

| Feature | Herdr TUI | herdr-core (preview) |
| --- | --- | --- |
| Spaces, tabs, splits, zoom, moves | Yes | Yes. Zoom is per window. Moving a tab or pane to another session or machine is not supported. |
| Live terminals | Herdr's cell surfaces | Drawn by wooloo with [libghostty-vt](https://github.com/ghostty-org/ghostty): colours, text attributes, cursor, wide characters |
| Typing, paste, key chords | Yes | Yes, encoded for each program's keyboard modes |
| Mouse reporting to programs | Yes | Yes: clicks, drags and the wheel, encoded for the program's mouse mode |
| Scrollback | Yes | Yes. The wheel scrolls back through the terminal's last 2,000 lines when you connect (over SSH they come [just after the screen](#over-ssh-the-screen-comes-first); what Core replays is also capped by its own `history_mb`, 5 MB per terminal by default, so on wide terminals the first connect can bring fewer), plus everything since, up to 10 MB of history per terminal (about 5,700 lines of 200 columns, more at narrower widths; the oldest lines go first), and a right-edge indicator shows your position while viewing history. Dragging selects across scrollback with edge autoscroll, **Copy** reads off-screen lines, and **Select All** copies the full buffer lazily. Typing returns to the live screen. In full-screen programs that ask for it (mode 1007), the wheel sends arrow keys. |
| Find in terminal | Not in wooloo (the TUI has its own) | **Pane → Find in Terminal** (⌘F while no document has the keyboard) searches the screen and scrollback, scrolls to each match and highlights it. Return goes to older matches, Shift-Return to newer ones. The first ⌘F in a pane also fetches the older lines Core keeps: see [How far Find reaches](#how-far-find-reaches). |
| Inline images | Herdr's images | Kitty graphics protocol images, including PNG, drawn above or below the text as the program asks and cut to their pane |
| Agent status | Herdr's detection and integrations | Reports from programs that emit OSC 7501. See [desktop validation](#desktop-validation). |
| Unread and pinned agents | Unread in wooloo | Shared with every Herdr client (`herdr.seen`, `herdr.pinned`) |
| Notifications | Herdr's sounds, toasts and system notifications | The same, from agent states |
| Resume agents after a reboot | Supported agents | Pending a Core release with OSC 7577 and support in the agent. See [migration status](#migration-status). |
| Worktrees from the Git bar and repository panel | Yes | Yes. Opening a worktree from the Git bar selects the checkout's Space, or a Space of wooloo's already open on that folder, or opens one there. **Open as Space** in the repository panel opens a plain Space on the folder |
| Agent views and popups | Yes | Not offered |
| Herdr's `config.toml` settings and reload | Yes | Settings that wooloo keeps itself; no config reload |
| SSH hosts | Herdr's saved profiles and `remote-api-bridge` | Hosts saved in wooloo, with `hc connect` over SSH |
| Files, editor and Git | Yes | Yes, on the connection's machine |
| Herdroid and wooloo Remote Access | Yes | Pending. Herdr's official mobile app connects to Core over SSH. |
| Terminals on a core's own machines (`machine/t7`) | — | Hidden. wooloo reaches each host directly, so they would show twice. |

### How far Find reaches

A pane is attached with its last 2,000 lines. The first ⌘F in a pane attaches it again with everything Core still keeps, and switches to that attachment when it holds more. The pane goes on being drawn and typed into meanwhile, and the switch keeps the scroll position, the selected text and the selected match: it waits until both attachments have received the same output, and moves only rows that hold the same text in both. After a resize, long lines can wrap differently in the two. After 2 seconds the switch then looks for the match you are on by its text and stays on it; from the newest match, the search starts again. A scrolled view or a selection stays as it is, and after 10 seconds the older lines are given up until the next ⌘F. While a full-screen program is in front, the switch waits until it exits. Core sends its history row by row, so a long line that had wrapped copies with line breaks after the switch, as it does after any attach. The deeper attachment is given up when another viewer, such as a phone, has the terminal at another size. The note in the find bar says how far the search goes ("Searched the last 2,648 lines").

What this adds depends on Core, not on wooloo. Core keeps up to `history_mb` of memory for each terminal's history, 5 MB by default. That is memory, not text, so it holds far fewer lines than 5 MB of output would: on a Mac with core 0.1.23, after 60,000 lines of about 75 columns, Core kept about 2,650. So ⌘F went from 2,051 lines to 2,648, and older lines gave "No results". To search further back, raise `history_mb` in Core's settings (`~/.config/herdr-core/config.toml`), which counts for terminals started afterwards. Measured with core 0.1.23 on Linux, with 60,000 lines of 74 characters: 2,915 lines kept by default, 12,002 with `history_mb = 20`. wooloo has its own limit, 10 MB of memory per terminal: about 16,000 rows of 80 columns.

### Over SSH the screen comes first

A pane of an SSH core shows its screen and takes typing at once. The last 2,000 lines before what it shows come a moment later on a second stream, without anything moving on screen: when every pane of the tab has its screen, nobody has typed for half a second, and little output is coming. They come one pane at a time, the focused one first.

The panes of a tab don't wait for each other: on a slow line each shows as its screen comes, and the places of the others are empty until then. A window in the background shows only the screens; its earlier lines come once it is in front.

Scrolling up past the top, dragging a selection there, **Select All** and ⌘F bring them right away, and the pane says "Loading earlier output…" until they are in. Select All takes them in when they come; a copy made before that has the lines that were there. Until they are in, the find bar searches what there is and does not say that it is done.

**On a slow line** (under about 250 KB/s) a history can hold up what you type for more than a second. The first one or two of a connection show how fast the line is, however far the machine; if it is slow, the others come only when you ask for them in one of those ways. Each time the connection returns or a new window opens, this starts again.

If the lines can't be brought, for example because a phone holds the terminal at another size, wooloo tries three times and then waits until you ask again.

## Known limits

- On SSH, each wooloo window holds three connections to the core for commands, events and live terminals. Each counts against the host's SSH session limit.
- A window that is not active when it connects watches its terminals. It follows the size set by the active viewer and takes control when brought to the front.
- When two windows or Macs reach the same Core, their layout comes from the same document. Each window keeps its own zoom and selection.

## Technical references and test evidence

- [Backend design and implementation history](proposals/herdr-core-backend.md) records protocol decisions, the migration phases and the Linux and macOS probes.
- [Manual test runbook and results](herdr-core-manual-tests.md) records reproducible GUI, SSH and multi-Mac checks.
- [Herdr ecosystem research, 2026-11-16](herdr-app-and-core.md) records the upstream landscape that informed the design.
- [Terminal benchmarks](perf/README.md#core-stage-benchmarks-scriptscore-terminal-benchsh) describes the Core workload and baseline checks.

## Historical protocol review

Reviewed on 2026-11-05 against Core 0.1.18, before wooloo implemented its Core backend. Version claims, open issues and recommendations below refer to that review.

### Version baseline and verification

The baseline is herdr-core **0.1.18**, recorded by the upstream [release commit `3965a46c`](https://github.com/herdrdev/herdr-core/commit/3965a46caae095a3ead01de237fa13955e52b8c6) on 2026-11-04. Its [OpenRPC schema](https://github.com/herdrdev/herdr-core/blob/3965a46caae095a3ead01de237fa13955e52b8c6/schema/hc.openrpc.json) also identifies version 0.1.18. The [README](https://github.com/herdrdev/herdr-core/blob/3965a46caae095a3ead01de237fa13955e52b8c6/README.md) and [protocol documentation](https://github.com/herdrdev/herdr-core/blob/3965a46caae095a3ead01de237fa13955e52b8c6/schema/README.md) at that commit are the sources for the behavior below.

The reviewed `master` tip was [`c6b316f8`](https://github.com/herdrdev/herdr-core/commit/c6b316f87c33e6f2ab1a1ceea3e3461e2b6bb61a), dated 2026-11-05. Its additional fix preserves the core environment across planned restarts; it is after the 0.1.18 release commit and must not be attributed to that baseline. The three reference files above were identical at the release commit and the reviewed tip.

Core and App distribute through `releases.herdr.dev`; their GitHub release collections were empty at review time. The Core `latest.json` distribution manifest returned HTTP 403, and the App manifest could not be retrieved through the web tool, so this review verifies source release versions rather than downloadable artifacts. No Core installation, server session, runtime compatibility test, or migration was performed. The existing local `herdr --version` reported 0.9.5; that executable is Herdr TUI, not Core.

### Relationship to Herdr TUI and App

| Component | Responsibility | Reviewed baseline |
| --- | --- | --- |
| Herdr TUI (`herdr`) | Existing multiplexer, its server, agent detection, and native cell-surface protocol | Published release 0.9.5; `master` at `ee5bfb50` |
| herdr-core (`hc`) | Persistent terminals, explicit program status, agent coordination, and remote machines | Source release 0.1.18 |
| herdr-app | Desktop client over Core, with spaces, tabs, splits, layouts, and JavaScript mods | Source release 0.1.13, 2026-11-04 |

The author [confirmed on 2026-10-29](https://github.com/herdrdev/herdr-app/issues/63#issuecomment-6508292436) that the separate backends are intentional: the app cannot attach to a TUI server, they cannot share agents today, and whether the TUI will move to Core remains undecided. Core is not a drop-in update to the `herdr` binary bundled by wooloo.

As a separate compatibility check, TUI `src/protocol/endpoint.rs`, `wire.rs`, and `surface_scroll.rs` had identical contents at `v0.9.5` and [the reviewed TUI tip `ee5bfb50`](https://github.com/herdrdev/herdr/tree/ee5bfb5041bb3e4a49d591c72308aae3c81ecdde/src/protocol). There was no new surface codec to adopt in that comparison. This does not establish runtime compatibility with every server change.

### Control API and transport

Core's API is **preview, protocol generation 1, version 0.x**. Its generation number is independent of the TUI endpoint's generation 1; the two protocols are incompatible.

On Unix, clients connect through a Unix socket; on Windows, through a named pipe. `hc connect` exposes the same protocol over stdin/stdout, including through SSH. Endpoint locations and overrides should follow the version's [security and endpoint rules](https://github.com/herdrdev/herdr-core/blob/3965a46caae095a3ead01de237fa13955e52b8c6/docs/security.md), rather than wooloo's existing TUI session paths.

A connection begins with newline-delimited JSON-RPC 2.0:

```json
{"jsonrpc":"2.0","id":1,"method":"terminal.list","params":{}}
```

`hc schema` and `rpc.discover` expose the OpenRPC document. `hello` returns the generation, core identity, supported methods, and features. Errors include a stable `data.kind` and a hint. Discover capabilities from the connected server instead of inferring them only from its version.

The schema compatibility test compares against `released.openrpc.json` and rejects structural breaks such as removed methods or fields, new required inputs, narrowed inputs, or incompatible result types. The documented policy is additive API evolution, with an intentional generation change for a real break. This does not settle behavioral defaults or CLI JSON compatibility: [Core #33](https://github.com/herdrdev/herdr-core/issues/33) asks for those guarantees and remained open without comments at review time. For an integration, prefer the socket API and explicit options over CLI output projections and assumed defaults.

The 0.1.18 schema groups its methods as follows:

| Area | Methods |
| --- | --- |
| Discovery and server | `hello`, `rpc.discover`, `server.status`, `server.stop`, `server.restart` |
| Terminal lifecycle | `terminal.run`, `terminal.list`, `terminal.get`, `terminal.kill`, `terminal.rm`, `terminal.keep`, `terminal.label` |
| Terminal interaction | `terminal.read`, `terminal.attach`, `terminal.send`, `terminal.wait`, `terminal.keys`, `terminal.interrupt`, `terminal.put` |
| Coordination | `templates.list`, `events.subscribe` |
| Remote machines | `machine.add`, `machine.list`, `machine.connect`, `machine.rename`, `machine.rm`, `machine.exec` |
| Files and documents | `file.read`, `file.write`, `file.edit`, `doc.get`, `doc.set` |

### Terminal streams and rendering

`hello` with `{"framed":true}` switches to framed mode after the reply. Attach requires this mode. Each frame has a little-endian channel number (`u32`), kind (`u8`), payload length (`u32`), and payload, capped at 16 MiB. Channel 0 carries JSON-RPC; other channels carry terminal streams.

| Kind | Value | Purpose |
| --- | --- | --- |
| DATA | 0 | JSON-RPC on channel 0; terminal output/input on stream channels |
| CREDIT | 1 | Receiver consumption, as a little-endian `u32` byte count |
| CLOSE | 2 | Stream termination; the server can provide a JSON reason |
| RESIZE | 3 | Column and row counts as little-endian `u16` values |
| FOCUS | 4 | Viewer focus gained or lost |
| FACTS | 5 | Viewer display facts as JSON |
| AUTOMATIC_INPUT | 6 | Terminal-generated replies, separately from human input; requires negotiation |

`terminal.attach` returns a channel, then the initial terminal paint and live output. The initial paint includes the current screen, optional history, status, title, and win32-input-mode state. Output excludes terminal queries already answered by Core. In wooloo, what is typed before that paint is complete waits for it, because only the paint says how to encode it. A paint that takes over 0.2 s from the attach's answer is asked for once more, without history; if that one is late too, it is waited for. What is typed waits for at most 5 s from its first key, wherever the person is and also while the Mac sleeps, and is then dropped as a whole. The rules are in `HeldTerminalInput` (#559): what reaches a terminal is whole runs of keys, where a run ends with a pause of 1 s, so the rest of a run whose beginning was dropped is refused until the paint is there and the person pauses. The window says what was lost. This is terminal output to interpret, not the TUI's `shell.surface.v1` cell grid, patches, and graphics blobs.

wooloo would need a terminal emulator and input encoding on the attach path, plus handling for terminal modes and graphics. `terminal.keys` exists for named-key RPC requests, but does not replace implementing interactive attach input. In particular, a viewer honoring win32-input-mode must encode those key events itself.

The last active viewer owns the terminal size; attaching, typing, resizing, or gaining focus counts as activity. Observe-only viewers neither type nor resize. Optional `resize_notifications` must be negotiated; confirmed observers apply incoming RESIZE before subsequent DATA. Automatic query replies use AUTOMATIC_INPUT only when both `hello.features` and the attach result confirm support. Sending kind 6 without negotiation can lose input on old cores; otherwise use DATA with its legacy activity semantics.

Streams start with 256 KiB of credit. The viewer acknowledges consumed bytes with CREDIT. wooloo sends one frame per 32 KiB consumed on a stream, not one per DATA frame, so that a burst does not fill the way out that typing shares (#471); a smaller debt goes out once the connection has been quiet for 5 ms, or before each read on a transport that cannot tell. While another stream goes on without a pause it can wait longer, which leaves its own stream at least 224 KiB of window. A stream more than 4 MiB behind receives a fresh repaint instead of the accumulated backlog. A stalled stream does not block channel 0 or other streams. Reconnection must establish new streams and reconcile authoritative state.

### Events, status, and persistence

`events.subscribe` returns a terminal snapshot and sequence number. Framed connections receive an event channel; a plain connection becomes notification-only. Events include terminal creation, loss, restart, finish, removal, keep changes, status, turn, title, labels, size, foreground process, and document changes. Remote terminals join the same stream with machine-qualified addresses such as `box/t7`.

Heartbeats carry the current sequence after 15 seconds without queued events. A subscriber that falls behind receives `missed` with a replacement terminal snapshot. Sequence numbers restart with each Core process, so reconnecting requires a fresh snapshot. Documents are not included in terminal snapshots and must be refetched separately after reconnect or missed notifications.

Status comes from **OSC 7501**, the Program Status Protocol. Core stores the program's report; it does not infer agent state from screen text or maintain a list of recognized agent brands. Programs without reports have no status. This differs from wooloo's current dependence on TUI detection and integrations, and needs an explicit presentation policy for terminals with no report.

Closing a viewer leaves programs running. Planned Core updates can preserve running terminals, but this must not be confused with recovery after program loss. `--keep` preserves a terminal record and recovers a fresh shell after loss; it does not rerun the original task or resume its conversation. Normal exit and explicit kill remain final. Child terminals end with their parent unless started with `--outlive-parent`.

Conversation resume references through OSC 7501 are still being discussed in [Core #15](https://github.com/herdrdev/herdr-core/issues/15). They are not a supported resume contract in 0.1.18.

### Spaces, files, and remote operations

Core stores opaque versioned JSON with `doc.get` and `doc.set`. Writes use the expected version and fail with `conflict` on stale updates. Each document is capped at 1 MiB and persists across restart and handover. Core does not interpret its contents.

The app stores its spaces, tabs, and splits in a `herdr-app` document. Terminal labels help associate terminals with app spaces and tabs, but do not represent their complete order or empty tabs. [App #43](https://github.com/herdrdev/herdr-app/issues/43) asks whether external clients may rely on that document's format and how to name or arrange work remotely. It remained open without an authoritative compatibility answer. Reusing that private document in wooloo would therefore introduce a separate format dependency, beyond Core's OpenRPC compatibility promise.

`file.read`, `file.write`, `file.edit`, and `machine.exec` can target local or added remote machines. File reads support line ranges and an 8 MB limit; writes accept base64 data up to 8 MB and replace the file atomically. `machine.exec` accepts an argument array or shell line and returns captured output and exit status. Its timeout defaults to 60 seconds, with a maximum of 600 seconds.

These methods could simplify wooloo's separate SSH file/Git transport, but their semantics require review before replacing it. For example, `file.write` follows symlinks, while wooloo currently validates workspace-relative paths and rejects escapes. The schema does not expose a dedicated Git worktree API. [Core #120](https://github.com/herdrdev/herdr-core/issues/120), requesting Git facts in terminal records, was still a proposal.

### Development direction and pending work

The visible direction is a terminal runtime usable by multiple clients, explicit status reporting, remote machines, and agent-to-agent coordination, with a customizable desktop app above it. This is an interpretation of the shipped architecture and repository activity, not a commitment to retire or migrate the TUI.

The following items were open at review time and must not be described as 0.1.18 features:

| Item | Proposed change or unresolved question |
| --- | --- |
| [Core #81](https://github.com/herdrdev/herdr-core/pull/81) | `terminal.report` / `hc report` for hooks without a terminal to emit OSC 7501 |
| [Core #90](https://github.com/herdrdev/herdr-core/pull/90) | Message-send metadata events for observing agent coordination |
| [Core #132](https://github.com/herdrdev/herdr-core/pull/132) | Draft `terminal.keys_if`, checking observed state before sending keys |
| [Core #71](https://github.com/herdrdev/herdr-core/pull/71) | `terminal.encode`, returning named-key encodings for attach clients |
| [Core #12](https://github.com/herdrdev/herdr-core/issues/12) | Whether reconnecting should automatically start an intentionally stopped Core |
| [Core #25](https://github.com/herdrdev/herdr-core/issues/25) | A Core-native TUI and shared structure across terminal and desktop clients |
| [Core #115](https://github.com/herdrdev/herdr-core/issues/115) | Canonical integration API, backend convergence, and migration guarantees; no response yet |

### Recommendation for wooloo

Keep Herdr TUI 0.9.5 as the current production backend. Evaluate Core in a separate proof of concept before planning a migration. The useful experiment is to discover the schema, subscribe and recover from missed events, attach and render a terminal, verify semantic input and resize behavior, and read/write files on a disposable remote workspace.

The decision should explicitly cover rendering and graphics, a no-status fallback, ownership of spaces/tabs/splits, conversation recovery, and continued access to existing TUI sessions. Core may reduce transport duplication and provide a better coordination API, but those benefits do not establish feature parity with wooloo's existing backend. Any future runtime checks must use isolated Core state and disposable repositories, leaving the user's running TUI and Core sessions untouched.
