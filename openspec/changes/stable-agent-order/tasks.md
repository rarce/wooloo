## 1. The rule

- [ ] 1.1 `AgentOrder`: the pure order (Space, tab, pane; stable; unknown last) and its use for a session's agents with pins
  first. Tests: states never change the order; Space → tab → pane; unknown last; pins first.

## 2. The lists

- [ ] 2.1 `HerdrStore.visibleAgents` (session path) and `HerdrAgentViewState.agents` (view path) order by `AgentOrder`;
  an explicit view `sort` and `agent_panel_sort = "priority"` are kept. Tests: an explicit sort and the priority option.
- [ ] 2.2 `AgentListGroups`: `needsYou` and `readyToReview` are filters of the one list; `others` goes. Tests: ⌥⌘J and
  ⇧⌥⌘J in list order, wrapping.
- [ ] 2.3 The Crew roster in manifest order. Tests.

## 3. The sidebar

- [ ] 3.1 One list without sections; the counter, its button, the clipping of the first waiting row and the line of
  agents hidden by the filters make sense without them.

## 4. Close

- [ ] 4.1 CI green; the Mac checks of #500 (several agents, one turns blocked or done and stays); re-record the agents
  sidebar snapshots; archive and fold the delta into `openspec/specs/agent-list-order`.
