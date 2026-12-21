## Context

herdr-core stores what a program reports with OSC 7501 (`crates/herdr-core/src/status.rs`): a root record
(`status`) and child records by id (`records`). Its own `state(t)` is the root's word; only with no root does a blocked
child count, and that rule (commit 74d904e4, 2026-12-14) is on core's `master`, in neither 0.1.22 (the pin) nor 0.1.23.
`terminal.list` in 0.1.23's schema has `records`, `reported`, `status_ms` and `status.kind` (`permission`, `question`,
`auth`); wooloo read only `status` (state, app, msg, title). Claude Code reports through OSC 7501 from 2.1.295, and
lists background commands, monitors and MCP tasks as records.

## Decisions

- **`AgentStatusRules.effective(root:records:turn:seen:)`** (pure, Foundation-only, in its own file):
  1. root `error` → `error`; root `blocked` → `blocked`;
  2. otherwise, if any record is `blocked` → `blocked`, with that record's kind and message (the first by id when
     there are several, so the answer is stable);
  3. otherwise the root's word: `working` as is; `idle` and `done` through `herdr.seen` and the turn (`done` while the
     turn is unseen, else `idle`; the report stands without the label); any other word as it came;
  4. no root and no blocked record → no state, so no row.
  Rule 2 with a root that is `working`, `idle` or `done` **differs from core's own rule**, on purpose: the person
  must see the question wherever Claude put it, a subagent's included. The risk is a child record left `blocked` after
  the question was answered; the program is expected to `clear` it, and the Mac check of #497 reads `records` while a
  question is open and after it is answered.
- **Lenient decoding.** `CoreTerminal.records` is decoded record by record; one that does not decode is dropped. The
  root `status` is decoded the same way (a bad one reads as absent), so a malformed report never loses the terminal and
  with it its pane. It decodes against 0.1.22's list (no `records`: empty) and 0.1.23's (a fixture of its schema).
- **The detail of a blocked agent** is its message (`msg`, usually the question); with none, a short phrase for
  `kind`: "Waiting for your answer", "Waiting for permission", "Waiting for you to sign in"; an unknown kind adds nothing.
- **One needs-you rule.** `AgentState.needsYou` is `blocked`. The Space's blocked count, the sidebar's "Needs you" group
  and the next-waiting key use it. `error` is urgent in the Space's dot (`mostUrgent`) and stays out of the count, as
  before; `needsAttention` (blocked or error) is not touched.
- **Silent baseline.** `HerdrNotifier.process` raises alerts on transitions and ignores the first snapshot of a
  connection. Now an agent that is `blocked` in that first snapshot gets the `.request` mark (so the Dock badge and the
  bell count it) without a sound, toast or bounce, unless the pane is the one being watched in the active app, as a
  transition would also skip. The existing test that expected no mark in that case changes.

## Risks

- A stuck blocked child record shows "needs you" until it is cleared.
- Dock badge: an agent already blocked at launch now counts in it.
