Real `terminal.read {lines: 0}` screens of Claude Code 2.1.353 (Opus 5.5, auto mode) on herdr-core 0.1.23,
captured on macOS 26.6.2 on 2026-12-21 in a throw-away core (HC_SESSION=macchecks) and repo under /private/tmp.
The text is what `hc read --json` returns in `text` (the screen, 120 rows).

- prompt-empty-fresh: a role just started, nothing typed: `PromptDraft.empty`.
- prompt-empty-after-turn: the same role right after it answered a prompt: `empty`.
- prompt-draft: the characters `fix` typed, not sent: `text`.
- prompt-slash-menu: `/` typed, the slash menu open above the box: `text` (a left-over command is a draft).

A role started by wooloo's crew runs `claude -n <role>`, and Claude then writes the name into the prompt box's top rule
(`────── mc-dev ─`). These two screens come from such a role (mc-dev, `--permission-mode auto`):

- prompt-role-empty: nothing typed: `empty`.
- prompt-role-draft: `fix` typed, not sent: `text`.

Both edges of the box are 200 characters wide in these two, the name included, and `PromptDraft.read` relies on it: it does
not read a box whose edges differ in width (#512). `CrewRestartTests.testPromptDraftReadsRealScreens` reads all six screens.

`styled-suggestion.vt` and `styled-draft.vt` are what an observe-only `terminal.attach` paints (Claude Code 2.1.356,
herdr-core 0.1.23, 200 by 120): after a turn, with the suggestion `yes` in the prompt (faint, cursor at the start), and with
`yes` typed and not sent. Their status line, plan name, folder and branch are neutral text.

Sanitised before they were committed: the screens come from a real account, so the plan name, the plan usage and its reset
time in the status line, the free-credits note in the slash menu, and the names and descriptions of the plugin commands in
that menu are replaced by neutral text of the same width, and clock times by "done 9:00 AM". The prompt box, its rules and
everything the parser reads are untouched.
