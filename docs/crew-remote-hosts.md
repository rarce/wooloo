# Crew roles on other hosts

Design for issue #440: a crew whose roles run on machines added to herdr-core (`hc machine add`), while
wooloo keeps one crew, one board and one messaging path. The code is written, and what needs a real Claude or a
Mac is still to be checked (`docs/crew-remote-mac-check.md`); `docs/crew.md` says how it is used. The openspec change is `openspec/changes/crew-remote-hosts/` (proposal, design that points here, tasks,
spec delta). Everything about single-host crews stays as `docs/crew.md` and `docs/crew-claude-nativo.md` say.

The research below was done against herdr-core **v0.1.23** (`crates/herdr-core/src`, tag `v0.1.23`), the
version `CrewMessaging.swift` already cites. Phase 0 (live checks 1-6 of §12) then ran against two real
herdr-core instances on Linux, in Docker, on **0.1.22** (the version the app pinned then;
`HerdrCoreInstall.swift` pins 0.1.23 since #507) and **0.1.23**; §12 has the results version by version and
`scripts/crew-remote-checks/` the harness. Where a result changed a decision, the section says so. What needs a
real Claude or a Mac is marked **pending (Mac)** in §12. References are `file:line` in that tree.

**Precondition for shipping #440: the pinned herdr-core is at least 0.1.23** (§10).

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

Verified live (check 1): the run's reply has `"parent":"t1"` on the hub and `"parent":"hub/t1"` on the machine, and the
hub terminal's saved record gains `"afar": ["<the machine's core id>"]` (absent before the run). **One more
parameter is needed:** a remote child ends when its parent terminal is killed unless the run also passes
`outlive_parent: true` (§3, §8).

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

**Verified in Docker (check 2, 0.1.22 and 0.1.23).** The remote role types `hc send <hub core's name>/tN "…"` (in
the test `hc send hub/t1`; `hc` fills `caller` from `HC_TERMINAL_ID`) and the hub's program reads
`<hc from="m/t1">…</hc>` (inside bracketed-paste markers when the program enabled them). `--if idle` against a
`working` hub is refused with `status_mismatch` ("t1 is working, not idle", "nothing was typed"). With the hub's
person typing a draft (a real attached client), the send **blocks until the person presses Enter** and then types after
the draft's line, and returns normally (`{"started":true,"status":"working","turn":3}`, rc 0, after 10.2 s); a draft left
alone makes the send return after `draft_wait` (58 s of 60, rc 0, `"status":"idle"`) and then **the message is appended
to the person's draft and submitted with it**: one line, `second draft<hc from="m/t1">…</hc>` (inside the paste markers).
A role's own tool call may time out before 58 s; that is the real Claude's (pending Mac). That is core's
behavior, the same for a local send, and a candidate for an upstream report; it is a risk of the feature (§10) and
check 7 looks at it. The hub core's name is `server.status`'s `core.name` (the host name on Linux).
**Pending (Mac):** the same with a real Claude (how its TUI takes the pasted tagged text and a held draft), the name a
Mac's core gives itself, and the `notes = false` and `draft_wait = 60` settings of `~/.config/herdr-core/config.toml`
(only the defaults were exercised).

### (b) `crew.*` labels, `foreground.argv`, `status.app` over the link

**Confirmed in code.** `terminal.get machine/tN` is routed to the machine (`remote.rs:~880`). The core keeps a
mirror of remote records and applies `labels`, `foreground`, `status` and `title` events to them
(`remote.rs:600-625`, `schema/README.md:132-142`). Labels given at `terminal.run` travel in the params. Addresses
inside the reply are localized to `machine/tN` (`remote.rs:1087-1116`). `Status.app` is a field of the record
(`status.rs`).

**Verified in Docker (check 4).** Over the link `terminal.get machine/tN` returns every `crew.*` label as sent;
`foreground.argv` carries `--session-id <uuid> -n <name> --append-system-prompt-file …` (`--resume` is only another
word in the same line); `status` is `{"app":"claude-code","state":"idle"}` once the program reports it. The
top-level `cwd` is **the cwd the run asked for, not resolved** (`/home/agent/link` for a symlink) and
`foreground.cwd` is the process's **physical** directory (`/home/agent/work`); §5 uses `foreground.cwd`. Lag after
sending the launch line, seen identically from the hub and from the machine at 100 ms polling: `status.app` 0.35-0.36 s,
`foreground.argv` 0.46 s on both versions (a Python script's start-up; one early hub sample had `status` already set while
`foreground` was still the shell, so `foreground` can trail `status`).
**Pending (Mac):** the real Claude's `foreground` (a Node process: name and argv as core reports them), its real
start-up lag, and `--resume` after a restart.

### (c) The star when the lead restarts

**Confirmed in code.** `parent` is set once, at start (`api/run.rs:116-123`); there is **no** re-parent call in
the API list (`api.rs:95-160`). What survives a restart:
- A lead terminal that is **lost** (core restart, holder lost) and kept (`keep: true`; wooloo's role terminals
  are kept, `CrewLauncherRun.swift:182`) stays `live` under the same address, with its `afar` saved
  (`runtime.rs:826-835`: `lost` is not `finished`, so `orphaned_afar` is not called).
- Peers and their outbox are persisted (`peers.json`, `remote.rs:756-806`, `tell_peer`).
- A terminal that **finishes** (the person closes the lead tab, the shell exits) calls `orphaned_afar`
  (`runtime.rs:836`); remote children that end with their parent (`remote.rs:~785-806`, `$/orphaned`) end, the
  others keep a `parent` that names a finished terminal and cannot reach anything. **Correction from the live check
  (5d, 5e):** a remote child ends with its parent **by default**: the machine's own record says `die_with_parent: true`
  although the request had no such member, and `die_with_parent: false` in the request is ignored. Only
  `outlive_parent: true` (`hc run --outlive-parent`) makes the child survive. §3 and §8 use it.

**Verified in Docker (check 5, 0.1.22 and 0.1.23).** With a kept hub terminal, a core restart keeps the address and the
`afar` grant, the machine's line is `connected` again and the remote role's `hc send` works in all three kinds of restart:
- `hc server restart` (live handover) and `kill -9` of the core: the hub's program is the same process and receives the
  role's message tagged. 0.1.22 only: after the `kill -9` restart the message is typed **without the bracketed-paste
  markers** (the screen mode is not restored); 0.1.23 keeps them. A multi-line note would submit line by line on
  0.1.22, hence the precondition on the pin (§10).
- `hc server stop` then start: the hub terminal returns at the same address and with the same `afar`, but as a
  **plain login shell** (`sh` on 0.1.22, `bash` on 0.1.23): the agent is gone. The role's `hc send` succeeds (rc 0)
  and the text is typed into that shell, bare, as a command. §3 and §6 ("Is the hub an agent") handle it.
- Closing the hub tab (`terminal.kill`, what the app calls, `CoreSessionBackend.swift:695`): the remote role launched
  without `outlive_parent` is `finished` (reason `killed`, signal 1); with it, it stays `live` with `parent` stale
  (`hub/t1`), and its `hc send hub/t1` returns `{"kind":"finished","message":"t1 has finished"}` (exit 11).
  `terminal.rm` of a live terminal is refused ("kill it first").

**Pending (Mac):** the same on macOS under launchd (the Docker cores ran with `setsid hc server start`, no service
manager), and what Bring Up does with these states, which is wooloo's code (phase 4 of the tasks).

### (d) Herdr Network with restricted egress

**Confirmed in code.** Nothing in herdr-core v0.1.23 is called "Herdr Network", and no source or doc
(`docs/machines.md`, `docs/security.md`) mentions egress rules; the part of the issue that cites that area
could not be located. What the code shows: a machine is one framed line that **this** core dials (SSH or a
`--via` command, `remote.rs:~300`); the remote's calls back (`$/…`, `hc send <parent>`) travel as messages on
that **same** line (`from_machine`, `tell_peer`). The remote host therefore needs no inbound or outbound
connection to the lead's host. The remote Claude still needs its own access to Anthropic's API; that is not
wooloo's to provide.

**Live only, not covered by phase 0** (the Docker machines were on an internal network, which is not a restricted
environment of the user's): everything about a restricted environment, whether the user's `--via` command works there.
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

1. **Prevention.** The hub keeps `keep: true` (already so). Remote roles are launched with
   **`outlive_parent: true`** (§8), so a closed hub does not kill work in progress, and without `rm`. Leaving out
   `die_with_parent` is **not** enough: the machine makes it true by default (§2c, checks 5d and 5e), so without
   `outlive_parent` closing the hub tab ends every remote role.
2. **Detection** (`openspec/changes/crew-remote-hosts/design.md`, "Phase 4", H1-H5). The plan and the board look up the hub each
   remote role names in its labels, `crew.hub` (address) and `crew.hub.core` (nonce), on the hub's core. A hub that is `finished`, absent,
   another terminal at the same address, or no longer the chosen one marks the role **"cannot reach the hub"**. The record's `parent` is not
   compared: it is an address with no nonce, so it cannot tell a reused one. A hub that is **alive but no longer an agent** (after
   `hc server stop` and start it is a plain shell at the same address, §2c) is one whose `foreground.pid` is its shell's `pid`; one with no
   `pid` or no foreground is not known yet. A Claude suspended with Ctrl+Z looks the same as one that ended, so the plan says what to do in that case; an editor that Claude opened looks like Claude.
   **"Machine unreachable" is not "stopped"**: `terminal.list` leaves out, with no error, the terminals of a machine that does not answer
   within 3 s, also while `machine.list` says it is connected (checked on 0.1.23). A placed role that is not listed is absent only when its own
   machine says so (`machine.exec` of `hc ls`), and only if it is still the machine the role was started on (its core's id, §4); a read that failed never starts, resumes or replaces anything.
3. **Recovery: relaunch with resume.** herdr-core cannot re-parent, so the recovery is the one wooloo already
   plans for any role with a recorded session: **Bring Up** plans the replacement of the role (only when it is idle, in its directory
   and with a conversation to resume), kills its terminal on the machine, and starts it again with `--resume <conversation>` and the current hub as
   `caller`. The conversation is preserved; the terminal address changes. Nothing is restarted without the
   plan being shown, as today. For a hub that came back as a shell, Bring Up resumes **the lead** with
   `--resume` **in the same terminal** (as any local role whose tab is at a shell), with the shell and variables its terminal was made with put back first (#520), and the remote roles are not relaunched, after which the remote roles'
   `hc send` reaches an agent again; the grant (`afar`) and the address are unchanged.
4. **Refusal until then.** `wooloo-crew send` to a role marked "cannot reach the hub" still delivers (the
   lead→role direction does not depend on the way back) but adds a warning that the role's replies will not
   arrive, and where to read its answer (`warning` in the reply, and on stderr). It sends nothing to a role that another core launched, to
   one that this core does not list on its machine, or to a local terminal of a placed role whose machine did not say that the role is not there. The role's prompt (§7) tells it to say in its own terminal when `hc send <hub>` fails and wait.

## 4. Where placement is kept

Nothing new goes in a versioned file. `.herdr/crew.toml` (herdr-crew's, which rejects unknown keys) and
`.herdr/wooloo-crew.toml` keep naming roles and their options only. Machine names, remote roots and which role
runs where are **personal** (another clone of the repository, or another person, has other machines), so they
live in **per-checkout local state in Git's common directory**, `wooloo-crew-hosts.json`, beside
`wooloo-crew-names.json` (`CrewConversationNames`), so every worktree of the checkout shares it:

```json
{ "format": 1,
  "hub": "lead",
  "machines": { "build-box": { "role": "dev-2", "root": "/home/ci/wooloo", "session": "wooloo",
                               "core": "6fb7994308e1db27aa0f7295e21a2208" } } }
```

- Written under the project lock (`CrewProjectLock`), atomically, with the same size limit and the same rule:
  a missing file means a crew with no remote roles. **One that is there and cannot be read stops a plan and a start**, since a role of a machine would
  start here too; a Revoke still ends the hub that was confirmed, or the terminals with the hub's mark, and starts nothing. A machine writes the labels of its terminals, so one counts only
  for the role that the file places there. Another that claims a role warns, and holds it back only if it names the conversation that the plan would resume (never the hub).
  A restart of the hub writes where the roles run in its prompt again, and leaves the hub as it is when the file cannot be read.
- **One remote role per machine in v1.** The plan and the editor refuse a second role on the same machine
  (§6 explains why: the machine is the only principal core attests). **A role also runs on one machine only**:
  a role is one session (one conversation, one terminal, one `crew.core` nonce), so the file refuses the same role
  on two machines, and placing it on another one means removing it from the first. A role that runs on a machine must
  exist in `crew.toml`; the file can only place it.
- A machine's name is what `hc machine ls` shows, and the file does not reject one that core accepts: core takes
  lowercase letters, digits, `-`, `_` and `.` (up to 32 bytes, starting with a letter or digit, not shaped like a
  terminal id), and a machine found on the network can be called `<name>~<4 hex>`. wooloo's own check only keeps
  out what cannot sit in an address (`name/t1`) or a JSON key: ASCII letters, digits, `.`, `_`, `-` and `~`, up
  to 64 bytes, starting with a letter or digit (`core-src/crates/herdr-core/src/addr.rs`, `network.rs`, v0.1.23).
- Each placed role also records the **session that launched it** (`"session": "<name>"`) and the permanent id of the
  machine's core (`"core"`, from `hc machine ls`), both written before the run and used by the plan and the transition
  check (§9). The run also carries two labels: the permanent id of the core that launched it (`crew.hub.server`), which decides whose role it is, and the session (`crew.hub.session`), for the texts. Two Macs with the checkout at the same path share the crew id and may share the session name; the id tells them apart,
  and a role of another core is left alone while it still counts as that machine's one role. A role without the id is touched only when its hub is on the selected core, or when the hosts file says that this session launched it before launches carried the id (the placement has no `core`). The id is what lets another session know that a machine is the same one: names belong to each core.
- `hub` is optional; default: the board writer role if it is local, else the first local role.
- `root` is absolute with no `..`; the machine must be in `hc machine ls` and connected, or the plan marks the
  role "machine unavailable" and does not start it.
- Someone who runs herdr-crew on the same repository sees nothing of this and starts every role locally; that
  is their own checkout's state.
- **Consent text.** Assigning a machine to a role (the editor control) and the plan's first start of that role
  show, as a confirmation, what the grant means (§6, "The grant"), in the scope the user accepted on 2026-12-21: *"Any
  program of your account on <machine> can type into <hub>'s terminal and read it, as if it were you, and so run
  commands on this Mac. They can read its screen, its scrollback and its record: the command line, with the
  conversation's id. The access stays when herdr-core restarts, and when <hub>'s agent restarts in the same terminal.
  Removing <machine> only suspends it. It ends only when <hub>'s terminal is **replaced** by a new one, which the Revoke button does, or when you close
  <hub>'s tab, which deletes its record."* Each sentence is a line of its own (the words are of 2026-12-28, the scope is
  the same). Start does not proceed without it. Because the state is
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
  `realpath`; the remote has no path the lead can resolve. For a remote role the check is: the terminal's
  **`foreground.cwd`** (read by the remote core, and the **physical** directory of the process, check 4) equals the
  role's expected path **compared as text after a lexical normalization** (collapse `//` and `.` segments and a
  trailing `/`; a `root` that is relative or has `..` is refused, and so is a terminal path that has one). The
  terminal's top-level `cwd` is **not used**: it is the directory the run asked for, unresolved (`/home/agent/link`
  for a symlink), and says nothing about where the process is now. A record with no `foreground` (a finished
  terminal, or one whose first poll has not happened) is refused for this check.
  - *False negatives:* `root` written through a symlink while the core reports the physical path. Mitigated at
    plan time: the plan asks the machine once (`machine.exec on:<m> realpath -- <root>`) and compares that.
  - *False positives:* two different directories cannot have equal normalized absolute text. What text
    comparison cannot see is a symlink swapped after the check, or a role that `cd`s elsewhere between
    messages (the same race `realpath` has locally). The checkout is **a consistency check, not the boundary**;
    the boundary is the label set plus `crew.core`, the `claude-code` status and the argv with
    `--session-id/--resume`, as locally.
  - *Limit:* if a host's core reports a non-physical `foreground.cwd` (not seen on Linux; **pending (Mac)** for
    a macOS machine) the check refuses; the message says what it compared, and the user fixes `root`.
- **Token** is `"<machine>:<crew.core>:<crew.session>"` for a remote role, so a terminal id reused after a core
  reinstall cannot match an old record.

## 6. Delivery and trust

### The grant: what the machine can do to the hub

Launching a remote role with `caller` = hub makes core add the machine to the hub terminal's `afar` set
(`remote/run.rs:30-32`). From then on **that machine** may call `terminal.send`, `get`, `read` and `wait` on the
hub (`CALLS_BACK`, `remote.rs:629`, checked at `remote.rs:640`). Verified (checks 3 and 6, 0.1.22 and 0.1.23): the
machine can

- type into the hub (the draft check applies, §2a), bare or with any `caller` it chooses (below);
- **read the hub's screen and scrollback** (`terminal.read`: every line typed there, paste markers included) and the
  hub's **record** (`terminal.get`: `argv` with the conversation's `--session-id`, `cwd`, labels, `foreground`,
  `status`);
