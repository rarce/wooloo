## Why

Issue #500. The agent list of the sidebar changes its order with the agents' states, so it is hard to tell which agent is
which: the sidebar splits it into "Needs you", "Ready to review" and the rest, and an agent that asks something or
finishes jumps from one section to another. The Crew roster does the same with the roles that need the person. A person
who supervises several agents looks for "the third one" by where it is; the state is already shown by the dot, the
detail and the marks, and does not also need to move the row.

## What Changes

- **A new capability, `agent-list-order`:** the agent list is one list in the order of the tabs (Space, then the tab within
  the Space, then the pane). A change of state never moves a row.
- **The sections go.** "Needs you" and "Ready to review" no longer split the list. What stays: the dot, the detail (a
  blocked agent's question), the request and done marks, the "Needs you · N" counter with its button (it goes to the
  first waiting agent in the list), the summary of what waits in agents the filters hide, and the keys ⌥⌘J and ⇧⌥⌘J.
- **⌥⌘J and ⇧⌥⌘J** walk the blocked and the finished agents in the order of the list.
- **What the person chose is respected:** the pins (they stay first, each group in order), the `sort` of a Herdr agent view
  from their config, and `ui.agent_panel_sort = "priority"` in their Herdr config (an explicit choice; the default,
  `spaces`, is the tab order).
- **The Crew roster** follows the order of the roles of the manifest, not the roles that need the person first.

## Impact

- Capability: `agent-list-order` (new).
- Code: `AgentOrder` (the pure rule), `AgentListGroups`, `HerdrAgentViewState.agents`, `HerdrStore.visibleAgents`, the
  sidebar's agent rows and its counter (`ContentView`), `CrewRoster.rows`.
- Tests: the order rule, ⌥⌘J / ⇧⌥⌘J, pins, the explicit sort; the roster's order. The Mac checks of the issue stay.
