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
- **Identity.** `crew.id` is the sibling file's `[crew] id`, written once as the value `crewID(root)` computes,
  so existing labels stay valid. A remote checkout is compared as normalized text with the physical path asked
  once at plan time; it is a consistency check, not the boundary.
- **Delivery.** Remote `cancelled`/timeout is `uncertain`; the nonce on screen or in 300 lines of scrollback
  confirms it; otherwise it stays uncertain, is never resent, and the user is told.
- **Way back.** `hc send <hub>` with core's `<hc from>` tag as origin evidence, verified by
  `wooloo-crew whois`; no per-launch token (it would sit in the hub's context and add nothing core does not
  attest). Between remote roles the hub relays and signs; `--relay-for` is accepted only from the hub and never
  carries authority.
- **No change for single-host crews**, tested explicitly (tasks 1.4, 6.3).

## Risks / Trade-offs

- Everything about the real line (labels, foreground, restart recovery, held sends) is assumed from v0.1.23 until
  the live checks run: phase 0 of the tasks is a gate.
- The core does not escape `</hc>`; origin checking relies on the hub running `whois`, which an agent can skip.
- No rate limit or history on the way back.
- The relaunch changes a remote role's terminal address.
- The bundled core's version may differ from v0.1.23.
