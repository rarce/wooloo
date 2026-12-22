## 1. The rule

- [x] 1.1 `AgentOrder`: the pure order (Space, tab, pane; stable; unknown last) and its use for a session's agents with pins
  first. Tests: states never change the order; Space → tab → pane; unknown last; pins first.

## 2. The lists

- [x] 2.1 `HerdrStore.visibleAgents` (session path) and `HerdrAgentViewState.agents` (view path) order by `AgentOrder`;
  an explicit view `sort` and `agent_panel_sort = "priority"` are kept. Tests: an explicit sort and the priority option.
- [x] 2.2 `AgentListGroups`: `needsYou` and `readyToReview` are filters of the one list; `others` goes. Tests: ⌥⌘J and
  ⇧⌥⌘J in list order, wrapping.
- [x] 2.3 The Crew roster in manifest order. Tests.

## 3. The sidebar

- [x] 3.1 One list without sections. `AgentQueues` (pure) says which counters show, where each goes and what the hidden line
  says; the view reports the rows not fully in view. Tests: no counter while the waiting rows are in view; a second row out
  of view shows it and it goes there; the list hidden by Crew/Board; "Ready · N" by the same rules; every waiting agent
  filtered out gives the line and no counter; no line when nothing is hidden (`AgentQueuesTests`).

## 4. Close

- [ ] 4.1 CI green; the Mac checks of #500 (several agents, one turns blocked or done and stays; in the TUI, focusing or
  zooming a pane does not reorder the list); re-record the agents
  sidebar snapshots; archive and fold the delta into `openspec/specs/agent-list-order`.
