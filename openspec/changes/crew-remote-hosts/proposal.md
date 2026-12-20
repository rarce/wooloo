## Why

A crew can only have roles on the Mac that runs herdr-core. Issue #440 asks for roles on other machines added to
that core (`hc machine add`), with one crew, one board and one messaging path. Research against herdr-core
v0.1.23 (`docs/crew-remote-hosts.md`) shows the issue's plan does not work as written: a remote role cannot
call back to a `parent` set on the destination, and the permission to call back is created only by a run
that names a local `caller` and no `parent`. Delivery to a remote terminal also reports `cancelled` even when
the text was typed, and a remote role has no `wooloo-crew`.

## What Changes

- A role can name a `machine` in `.herdr/wooloo-crew.toml` (never in `crew.toml`, which herdr-crew validates),
  with a remote `root` per machine and an optional stable crew `id`.
- Remote roles are launched with `terminal.run on:<machine>` and `caller` = the crew's hub terminal, with
  neither `parent` nor `no_parent`, so core grants them `hc send <hub>`.
- `wooloo-crew send` accepts recipients on the crew's declared machines; a remote `cancelled` or timeout is
  `uncertain` and is resolved by looking for the message nonce with `terminal.read`.
- Remote roles reach the hub with plain `hc send`; the hub verifies the origin with a new
  `wooloo-crew whois`, and forwards between remote roles with `wooloo-crew send --relay-for`.
- A hub that is replaced is detected and its remote roles are relaunched with resume by the Bring Up plan.
- The board reads a remote role's memory with `file.read on:<machine>`; the Crew tab shows the machine and the
  new states.
- Crews with no `machine` do not change.

## Capabilities

### New Capabilities

- `crew-remote-hosts`: crew roles on machines of the Space's herdr-core.

## Impact

Touches the manifest reader and editor (`CrewClaudeOptions`, `CrewManifestEditor`), the launcher
(`CrewLauncherRun`, `CrewLauncherPrompt`), planning (`CrewPlanner`, `CrewPlanModel`), `CrewMessaging` and the
`wooloo-crew` helper, the board (`CrewBoardLive`, `CrewBoardReader`) and the Crew tab. #439 changes
`CrewLauncherPrompt`, `CrewNativeSkill` and `CrewMessaging.frame` at the same time; the code phases that touch
them start after it merges. herdr-crew is not changed.
