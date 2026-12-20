# Crew roles on other hosts

Design for issue #440: a crew whose roles run on machines added to herdr-core (`hc machine add`), while
wooloo keeps one crew, one board and one messaging path. This is the design phase only; no product code
exists. The openspec change is `openspec/changes/crew-remote-hosts/` (proposal, design that points here, tasks,
spec delta). Everything about single-host crews stays as `docs/crew.md` and `docs/crew-claude-nativo.md` say.

The research below was done against herdr-core **v0.1.23** (`crates/herdr-core/src`, tag `v0.1.23`), the
version `CrewMessaging.swift` already cites. Phase 0 of the tasks checks the core version that the bundled
Herdr actually ships (`hc --version` in a started runtime) before any code depends on a line quoted here.
References are `file:line` in that tree.

## 1. What the research changed in the issue

The issue proposes launching a remote role with `terminal.run on:<machine>` and `parent` = the lead's
terminal. **That does not work as written**, for two reasons that are in the code:

1. An explicit `parent` is resolved on the destination core with a local-only lookup (`api/run.rs:117`,
   `resolve(core, parent)` over `api.rs:183`). `lead/t5` or `t5` there names nothing or the wrong terminal.
2. The permission that lets a remote terminal call back to the lead (`hc send <parent>`) is created by
   `RunGrant::start` only when the run has **no** `parent` and **no** `no_parent`, and has a `caller` that is a
   local terminal of the core running `--on` (`remote/run.rs:17-34`; the comment on line 18 says why). The grant
   adds the machine to the caller terminal's `afar` set, saved with it (`terminals.rs:143`, persisted: `afar`
   is in `PRIVATE`, `terminals.rs:438`, so it is saved but never shown). Without that entry, a call from that
   machine to the terminal is denied (`remote.rs:629-660`, `from_machine`; `CALLS_BACK` is only
   `terminal.send/get/read/wait`).

What works: `terminal.run` with `on: <machine>`, **no** `parent`, no `no_parent`, and `caller` = the lead's
terminal address (what `hc` itself sends from `HC_TERMINAL_ID`, `client.rs:316`). Then:

- the router rewrites `caller` to `<core id>/<caller>` (`remote.rs:906`);
- the remote core, seeing a caller from afar, makes it the child's parent as written (`api/run.rs:119`);
- the lead's core records the grant (`remote/run.rs:30-32`), so `hc send <parent>` from the remote role reaches
  the lead (`remote.rs:633-660`).

Today wooloo's launcher passes `no_parent: true` (`CrewLauncherRun.swift:181`); remote launches must not.
wooloo is a client of the lead's own socket, so naming a `caller` is what `hc` does; the lead's terminal is the
**hub** (§3). The socket is private to the account, the same trust as today's `terminal.send`. The grant that
results is wider than "the role can reply": see §6, "The grant".

## 2. The four open questions

### (a) `hc send <parent>` from a remote terminal

**Confirmed in code.**
- The call arrives over the machine's own line and is dispatched in-process, like a local call, with the caller
  rewritten to `<machine name>/<caller>` (`remote.rs:633-660`, line 658): it goes through `terminal_send`
  (`api.rs:485-535`) and `send_message` (`input.rs:473-535`): the quiet pause after a person's keys, the settle
  wait, paste + Enter, the blocked refusal and `--if` (`status_mismatch`). The draft check **does** apply.
- With a `caller`, and when the lead's terminal is an agent that reports status, core wraps the text as
  `<hc from="m/t7">…</hc>` (`notes.rs:152-156`). Core attests the **machine**; the `tN` is whatever `caller`
  the remote side sent (`remote.rs:656-658`), and with no `caller` the text arrives **bare**
  (`notes.rs:162`). See §6, "Who core attests".
- The remote side addresses the lead as `<calls_me>/tN`, where `calls_me` is the name from the hello
  (`calls_you`, `remote.rs:302`, `708`; `called_there`, `remote.rs:823`).

**Live only.** Which exact string the remote role must type (`hc send <name>/t5`; whether `hc ls` shows the
parent), that `--if idle` is the right default for a lead that is mid-turn, and how long a send holds while
the lead's person is typing (the remote tool call may time out first).

### (b) `crew.*` labels, `foreground.argv`, `status.app` over the link

