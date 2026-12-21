## Why

Claude Code updates itself and says "Update installed · /restart to apply". In a crew role `/restart` refuses: the role starts
with `--append-system-prompt-file` (and maybe `--allowed-tools`), which a restart cannot carry over (#504). The flag stays,
because the role's instructions must live in the system prompt, where they survive compaction. Today the person has to
type `/exit` in the tab and press Bring Up, which resumes the same conversation on the new binary. That works, but nothing
tells them a role runs an older Claude, and doing it for a crew of five is five tabs.

## What changes

- Each role's terminal records the Claude version it was started with (labels `crew.claude_version` and `crew.claude_pid`,
  written by the same code that writes `crew.session`).
- The Crew roster says "Claude X installed · restart to apply" for a role that runs an older one, and offers **Restart to
  Apply Update** per role and **Restart Idle Roles** for the crew.
- A restart acts only on a role that is idle or done, has no question open, no draft typed and Claude in front. It sends
  `/exit`, waits for the shell, and resumes the same conversation with the plan Bring Up makes (`resumeAgent`), restricted to
  the chosen roles. It never starts a new conversation, and it never happens without the person asking.
- `docs/crew.md` documents the action and the manual workaround.

## Impact

`CrewLauncherRun` (labels, restart run), `CrewPlanner` (plan restricted to roles), `CrewClaudeAvailability` (installed
version with its own age), `WoolooCrew` and `CrewSpaceView` (roster row, menus), a new pure `CrewRestart`, `docs/crew.md`.
No change to the prompt, the flags or the options files.
