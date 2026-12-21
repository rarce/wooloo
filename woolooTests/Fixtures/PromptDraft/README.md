Real `terminal.read {lines: 0}` screens of Claude Code 2.1.353 (Opus 5.5, auto mode) on herdr-core 0.1.23,
captured on macOS 26.6.2 on 2026-12-21 in a throw-away core (HC_SESSION=macchecks) and repo under /private/tmp.
The text is what `hc read --json` returns in `text` (the screen, 120 rows).

- prompt-empty-fresh: a role just started, nothing typed: `PromptDraft.empty`.
- prompt-empty-after-turn: the same role right after it answered a prompt: `empty`.
- prompt-draft: the characters `fix` typed, not sent: `text`.
- prompt-slash-menu: `/` typed, the slash menu open above the box: `text` (a left-over command is a draft).

A role started by wooloo's crew runs `claude -n <role>`, and Claude then writes the name into the prompt box's top rule
(`────── mc-dev ─`). These two screens come from such a role (mc-dev, `--permission-mode auto`):

- prompt-role-empty: nothing typed. Expected `empty`; `PromptDraft.read` returns `unknown` today, because the top rule is
  not made only of rule characters, so Restart to Apply Update refuses every role ("can't tell whether something is typed").
- prompt-role-draft: `fix` typed. Expected `text`; also `unknown` today.

No test reads these two yet: it would fail until the parser accepts a rule that carries the role's name.

Sanitised before they were committed: the screens come from a real account, so the plan name, the plan usage and its reset
time in the status line, the free-credits note in the slash menu, and the names and descriptions of the plugin commands in
that menu are replaced by neutral text of the same width, and clock times by "done 9:00 AM". The prompt box, its rules and
everything the parser reads are untouched.
