## 0. Gate: live checks

- [ ] 0.1 Record the bundled core version and run live checks 1-4 of `docs/crew-remote-hosts.md` (launch with
  `caller` and no `parent`, `hc send` back, labels and foreground over the link, hub restart). Update the doc
  where the code differs; stop and report if a check fails.
- [ ] 0.2 Run live checks 5-7 (uncertain delivery and `terminal.read`, forged origins, text-compared checkout).

## 1. Manifest and identity (pure, testable without a Mac)

- [ ] 1.1 Parse and write `machine`, `[machines.<name>] root`, `[crew] id`, `hub` in `.herdr/wooloo-crew.toml`;
  reject relative roots and `..`; keep `crew.toml` untouched.
- [ ] 1.2 Treat a role's `machine` as a sensitive option confirmed before Start (`CrewClaudeAcceptance`).
- [ ] 1.3 `crew.id`: file id first, else `crewID(root)`; write it once, equal to the computed value; test that a
  moved checkout keeps the id and that existing labels still match.
- [ ] 1.4 **No-change test:** a manifest without `machine` produces the same plan, launch parameters (`no_parent`,
  labels), `crewTerminals` result and `crewID` as before this change (golden comparison against fixtures).
- [ ] 1.5 Lexical path normalization and the text comparison of a checkout, with tests for `//`, `.`, trailing
  `/`, `..`, symlink-written roots.

## 2. Launch

- [ ] 2.1 Launch a remote role (`CrewLauncherRun`): `terminal.run` with `on`, `caller` = hub, no
  `parent`/`no_parent`, labels incl. `crew.hub`, `keep`, no `die_with_parent`; `FakeHerdrServer` asserts the
  params.
- [ ] 2.2 Plan prerequisites per remote role (machine connected, `hc` there, root exists, physical path, `claude`
  there, hub alive) shown before Start.
- [ ] 2.3 Remote role prompt (after #439 merges): hub address, failure behavior; no `wooloo-crew` path.
- [ ] 2.4 Worktree roles on a machine: implement with `machine.exec`, or refuse in the plan; decide after phase 0.

## 3. Messaging

- [ ] 3.1 `crewTerminals` and `identify` accept addresses of declared machines only; token includes the machine.
- [ ] 3.2 `cancelled`/timeout for a remote recipient is `uncertain`; resolve with `terminal.read`
  (`lines` 300): nonce found is delivered, not found or incomplete stays uncertain, never resent, reservation
  kept, user told. Tests on `FakeHerdrServer` for each outcome including a rotated scrollback.
- [ ] 3.3 `wooloo-crew whois <machine/tN>` (read-only) with the `identify` rules; forged-origin tests.
- [ ] 3.4 `wooloo-crew send --relay-for <role>` accepted only from the hub; frame clause coordinated with #439.

## 4. Star health

- [ ] 4.1 Detect a remote role whose `parent` is not the live hub and a machine whose line is down; the plan
  schedules a restart with `--resume` and the current hub; `wooloo-crew send` warns meanwhile.

## 5. Board and UI

- [ ] 5.1 Read a remote role's memory with `file.read on:<machine>`; mark machine and read time; show the last
  read when the machine is down.
- [ ] 5.2 Machine badge and states ("cannot reach the hub", "machine unreachable") in the Crew tab, roster and
  Space view; replace the `/` filters by the declared-machine rule.
- [ ] 5.3 Machine picker and root in the manifest editor and setup, shown only when `hc machine ls` has machines.

## 6. Validation

- [ ] 6.1 Unit tests for 1-4; `swift` checks on macOS CI.
- [ ] 6.2 Live checks 8-10 of the doc on a Mac in an isolated session.
- [ ] 6.3 **Single-host regression:** run the whole Crew test suite and live check 11 on a crew without a
  machine; the output strings of `wooloo-crew send`, labels and launch parameters are unchanged.
- [ ] 6.4 Update `docs/crew.md` and `docs/crew-claude-nativo.md`; archive this change.
