## Why

A crew can only have roles on the Mac that runs herdr-core. Issue #440 asks for roles on other machines added to
that core (`hc machine add`), with one crew, one board and one messaging path. Research against herdr-core
v0.1.23 (`docs/crew-remote-hosts.md`) shows the issue's plan does not work as written: a remote role cannot
call back to a `parent` set on the destination, and the permission to call back is created only by a run
that names a local `caller` and no `parent`. Delivery to a remote terminal also reports `cancelled` even when
the text was typed, and a remote role has no `wooloo-crew`.

## What Changes

- A role can be placed on a machine, with a remote `root`, in per-checkout local state in Git's common
  directory (`wooloo-crew-hosts.json`); no versioned file changes. One remote role per machine in v1.
- Remote roles are launched with `terminal.run on:<machine>` and `caller` = the crew's hub terminal, with
  neither `parent` nor `no_parent` and with `outlive_parent: true` (a closed hub tab would otherwise end them), so
  core grants them `hc send <hub>`. Shipping needs the pinned herdr-core at 0.1.23 or later.
- `wooloo-crew send` accepts recipients on the crew's declared machines; a remote `cancelled` or timeout is
  `uncertain` and is resolved by looking for the message nonce with `terminal.read`.
- Remote roles reach the hub with plain `hc send`. Core attests the machine, not the terminal, so the machine
  is the principal; the hub checks it with a new `wooloo-crew whois` and forwards between remote roles with
  `wooloo-crew send --relay-for`. The risks of the grant (a process on the machine can type into the hub as the
  person and read its screen, scrollback and record, until the hub terminal is replaced, which a restart does not do; removing the machine only
  suspends it; closing the lead's tab deletes its record, which ends it) are stated and consented to. A remote role checks that the hub is an agent before it sends.
- A hub that is replaced is detected and its remote roles are relaunched with resume by the Bring Up plan.
- The board stays on this Mac and is written by a role that runs here. A role on a machine keeps no notes for it: what it
  learns goes in its messages to the lead. The Crew tab shows the machine and the new states.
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