- keep doing so **indefinitely**: the grant is persisted (`core.save`, `remote/run.rs:32`), is not renewed
  (`:27-28` returns early when it exists), and is only revoked when the launch that created it fails
  (`remote/run.rs:44-58`).

and cannot: reach any **other** hub terminal (`denied: m may only reach the terminals here that started its own`),
call anything but `send/read/get/wait` on this one (`keys`, `interrupt`, `label`, `kill`: `denied: hub only takes
send, read, get and wait from here`), or run commands or read files on the hub (`machine.exec`, `file.*`, `doc.*`:
`machine_unknown`, since the machine has no entry for the hub).

How long it lasts, as observed. The grant is the machine's **core id** in the hub terminal's `afar`:
- It survives the role finishing (`exit`) and the hub's record of the role being dropped (`hc rm m/tN`): the machine
  still sends, reads and gets.
- `hc machine rm` **suspends** it, it does not revoke it: with no line the machine's calls fail with `unavailable`
  ("hub is not connected"), and `afar` is untouched. `hc machine add` of the same machine **restores access with no
  new launch**, because the core id is stable (it was identical before and after, and equal to the machine's own
  `core.json` id). Nothing in the schema clears `afar` on a live terminal.
- **Restarts do not end it.** A core restart (`hc server restart`), `kill -9` of the core, `hc server stop` and start,
  and Bring Up's resume of the lead in the same pane (`resumeSteps(… pane: .existing)`) all keep the terminal's address
  and its `afar` (check 5).
