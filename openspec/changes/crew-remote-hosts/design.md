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
