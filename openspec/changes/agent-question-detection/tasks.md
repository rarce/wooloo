## 1. The rules

- [ ] 1.1 `AgentStatusRules` (Foundation-only): `effective(root:records:turn:seen:)`, `blockedDetail(kind:)`.
- [ ] 1.2 Tests: the cases of the spec, and the property that `blocked`, `working` and `error` never become `idle`/`done`.

## 2. herdr-core

- [ ] 2.1 `CoreStatus.kind`, `CoreTerminal.records`, lenient decoding; a fixture of 0.1.23's `records` that also decodes as
  0.1.22's list without them.
- [ ] 2.2 `CoreSessionBackend`: state and row from `effective`; the row's detail; a row for a rootless blocked child.

## 3. The count and the alerts

- [ ] 3.1 `AgentState.needsYou`, used by `AgentListGroups` and `SpaceAttention`; tests that the three agree and `error` stays out.
- [ ] 3.2 `HerdrNotifier`: silent marks for agents blocked in the first snapshot; the test that expected none changes; tests
  of the transitions (baseline, watched pane, reconnect, answered).

## 4. Archive

- [ ] 4.1 CI green; the Mac checks of #497 (which layer loses the question, on both backends); archive and fold the
  `agent-attention` delta into `openspec/specs/agent-attention`.
