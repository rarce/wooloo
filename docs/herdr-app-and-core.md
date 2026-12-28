# Herdr app and herdr-core: what they mean for wooloo

This research records the ecosystem as of 2026-11-16, based on upstream sources and herdr.dev. Facts marked "as of 2026-12-11" were checked again on that date, and [How the app models and names Spaces and tabs](#how-the-app-models-and-names-spaces-and-tabs) was added then. See the [migration status](herdr-core.md#migration-status) for what wooloo and Herdroid support today. The [herdr-core 0.1.18 protocol review](herdr-core.md#historical-protocol-review) covers the earlier protocol baseline.

## Summary

- Herdr now has three products with two incompatible backends. The **desktop app** (repository `herdr-app`, shipped under the name "Herdr") runs on **herdr-core** (`hc`). The **Herdr TUI** (`herdr` 0.9.x), which wooloo bundles and speaks to, has its own server. They do not share sessions, agents or APIs.
- herdr.dev is now app-first. The TUI is "the original Herdr" and "keeps working", with no deprecation or migration statement. Whether the TUI moves onto Core is still undecided upstream.
- Upstream activity has moved to Core and the app. Core shipped 0.1.19–0.1.21 in eight days; the app shipped 0.1.14–0.1.16. The TUI's last release is 0.9.5 (2026-10-14) and its `master` has no commits after 2026-10-29. As of 2026-12-11: Core is at 0.1.23 and the app at 0.1.21. The TUI is still on 0.9.5, but its `master` received fixes on 2026-11-19 and OSC 7501 support on 2026-12-05, published only as a preview build (see [State of the three projects](#state-of-the-three-projects)).
- Every contract wooloo uses is TUI-only: the JSON socket API and its events, the `shell.surface.v1` cell endpoint, `config.toml` and its key bindings, screen-based agent detection, `remote-api-bridge`, and the session directory layout. None of them exists in Core.
- The app overlaps with most of wooloo's scope, and the official phone apps work only with Core. wooloo's distinct position is a native macOS client for TUI sessions, with deeper Git and editor features. That position depends on the TUI staying alive.
- Core is not a superset of the TUI protocol. It adds feature negotiation, multiplexed streams with flow control, event recovery, program-reported status, labels, shared documents, agent hierarchy, and machines/files in the API. It drops workspaces, tabs, cell surfaces and detection.
- The community is filling the gap. Several open-source TUIs run on Core and share the app's `herdr-app` document. Sheprd, a native GPUI client, already speaks both backends. Forks such as Herdr Extended keep the TUI protocol alive.
- Recommendation: keep the TUI backend, stop counting on upstream TUI changes, and turn the Core proof of concept from the [0.1.18 protocol review](herdr-core.md#historical-protocol-review) into planned work with explicit decision triggers (below).

## State of the three projects

| | Herdr TUI (`herdr`) | herdr-core (`hc`) | Herdr app (`herdr-app`) |
| --- | --- | --- | --- |
| Role | Terminal multiplexer with its own server | Headless terminal runtime ("Core draws nothing") | Desktop client of Core |
| Latest release | 0.9.5, 2026-10-14 | 0.1.21, 2026-11-12, plus unreleased work | 0.1.16, 2026-11-14 |
| Latest release as of 2026-12-11 | 0.9.5; a prerelease `preview-2026-12-05-47171967debc` | 0.1.23, 2026-12-01 ([`d2148434`](https://github.com/herdrdev/herdr-core/commit/d21484342a1431b018f41e753b328ad049983649)) | 0.1.21, 2026-12-08 ([`4e6c8b3b`](https://github.com/herdrdev/herdr-app/commit/4e6c8b3b3a146925aeae9069d4c06d328c2c44a1)) |
| Activity since 2026-11-05 | No commits on `master` after 2026-10-29; a monthly stale-issue job was added on 2026-10-28 | 83 commits from the 0.1.18 release commit to `master` (2026-11-15) | Several fixes a day |
| Activity, 2026-11-16 to 2026-12-11 | 9 commits: fixes on 2026-11-19 (stale screens for slow clients, handoff reads, light themes) and on 2026-12-05 "honor osc 7501 program status" (#6349) and Copilot detection | 31 commits after 0.1.23 on `master`; unreleased `network.*` and `machine.access`/`machine.block` methods (47 in the schema, 36 in 0.1.23) | Releases 0.1.17–0.1.21; `master` adds "Your herd" (Core's network) after 0.1.21 |
| Distribution | herdr.dev/install.sh, Homebrew `herdr`, GitHub releases | releases.herdr.dev/core, `hc update` | releases.herdr.dev/app, `Herdr.dmg`, Homebrew cask `herdr-app` |
| Platforms | macOS, Linux, Windows | macOS, Linux (x86_64, aarch64), Windows x86_64 | macOS Apple Silicon only (Intel from source, [app #140](https://github.com/herdrdev/herdr-app/issues/140)), Linux, Windows |

Sources: the repositories' READMEs, tags and commit history ([herdr](https://github.com/herdrdev/herdr), [herdr-core](https://github.com/herdrdev/herdr-core), [herdr-app](https://github.com/herdrdev/herdr-app)) as of 2026-11-16. The TUI's quiet period may be a pause; nothing upstream calls it an end of development. The 2026-12-11 rows come from the same repositories (Core `master` at [`aa371438`](https://github.com/herdrdev/herdr-core/commit/aa3714387d2acdc988d4a55feaebe51f4a582644), app `master` at [`97a21d50`](https://github.com/herdrdev/herdr-app/commit/97a21d50a1d0a2aaab85bc3d80c6612352cf8e45)), the [TUI preview release](https://github.com/herdrdev/herdr/releases/tag/preview-2026-12-05-47171967debc), and the release manifests at `releases.herdr.dev/{core,app}/latest.json`. The TUI commits of 2026-11-19 and 2026-12-05 show it is still maintained, and the 2026-12-05 ones let the TUI read Core's status protocol (OSC 7501) from programs. No statement on its future came with them.

### Positioning on herdr.dev

- The home page presents the app: "Herdr is an app for running coding agents that you shape by asking." Its main link is "Download Herdr", and the TUI is a secondary link to herdr.dev/tui.
- Its FAQ: "Herdr TUI is the original Herdr: a terminal app with its own server. This is a new, separate program built on herdr-core." Also: "They don't share agents, so what runs in one doesn't show up in the other." Also: "Herdr TUI keeps working, and everything for it is at herdr.dev/tui."
- herdr.dev/core calls Core the runtime under the app and invites other clients: "The Herdr app is one client. The same API is open to yours."
- herdr.dev/mobile offers official iPhone, iPad and Android apps that connect over SSH. They work with herdr-core ("Herdr TUI isn't supported").
- There is no TUI-to-app migration guide and no deprecation notice.

### Direction is still undecided

- [App #63](https://github.com/herdrdev/herdr-app/issues/63), "Share agents between Herdr TUI and the app?", was closed. The maintainer's answer (2026-10-29) says the backends are separate on purpose, the app will not attach to a TUI server, and "whether the tui moves onto herdr-core later is still open". Users asked for an import path or a decision; no later answer.
- [Core #115](https://github.com/herdrdev/herdr-core/issues/115) asks for the long-term integration API and a migration strategy for downstream tools. It is open with no replies.
- [Core #25](https://github.com/herdrdev/herdr-core/issues/25) asks for a terminal UI over Core. Remote-first TUI users describe losing `herdr --remote` (one session on a server, any client attached, sidebar with agent states). A third party published [hc-tui](https://github.com/followcat/hc-tui) v0.1.0 (2026-11-09), which reads the app's `herdr-app` document for spaces and tabs.
- [Core #33](https://github.com/herdrdev/herdr-core/issues/33) (what the compatibility check promises) is open with no replies.

The issues show users moving from the TUI to the app ("I migrated from the TUI to the app today"). The main thing they say they lose is agent conversation resume after a reboot ([Core #15](https://github.com/herdrdev/herdr-core/issues/15)).

As of 2026-12-11: #63 has no new maintainer answer, and #115 and #33 still have no replies. #25 is open; its recent comments are hc-tui release notes and +1s. #15 was closed as completed on 2026-11-26: Core 0.1.23 restarts a kept terminal's program when the program reported how to resume it (OSC 7577).

## Core since the 0.1.18 review

The method list in the OpenRPC schema is unchanged from 0.1.18 to `master`: no methods were added or removed. As of 2026-12-11 that no longer holds: 0.1.22 and 0.1.23 have 36 methods (adding `terminal.put_begin`/`put_chunk`/`put_finish`/`put_abort` for pasting files in pieces), and `master` has 47 (adding `machine.access`, `machine.block` and nine `network.*` methods, unreleased). `doc.get` and `doc.set` are unchanged. Changes that matter for a future wooloo client:

- **`events.subscribe` accepts `docs`** (unreleased, [#273](https://github.com/herdrdev/herdr-core/pull/273); released in 0.1.22, 2026-11-22). A subscriber can name the documents it wants, or a prefix ending in `*`. A client following only `herdr-app` no longer receives every document change. Naming only documents also narrows terminals: the initial and `missed` snapshots then list no terminals ([schema/README.md](https://github.com/herdrdev/herdr-core/blob/aa3714387d2acdc988d4a55feaebe51f4a582644/schema/README.md#documents)), so a client that needs both names a terminal filter too or stays unfiltered.
- **Kept terminals resume their program** (0.1.23). A program that reports how to resume it with OSC 7577 is started again in its folder after a reboot, crash or core stop; others still get a shell. The app's guide lags this: `defaults/AGENTS.md` at `master` [`97a21d50`](https://github.com/herdrdev/herdr-app/blob/97a21d50a1d0a2aaab85bc3d80c6612352cf8e45/defaults/AGENTS.md) still says a lost terminal gets a shell and "its original command is never run again".
- **`server.restart` accepts `environment`** (0.1.20, `hc server restart --fresh`). Restarts and updates keep the environment the core started with, unless asked for a fresh one.
- **macOS service model** (0.1.18–0.1.20). The core is its own app, "Herdr Core", started by launchd separately from the window. It asks once for local network and microphone access. Holders register as background apps. This is the same problem wooloo solves for the TUI with its own launchd job (`HerdrRuntime.swift`).
- **Kept-terminal recovery** (0.1.21 through 0.1.22). `restore_screen = true` shows a lost program's last screen above the new shell. Recovery still starts a shell and never reruns the program. A recovery-command prototype for #15 exists only on a fork. 0.1.23 changed this for programs that report OSC 7577 (above).
- **Attach fixes.** The primary screen is replayed when attaching on the alternate screen. A character cut by the first paint is kept. Observers no longer resize. Image queries are answered by the viewer. Any client that renders Core's attach stream depends on these.
- **Status fixes.** Status resets when an agent exits back to the shell, and is announced after crash adoption. `terminal.list` always includes `machines`.

## What Core adds over the TUI protocol

Compared here: the TUI 0.9.5 API as reported by `herdr api schema --json` (protocol 22, schema version 1, 128 method and event names) and its `herdr-client.sock` endpoint, against Core's OpenRPC schema on `master` (32 methods). Neither is a superset of the other. Core drops the TUI's structure and presentation and adds the following.

| Area | Core | Closest in the TUI |
| --- | --- | --- |
| Discovery and compatibility | `hello` negotiates generation and features. `rpc.discover` returns the whole API as OpenRPC. CI rejects structural breaks against `released.openrpc.json` | `herdr api schema --json` exists, but has no feature negotiation and no published compatibility check |
| Multiplexed transport | One framed connection carries JSON-RPC on channel 0 and any number of terminal streams, with per-stream CREDIT flow control. A stream over 4 MiB behind gets a repaint instead of the backlog, and a stalled stream blocks nothing else | Two sockets: JSON on `herdr.sock` and one surface stream per tab on `herdr-client.sock`. Frames are dropped when a client lags (see `TODO.md`) |
| Size ownership and viewers | The last active viewer owns the size. `observe` viewers never type or resize. Optional resize notifications. Terminal-generated replies are marked `AUTOMATIC_INPUT` so they do not count as human activity | The server lays out panes for its clients; no observe-only role |
| Event recovery | Events carry sequence numbers, a heartbeat every 15 s, and `missed` with a replacement snapshot when a subscriber lags. Subscriptions filter by terminal, labels, `children_of` and (unreleased) `docs` | `events.subscribe` without sequence or loss signal. wooloo takes a fresh `session.snapshot` after each event for this reason |
| Program status protocol | OSC 7501: the program reports `working`/`blocked`/`done`/`error` in-band, and the core keeps a `turn` counter of finished work. Independent of agent brands | Screen detection plus per-agent integrations (`integration.install`) and `pane.report_agent`. More agents work without changes, but status depends on Herdr knowing them and their screens: 0.9.5 misses some questions of the current Claude Code, which wooloo [looks for itself](herdr-connection.md#questions-herdr-misses) |
| Free-form labels | `terminal.label`: arbitrary `key=value`, never interpreted, filterable in `terminal.list` and subscriptions. Clients build shared state on them (`herdr.seen`, `herdr.pinned`, `herdr.space`) | `pane.report_metadata`, `workspace.report_metadata` |
| Shared client documents | `doc.get`/`doc.set`: opaque versioned JSON up to 1 MiB, compare-and-set on the version, persisted across restarts, per machine with `on`. This is where the app keeps spaces and tabs | None: the server owns the structure itself |
| Agent hierarchy | Terminals started inside a terminal become its children: `parent`, `die_with_parent`/`outlive_parent`, `wait --children`, notes to the parent when a child needs attention or ends | `agent.start`, `agent.prompt`, `agent.wait` act on agents; no parent/child lifetime |
| Templates | `templates.list` and `terminal.run` with a template name: a command plus a role prompt | None |
| Draft-aware input | `terminal.send` waits up to 60 s for a person to send or clear an unfinished draft (`draft_wait`). `if` conditions on observed state. `terminal.interrupt` reports what it observed. `terminal.keys` encodes named keys for the program's current keyboard modes | `pane.send_text`, `pane.send_keys`, `agent.send_keys` send immediately |
| Pasted files | `terminal.put` writes bytes to a file beside a terminal, on its machine, for its program to read (a pasted image) | None; wooloo pastes paths |
| Lifetime | Finished terminals stay readable until `terminal.rm`. `keep` restarts a lost terminal as a shell, optionally under the old screen (`restore_screen`). `server.restart` adopts running programs and keeps the environment | The TUI restores layouts and resumes supported agent conversations (`pane.report_agent_session`) but not processes. `server.live_handoff` covers planned upgrades |
| Machines in the API | `machine.add`/`list`/`connect`/`rename`/`rm`. Machine-qualified addresses (`box/t7`) in one terminal list and event stream. `on` targets a machine for `terminal.run`, `file.*`, `doc.*` and `machine.exec` | Remote work happens through the CLI (`herdr --remote`, saved SSH machines, `remote-api-bridge`). The socket API addresses one server |
| Files and commands | `file.read`, `file.write` (atomic), `file.edit` (exact-match edits), `machine.exec` (argv, output and exit code, no terminal) on any machine | None; wooloo runs its own SSH file and Git transport |
| Transports | Unix socket, Windows named pipe, and `hc connect` over stdin/stdout, so the same protocol runs over SSH without a bridge | Unix socket (named pipe on Windows); `remote-api-bridge` for SSH |

The TUI has things Core lacks: workspaces, tabs, splits and layouts; the cell surface (`shell.surface.v1`) and semantic input encoded by the server; agent detection and integrations; Git worktrees (`worktree.*`); plugins, popups, notifications and sounds; copy mode, search, links and selection; config reload. Agent conversation resume is TUI-only for now ([Core #15](https://github.com/herdrdev/herdr-core/issues/15)).

For wooloo, the additions that would pay off most are event recovery with sequence numbers, observe-only viewers, OSC 7501 for agents Herdr does not detect, `machine.*` with `on` (one connection for remote terminals, files and commands), and `hc connect` in place of `remote-api-bridge`. The cost is that wooloo would have to own the structure (spaces, tabs, splits), terminal emulation and key encoding.

### A documented multi-client contract: labels

The app's [docs/labels.md](https://github.com/herdrdev/herdr-app/blob/master/docs/labels.md) specifies how "the desktop app, the phone app, a terminal UI" share per-agent state through Core terminal labels:

- `herdr.seen=<turn>` records the last turn a person looked at. It tells "done" apart from "idle", and a lower write means "mark unread". A terminal a client starts gets `herdr.seen=0`.
- `herdr.pinned=1` marks a pinned agent.

Correction (2026-12-11): labels.md covers only these two labels, and has not changed since 2026-11-01 ([`8dffe02`](https://github.com/herdrdev/herdr-app/commit/8dffe02)). `herdr.space` and `herdr.tab`, which tie terminals to the app's Spaces and tabs, are documented in the app's agent guide, [`defaults/AGENTS.md`](https://github.com/herdrdev/herdr-app/blob/97a21d50a1d0a2aaab85bc3d80c6612352cf8e45/defaults/AGENTS.md) ("A terminal with those labels shows up there"). See [How the app models and names Spaces and tabs](#how-the-app-models-and-names-spaces-and-tabs).

This is the first written contract aimed at third-party clients other than the OpenRPC schema. The space/tab structure itself (order, names, empty tabs) still lives in the private `herdr-app` document. [App #43](https://github.com/herdrdev/herdr-app/issues/43), which asks whether other clients may read it, is open without an answer. As of 2026-12-11 it still has no maintainer reply, and [#313](https://github.com/herdrdev/herdr-app/issues/313) (name a Space or tab from labels) and [#1800](https://github.com/herdrdev/herdr-app/issues/1800) (a contract for writing the document) ask the same questions from other angles, also unanswered.

## How the app models and names Spaces and tabs

Checked on 2026-12-11 against herdr-app 0.1.21 ([`4e6c8b3b`](https://github.com/herdrdev/herdr-app/commit/4e6c8b3b3a146925aeae9069d4c06d328c2c44a1)) and `master` ([`97a21d50`](https://github.com/herdrdev/herdr-app/commit/97a21d50a1d0a2aaab85bc3d80c6612352cf8e45)); the code cited below is the same in both, except where noted. Paths are in the herdr-app repository. None of this is a published contract: [#43](https://github.com/herdrdev/herdr-app/issues/43), [#313](https://github.com/herdrdev/herdr-app/issues/313) and [#1800](https://github.com/herdrdev/herdr-app/issues/1800) ask for one and are unanswered.

### The `herdr-app` document

Each machine's core holds one `herdr-app` document with the Spaces of that machine (`src/mirror.rs`, `src/mirror_sync.rs`). The app reads it with `doc.get {name: "herdr-app", on}` and writes it with `doc.set` and the version it last read. It keeps one slot per machine, so a remote machine's Spaces live in that machine's core, with ids and terminal addresses local to it; the app adds a `<machine>/` prefix only in memory.

| Aspect | What the app does |
| --- | --- |
| Shape | `{"spaces": [{"id", "name", "folder", "tabs": [{"id", "name", "root"}]}]}`. Every field may be missing and defaults to `""`, `[]` or an empty row (`shared_fields_can_be_omitted` in `src/mirror.rs`). A null value is an empty document |
| Format version | None. There is no `schema` or `version` field in the value; the only version is Core's document version |
| Compare-and-set | Each write passes the version read. On `conflict`, the app reads the document again and replaces its model with it: "On simultaneous edits the newest accepted document wins (no merging)" (`defaults/AGENTS.md`). A change the app had not written yet is dropped |
| Undecodable document | Not written over. The machine's layout becomes unavailable ("Cannot read this machine's layout"), and structural commands fail until it reconnects |
| Unknown fields | Kept on Spaces and tabs (`rest`, flattened), so a newer build's fields survive an older build's write (test `unknown_space_and_tab_fields_survive_a_read_and_write`). Inside `root`, nodes are typed: unknown node fields are not kept |
| Private to each screen | Selected Space and tab, focus, zoom, settled tabs, recent Spaces, attention, and Space colors (`shared("space.colors")` in the Spaces mod). None of these is in the document |

`root` is a layout tree (`src/layout.rs`): the root has the tab's id and is a `row` or `column` with `children`. A pane is `{"id", "type": "block", "content": {"terminal": "<address>"}}`, or `{"content": {"mod": "<name>", "props": …}}` for a mod pane such as a Markdown viewer. Sizes are `{"weight": n}` or `{"px": n}`. A pane name is the block's `title` (`pane.rename`, 0.1.17). Floating panes are in `floating` (proposal [#718](https://github.com/herdrdev/herdr-app/issues/718)).

| Field | Spaces | Tabs |
| --- | --- | --- |
| `id` | `sp` + 32 hex digits, random (`Model::fresh_id`); never changes. Spaces adopted from a label use the label's value as the id | `tb` + 32 hex digits. Adopted terminals use their `herdr.tab` value, or `adopt:tb:<terminal>` without one. Panes are `p…`, split containers `s…` |
| `name` | `""` when nobody named it; the display name is then derived (below). Set by `space.new {name}` or `space.rename`, trimmed | `""` when nobody named it. Set by `tab.new {name}` or `tab.rename`, trimmed. `terminal.open` names the tab after its program (`argv[0]`'s base name, else `shell`) |
| Order | Array order, which every screen shares. In memory, the local machine's Spaces come first, then each machine's block by name; `space.move` stays inside a block | Array order. New tabs go after the selected tab; background tabs (`focus: false`) go last |
| `folder` | The folder the Space was made in: the given folder, the focused pane's live folder, or home (empty on another machine, meaning its home). Never updated afterwards; [#1053](https://github.com/herdrdev/herdr-app/issues/1053), which asked to write folder changes, was closed without a change | — |
| Machine | Not stored: it is the core whose document holds the Space | — |
| Empty | A Space always has a tab: closing its last tab closes the Space (`Model::remove_tab`). Whether `tabs: []` is valid was asked in #313 and not answered | A tab whose last pane closes is removed. A tab can hold only mod panes, so it can have no terminal; labels cannot describe it |

### Names

The rules are in `src/model.rs` (`space_name`, `tab_name`, `folder_name`), the mod API declarations in `defaults/herdr.d.ts`, and `defaults/AGENTS.md`.

- **Space name.** A name someone gave wins. Otherwise "a space nobody named is called after where its first terminal is now (its repo, else its folder, `~` at home) and follows it". In code: the first terminal of the first tab with one; the top folder of its Git checkout (a linked worktree's own folder), else its live folder (the foreground program's `cwd`, else the shell's), else the Space's `folder`. `folder_name` takes the last path component, `~` for the home folder or an empty path, and `/` for the root. The app's own home folder is used even for Spaces on other machines.
- **Defaults.** New Spaces have no name (`space.new` "default: none"). The person's **New Space** and the worktree mod's "open a worktree" both call `space.new` without a name, so a worktree Space shows its checkout folder. Only some shipped mods (the Herdr 98 layout) prompt for one.
- **Uniqueness.** None. Ids identify Spaces; any number of Spaces may show the same name, and nothing renames duplicates. A document holding the same id twice is shown twice ([#1560](https://github.com/herdrdev/herdr-app/issues/1560), open).
- **Rename.** `space.rename {id, name}` stores the trimmed name; `""` makes it automatic again. The rename prompt starts empty for an automatic name ("empty: named after its folder"). Renaming changes only the document: the id, the `herdr.space` labels and the folder stay.
- **Folder changes.** An automatic name follows the first terminal as it changes folder or repository. A stored name and the stored `folder` do not change. New tabs start in the focused pane's live folder, else the Space's `folder`.
- **`named`.** The mod API reports `named: true` when the stored name is not empty. [#1887](https://github.com/herdrdev/herdr-app/issues/1887) reports that the phone app stores the folder's base name for Spaces it creates, so they report `named: true` and stop following their terminal.

| | Tabs |
| --- | --- |
| Stored name | `""` unless someone named it; `tab.rename` with `""` makes it automatic again |
| Automatic name, mod API, `where` label | Its position in the Space: `1`, `2`, … (`Model::tab_name`) |
| Automatic name in the shipped tab bars | The lead agent's live terminal title when it says something (not empty, a path, `user@host`, the terminal id or the program's own name), else the program's name, else `Terminal` (`defaults/mods/sheet-tabs/main.js`, `defaults/mods/tabs/main.js`). A tab named after its program also follows the agent's title ([#1447](https://github.com/herdrdev/herdr-app/issues/1447), 0.1.19) |
| Relation to terminal titles | Only unnamed tabs, and tabs named exactly after their program, follow the agent's title. A stored name never does. [#1933](https://github.com/herdrdev/herdr-app/issues/1933) reports that the phone app stores tab names (`main`, `tab-1`), so its tabs never follow the title |

### Labels that tie terminals to Spaces and tabs

| Label | Value | Written by the app |
| --- | --- | --- |
| `herdr.space` | The Space id, local to the terminal's machine (no `<machine>/` prefix) | At `terminal.run` for every terminal it starts, with `herdr.tab` and `herdr.seen=0` (0.1.21: inline in `spawn`, `src/window.rs:2877` at `4e6c8b3b`). `master` moves this to `start_launch` and adds `herdr.launch=<pane id>`, which 0.1.21 does not write. On `terminal.keep` (giving a paneless terminal a pane). `terminal.park` writes it empty |
| `herdr.tab` | The tab id, local to the machine | Same as `herdr.space` |
| `where` | Names, not ids: `<Space name> / <tab name>`, with the automatic names above (tab numbers) | For every terminal in a pane, and for paneless sub-agents with their parent's, whenever it changes (`write_where`). `hc ls` and Core's picker show it. "The ids … are what the app groups by; only this follows renames and moves" |

The app never moves a pane to another tab or a tab to another Space (`Model::move_pane` stays inside its tab), so the id labels it writes stay true while the document holds the terminal.

**Adoption of terminals no pane holds** (`reconcile`, `adopt_layout`, `adoptable` in `src/window.rs`). On each terminal listing, the app takes every live terminal on a machine whose document it has read, that no pane holds and that has a non-empty `herdr.space`. It checks again with `terminal.get`, turns on `keep`, then places it:

- a `herdr.space` id the document does not have becomes a new, unnamed Space with that id, in the terminal's live folder;
- in a new Space, the first terminal's tab gets its `herdr.tab` id, or `adopt:tb:<terminal>` without one. In an existing Space, a `herdr.tab` id that exists anywhere in the model adds the terminal as a split beside that tab's last pane: the lookup (`model.tab(&ctx_id)`) is not limited to the labelled Space, so a tab id held by another Space gets the split there. An unknown id, or none (`adopt:tb:<terminal>`), becomes a new unnamed tab at the end of the labelled Space;
- pane and container ids are `adopt:p:<terminal>` and `adopt:s:<terminal>`. When an `adopt:<kind>:<terminal>` id is already taken, `adoption_id` appends `:1`, `:2`, … until it is free. A machine's batch is applied in address order, so two screens produce the same document.

Terminals without `herdr.space` (another program's) stay out of the app. A pane whose terminal exited or was killed is removed; a failed lookup is not taken as an exit. Only labels can make a terminal appear: there is no label for a name, a split direction or a position ([#313](https://github.com/herdrdev/herdr-app/issues/313)).

**Machines.** The app starts terminals on another machine with `on`, writes labels with that machine's local ids, and keeps the layout in that machine's `herdr-app`. Machines added with `--temp` get no Spaces. A client that connects to each machine's core directly, as wooloo does over SSH, sees the same document and labels the app wrote there.

### Words in the app and other clients

- **The app** says "space" and "tab" everywhere. Menus use title case: **New Space**, **Rename Space…**, **Close Space**, **New Tab** (`src/macos.rs`); sidebar and palette text is sentence case: "New space", "New space there". The command palette groups them under **Space** with titles like "Rename space", and accepts "workspace" as a search keyword (`defaults/frame/palette/main.js`). herdr.dev says "Use a space for each repo and a tab for each task" and does not use "project" or "workspace". "Workspace" otherwise appears only in internal mod names (`workspace-chrome`, `workspace-status`).
- **The phone apps** (closed source; herdr.dev/mobile): "The spaces you made in the Herdr app show up on your phone, each tab drawn as a small map of its panes." Issue reports, not source, say they write the `herdr-app` document: their Spaces and tabs get stored names (#1887, #1933), and their terminals have no `herdr.space` label. An Android client on a host with only herdr-core could not pick a folder for a new Space ([#1260](https://github.com/herdrdev/herdr-app/issues/1260), open).
- **[hc-tui](https://github.com/followcat/hc-tui)** (v0.1.32, 2026-12-10) reads `herdr-app` and never writes it. It keeps its own `hc-tui` document, starts terminals with `herdr.space`, `herdr.tab` and `herdr.seen=0`, and derives automatic Space names from the first terminal's live folder and tab names as the app's tab bar does (`docs/layout.md`, `crates/hc-tui/src/project_snapshot.rs`). Its documentation calls a Space a "workspace".
- **[rodeo](https://github.com/lukeed/rodeo)** (v0.2.1) reads and writes `herdr-app` with the app's id prefixes (`sp`/`tb`/`p`/`s` + 32 hex), `folder_name`, numbered tab names and the `where` label (`crates/doc/src/`), and keeps mod panes in its tree types.
- **[xxb/herdr-tui](https://github.com/xxb/herdr-tui)** (v0.25.0) describes "bidirectional Space/Tab sync"; not reviewed further.

### What other clients can rely on

- Reading `herdr-app` works and is what the phone apps, hc-tui and rodeo do, but its shape has no version and no stated compatibility. Read every field as optional and skip what does not decode.
- Write only with the version read, keep unknown Space and tab fields, and keep nodes you do not understand (mod panes, `px` sizes, `floating`). A conflict means read and apply the change again; the app itself does not merge.
- Leave `name` empty unless a person chose a name, so the Space or tab keeps following its terminal as it does in the app.
- Use the app's id formats, write `herdr.space`/`herdr.tab` with the ids where the terminal is, and `herdr.seen=0` when starting a terminal. A label naming an unknown Space or tab means a new Space or tab with that id.

## The app compared with wooloo

| Area | Herdr app 0.1.16 | wooloo |
| --- | --- | --- |
| Backend | herdr-core only; cannot attach to a TUI server | Herdr TUI 0.9 only (bundled 0.9.5) |
| Toolkit and rendering | Rust with GPUI; terminal state through vendored Ghostty (libghostty) | SwiftUI/AppKit; native Core Text drawing of Herdr's cell surfaces |
| Structure | Spaces, tabs, splits, agents rail, peek, command palette | Spaces, tabs, splits, agents list, command palette |
| Customization | Layouts and JavaScript mods (QuickJS); mods can run programs, read files and use the network | Native settings and the TUI's `config.toml` |
| Files and Git | Basic; Markdown/image/PDF previews and Files/Changes toggles are open requests ([#91](https://github.com/herdrdev/herdr-app/issues/91), [#168](https://github.com/herdrdev/herdr-app/issues/168)) | Explorer, editor, diffs, history, branches, worktrees, project search |
| Remote | SSH machines through Core; each machine's core stores its own structure | SSH profiles saved in Herdr, `remote-api-bridge`, SSH file transport |
| Mobile | Official iOS/iPadOS/Android apps over SSH, Core only | Companion Android app (unpublished) through tunnel or direct SSH, TUI `remote-api-bridge` |
| Agent state | Programs report it through OSC 7501; no detection | TUI's screen detection and integrations |
| Resume after reboot | Fresh shells; conversations not resumed | TUI restores layouts and resumes supported agent sessions |
| Notifications | macOS Notification Center alerts requested ([#120](https://github.com/herdrdev/herdr-app/issues/120), [#634](https://github.com/herdrdev/herdr-app/issues/634)) | Herdr's sounds, toasts and system notifications |
| Updates and privacy | SHA-256 checked against the release manifest, no separate signature; telemetry on by default | Sparkle with EdDSA signatures; no telemetry |
| macOS Intel | Not shipped | Universal build |

The app ships fixes several times a day, so this snapshot will age fast. Its open issues match features wooloo already has (previews, Git panels, notifications, Intel). That gap may close.

## Open-source projects responding to the split

Found with GitHub searches for `herdr`, `herdr-core` and `herdr tui` and the TUI's fork list on 2026-11-16. Stars and descriptions are from GitHub that day; nothing was installed or run. Hundreds of other repositories are mods, layouts, plugins and orchestration scripts; they are left out. The search found no bridge that serves the TUI's socket API (`herdr.sock`, `herdr-client.sock`) on top of Core, so existing TUI clients such as wooloo cannot reach Core sessions through one.

### Terminal UIs on Core (replacing the TUI)

These answer [Core #25](https://github.com/herdrdev/herdr-core/issues/25). All of them rebuild spaces and tabs on top of Core, mostly by sharing the app's private `herdr-app` document.

| Project | Approach |
| --- | --- |
| [followcat/hc-tui](https://github.com/followcat/hc-tui) (Rust, ★15, v0.1.0; ★66, v0.1.32 as of 2026-12-11) | TUI look and keys over `hc`, local or `--remote` over SSH. Reads spaces and tabs from the `herdr-app` document. Status only for programs that report OSC 7501. Never writes `herdr-app`; keeps its own `hc-tui` document |
| [lukeed/rodeo](https://github.com/lukeed/rodeo) (★8; ★18, v0.2.1 as of 2026-12-11) | Keyboard-first TUI over `hc` 0.1.18+. Shares spaces, tabs and panes with the desktop app both ways |
| [xxb/herdr-tui](https://github.com/xxb/herdr-tui) (`hct`, ★1; v0.25.0 as of 2026-12-11) | Reads and writes `doc("herdr-app")`, syncing with the desktop and Android apps |
| [MohammedRashad/herdr-tui-support](https://github.com/MohammedRashad/herdr-tui-support) (Python) | Describes itself as replacing "the removed TUI" for phone SSH use. Takes structure from the app's own CLI (`herdr-app ls`/`do`), so it needs the app running; falls back to `hc` alone |
| [SuTang-vain/herdr-core-tui](https://github.com/SuTang-vain/herdr-core-tui) | Experimental: the Herdr TUI itself with a herdr-core pane backend |
| [takagiy/herdr-core.nvim](https://github.com/takagiy/herdr-core.nvim), [bunnylushington/herdr-core-mode](https://github.com/bunnylushington/herdr-core-mode), [moneylobster/herdr-core-el](https://github.com/moneylobster/herdr-core-el) | Core clients inside Neovim and Emacs |

### Desktop and mobile clients that speak both backends

| Project | Approach |
| --- | --- |
| [sheprd-labs/sheprd](https://github.com/sheprd-labs/sheprd) (Rust/GPUI, ★2313, macOS/Linux/Windows; formerly `penso/herdr-gpui`) | The closest analogue to wooloo. It is a native client of the TUI server ("Herdr 1", terminal cells from `herdr-client.sock`) and adds "Herdr 2" (Core) terminals. Its own `sheprd-terminal` emulates Core's raw output and draws it with the same painter. Core has no workspaces, so Sheprd keeps its own per host. Releases bundle a pinned herdr-core. Both kinds of tab live side by side in the same workspaces; nothing migrates between them |
| [ZingerLittleBee/Heeler](https://github.com/ZingerLittleBee/Heeler) (iOS/iPadOS, ★900) | Over SSH to the TUI (a streamlocal channel onto `herdr.sock`), the desktop app/Core, or tmux. libghostty renders the terminal |
| [0cv/herdr-mobile-relay](https://github.com/0cv/herdr-mobile-relay) (★381) | Mobile web app with relays for the TUI (0.7.5+) and for herdr-app/`hc` (tested with core 0.1.18, app 0.1.13) |

### Core-only clients

Mobile and web clients for Core: [afloury/wherdr](https://github.com/afloury/wherdr) (browser and phone, talks to `HC_SOCKET`), [juanibiapina/herdr-mobile](https://github.com/juanibiapina/herdr-mobile), [tajchert/flocket](https://github.com/tajchert/flocket), [lucasscariot/herdie](https://github.com/lucasscariot/herdie), [isaacasamoah/voyagershell](https://github.com/isaacasamoah/voyagershell) (a workspace built on Core). [Heretikio/herdr-wake](https://github.com/Heretikio/herdr-wake) starts Core at boot and resumes agent sessions, a stopgap for #15. [devswha/ovis](https://github.com/devswha/ovis) (★2082) is a browser and phone client for the TUI (0.9.0+) whose desktop build has terminals of its own.

### TUI forks that keep the original protocol

| Project | What it changes |
| --- | --- |
| [hdosys/herdr-ext](https://github.com/hdosys/herdr-ext) ("Herdr Extended", ★11) | An upstream-first patch queue on 0.9.5 (release 2026.10.29.1: fixes for terminal crashes, shutdown session preservation, live Unix sockets). The executable, config, state, sessions, sockets and protocol stay `herdr`, and attachment negotiates the upstream endpoint protocol. A candidate source for wooloo's bundled runtime if upstream TUI fixes stop |
| [wkentaro/lawn](https://github.com/wkentaro/lawn) | Forked at `ee5bfb50` (0.9.5). Adds a `pane_presentation_v1` capability for "parking". Older servers keep working without it, which shows forks extending the protocol through capability negotiation |
| [Rivaldito/shepherd](https://github.com/Rivaldito/shepherd) | Forked at `ee5bfb50`. Adds orchestration (roles, patterns, worktrees, an event bus), turns off upstream update checks, and follows upstream with a sync routine |
| [jerryfane/herdr](https://github.com/jerryfane/herdr) | Server features for the Herdrup iOS app: messaging, push notifications, a live streaming terminal. Published as preview builds |
| [andreconde21/sheprd](https://github.com/andreconde21/sheprd) | A client-side fork (different from sheprd-labs) with cross-machine project groups; talks to stock servers |

### What this means for wooloo

- **Sheprd shows a dual-backend path that works**, and it competes with wooloo directly: TUI cells where a TUI server exists, its own emulator for Core output, workspaces kept by the client, and a pinned core bundled with the app. It is the reference to study before wooloo's Core proof of concept.
- **The `herdr-app` document is becoming a de facto shared format.** At least three Core TUIs read it, and two write it, without the guarantee asked for in [App #43](https://github.com/herdrdev/herdr-app/issues/43). A wooloo Core client could join that convention for interoperability with the app and phones. It should read it defensively and write it only with compare-and-set on the version.
- **The TUI protocol is fragmenting through forks.** Forks are extending it (`pane_presentation_v1`, Herdrup's streaming terminal). wooloo should keep negotiating capabilities, as it does with `surface_codecs`, rather than assume a server is upstream 0.9.5.
- **Herdr Extended is a fallback** if the TUI stays unmaintained: it keeps the protocol and state layout that wooloo bundles today. Before relying on it, check that its release assets and checksums can replace `scripts/bundle-herdr.sh`'s GitHub source.
- **Naming in the community:** Sheprd calls the TUI server "Herdr 1" and Core "Herdr 2". herdr.dev uses neither name.

## Impact on wooloo's development

### What wooloo depends on, and Core lacks

| wooloo component | TUI contract it uses | Core equivalent |
| --- | --- | --- |
| `HerdrStore`, `HerdrEventStream` (`HerdrConnection.swift`) | `herdr.sock` JSON: `session.snapshot`, `events.subscribe`, about 30 `workspace.*`/`tab.*`/`pane.*`/`layout.*` methods and events | `terminal.*` and `events.subscribe` over JSON-RPC. No workspaces, tabs or splits: the app keeps those in a private document |
| `HerdrSurfaceStream`, `HerdrSurfaceDecoder`, `TerminalPaneView` | `herdr-client.sock`, `shell.surface.v1` cell grid, patches, `surface_scroll`, blobs | `terminal.attach` raw terminal output. The client must run its own emulator (the app uses libghostty) |
| Input (`TerminalInputTests`) | `shell.input.semantic.v1`; Herdr encodes keys | The viewer encodes keys itself (win32-input-mode included); `terminal.keys` exists only for named keys |
| Agents list and alerts (`HerdrNotifier`) | `pane.agent_detected`, `pane.agent_status_changed`, `[ui.sound]`/`[ui.toast]` | OSC 7501 status and `turn`; `herdr.seen` labels; no detection, no sound/toast config |
| Settings (`HerdrConfig`, `HerdrShortcuts`) | `~/.config/herdr/config.toml`, `herdr config check`, `server.reload_config` | `~/.config/herdr-core/config.toml` (shell, draft wait, restore screen); keys belong to each client |
| Remote and mobile (`HerdrRemoteBridge`, `MobileSSHAccess`) | `herdr remote-api-bridge`, `terminal session control` | `hc connect` over SSH; `hc machine` |
| Bundled runtime (`HerdrRuntime.swift`, `scripts/bundle-herdr.sh`) | Herdr 0.9.5 binaries from GitHub releases, wooloo's own launchd job | Core installs itself as "Herdr Core" under launchd and updates itself; release assets are on releases.herdr.dev, not GitHub |

Supporting Core is a second backend, not an upgrade. The terminal path is the largest part: the surface pipeline and its performance work (`docs/perf/README.md`) have no Core counterpart. [SwiftTerm evaluation](swiftterm-evaluation.md) is the starting point for choosing an emulator.

### Risks

1. **TUI stagnation.** If the TUI stays quiet, wooloo keeps 0.9.5's bugs. The upstream requests in `TODO.md` (scrolled patches with graphics, the ~43 fps limit, popup titles as cells) become unlikely to land. The [plugin plan](herdr-plugins.md) targets a TUI-only plugin system.
2. **Audience drift.** The users wooloo targets, developers who want a native window over their agent sessions, are the ones the app is built for. Users who move to the app lose their TUI sessions, and wooloo with them.
3. **Mobile overlap.** The official phone apps cover what wooloo's unpublished Android companion and Remote Access aim to do, but for Core. A companion that only reaches TUI sessions has a shrinking audience. `RemoteAccessLink` and the Android parser change together, so a change of direction costs both.
4. **Contract uncertainty on Core.** Only the OpenRPC schema and the labels document are written promises. Spaces and tabs (the `herdr-app` document, #43), CLI JSON and behavioral defaults (#33), and resume (#15) are not settled. A wooloo Core client that copies the app's structure takes on a private format.
5. **Naming on the Mac.** The app installs `~/Applications/Herdr.app` and a `herdr-app` command. The core installs a "Herdr Core" app and `hc`. The TUI command stays `herdr`. Setup, the session picker and support answers should say "Herdr TUI" wherever "Herdr" could now mean the app.

### Advantages wooloo still has

- It works with existing TUI sessions, which the app cannot open. Users who stay on the TUI, including remote-first users who rely on `herdr --remote` ([Core #25](https://github.com/herdrdev/herdr-core/issues/25)), have few GUI options: among the projects found, only Sheprd also does this (see above).
- TUI resume after reboot and screen-based agent detection work today for agents that do not report OSC 7501.
- Native macOS behavior, Intel support, signed updates, no telemetry, and an editor/Git feature set the app has not reached.

## Recommendations

1. **Keep Herdr TUI 0.9.5 as the production backend.** Nothing upstream retires it, and it is the only backend wooloo can render today.
2. **Stop planning on upstream TUI changes.** Keep the drafted TUI issues in `TODO.md` as optional. Avoid new features that work only with a new TUI release (for example, the popup title proposal), and prefer wooloo-side workarounds.
3. **Use TUI vocabulary in user-visible text.** Say "Herdr TUI" where the README, setup and errors mean the TUI server, so users with the app installed are not confused.
4. **Prepare a backend seam before writing a Core client.** The UI should depend on wooloo's own model (Spaces, tabs, panes, agents, surfaces) rather than on TUI method names, so a second backend can plug in. This is a design step, not a commitment to Core.
5. **Run the Core proof of concept** described in the [0.1.18 protocol review](herdr-core.md#historical-protocol-review), with these additions:
   - Choose a terminal emulator for `terminal.attach` and measure it against `scripts/terminal-bench.sh` baselines.
   - Implement the `herdr.seen`/`herdr.pinned` label contract for the agents list.
   - Subscribe with `docs` to follow `herdr-app` read-only, and document the dependency on its shape until #43 is answered.
   - Run against an isolated `HC_SESSION`, never the user's core.
6. **Decide on the mobile companion separately.** Before publishing it, weigh it against the official Core-only phone apps.

### Decision triggers

Revisit the backend decision when any of these happen:

- An upstream statement on the TUI's future (#63, #115), or a TUI release after 0.9.5, or a long gap with none.
- A Core-native TUI (#25), which would make Core the shared backend for terminal users too.
- An answer on #43 that makes the `herdr-app` document readable by other clients.
- Resume support in Core (#15), which removes the TUI's main remaining advantage for users.
- A wooloo user request to open app/Core sessions.

### Watch list

| Item | Why it matters to wooloo |
| --- | --- |
| [herdr commits](https://github.com/herdrdev/herdr/commits/master) and [releases](https://github.com/herdrdev/herdr/releases) | Whether the backend wooloo bundles is still maintained |
| [App #63](https://github.com/herdrdev/herdr-app/issues/63), [Core #115](https://github.com/herdrdev/herdr-core/issues/115) | Convergence and migration decisions |
| [Core #25](https://github.com/herdrdev/herdr-core/issues/25), [hc-tui](https://github.com/followcat/hc-tui) | Whether terminal users move to Core |
| [App #43](https://github.com/herdrdev/herdr-app/issues/43), [labels.md](https://github.com/herdrdev/herdr-app/blob/master/docs/labels.md) | Contracts a third-party Core client may rely on |
| [App #313](https://github.com/herdrdev/herdr-app/issues/313), [#1800](https://github.com/herdrdev/herdr-app/issues/1800), [#1887](https://github.com/herdrdev/herdr-app/issues/1887), [#1933](https://github.com/herdrdev/herdr-app/issues/1933), [#1560](https://github.com/herdrdev/herdr-app/issues/1560) | Name labels at adoption, rules for writing `herdr-app`, stored vs automatic names from other clients, duplicate Space ids (added 2026-12-11) |
| App `src/mirror.rs`, `src/model.rs` (`space_name`, `tab_name`), `adopt_layout` in `src/window.rs`, `defaults/AGENTS.md` | The de facto Space and tab format and naming rules wooloo follows in shared mode (added 2026-12-11) |
| [Core #15](https://github.com/herdrdev/herdr-core/issues/15), [Core #33](https://github.com/herdrdev/herdr-core/issues/33) | Resume and compatibility guarantees |
| [sheprd-labs/sheprd](https://github.com/sheprd-labs/sheprd), [hdosys/herdr-ext](https://github.com/hdosys/herdr-ext) | A dual-backend native client to compare against; a maintained TUI distribution |
| [Core CHANGELOG](https://github.com/herdrdev/herdr-core/blob/master/CHANGELOG.md), [OpenRPC schema](https://github.com/herdrdev/herdr-core/blob/master/schema/hc.openrpc.json) | API changes before a client is written |
