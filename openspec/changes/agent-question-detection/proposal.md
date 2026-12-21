## Why

A person who runs agents in wooloo relies on "needs you" (the agent's row, the Space's bell, ⌥⌘J and the alerts) to know
that Claude is asking something. Issue #497: sometimes a question (AskUserQuestion or a tool permission) is not shown.
The diagnosis (read-only, on the code and on the upstream repositories) found that wooloo's translation never overwrites
a root `blocked`, but it reads only the root OSC 7501 record of a herdr-core terminal. Core keeps child records too
(`records`), and a program may put its question on one (a subagent, a background task, a startup dialog); wooloo then
shows an agent that is working, or no agent at all. Two smaller holes: a state word wooloo does not know is read as
finished (`done`/`idle`), and an agent that is already blocked when wooloo connects raises no mark.

What is Herdr's, not wooloo's (stale screen manifests of the TUI; Claude Code below 2.1.295, which reports nothing to
core), is out of this change and is for the Mac checks of the issue.

## What Changes

- **A new capability, `agent-attention`:** what makes an agent "need you", for both backends.
- **herdr-core:** the agent's state is read from the root record *and* its child records. A blocked record means
  "needs you" while there is no root or the root works; a root `error` stays `error`; a root at idle or done ignores
  a leftover blocked record. (Core 0.1.23 lists `records` and `kind`; the 0.1.22 pin does not, so this part waits for the pin.) A terminal with only a blocked child record (no root) has an
  agent row. Records are decoded leniently: a malformed one is dropped, never the terminal.
- **A word wooloo does not know** is kept as it is (shown as it came); only `idle` and `done` go through `herdr.seen` and
  the turn.
- **The row's detail** of a blocked agent is the program's message; without one, what kind of wait it is (a question,
  a permission, a sign-in).
- **One rule for "needs you"** (`blocked`, root or child; not `error`), used by the Space's bell, the sidebar's groups
  and ⌥⌘J.
- **Alerts:** an agent that is already blocked when the first snapshot of a connection arrives is marked as needing
  you, silently (no sound, toast or Dock bounce), so a question that was waiting during a reconnect is not lost.
- Not changed: `error` keeps its urgent dot and stays out of the count; the Herdr TUI's detection; no hook is installed
  (reporting `blocked` from Claude's hooks is a later step, after the Mac checks of #497).

## Impact

`CoreProtocol` (`CoreStatus.kind`, `CoreTerminal.records`), `CoreSessionBackend` (state and row), a new Foundation-only
`AgentStatusRules`, `WoolooSession` (`AgentState.needsYou`, the groups), `HerdrDestinations` (`SpaceAttention`),
`HerdrNotifications` (baseline marks), and their tests.