- **Closing the hub's tab does not end it either.** The app closes a tab with `terminal.kill` and no `rm`
  (`CoreSessionBackend.swift:695`; the terminal is `keep: true`), so the finished record stays with its `afar`: from a
  plain shell on M, `hc read hub/t1` still returns the hub's scrollback, `hc get hub/t1` its record (`argv` with the
  `--session-id`, `reason: killed`) and `terminal.read`/`get` answer the same; a send is refused (`finished`, rc 11).
  `hc rm` of the finished record ends it: `read`, `get` and `send` are `denied` (check 5d, R2; 0.1.22 and 0.1.23).
  That is core's behavior; wooloo ends it itself when the tab belongs to a hub with remote roles (decision 2 below).
- It ends only when the hub terminal is **replaced**: a new terminal starts with `afar` empty (the replacement was
  `denied` for the machine, the killed and removed old one too). **"Replace" means a new terminal: restarting is not
  replacing.**

Decisions: the read access (screen, scrollback, record), the persistence, the suspension and the survival of restarts
and of a kept finished record are all in the consent text (§4) and in §10. **The Remove Machine UI says so: removing a
machine suspends its access to the hub and re-adding it restores it; the only real revocation is replacing the hub's
terminal.** When the plan sees a remote role or machine removed from the local state while the hub's `afar` may still
hold it, it says "that machine can still reach <hub> until its terminal is replaced" and offers **Revoke**: kill the
hub's terminal, `terminal.rm` its record, start a new lead terminal with `--resume` (a new terminal has an empty
`afar`), then relaunch the remote roles as §3 says for a stale `parent`, which gives the machines that stay a new grant
and leaves the removed one with none. A restart of the hub, or Bring Up's resume of the lead in the same pane, is **not**
this offer: it keeps the permission.