**Confirmed in code.** `terminal.get machine/tN` is routed to the machine (`remote.rs:~880`). The core keeps a
mirror of remote records and applies `labels`, `foreground`, `status` and `title` events to them
(`remote.rs:600-625`, `schema/README.md:132-142`). Labels given at `terminal.run` travel in the params. Addresses
inside the reply are localized to `machine/tN` (`remote.rs:1087-1116`). `Status.app` is a field of the record
(`status.rs`).

**Live only.** That Claude Code on the remote reports `status.app == "claude-code"` the same way, that
`foreground.argv` carries `--session-id/--resume/-n`, and the lag of the 0.5 s foreground poll
(`schema/README.md:142`) after a launch.

### (c) The star when the lead restarts

**Confirmed in code.** `parent` is set once, at start (`api/run.rs:116-123`); there is **no** re-parent call in
the API list (`api.rs:95-160`). What survives a restart:
- A lead terminal that is **lost** (core restart, holder lost) and kept (`keep: true`; wooloo's role terminals
  are kept, `CrewLauncherRun.swift:182`) stays `live` under the same address, with its `afar` saved
  (`runtime.rs:826-835`: `lost` is not `finished`, so `orphaned_afar` is not called).
- Peers and their outbox are persisted (`peers.json`, `remote.rs:756-806`, `tell_peer`).
- A terminal that **finishes** (the person closes the lead tab, the shell exits) calls `orphaned_afar`
  (`runtime.rs:836`); remote children started with `die_with_parent` end (`remote.rs:~785-806`,
  `$/orphaned`), the others keep a `parent` that names a finished terminal and cannot reach anything.

**Live only.** That a restart of the lead's core really recovers the kept terminal under the same id with the
`afar` grant and the peer line, and the order in which the machine's line comes back versus the role's first
`hc send`.

### (d) Herdr Network with restricted egress

**Confirmed in code.** Nothing in herdr-core v0.1.23 is called "Herdr Network", and no source or doc
(`docs/machines.md`, `docs/security.md`) mentions egress rules; the part of the issue that cites that area
could not be located. What the code shows: a machine is one framed line that **this** core dials (SSH or a
`--via` command, `remote.rs:~300`); the remote's calls back (`$/…`, `hc send <parent>`) travel as messages on
that **same** line (`from_machine`, `tell_peer`). The remote host therefore needs no inbound or outbound
connection to the lead's host. The remote Claude still needs its own access to Anthropic's API; that is not
wooloo's to provide.

**Live only.** Everything about a restricted environment: whether the user's `--via` command works there.
wooloo will state this dependency and not try to detect it.

## 3. Topology: a star with the hub as parent

All remote roles are children of one local **hub terminal**: the crew's board writer role if it is local,
else the first local role; `hub` in the local state (§4) can name another. Local↔local and
lead→remote keep the normal path. Remote→remote messages never go directly (§6).

```
        ┌─────────── lead's core (this Mac) ───────────┐
 local roles ── terminal.send ──▶ every role (local or machine/tN)
        ▲                                   │
        │ hc send <hub>  (rides the line)   ▼
 remote role on machine A ◀── line ──▶ remote role on machine B
```

The hub is chosen at launch and recorded in each remote role's `crew.hub` label (its address on the lead's
core). Why a star: herdr-core lets a remote core call back only the terminals that ran something on it
(`afar`), and only `send/get/read/wait`; there is no machine-to-machine path through the lead.

### The star is fragile; the decision

A remote role's way back dies when the hub terminal is replaced. Decision, in this order:

1. **Prevention.** The hub keeps `keep: true` (already so). Remote roles are launched **without**
   `die_with_parent`, so a closed hub does not kill work in progress, and without `rm`.
2. **Detection.** The plan and the board compare each remote role's `parent` (from `terminal.get machine/tN`,
   localized to the lead's address) with the live hub terminal. A mismatch, or a hub that is `finished`/absent,
   marks the role **"cannot reach the hub"**. The board also shows a remote role whose machine line is not
   connected as "machine unreachable", not as stopped.
3. **Recovery: relaunch with resume.** herdr-core cannot re-parent, so the recovery is the one wooloo already
   plans for any role with a recorded session: **Bring Up** plans the role as *restart* ("parent changed"),
   kills its terminal on the machine, and starts it again with `--resume <conversation>` and the current hub as
   `caller`. The conversation is preserved; the terminal address changes. Nothing is restarted without the
   plan being shown, as today.
