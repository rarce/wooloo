## 1. The rules

- [x] 1.1 `AgentStatusRules` (Foundation-only): `effective(root:records:turn:seen:)`, `blockedDetail(kind:)`.
- [x] 1.2 Tests: the cases of the spec, and the property that `blocked`, `working` and `error` never become `idle`/`done`.

## 2. herdr-core

- [x] 2.1 `CoreStatus.kind`, `CoreTerminal.records`, lenient decoding; a fixture of 0.1.23's `records` that also decodes as
  0.1.22's list without them.
- [x] 2.2 `CoreSessionBackend`: state and row from `effective`; the row's detail; a row for a rootless blocked child.

## 3. The count and the alerts

- [x] 3.1 `AgentState.needsYou`, used by `AgentListGroups` and `SpaceAttention`; tests that the three agree and `error` stays out.
- [x] 3.2 `HerdrNotifier`: silent marks for agents blocked in the first snapshot; the test that expected none changes; tests
  of the transitions (baseline, watched pane, reconnect, answered).

## 4. Archive

- [x] 3.3 Review of the first round: the child's own words, the stale `.done` replaced by the baseline mark, the hidden pane
  revealed, core sessions fed to the notifier, the crew's send and launch checks and its roster on the one rule, a strange
  `kind` kept lenient, the "silent" tests made able to fail, the row named for its program.
- [x] 4.1 CI green; the Mac checks of #497 (which layer loses the question, on both backends). Before archiving, note that
  the `records` rule and the kind detail are inert at the 0.1.22 pin, that a child left blocked also blocks note delivery
  (`ReviewNoteDelivery.liveAgent`), and that bumping the pin to 0.1.23 or later needs the Mac check that reads `records`
  after the question is answered. Then archive and fold the `agent-attention` delta into `openspec/specs/agent-attention`.
  The change does not close #497 by itself.
  **Done, 2026-12-28.** The Mac checks of 2026-12-21 and the ones on Linux of 2026-12-28 (comments on #497) say which layer
  loses the question: Herdr's own detection, on the TUI. herdr-core got every tried case right. The pin is 0.1.23 by now, so
  the `records` rule and the kind's words act; the records of real subagents were only ever seen `working`, and gone when
  the subagent ended. What is left of #497 is the change `missed-claude-questions`.
