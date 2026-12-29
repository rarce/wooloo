## Why

The AGENTS section of the sidebar spends most of its room on where an agent runs (`space · tab`, the program's name) and
leaves its task for a gray line at the end. While an agent asks something its task is lost, because one text held both.
"Needs you · N" and "Ready · N" take 71 pt at the bottom, and only when a row is out of view. The Crew and Board tabs
repeat the Space's name and their own menus, show the same decisions twice, and say an agent's state only with a dot.

## What Changes

- **One header for Agents, Crew and Board**, with the agents that wait and the ones that finished counted in any tab.
  The rows at the bottom go. The tabs carry no counts.
- **Agents**: a group per Space, in the order of the tabs. A row says its task, then its state in words and for how long,
  its program and tab, and then its question.
- **Crew**: each role says its state beside its name, then its task and its question. The decisions are in Board.
- **Board**: decisions as rows, the next steps in view, and what the roles do only in Crew.

## Impact

- Capabilities: `agent-rows` (new), `agent-list-order` (counters, groups), `crew-panels`.
- Code: `AgentRow` and `AgentRowView` (new), `AgentQueues`, `HerdrAgent.task`/`says`, `HerdrStore.agentTimes`,
  `ContentView`, `CrewRosterPanel`, `CrewBoardPanel`.
- No backend says since when an agent is in its state: wooloo notes the changes it sees, so an agent that was already so
  when the window connected shows no time.
- A pending crew decision shows only in Board while that tab is there.
