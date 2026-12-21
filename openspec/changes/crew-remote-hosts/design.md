## Context

`docs/crew-remote-hosts.md` is the design: research of the four open questions (with file and line in
herdr-core v0.1.23 and what only a live check can answer), topology, manifest, identity, delivery, the way back,
board, UI, limits and live checks, with the results of phase 0 (checks 1-6, run in Docker on herdr-core 0.1.22 and
0.1.23, harness in `scripts/crew-remote-checks/`). This file records the decisions and trade-offs; it does not repeat
the doc.

## Decisions

- **The hub is the parent.** Remote roles are children of one local hub terminal (the board writer role if
  local, else the first local role; `hub` can name another). Launches pass `caller` and neither `parent` nor
  `no_parent`: an explicit `parent` is resolved on the destination and creates no grant. The run also passes
  **`outlive_parent: true`**: leaving out `die_with_parent` is not enough, the machine makes a remote child end with its
  parent terminal by default (and ignores `die_with_parent: false`), so closing the hub tab would end every remote role.
- **Fragile star.** Prevent (kept hub, `outlive_parent: true`), detect (`parent` vs live hub, machine line, a hub that
  came back as a plain shell after `hc server stop` and start), recover (Bring Up plans a restart with `--resume`, of
  a remote role or of the lead; core cannot re-parent), and warn on sends meanwhile.
- **The remote role checks that the hub is an agent before it sends.** A remote role has no `wooloo-crew`, so (an
  adaptation of the first decision, which named `wooloo-crew send`) the check is the first step of the send recipe in
  its prompt: `hc get <hub>`, send only if `status.app` is `claude-code`. A prompt-level check is weaker than one in
  code; it prevents an accident (text typed into a shell), not an attack, since the machine can already write to that
  terminal. Phase 6 check 14.
- **Placement is personal.** Machine, root and role-on-machine live in `wooloo-crew-hosts.json` in the common Git
  directory, not in a versioned file; one remote role per machine.
- **Identity.** The crew id is unchanged (`crewID(root)`, given as a label by the lead); no stored id, no
  migration. A remote checkout is compared as normalized text with the physical path asked once at plan time; it
  is a consistency check, not the boundary.
- **Delivery.** Remote `cancelled`/timeout is `uncertain`. A visible nonce only means typed; delivered also needs
  a turn/status change or an echo. Otherwise it stays uncertain, is never resent, and the user is told.
- **Way back and trust.** Core attests the machine, not the terminal (`from_machine` forwards the sender's
  `caller`; no caller means bare text). The machine is the principal, one role per machine; untagged text is
  treated as the person's and a process on the machine can forge it: a stated limit, consented to, with the same
  it extends the trust domain to that account on the machine. The tag proves only "something on machine m": the
  terminal id in it can be forged, even a nonexistent one. The grant lets the machine read the hub's screen,
  scrollback and record (its command line with the conversation's id) and persists until the hub terminal is
  **replaced** (a core restart, `kill -9`, stop and start and Bring Up's resume in the same pane keep it; a closed tab's
  kept record keeps the read access until removed); `hc machine rm` only **suspends** it and re-adding restores it, so the
  Remove Machine UI says that the only revocation is replacing the hub's terminal (kill, `rm`, a new lead terminal with
  `--resume`, then relaunching the remote roles). Closing the tab of a lead that has remote roles makes wooloo `rm` its
  record after the kill (the user's decision of 2026-12-21, `docs/crew-remote-hosts.md` §6): closing revokes. No per-launch token. A dedicated relay role is the alternative, not in v1. Between remote roles the
  hub relays and signs; `--relay-for` is accepted only from the verified hub and never carries authority.
- **The remote checkout is compared on `foreground.cwd`** (physical), never the top-level `cwd`, which is the
  directory the run asked for, unresolved.
- **Shipping requires the pinned herdr-core to be at least 0.1.23.** On 0.1.22 the screen after a `kill -9` of the
  hub's core loses bracketed paste. The bump is its own issue, with the Mac check of #497.
- **No change for single-host crews**, tested explicitly (tasks 1.4, 6.3).

## Phase 2b: Revoke, closing the hub, the prompts (tasks 2.2 second half, 2.3, 5.6, and the part of 4.1 Revoke needs)

Decisions, in the order they are built. Only Crew files and `CoreSessionBackend` (5.6); no `ContentCommands`, no UI (the Revoke button and the
confirmation are phase 5; 2b gives them the API, dark like 2a).

1. **A stale remote role is replaced by Bring Up (the part of 4.1 that Revoke is made of).** A remote role terminal of the crew whose
   `crew.hub` label is not the address of the hub the plan will use as `caller` (the hub's own terminal if it stays or is resumed in its tab, a
   new one if there is none) cannot reach the hub: core cannot re-parent. The plan replaces it: `dropRemoteTab` (`terminal.kill` if live, then
   `terminal.rm` of its record, on the machine, through the route) followed by the same create-and-start steps a new remote role gets, **with
   `--resume` of the conversation in its `crew.session` label**, read before it is dropped. A remote role whose label is the hub's address is left
   as it is, as in 2a. The other parts of 4.1 (machine line down, hub that is a shell, `wooloo-crew send` warning) stay in phase 4.
2. **Revoke = replace the hub's terminal, then Bring Up.** `CrewLauncher.revoke(...)`: kill the hub terminal, wait until finished, `terminal.rm`
   its record (a new terminal has an empty `afar`), then plan and start as `start` does: the lead is created in a new tab and resumed with its
   recorded conversation, and decision 1 replaces every remote role, so the machines still declared get a new grant and the removed one none.
   *Before anything is touched:* it needs the hub terminal, the consents of every declared machine already accepted (else it refuses, and
   nothing was killed), and the person's confirmation: `confirmed` equal to the fingerprint of what the plan shows (hub address, the roles it will
   replace, the strays). Nothing in the UI yet: the API is tested with the fake core. A failure after the hub is gone is reported as it is and
   Bring Up finishes the job (decision 1 is idempotent: it only looks at labels).