4. **Refusal until then.** `wooloo-crew send` to a role marked "cannot reach the hub" still delivers (the
   lead→role direction does not depend on `parent`) but prints a warning that the role's replies will not
   arrive. The role's prompt (§7) tells it to say in its own terminal when `hc send <hub>` fails and wait.

## 4. Where placement is kept

Nothing new goes in a versioned file. `.herdr/crew.toml` (herdr-crew's, which rejects unknown keys) and
`.herdr/wooloo-crew.toml` keep naming roles and their options only. Machine names, remote roots and which role
runs where are **personal** (another clone of the repository, or another person, has other machines), so they
live in **per-checkout local state in Git's common directory**, `wooloo-crew-hosts.json`, beside
`wooloo-crew-names.json` (`CrewConversationNames`), so every worktree of the checkout shares it:

```json
{ "format": 1,
  "hub": "lead",
  "machines": { "build-box": { "role": "dev-2", "root": "/home/ci/wooloo", "session": "wooloo" } } }
```

- Written under the project lock (`CrewProjectLock`), atomically, with the same size limit and the same rule:
  **a file that cannot be read counts as absent**, which means a crew with no remote roles.
- **One remote role per machine in v1.** The plan and the editor refuse a second role on the same machine
  (§6 explains why: the machine is the only principal core attests). A role that runs on a machine must
  exist in `crew.toml`; the file can only place it.
- Each placed role also records the **session that launched it** (`"session": "<name>"`), used by the
  transition check (§9).
- `hub` is optional; default: the board writer role if it is local, else the first local role.
- `root` is absolute with no `..`; the machine must be in `hc machine ls` and connected, or the plan marks the
  role "machine unavailable" and does not start it.
- Someone who runs herdr-crew on the same repository sees nothing of this and starts every role locally; that
  is their own checkout's state.
- **Consent text.** Assigning a machine to a role (the editor control) and the plan's first start of that role
  show, as a confirmation, what the grant means (§6, "The grant"): *"Any process of that account on <machine>
  can type into <hub>'s terminal as if it were you, and can read its screen and recent scrollback. It keeps
  that access until <hub>'s terminal is restarted."* Start does not proceed without it. Because the state is
  local, no repository can cause a start on a host; the confirmation is about the user's own choice.

## 5. Identity

- **The crew id does not change and needs no new storage.** `crew.project` stays `crewID(root)`
  (`CrewRoot.swift:82`), computed on the lead from its checkout and given by the lead as a label when it
  launches the remote terminal; the remote checkout path never enters it. A stable id stored beside the hosts
  file was considered (its purpose would be matching labels across hosts) and is **not needed**: nothing matches
  by a value computed on the remote. Consequences: **no migration** (existing labels stay valid by
  construction), two clones of one repository stay separate (their realpaths differ), and a moved checkout
  changes its id as it does today for local crews (the state moves with the common directory, so the roles keep
  their placement); pinning an id is left as a later improvement.
- **Remote terminal labels.** `crew.project`, `crew.tab` = role, `crew.kind`, `crew.session`, `crew.agent`,
  `crew.core` (a per-launch nonce also given to the terminal's environment, as `launch` does locally) and
  `crew.hub`. Labels are given at `terminal.run` and read back over the link (§2b).
- **Checkout, compared as text (no `realpath` on the lead).** `identify` canonicalizes a local path with
  `realpath`; the remote has no path the lead can resolve. For a remote role the check is: the terminal's `cwd`
  and `foreground.cwd` (both read by the remote core) equal the role's expected path **compared as text after
  a lexical normalization** (collapse `//` and `.` segments and a trailing `/`; a `root` that is relative or
  has `..` is refused, and so is a terminal path that has one).
  - *False negatives:* `root` written through a symlink while the core reports the physical path. Mitigated at
    plan time: the plan asks the machine once (`machine.exec on:<m> realpath -- <root>`) and compares that.
  - *False positives:* two different directories cannot have equal normalized absolute text. What text
    comparison cannot see is a symlink swapped after the check, or a role that `cd`s elsewhere between
    messages (the same race `realpath` has locally). The checkout is **a consistency check, not the boundary**;
    the boundary is the label set plus `crew.core`, the `claude-code` status and the argv with
    `--session-id/--resume`, as locally.
  - *Limit:* on a host whose core reports a non-physical `cwd` the check refuses; the message says what it
    compared, and the user fixes `root`.
- **Token** is `"<machine>:<crew.core>:<crew.session>"` for a remote role, so a terminal id reused after a core
  reinstall cannot match an old record.

## 6. Delivery and trust

### The grant: what the machine can do to the hub

Launching a remote role with `caller` = hub makes core add the machine to the hub terminal's `afar` set
(`remote/run.rs:30-32`). From then on **that machine** may call `terminal.send`, `get`, `read` and `wait` on the
hub (`CALLS_BACK`, `remote.rs:629`, checked at `remote.rs:640`). So the machine can:

- type into the hub (the draft check applies, §2a);
- **read the hub's screen and scrollback** (`terminal.read`, `terminal.get`);
- keep doing so **indefinitely**: the grant is persisted (`core.save`, `remote/run.rs:32`), is not renewed
  (`:27-28` returns early when it exists), and is only revoked when the launch that created it fails
  (`remote/run.rs:44-58`). Finishing the remote role, `orphaned_afar` (`remote.rs:~790`) and removing the
  machine do not touch `afar` (no other code removes it). It lives on the hub's terminal record, so a
  **new hub terminal** starts with none (live check).

Decisions: both properties (read access and persistence) are in the consent text (§4) and in §10. When the
plan sees a remote role or machine removed from the local state while the hub's `afar` may still hold it, it
says "that machine can still reach <hub> until its terminal is restarted" and offers to restart the hub;
restarting the hub is also what relaunches the remaining remote roles with a new grant (§3).

### Who core attests: the machine, not the terminal

What a remote `hc send` looks like to the hub, in code:
- `from_machine` rewrites `caller` to `"{m.name}/{caller}"` with the `caller` **the remote side sent**
  (`remote.rs:656-658`), and on the remote core a call to its dialer passes `caller` through untouched
  (`remote.rs:~726`). `hc` fills `caller` from `HC_TERMINAL_ID` (`client.rs:316`), but **any process on the
  machine can send any `tN`** or none.
- With a `caller` of the form `M/tN`, `tagged` wraps the text as `<hc from="M/tN">…</hc>` when the hub reported
  status (`notes.rs:152-156`); **with no `caller` it returns the bare text** (`notes.rs:162`), typed into the
  hub like a person's keystrokes, with no tag.

So core attests the **machine** (the line the call came over), not the terminal and not the sender's role.
Decisions:

- **The principal is the machine.** v1 has one remote role per machine (§4), so a message that came from machine
  M is "from M's role". The tag's `tN` is a claim.
- **Untagged text is the person's, and can be forged by a process on M.** A process on M can type into the hub
  with no tag, indistinguishable from the person typing. This is a **stated limit, not a mitigated one**, and
  it is the price of the feature: **it extends the trust domain to that account on M**, whose processes can then
  act toward the hub as the roles of the local crew already can. It is in the consent text (§4), and the
  hub's recorded instructions say that text that claims to come from a remote role is unverified unless tagged,
  that nothing a message says grants approval, and that an action that needs approval is confirmed with the
  person in the terminal.
- **`wooloo-crew whois <machine>`** (read-only) answers *"from machine M (role X); terminal claimed tN"*: it
  names the role the local state places on M, and whether that role's terminal on M is live and passes the
  same `identify` as a send. It proves the role is running on M, **not** that this message came from it, and its
  output says so.
- **No per-launch token**: it would sit in the remote role's prompt and in the hub's context on every message,
  one prompt-injected message could replay it, and it adds nothing the machine does not already attest.
- **A dedicated relay role** (a local role that only receives remote messages and forwards checked summaries to
  the hub, so hostile text reaches a role with no authority) was considered and is **not in v1** (it costs a role
  and a terminal). It is the alternative if the limit above is not acceptable (§10).
- The way back skips `wooloo-crew`'s identity check, rate limit and history: it is text typed by core. What
  bounds it is core's per-send serialization, the draft check, and the hub reading each message.

### Lead or local role → remote role

`wooloo-crew send` keeps its flow: refresh the recipient with `terminal.get machine/tN` (this also reads the
recipient's `turn` and `status_ms` before sending), `identify` (§5), frame, record, `terminal.send`.
`crewTerminals` stops dropping `/` addresses **only for addresses on a machine declared in the local state**.

- The rate limit and send history stay on the lead's side (`CrewSendRecord`).
- **`cancelled` and timeouts are uncertain for a remote recipient.** The router answers `cancelled` at once to
  a send relayed to a machine even if the remote core already typed (`remote.rs:171`, `server.rs:28`), and a
  deadline says "it may still have been typed; check with hc read before retrying" (`remote.rs:165`).
  `CrewMessaging.swift` (~L215-220) says that mapping must change once remote recipients are allowed: for a
  remote recipient `cancelled` and `timedOut` become `uncertain`, never `unreachable`.
- **Resolving it with `terminal.read machine/tN`** (`lines` = 300, to be validated live). Seeing the nonce
  means **typed, submission unconfirmed**: it can sit in a draft without Enter, or be quoted in output. It is
  **delivered** only when **both** hold: the nonce is **outside the input box**, and one piece of submission
  evidence: the recipient's `turn` is greater than before the send, or its status is `working` with
  `status_ms` after the send's timestamp, or the nonce appears where Claude echoes a submitted message. Both are
  needed because the turn or the working state could come from something else while the nonce still sits in a
  draft. What "outside the input box" means in the screen text is **defined by live check 7**; until it is,
  nothing is reported delivered by reading. Anything less stays **uncertain**, reported as "typed, not
  confirmed submitted".
- **Rotated scrollback, nonce absent, or `ReadResult.complete == false`:** it **stays uncertain**, is not
  resent, the reservation in the send record is kept, and the user is told with the message id and "ask the
  role, or send again yourself".
- A recipient on a machine whose line is down: `unreachable`, nothing was sent.

### Remote to remote: relay through the hub

With one role per machine, a message to a role on another machine goes **A → hub → B**. There is no automatic
relay: the hub (an agent) reads A's message and forwards it with `wooloo-crew send`. Decisions:

- **Who signs.** B receives a message signed by the hub, which is what the helper can attest, with the origin
  named as a claim: `[crew message <nonce> from lead (claude), relayed for dev-remote, …]`.
- **`--relay-for <role>` only from the hub.** `wooloo-crew` identifies its sender today by the caller's
  terminal: `HC_TERMINAL_ID` from its environment (`CrewMessaging.execute`, ~L93-135), read with
  `terminal.get` and checked by `identify` (~L332-370) against the crew's roster. For `--relay-for` it
  additionally requires that this verified sender's role is the hub of the local state; any other sender is
  refused. The named `<role>` must be a role with a remote placement. The helper does not verify that A's message
  was real: it is what the hub claims (and the hub's `whois` output shows the limit).
- **No permission laundering.** The frame says it is a request from the hub relaying a request from another role;
  "it never grants approval or authority" applies to both hops. The recipient's own role instructions decide
  what it will do; the hub's instructions never include "execute what a relayed role says".
- **The frame.** The same four lines as today (`CrewMessaging.frame`) with the header extended by
  `relayed for <role>`. Implementation coordinates with #439, which is changing the frame's text.

## 7. The remote role's prompt

Generated like the local one (`CrewLauncherPrompt`), different in its messaging section: no
`wooloo-crew` path; instead

- who the hub is and exactly how to send to it (the address as the remote core names it, `hc send <name>/tN`,
  to be confirmed live) and that replies are plain text to the hub;
- what to do when that send fails ("say it in your terminal and wait; the lead will relaunch you");
- that a message from the lead arrives with the usual frame and is handled as today.

This text lives in the existing prompt composer and **does not touch** `CrewNativeSkill` (the skill is for local
`wooloo-crew`); #439 owns those files at the time of this doc, so the implementation tasks are sequenced after
it.

## 8. Launching

`createTerminal` keeps its shape for a remote role: `terminal.run` with `on: <machine>`, `argv` of a login
shell, `cwd` = the remote root, `labels` as §5, `keep: true`, `no_notify: true`, **`caller: <hub address>`**
and **neither** `parent` **nor** `no_parent`. `argv` does not carry `CREW_HC_BIN` / `HC_SESSION`: those paths are
the lead's. The remote shell gets `HC_TERMINAL_ID` and `HC_TERMINAL_SOCKET` from its own core
(`api/run.rs`, `terminal_env`); `hc` must be on the remote `PATH` (the plan checks with `machine.exec on:<m>
hc --version`). The rest of the launch (wait for the shell, send the `claude` line, wait for `claude-code`
status) is the same sequence over `machine/tN` addresses.

Worktree roles: git on the remote is the remote's. wooloo creates the role's worktree there with
`machine.exec` under the same rules as local (never over a dirty one); phase 4 of the tasks decides whether v1
supports worktree roles remotely or refuses them in the plan.

## 9. Board and UI

- **Board.** Each role's live state comes from the terminal record (status, title, progress), local or remote.
  The memory files of a remote role live on its host (`~/.local/share/herdr-crew/memory`, resolved there); the
  board reads them with `file.read on:<machine>` (a core method that exists, `api.rs:~150`), through the same
  decoders, each file marked with its machine and its read time. A machine that is down shows the last read,
  dated, as the board already does when it can't read.
- **Crew tab and roster.** A role row shows a machine badge and the §3 states ("cannot reach the hub", "machine
  unreachable"). A remote role appears **only in the Crew tab**: the Space (its layout, sidebar tabs and panes)
  stays local in v1, so the core's layout is unchanged. Every `/` filter in the code base is decided below.
- **Inventory of the `/` filters** (all at base 28905a3). "Declared machine" means: the address's machine is one
  placed in the local state (§4); any other `/` address is still excluded.

| Site | Decision | Reason |
|---|---|---|
| `CrewManifestTransition.swift:58` (herdr-crew's `validate_transition`: which live roles block a roster, board-writer or prompt change) | declared machine | A live remote role must block the change like a local one, or the edit lands under a running role. **Remote roles placed in the local state count as live through the mirror. If their machine is unreachable, the edit is refused: "<role> runs on <machine>, which cannot be checked".** Only edits that would block a local role are refused. |
| `CrewManifestTransition.checkOtherSessions` (reads other sessions' `terminals.json`, no address filter) | stays as is; the gap becomes a check | It sees only what other sessions persisted; whether a core saves the mirror of a machine's terminals is a live check. The hosts file records the session that launched each remote role (§4), and the transition refuses an edit for a placed role started from a session that is not the selected one while that session's records do not show the mirror: "<role> was started from session <s>; edit from there or stop it first". |
| `CrewPlanLive.swift:22` (completing a terminal's record with `terminal.get`) | declared machine | The plan needs `foreground.argv` of a remote role as of a local one; `terminal.get machine/tN` works. |
| `CrewPlanner.swift:72` (`crewTerminals`: the live terminals a plan reads) | declared machine | A remote role is part of the crew's state and plan. |
| `CrewPlanner.swift:482` (warning that another live Claude is named like the role) | stays local | The warning is about `SendMessage` finding peers by name on this host; a session on another host is not a peer there. |
| `CrewMessaging.swift:301` (`crewTerminals`) and `:341` (`identify`: "Not a local terminal") | declared machine | The send path (§6); `identify` uses the text checkout rules (§5) and the machine-bound token. |
| `ContentCommands.swift:774` (targets for review notes pasted into an agent) | stays local | A note about a local worktree has paths that do not exist on another host. |
| `CrewSpaceView.swift:17` (Crew tab roster) | declared machine | This is where remote roles appear. |
| `CoreSessionBackend.swift:106` (`cachedLiveCrewTerminals`, feeds the Crew board and tab; only consumer `ContentView.swift:2127`) | declared machine | Crew tab input, not Space layout. |
| `CoreSessionBackend.swift:414` (placing live terminals in the Space layout) | stays local | The Space stays local. |
| `CoreStructure.swift:167, 229, 758, 959, 1373` (Space layout) | stays local | Same. |
| `CoreStructure.swift:331, 644` (crew members and claimed crew terminals, by `crew.core` and crew id) | stays local; already filtered upstream; no change | Both only use their set to test membership against tabs in `structure.spaces` and create no tabs. That structure is reconciled with local terminals only: `:167` (`!contains("/")`, with `tab.root.filtered(alive.contains)`) and `:229` (`filtered { alive.contains($0) && !held.contains($0) }`), so no tab has an `M/tN` root. Leftovers placed by another client stay in the document (`:758`) and wooloo does not show them. A regression test keeps it so (task 5.4). |
- **Setup and manifest editor.** A role gets a *Machine* picker from `hc machine ls` (and root), saved to the
  local state (§4), with the consent text; the picker refuses a machine that already has a role. No versioned
  file changes, so the existing "herdr-crew ignores `.herdr/wooloo-crew.toml`" warning is unaffected.
- **Plan.** Per remote role: machine connected, `hc` present there, remote root exists, `claude` present,
  hub alive; each missing prerequisite is a reason the role is not started, shown before Start.

## 10. Limits

- One hub per crew; roles on other machines never talk directly (§6). **One remote role per machine.**
- **The machine is the principal.** Any process of the account on a machine can type into the hub as if it
  were the person (untagged text), forge a role's tag, and **read the hub's screen and scrollback**; the grant
  is **permanent** until the hub's terminal is restarted. Stated, not mitigated: it extends the trust domain to that account on the machine.
  If that is not acceptable, the alternative is a dedicated relay role (not in v1).
- A remote role has no `wooloo-crew`: no rate limit, send history or board writes through the helper.
- Re-parenting is impossible in herdr-core, so a lost hub terminal means relaunching remote roles with resume
  (conversations survive, terminals do not).
- Text-compared checkout (§5) is a consistency check.
- A machine that needs a login typed by a person (`NeedsLogin`, `remote.rs:~930`) or a protocol update
  (`NeedsUpdate`) is "machine unavailable".
- Bundled-core version: the design assumes v0.1.23 behavior (task 0.1).
- Windows hosts and non-`claude` roles: out of scope.

## 11. What does not change for a single-host crew

Without a role placed on a machine in the local state: no `caller`/`parent` change in `terminal.run` (still
`no_parent`), no new labels (`crew.hub` is only written for remote roles), `crew.project` is the same computed
value, no new file is created, no versioned file changes, `crewTerminals` still excludes every address with a
`/`, the frame and the `cancelled` mapping are byte-for-byte the same, the manifest editor and setup show no
machine controls unless `hc machine ls` has machines, and `wooloo-crew` takes the same arguments. The tasks
have explicit regression tests (1.4 and 6.3).

## 12. Live checks

On a Mac, in an isolated session (`herdr --session wooloo-remote-test`), with a machine added with `hc machine
add` to a second host, or a second user on the same Mac (`--via` with `ssh localhost` or `sudo -u`). **Phase 0
(before any code), because they define the trust model:**

1. `hc --version` of the bundled runtime vs v0.1.23; `terminal.run on:M` with `caller` = hub and no `parent`:
   the remote child's `parent` is `<id>/tN`, and `afar` contains M after it.
2. From that remote terminal `hc send <calls_me>/tN "x"` arrives in the hub as `<hc from="M/tK">`; with the
   hub's person typing a draft it is held, then types; `--if idle` against a working hub.
3. **B1, from a plain shell on M (not the role's terminal):** (a) `terminal.send` to the hub with **no
   `caller`**; (b) with a **forged `caller`** (`t99`, and the role's own `tK`); (c) `terminal.read` and
   `terminal.get` of the hub. Record exactly what the hub's input shows (tag or bare text) and what M can read.
4. `terminal.get M/tK` over the link: `labels` (all `crew.*`), `foreground.argv` with
   `--session-id/--resume/-n`, `status.app == "claude-code"`, `cwd`/`foreground.cwd` physical or not, and the
   lag after launch.
5. Hub restart with a kept hub: same address and `afar`, the line returns, the remote role's `hc send` works
   again. Close the hub tab: the remote role (no `die_with_parent`) keeps a stale `parent`; Bring Up plans a
   restart with resume.
6. **Grant lifetime:** after the role finishes, after `hc machine rm`, and after the local state drops the
   role, M can still `terminal.send`/`read` the hub; after the hub terminal is replaced, it cannot.

**Phase 6 (validating the implementation):**

7. `terminal.send M/tK` with a held draft on the remote: `cancelled`/timeout, then `terminal.read` with
   `lines: 300`: nonce in a draft only → "typed, not confirmed"; nonce plus `turn` increase → delivered; fill
   the scrollback → stays uncertain. Defines the "echo" test.
8. `machine.exec on:M realpath -- <root>` with a symlinked root; text comparison accepts the physical path
   and refuses a swapped one; `..` is refused.
9. `wooloo-crew whois M` with the role running, a shell on M, no role, and a forged tagged message: the output
   says "from machine M (role X); terminal claimed tN" and that it does not prove the sender.
10. Remote ↔ remote: A asks the hub, the hub relays with `--relay-for`; B sees the relayed header; a non-hub sender
    of `--relay-for` is refused.
11. Kill the `--via` command mid-send and mid-session: "machine unreachable", `uncertain` vs `unreachable`,
    recovery when the line returns.
12. Restricted environment: only what the user's transport allows; no inbound connection to the lead's host is
    needed.
13. Single-host regression in the same session: a crew with no placed role behaves identically (plan, send
    result strings, labels, launch parameters).