**Decided by the user, 2026-12-21.**
1. **The scope of the access is accepted as it is**: the machine can write to the hub, read its screen and scrollback and
   read its record (the command line, with the conversation's id); it survives restarts of the core and of the lead in
   the same pane (Bring Up's resume); `hc machine rm` only suspends it; **only replacing the hub's terminal revokes**,
   and the UI has a **Revoke** button for that (kill, `rm`, a new lead terminal with `--resume`, relaunch of the remote
   roles). The consent text (§4) says exactly this.
2. **Closing the tab of a lead that has remote roles deletes its record.** The app closes a tab with `terminal.kill`
   and no `rm` (`CoreSessionBackend.swift:695`), which leaves the finished record, with its `afar`, readable by the
   machine. So when the terminal being closed is the hub of a crew with a remote role, wooloo calls `terminal.rm` on it
   once the kill is answered: **closing the tab revokes**, and the finished record is lost (its entry in the list of
   finished terminals, its screen and its history). Other tabs, and a crew with no remote role, close as today. The lead's
   conversation is not lost with the record, since Bring Up starts a new lead terminal with `--resume` and a new, empty
   `afar`; that the id it resumes comes from the crew's recorded state and not from the deleted record is checked when
   the task is built (tasks 5.6).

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
**Verified (check 3, from a plain shell on M, not a terminal of M's core, `HC_TERMINAL_ID` unset):**
- `terminal.send` with **no `caller`** is accepted and the hub's program reads **bare text**, no tag (what a person's
  paste looks like);
- with `"caller":"t99"`, a terminal that **does not exist** on M, it is accepted and reads
  `<hc from="m/t99">…</hc>`; with `"caller":"t1"`, the role's own terminal, `<hc from="m/t1">…</hc>`; the same through
  `HC_TERMINAL_ID=t99 hc send`. Core adds the `m/` prefix (not forgeable); everything after it is whatever the sender
  chose;
- the same plain shell reads the hub's whole screen and its record (above).

So **a tag proves only "something on machine m"**: the terminal id in it can be forged, even for a terminal that does
not exist, and so can its absence. Decisions:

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
  output says so; it never reports `tN` as established, since core accepts any `tN`, existing or not (above). It
  may add that the claimed terminal is or is not a terminal of M, as an observation, not as proof of the sender.
- **No per-launch token**: it would sit in the remote role's prompt and in the hub's context on every message,
  one prompt-injected message could replay it, and it adds nothing the machine does not already attest.
- **A dedicated relay role** (a local role that only receives remote messages and forwards checked summaries to
  the hub, so hostile text reaches a role with no authority) was considered and is **not in v1** (it costs a role
  and a terminal). It is the alternative if the limit above is not acceptable (§10).
- The way back skips `wooloo-crew`'s identity check, rate limit and history: it is text typed by core. What
  bounds it is core's per-send serialization, the draft check, and the hub reading each message.

### Remote role → hub: is the hub an agent? (adaptation)

After `hc server stop` and start the hub terminal returns at the same address as a **plain shell** (§2c): a role's
`hc send` succeeds and its text is typed into that shell as a command. Decision: before every send to the hub the
remote role checks, with `terminal.get` (allowed to the machine, check 3), that the recipient's `status.app` is
`claude-code`, and **refuses with a clear message otherwise** ("<hub> is not running Claude; tell the person, the lead
will be relaunched"). Bring Up relaunches the lead with `--resume` (§3). Phase 6 check 14 exercises it.

**Adaptation of where it runs.** The decision was first written for `wooloo-crew send`, but a remote role has no
`wooloo-crew` (§7, §10): it replies with plain `hc send`. So the check is the first step of the **send recipe in the
role's prompt**: `hc get <hub>`, send only if `"app":"claude-code"` appears in `status`, otherwise say so in its terminal
and wait. A prompt-level check is weaker than one in code (an agent can skip it), and that is enough here: it prevents
an accident, not an attack, because the machine can already write to that terminal bare, with any tag, by calling
core directly. It is not a trust-model control and the consent text does not rely on it. A helper that does it in
code is the alternative if prompt-only proves not to be enough.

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
  **delivered** only when **all three** hold: the nonce is **outside the input box**; one piece of submission
  evidence: the recipient's `turn` is greater than before the send, or its status is `working` with
  `status_ms` after the send's timestamp, or the nonce appears where Claude echoes a submitted message; and **the
  line that holds the nonce begins with the frame's header** (`[crew message <nonce> …`). The first two are
  needed because the turn or the working state could come from something else while the nonce still sits in a
  draft. The third is needed because core, after `draft_wait`, **appends** a message to the draft the person left and
  submits both as one line (`second draft[crew message …]`, check 2): that line is outside the box and the turn
  advances, but it is the person's text with the message stuck to it, not the message. What "outside the input box"
  means in the screen text is **defined by live check 7**; until it is, nothing is reported delivered by reading.
  Anything less stays **uncertain**, reported as "typed, not confirmed submitted"; a nonce on a line that does not
  begin with the header is reported as "submitted joined to text that was already in the input", never as delivered,
  and, like the other uncertain results, is not resent.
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
  verified in check 2; only the name a Mac's core gives itself stays to be seen) and that replies are plain text to the hub;
- the **send recipe**: `hc get <hub>` first and send only if its `status.app` is `claude-code` (§6, "Is the hub an
  agent"), else say so in the role's own terminal and wait;
- what to do when that send fails ("say it in your terminal and wait; the lead will relaunch you");
- that a message from the lead arrives with the usual frame and is handled as today.

This text lives in the existing prompt composer and **does not touch** `CrewNativeSkill` (the skill is for local
`wooloo-crew`); #439 owns those files at the time of this doc, so the implementation tasks are sequenced after
it.

## 8. Launching

`createTerminal` keeps its shape for a remote role: `terminal.run` with `on: <machine>`, `argv` of a login
shell, `cwd` = the remote root, `labels` as §5, `keep: true`, `no_notify: true`, **`caller: <hub address>`**
**`outlive_parent: true`** and **neither** `parent` **nor** `no_parent`. Without `outlive_parent` the machine makes the
child end with its parent terminal (checks 5d, 5e); `die_with_parent: false` is ignored. `argv` does not carry `CREW_HC_BIN` / `HC_SESSION`: those paths are
the lead's. The remote shell gets `HC_TERMINAL_ID` and `HC_TERMINAL_SOCKET` from its own core
(`api/run.rs`, `terminal_env`); `hc` must be on the remote `PATH` (the plan checks with `machine.exec on:<m>
hc --version`). The rest of the launch (wait for the shell, send the `claude` line, wait for `claude-code`
status) is the same sequence over `machine/tN` addresses.

**As built (phase 2a).** `argv` is `/usr/bin/env -u HC_SOCKET WOOLOO_CREW_INSTANCE=<nonce> CREW_HOST=herdr-core /bin/sh -c 'exec "${SHELL:-/bin/sh}" -l'`:
the lead cannot know where the account's shell lives on the machine, and core gives the terminal `HC_TERMINAL_ID` and
`HC_TERMINAL_SOCKET` itself (`terminal_env`), never `HC_SOCKET`, so the `-u` is only parity with the local launch.
**Pending (Mac):** what the real Claude shows as `foreground.argv` (and `foreground.name`) of a role started this way, which the
plan and `identify` read. The role's prompt file is written **on the machine** with `machine.exec` (stdin as `input`) at
`<root>/.herdr/prompts/<role>.txt`, because `--append-system-prompt-file` is read there; phase 2b gives it its own text (§7), 2a
writes the local text. The start waits for the shell, then compares `foreground.cwd` with the root (§5) **before** typing the
`claude` line, and a role is started only after the hub's terminal exists (remote roles come last in the plan), so `caller` is its address.
What the person accepted (`CrewHostsConsent`) is kept on this Mac beside the Claude options' (`CrewHostsAcceptance`); a start that
would run a role on a machine whose words were not accepted is refused, and the plan carries them (`consents`, with a fingerprint
the start presents). **The confirmation dialog itself is not in 2a** (it needs the Crew sheet): until it is, such a start is refused.

`machine.exec` runs its `line` through the account's login shell, which may be fish or nushell, so the probe and the prompt write are POSIX scripts
given to **`/bin/sh -c '<script>'`** (`CrewMachines.posix`), never a bare line. A root with a `'` or a `\` is refused, when the placement is written (`CrewHosts.placing`, `CrewHostsPath.shellSafe`) and, for a file that
already holds one, in the plan ("the folder on <machine> has a ' or \ in its path; wooloo can't run commands there safely"; the machine is not
probed): the double quoting of `posix()` is not read the same by fish or nushell for those two characters. A machine whose terminals cannot be read (its line is down while the
list still shows them) keeps its role as it is: the plan leaves it alone with "<machine> could not be reached; its role is left as it is" instead of
planning from a list entry that has no foreground. A reachable role whose tab is stopped is resumed in it as any role is; when no lead runs or starts
with the plan, the plan warns "<role> on <machine> has no lead to call back to" and does not block.

Worktree roles: git on the remote is the remote's. **Decided for v1 (2026-12-21): the plan refuses them**, with
"<role> uses a worktree; roles on another machine can't use one yet: set worktree = false or keep it on this Mac"
(`CrewRemotePlan`, problem `worktreeRole`). The way forward is `machine.exec`: wooloo would create the role's worktree
on the machine with the same rules as local (never over a dirty one), and the plan would stop refusing it.

## 9. Board and UI

- **Board.** Each role's live state comes from the terminal record (status, title, progress), local or remote.
  A role on a machine keeps no notes for the board: its prompt says that the board stays on the hub's Mac and that what
  it learns goes in its messages to the hub. So there is nothing to read on the machine, and **the board's writer must
  run on this Mac**: one that is placed on a machine writes nothing, which the plan, the Crew tab and the board say.
  A save refuses to choose such a writer; a crew that already has one still opens and starts.
- **Crew tab and roster.** A role row shows a machine badge and the §3 states ("cannot reach the hub", "machine
  unreachable"). A remote role appears **only in the Crew tab**: the Space (its layout, sidebar tabs and panes)
  stays local in v1, so the core's layout is unchanged. Every `/` filter in the code base is decided below.
- **Inventory of the `/` filters** (all at base 28905a3). "Declared machine" means: the address's machine is one
  placed in the local state (§4); any other `/` address is still excluded.

| Site | Decision | Reason |
|---|---|---|
| `CrewManifestTransition.swift:58` (herdr-crew's `validate_transition`: which live roles block a roster, board-writer or prompt change) | declared machine | A live remote role must block the change like a local one, or the edit lands under a running role. **A role placed in the local state counts as live when the list shows its terminal or its machine says so. If the machine does not answer, the edit is refused: "The crew places <role> on <machine>, which cannot be checked".** Only edits that would block a local role are refused. |
| `CrewManifestTransition.checkOtherSessions` (reads other sessions' `terminals.json`, no address filter) | stays as is; the gap becomes a check | It sees only what other sessions persisted, and a core keeps the terminals of its machines in memory only (checked on 0.1.23), so those records never show a remote role. The hosts file records the session that launched each remote role (§4), and the transition refuses an edit for a placed role started from a session that is not the selected one: "<role> was started from session <s>; edit from there or stop it first". It is allowed once the same machine (by its core's id) is connected in the selected session and says that the role is not running. A placed role with no recorded session blocks only when its connected machine says that it runs; when the machine cannot be asked, the save succeeds with a warning. A live role that another core launched is refused with a sentence of its own. |
| `CrewPlanLive.swift:22` (completing a terminal's record with `terminal.get`) | declared machine | The plan needs `foreground.argv` of a remote role as of a local one; `terminal.get machine/tN` works. |
| `CrewPlanner.swift:72` (`crewTerminals`: the live terminals a plan reads) | declared machine | A remote role is part of the crew's state and plan. |
| `CrewPlanner.swift:482` (warning that another live Claude is named like the role) | stays local | The warning is about `SendMessage` finding peers by name on this host; a session on another host is not a peer there. |
| `CrewMessaging.swift:301` (`crewTerminals`) and `:341` (`identify`: "Not a local terminal") | declared machine | The send path (§6); `identify` uses the text checkout rules (§5) and the machine-bound token. |
| `ContentCommands.swift:774` (targets for review notes pasted into an agent) | stays local | A note about a local worktree has paths that do not exist on another host. |
| `CrewSpaceView.swift:17` (Crew tab roster) | declared machine (`crewRosterNow`) | This is where remote roles appear. |
| `CoreSessionBackend.swift:106` (`cachedLiveCrewTerminals`, feeds the inline board, whether the Board tab shows, and the Revoke link) | stays local (decided in phase 5, PR 1) | A property of the window reads it and can't read the hosts file; what asks for it opens those terminals here, or looks for the hub's mark, which a machine could write on its own terminal. |
| `CoreSessionBackend.swift:414` (placing live terminals in the Space layout) | stays local | The Space stays local. |
| `CoreStructure.swift:167, 229, 758, 959, 1373` (Space layout) | stays local | Same. |
| `CoreStructure.swift:331, 644` (crew members and claimed crew terminals, by `crew.core` and crew id) | stays local; already filtered upstream; no change | Both only use their set to test membership against tabs in `structure.spaces` and create no tabs. That structure is reconciled with local terminals only: `:167` (`!contains("/")`, with `tab.root.filtered(alive.contains)`) and `:229` (`filtered { alive.contains($0) && !held.contains($0) }`), so no tab has an `M/tN` root. Leftovers placed by another client stay in the document (`:758`) and wooloo does not show them. A regression test keeps it so (task 5.4). |
- **Setup and manifest editor.** A role gets a *Machine* picker from `hc machine ls` (and root), saved to the
  local state (§4), with the consent text; the picker refuses a machine that already has a role. No versioned
  file changes, so the existing "herdr-crew ignores `.herdr/wooloo-crew.toml`" warning is unaffected.
- **Plan.** Per remote role: machine connected, **the hub's core and the machine's are at least 0.1.23** (§10), `hc`
  present there, remote root exists, `claude` present,
  hub alive; each missing prerequisite is a reason the role is not started, shown before Start.

## 10. Limits

- One hub per crew; roles on other machines never talk directly (§6). **One remote role per machine.**
- **The machine is the principal.** Any process of the account on a machine can type into the hub as if it
  were the person (untagged text), forge a role's tag (any `tN`, even one that does not exist), and **read the hub's
  screen, scrollback and record** (its command line with the conversation's id); the grant is **permanent** until the
  hub's terminal is **replaced** (restarting the core or the lead in the same terminal keeps it; closing
  the lead's tab, which wooloo follows with `terminal.rm` when the crew has remote roles, ends it), and `hc machine rm` only suspends it (re-adding restores it). Stated, not mitigated:
  it extends the trust domain to that account on the machine.
  If that is not acceptable, the alternative is a dedicated relay role (not in v1).
- A remote role has no `wooloo-crew`: no rate limit, send history or board writes through the helper.
- Re-parenting is impossible in herdr-core, so a lost hub terminal means relaunching remote roles with resume
  (conversations survive, terminals do not).
- Text-compared checkout (§5) is a consistency check.
- A machine that needs a login typed by a person (`NeedsLogin`, `remote.rs:~930`) or a protocol update
  (`NeedsUpdate`) is "machine unavailable".
- **Core version: shipping #440 requires the pinned herdr-core to be at least 0.1.23** (`HerdrCoreInstall.swift` pinned
  0.1.22 when this was written and pins 0.1.23 since #507). On 0.1.22 a `kill -9` of the hub's core restores the screen without bracketed paste, so a multi-line
  message from a role would submit line by line; 0.1.23 does not. The bump is its own issue and goes with the Mac check
  of #497. Everything else in §12 behaved the same on both versions. **The pin only constrains what wooloo installs:**
  `HerdrCoreInstall` never replaces a core that is already there, so a hub or a machine can run an older one. The plan
  (§9) therefore reads the hub's core version (`server.status`) and each remote machine's (`hc machine ls` reports it as
  `version`) and **refuses a remote role below 0.1.23**, naming which core is old.
- **A held draft joins the message.** After `draft_wait` (60 s) a message sent while the person has typed something
  in the hub's input is appended to that draft and submitted with it (check 2). It is core's behavior, also for local
  sends, and a candidate for an upstream report; the design does not work around it, and check 7 records what the
  delivery test sees in that case.
- **A hub that restarted as a shell** receives a role's text as commands until Bring Up relaunches the lead; the role's
  send recipe checks first (§6), which is a guard against accidents, not a boundary.
- Windows hosts and non-`claude` roles: out of scope.

## 11. What does not change for a single-host crew

Without a role placed on a machine in the local state: no `caller`/`parent` change in `terminal.run` (still
`no_parent`), no new labels (`crew.hub` is only written for remote roles), `crew.project` is the same computed
value, no new file is created, no versioned file changes, `crewTerminals` still excludes every address with a
`/`, the frame and the `cancelled` mapping are byte-for-byte the same, the manifest editor and setup show no
machine controls unless `hc machine ls` has machines, and `wooloo-crew` takes the same arguments. The tasks
have explicit regression tests (1.4 and 6.3).

## 12. Live checks

**Phase 0 ran in Docker** (checks 1-6), against two real herdr-core instances on Linux, a **hub** and a **machine M**
added with `hc machine add --via ssh`, on an internal Docker network, on **0.1.22** and **0.1.23** with the fake
Claude described below. **By the user's decision of 2026-12-21 this Docker evidence replaces the Mac gate for starting
code**: phase 1 and 2 begin on it. What only a Mac can show is checked on the Mac together with the first launch code
(phase 2, task 0.2), not before. The harness is `scripts/crew-remote-checks/` (its README says how to run it and what it does not
prove); it prints a literal transcript per check, which stays out of the repository. What follows is the summary by
check and version; **pending (Mac)** is what only a real Claude on macOS can show.

The fake (`tools/fake-claude`) is a Python script that enables bracketed paste, reports `OSC 7501 state=idle:app=claude-code`
(`working` while it handles a typed line) and logs every byte it is typed. **It proves core's behavior; it does not prove
Claude Code's** (below, "Pending on the Mac").

### Phase 0 results

| # | Checked | 0.1.22 | 0.1.23 | Against the design |
|---|---|---|---|---|
| 1 | `terminal.run on:M` with `caller` = hub, no parent | child `parent` `t1` on the hub, `hub/t1` on M; hub terminal `afar` = M's core id (absent before) | same | **matches** |
| 2 | role's `hc send hub/t1` | arrives `<hc from="m/t1">…</hc>` | same | **matches** |
| 2 | hub's person has a draft | send blocks until Enter (10 s in the run), then types after the draft; draft left alone: returns after 58 s of `draft_wait` 60 and the text is **appended to the draft**, one line | same | matches the wait; **the append is new** (§10) |
| 2 | `--if idle` to a working hub | `status_mismatch`, rc 10, "nothing was typed" | same | **matches** |
| 3 | plain shell on M, `terminal.send` with no `caller` | accepted; hub reads **bare text** | same | **matches** `notes.rs:162` |
| 3 | forged `caller` `t99` (not a terminal), and the role's `t1` | accepted; `<hc from="m/t99">`, `<hc from="m/t1">` | same | confirms: the tag proves the machine only |
| 3 | `terminal.read` and `terminal.get` of the hub | whole screen text; whole record (`argv` with `--session-id`, cwd, labels, foreground, status) | same | **wider** than the doc said (record) |
| 3 | other hub terminals; `keys`, `interrupt`, `label`, `kill`; `exec`, `file`, `doc` on the hub | `denied` (not its own); `denied` (only send/read/get/wait); `machine_unknown` | same | **matches** `CALLS_BACK` |
| 4 | `terminal.get M/tK` over the link | all `crew.*` labels; `foreground.argv` with `--session-id <uuid> -n <name> …`; `status.app` `claude-code`; top-level `cwd` as asked, `foreground.cwd` physical | same; lag status 0.35 s, argv 0.46 s (the same on both) | **matches**; use `foreground.cwd` (§5) |
| 5 | hub core restarts: `restart`, `kill -9` | same address and `afar`, line `connected`, role's `hc send` works; hub program unchanged; after `kill -9` the message arrives **without bracketed-paste markers** | same, **with** the markers | matches; **0.1.22 differs** (precondition, §10) |
| 5 | hub core `stop` then start | hub terminal back at the same address and `afar` as a **shell** (`sh`); role's send typed into it | same, as `bash` | **differs**: the hub is no longer an agent (§3, §6) |
| 5 | hub tab closed (`terminal.kill`) | remote role launched as before **ends** (`die_with_parent` true, `die_with_parent: false` ignored); with `outlive_parent: true` it lives with a stale `parent`; send to the dead hub: `finished`, rc 11; `terminal.rm` of a live hub refused | same | **differs**: `outlive_parent: true` is required (§3, §8) |
| 6 | access after the role finished; after `hc rm m/tN` | still sends, reads, gets | same | **matches** (the grant outlives the role) |
| 6 | `hc machine rm` and add again | no line: `unavailable`, exit 5; after add, access is back with no launch, `afar` unchanged (M's core id is stable) | same | **differs**: suspends, does not revoke (§6) |
| 6 | hub tab closed (`terminal.kill`, no `rm`) | finished record keeps `afar`: M reads the scrollback and the record (`--session-id` in `argv`); a send is `finished`; after `hc rm` of the record all three are `denied` | same | **new** (§6): closing the tab leaves read access |
| 6 | hub terminal replaced | new hub terminal `denied`, `afar` none; old one killed and removed `denied` | same | **matches for replacement; restarts keep it** (row 5) |

Versions: the two runs differ only in the `kill -9` row (bracketed paste), the shell the kept terminal returns as, and
a different `identity` string; everything else in the table is identical apart from timings (the lag differed by 0.01 s
between the two runs, and by more between earlier ones: it is run noise).

### Pending on the Mac (not shown by the fake or by Linux), checked with phase 2

**[crew-remote-mac-check.md](crew-remote-mac-check.md) is the one list of checks for a person at a Mac**: these, checks 7-11, 13 and 14 below, and what each PR of phase 5 left for a Mac. Check 12 needs no step there: the whole list works with nothing but the person's own `ssh` to the other machine.

These need a real Claude Code on a Mac with the bundled runtime, in an isolated session
(`herdr --session wooloo-remote-test`), and a machine added with `hc machine add` to a second host or a second user
(`--via ssh localhost` or `sudo -u`):

- Claude Code's own TUI: how it takes the pasted tagged line and a held draft (checks 2, 7), queued lines while it
  works, whether `claude --resume` after a hub `stop`/start restores the lead, its `foreground` name and argv
  (a Node process), its real start-up lag and its own `OSC 7501` reports.
- macOS: launchd's lifecycle for the cores (the Docker cores ran under `setsid hc server start`), the core's name for
  itself (`calls_me`), whether a macOS machine's `foreground.cwd` is physical, and `hc` on a remote `PATH` through the
  user's `--via`.
- The `config.toml` settings the design relies on (`notes = false`, `draft_wait = 60`): only the defaults were run.
- A real network between the hosts, more than one unix user on M, more than one hub for one M.

### Phase 0, the checks as they were specified

The checks as specified (on a Mac, in an isolated session). They define the trust model and were run **in Docker before
any code**, which the user accepted as the gate (above); the parts marked in "Pending on the Mac" are repeated there
with the first launch code:

1. `hc --version` of the bundled runtime vs v0.1.23; `terminal.run on:M` with `caller` = hub and no `parent` (and
   `outlive_parent: true`): the remote child's `parent` is `<id>/tN`, and `afar` contains M after it.
2. From that remote terminal `hc send <calls_me>/tN "x"` arrives in the hub as `<hc from="M/tK">`; with the
   hub's person typing a draft it is held, then types (after `draft_wait` it joins the draft); `--if idle` against a
   working hub.
3. **B1, from a plain shell on M (not the role's terminal):** (a) `terminal.send` to the hub with **no
   `caller`**; (b) with a **forged `caller`** (`t99`, and the role's own `tK`); (c) `terminal.read` and
   `terminal.get` of the hub. Record exactly what the hub's input shows (tag or bare text) and what M can read.
4. `terminal.get M/tK` over the link: `labels` (all `crew.*`), `foreground.argv` with
   `--session-id/--resume/-n`, `status.app == "claude-code"`, `cwd`/`foreground.cwd` physical or not, and the
   lag after launch.
5. Hub restart with a kept hub: same address and `afar`, the line returns, the remote role's `hc send` works
   again. Close the hub tab: the remote role launched with `outlive_parent: true` keeps a stale `parent` (without it
   the role ends); Bring Up plans a restart with resume. Hub `stop` and start: the hub is a shell; Bring Up
   relaunches the lead with `--resume`.
6. **Grant lifetime:** after the role finishes, after `hc machine rm` (suspended; re-adding restores it), after the
   local state drops the role, after a core restart, and after the hub's tab is closed without `rm` (read and get only),
   M can still `terminal.send`/`read` the hub; after the hub terminal is replaced, or its record removed, it cannot.

**Phase 6 (validating the implementation):**

7. `terminal.send M/tK` with a held draft on the remote: `cancelled`/timeout, then `terminal.read` with
   `lines: 300`: nonce in a draft only → "typed, not confirmed"; nonce plus `turn` increase → delivered; fill
   the scrollback → stays uncertain. Defines the "echo" test. Also the case phase 0 found: the draft left alone past
   `draft_wait`, where core appends the message to the person's draft and submits both; record what the nonce looks
   like in that line and that the delivery test reports it as "submitted joined to text that was already in the input" (the header does not begin the
   line), not as delivered.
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
14. **The hub is a shell:** after `hc server stop` and start on the lead's core (the hub terminal returns as a shell at
    the same address), a remote role following its prompt's send recipe runs `hc get <hub>`, sees that `status.app` is
    not `claude-code`, **does not send**, and says so in its own terminal; after Bring Up relaunches the lead with
    `--resume`, the same recipe sends. With a real Claude this also shows whether the role follows the recipe at all.