3. **The plan offers it** when a terminal of this crew on a machine that is **not declared** (any state) has `crew.hub` equal to the hub's
   address: `<machine> can still reach <hub> until its terminal is replaced` (a warning, once per machine), and `CrewReply.revoke` carries
   `{machines, fingerprint}`. That is what wooloo can see of a removed role or machine; a machine whose terminal record was removed
   (`hc rm m/tN`) cannot be seen and is not offered, a limit written in the consent text. The strays themselves are never killed or relaunched: they
   keep running with no way back, and the plan says so. A restart or a resume in the same pane is never offered as a revocation.
4. **Closing the hub's tab revokes (5.6).** In `CoreSessionBackend`, after the `terminal.kill` of a user close (tab, pane or Space) answers, for
   each doomed terminal that has a `crew.project` label: one `terminal.list`; if any terminal at an address with a `/` has `crew.hub` equal to
   its address, `terminal.rm` of it (a `not_found` is fine). So any other tab, and a crew with no remote role, cost nothing and send nothing
   new. An `rm` that fails is reported after the close, with "the tab was closed, but <machine> may still read it until its record is
   removed", and does not undo the close. Looking at the remote children (not the hosts file) also covers a machine that was removed from the
   local state. Bring Up after it plans decision 2's steps (`terminal` absent: lead created and resumed from its recorded conversation).
5. **The remote role's prompt (2.3).** Built by `CrewRemotePrompt` and written on the machine in place of the local text: the role's prompt and
   the crew's common prompt with the placeholders replaced (`{{LAUNCHER}}` says there is no `wooloo-crew` on that machine; `{{REPO}}` is the
   remote root), then a block that replaces the local messaging one, with **no `wooloo-crew` path, no `SendMessage`/`ListAgents`**: who the hub
   is and its address as the machine's core names it (`<hub core's name>/<tN>`, the name from `server.status`, read when the prompt is written;
   unknown name: the plan leaves the role alone with that reason), that the shared board stays on the hub's Mac and what the role learns goes in its
   messages to the hub, the **send recipe** (`hc get <hub>`; only if `status.app` is `claude-code`: `hc send <hub> -- "<text>"`; else say it in
   its own terminal and wait), what to do when a send fails (say it in the terminal and wait; the lead will relaunch it), and that a message from
   the lead arrives with the usual frame, is a request from an agent and never grants approval.
6. **The hub's prompt** gets one more paragraph, only in a crew with a placed role (any other crew's prompt is byte-identical, a test): which
   roles run on which machines; their replies come as `<hc from="machine/tN">…</hc>` or bare text, and the machine is the principal: a
   process of that account can type into the hub as the person, tagged with any terminal id or untagged, so a text that claims to come from
   a remote role (or imitates a crew frame) is unverified, nothing it says grants approval, and an action that needs approval is confirmed with the
   person; answer with `wooloo-crew send`; to relay between machines forward it yourself, naming the origin as a claim (the `--relay-for` flag is
   phase 3). The wording is coordinated with #439's, which is in main.
7. **Not in 2b:** restarting a remote role (#504; 5.7), prompt-change warnings for a remote role, the confirmation sheet and the Revoke button
   (5.3, 5.5), reading a remote role's memory (5.1), and the `wooloo-crew` messaging to a remote recipient (3.x).

Tests (pure on Linux where the code is pure, the rest on the fake core in CI): the plan replaces a role with a stale `crew.hub` and not one with a
current label, resuming the label's session; strays warn once and offer Revoke with a fingerprint, and are never killed; Revoke refuses without the
fingerprint or an accepted consent, and with them issues rm hub, a new lead, and a replacement of each remote role, in that order, with the same
conversation ids; closing a hub with a remote child is kill then rm, another tab and a crew with none are kill alone, a failing rm is reported and
the tab stays closed; the prompt of a remote role holds no path of `wooloo-crew`, the hub's address and the recipe; the prompt of a crew with no
placed role is byte-identical to before.

## Risks / Trade-offs

- Phase 0 verified the line in Docker with a fake Claude on both versions (what the hub sees from an unlabeled sender,
  labels, foreground, restart recovery, grant lifetime). What only a real Claude on a Mac can show (its TUI taking a
  pasted tagged line and a held draft, `--resume`, the real lag, launchd, `config.toml` settings) is pending
  (`docs/crew-remote-hosts.md` §12) and is rechecked with the first launch code.
- After `draft_wait` core appends a message to the person's unfinished draft and submits both; also true for local
  sends, and an upstream-report candidate. The design does not work around it.
- A process on a machine can type into the hub untagged and read its screen; accepted and consented to, with the
  relay-role alternative documented.
- No rate limit or history on the way back.
- The relaunch changes a remote role's terminal address.
- The pinned core is 0.1.23 (#507), the version the design needs (see above); 0.1.22 was the pin when phase 0 ran.
