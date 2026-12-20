## Context

`docs/crew-remote-hosts.md` is the design: research of the four open questions (with file and line in
herdr-core v0.1.23 and what only a live check can answer), topology, manifest, identity, delivery, the way back,
board, UI, limits and live checks. This file records the decisions and trade-offs; it does not repeat the doc.

## Decisions

- **The hub is the parent.** Remote roles are children of one local hub terminal (the board writer role if
  local, else the first local role; `hub` can name another). Launches pass `caller` and neither `parent` nor
  `no_parent`: an explicit `parent` is resolved on the destination and creates no grant.
- **Fragile star.** Prevent (kept hub, no `die_with_parent`), detect (`parent` vs live hub, machine line),
  recover (Bring Up plans a restart with `--resume`; core cannot re-parent), and warn on sends meanwhile.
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
  it extends the trust domain to that account on the machine. The grant lets the machine read the hub's screen and persists until the hub terminal is
  restarted. No per-launch token. A dedicated relay role is the alternative, not in v1. Between remote roles the
  hub relays and signs; `--relay-for` is accepted only from the verified hub and never carries authority.
- **No change for single-host crews**, tested explicitly (tasks 1.4, 6.3).

## Risks / Trade-offs

- Everything about the real line (what the hub sees from an unlabeled sender, labels, foreground, restart
  recovery, grant lifetime) is assumed from v0.1.23 until the live checks run: phase 0 is a gate and defines the
  trust model.
- A process on a machine can type into the hub untagged and read its screen; accepted and consented to, with the
  relay-role alternative documented.
- No rate limit or history on the way back.
- The relaunch changes a remote role's terminal address.
- The bundled core's version may differ from v0.1.23.
