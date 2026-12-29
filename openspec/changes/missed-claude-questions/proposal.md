## Why

On the Herdr TUI, a question of Claude Code sometimes does not show as "needs you" (#497). The cause is Herdr's: 0.9.5 finds
Claude's state on the screen, and its rules miss the multiple-choice form of AskUserQuestion and every form tried in a named
session (`claude -n x`, which crews use). It then says `idle` or `done`, and wooloo shows what it receives. Herdr's PR 6349,
which honours the state Claude reports by itself (OSC 7501), is only in a preview (2026-12-05); the last stable is 0.9.5.

Apart from that, on both backends, a question right after another with no `working` between them gave no alert.

## What Changes

- **wooloo looks for the form itself.** When Herdr says that a Claude agent stopped, wooloo reads that pane's screen and, if
  Claude's question form is open on it, shows the agent, its tab and its Space as blocked, until the form closes. It needs no
  setting, writes nothing, and works with the person's own Herdr and over SSH.
- **Another question alerts again** when it is known to be another one: its words or its kind changed. A repeated snapshot, a
  report with less detail and a reconnection never do.
- Not changed: Herdr's configuration, its detection rules, and what its own TUI and other clients show.

## Impact

`ClaudeQuestionScreen`, `TUIQuestionWatch` (new, Foundation-only), `HerdrEventStream`, `TUISessionBackend`,
`HerdrAgentViewState`, `HerdrNotifier`, `HerdrAgent`/`WoolooAgent` (`question`), and their tests.
