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
  2. otherwise, when there is no root or it is `working`, if any record is `blocked` → `blocked`, with that record's kind
     and message (the first by id when there are several, so the answer is stable). A root at `idle` or `done` does not
     count a blocked record (see the trade-off below);
  3. otherwise the root's word: `working` as is; `idle` and `done` through `herdr.seen` and the turn (`done` while the
     turn is unseen, else `idle`; the report stands without the label); any other word as it came;
  4. no root and no blocked record → no state, so no row.
  Rule 2 with a root that is `working` **differs from core's own rule**, on purpose: the person must see the question
  wherever Claude put it, a subagent's included.
  **Trade-off:** a subagent's question happens inside the main turn, and a root that is back at `idle` or `done` with a
  record still `blocked` is the typical leftover of a program that did not clear it; counting it would hold "needs you"
  for a question nobody asks. The cost is that a *background* record that blocks while the root waits at its prompt (an
  MCP authentication, for example) is missed. The Mac check of #497 settles which of the two happens.
- **Lenient decoding.** `CoreTerminal.records` is decoded record by record; one that does not decode is dropped. The
  root `status` is decoded the same way (a bad one reads as absent), so a malformed report never loses the terminal and
  with it its pane. It decodes against 0.1.22's list (no `records`: empty) and 0.1.23's (a fixture of its schema).
- **The detail of a blocked agent** is its message (`msg`, usually the question); with none, a short phrase for
  `kind`: "Waiting for your answer", "Waiting for permission", "Waiting for you to sign in"; an unknown kind adds nothing.
- **One needs-you rule.** `AgentState.needsYou` is `blocked`. The Space's blocked count, the sidebar's "Needs you" group
  and the next-waiting key use it. `error` is urgent in the Space's dot (`mostUrgent`) and stays out of the count, as
  before; `needsAttention` (blocked or error) is not touched.
- **A trace of what is dropped.** A status or a record that does not decode is logged (`os.Logger`, subsystem
  `dev.wooloo`, category `core-status`) with the terminal's address and the record's key, at most once a minute for each
  pair: #497 is about something that did not show without a trace.
- **Silent baseline.** `HerdrNotifier.process` raises alerts on transitions and ignores the first snapshot of a
  connection. Now an agent that is `blocked` in that first snapshot gets the `.request` mark (so the Dock badge and the
  bell count it) without a sound, toast or bounce, unless the pane is the one being watched in the active app, as a
  transition would also skip. The existing test that expected no mark in that case changes.

  An agent whose mark was acknowledged and is still blocked is not marked again by a reconnect: `HerdrNotifier` keeps the
  acknowledged panes through the reset a lost connection causes, and forgets a pane when it is no longer blocked.

- **The same rule where text is typed.** The crew's `wooloo-send` and its launch check (`CrewMessaging`,
  `CrewLauncherRun`) read the child records through `AgentStatusRules.needsYou`: core refuses a `terminal.send` to a
  blocked root only, so typing into a role whose subagent has a dialog open would answer it. The roster's "needs you"
  (`CrewRosterRow.needsYou`) is `AgentState.needsYou` as well: an error is urgent, not a question.
- **Core sessions reach the notifier.** `HerdrMetadataPool` only takes TUI sessions, so a window's `observe` feeds its
  own herdr-core store to `HerdrNotifier` (sound, toast, badge, baseline). Each window has a store of its own for the one
  session, so the notifier keeps the windows that show a context in the order they attached (`attach`/`detach`) and
  follows only the first: the others' snapshots are ignored, so a skew between stores gives no double alert and no
  cleared mark. When the first detaches the next takes over; only the last to detach forgets the context (its marks,
  statuses and baseline). The notifier also knows which windows are down (a `nil` since their last session). A `nil` while another window
  is up changes only the order: if the feeder dropped, the first window that is up takes the front, so its next snapshot
  is compared with the last statuses and a change during the gap alerts once; the window that comes back waits its turn.
  When every window is down the context is a sole owner's: the baseline goes and the first window to return, whichever
  it is (a session of a window moves it ahead of the windows that are down), feeds a silent baseline, so what finished
  during the outage does not play all at once.
  What is guaranteed is one feeder per context and no wipe by a window that leaves; not that two windows' views agree.
- **A seen question is keyed by its turn.** The acknowledged set remembers the agent's `progress` (turn), so a new question
  in a later turn, asked while the connection was down, is marked again; a second question within the same turn is not.
- **The words of a blocked child are its own** (`msg`, `kind`), never the root's message ("Editing Foo.swift"); a rootless
  record's row is named for its program, never for what it waits for. A blocked child in a hidden pane reveals it.

## Risks

- **The child-record path and the kind detail are inert at the pinned core.** The pin is herdr-core 0.1.22
  (`HerdrCoreInstall.swift:9`), whose `terminal.list` has neither `records` nor `status.kind`. Until the pin moves to
  0.1.23 or later (or someone runs a newer core), only the root-record paths of this change act: the unknown word kept as
  it came, the one needs-you rule and the baseline mark. **This change does not close #497**; what is still open is
  which layer loses the question, for the Mac checks.
- **A child record left `blocked`** (the program did not clear it) shows "needs you" while the root works, and it also
  blocks the delivery of notes to that agent (`ReviewNoteDelivery.liveAgent`, `!= "blocked"` → `.agentBlocked`) until the
  program restarts. A root at `idle` or `done` stops counting it (rule 2), which limits both.
- **Bumping the pin to 0.1.23 or later must come with the Mac check that reads `records`** after a question is answered,
  to see that the program clears the record.
- Dock badge: an agent already blocked at launch now counts in it.
