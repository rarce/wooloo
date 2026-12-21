## Context

Where the order changes today:

- `AgentListGroups` (`WoolooSession.swift`) splits the list into `needsYou` (blocked), `readyToReview` (done) and `others`.
  The sidebar draws the three, so a state change moves a row between sections.
- `HerdrAgentViewState.agents(…prioritySort:)` sorts by `attention` and then by `stateChangeSeq` when the Herdr view
  has no `sort` of its own and the person's Herdr config says `ui.agent_panel_sort = "priority"`.
- `CrewRoster.rows` puts the roles that need the person first.

What is already in order: a herdr-core snapshot lists agents following its structure (Space, tab, the tab's terminals),
and pins go first. The Herdr TUI's agent list has no stated order, so wooloo does not rely on it.

## Decisions

- **One pure rule, `AgentOrder`** (Foundation-only): the position of an agent is (Space index, tab index, pane index), and
  the sort is stable, so equal places keep the order they came in; an agent with an unknown Space or tab goes last. Both
  paths use it: the session path (`HerdrStore.visibleAgents` without a Herdr view) with the indices of `session.spaces`,
  `session.tabs` and `session.panes`; and the Herdr view path (`HerdrAgentViewState.agents`) with the view row's
  `workspaceOrder` and `tabOrder`, keeping Herdr's order within a tab. An agent that does not say its Space or tab takes
  them from its pane when the session lists the pane. "Pane order" is the session's pane order (what the snapshot lists),
  which does not change with the state, the focus or a zoom; it is not the layout's reading order.
- **Pins stay first** (herdr-core only: the TUI has none), each group in tab order.
- **Explicit choices win.** A Herdr view with a `sort` of its own sorts as it says; the filter still applies. A person
  who set `ui.agent_panel_sort = "priority"` chose it: it stays, and only it. The default is tab order, so a person who
  never touched it never sees an agent move because of its state. **With `priority` the list does reorder by state**
  (needing the person first, then the most recent change): whoever wants a list that never moves a row must not turn it
  on. The option is Herdr's, read from its `config.toml`; wooloo has none of its own.
- **No sections; counters and a line.** `AgentListGroups` keeps its API (`needsYou`, `readyToReview`, `nextWaiting`,
  `nextFinished`) but the two lists are filters of the one list in list order, and `others` goes. The sidebar draws one
  `ForEach`. The pure part is `AgentQueues` (which counters show and where each goes); the view only reports which rows
  are not fully in view (`AgentRequestVisibility`).
  - "Needs you · N" shows when Crew or Board hides the list, or when any waiting row is not fully in view (not only the
    first). Its button goes to the first waiting row that is not in view, or to the first when the list is hidden; ⌥⌘J
    goes on from there. N counts the waiting agents of the list, after the filters.
  - "Ready · N" does the same for the finished agents (⇧⌥⌘J), less prominent.
  - Waiting or finished agents the Space filter or the Herdr view hides get no counter (there is no row to go to): one
    line above the list says "N waiting hidden" (and "N ready hidden"), which the keys reach. No line when nothing is
    hidden.
- **⌥⌘J and ⇧⌥⌘J** walk every agent of the connection in tab order, pins first, whatever the Space filter, the Herdr
  view's filter, its `sort` or `ui.agent_panel_sort`. With an explicit Herdr view sort the sidebar follows that sort while
  the keys keep tab order: the keys are about what waits, not about the person's view.
- **Crew roster:** the manifest's order. A role that needs the person is shown by its dot.

## Risks

- A person who liked the inbox order loses it. The counter, the dots and the keys are what remains of it; a Herdr view
  with a `sort` or `ui.agent_panel_sort = "priority"` brings an order by state back on purpose.
- Existing pixel snapshots of the agents sidebar change (the sections go); they are re-recorded on the Mac.
