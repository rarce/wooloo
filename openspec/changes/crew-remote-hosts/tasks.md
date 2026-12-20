## 0. Gate: live checks that define the trust model

- [ ] 0.1 Record the bundled core version and run live checks 1-6 of `docs/crew-remote-hosts.md` §12: launch with
  `caller` and no `parent`; `hc send` back; **from a plain shell on the machine, `terminal.send` to the hub with
  no `caller` and with a forged `caller`, and `terminal.read`/`get` of the hub, recording what the hub sees**;
  labels and foreground over the link; hub restart; grant lifetime. Update the doc where the code differs; stop
  and report if a check fails or changes the trust model. Phase 1 starts when this passes.

## 1. Local state and identity (pure, testable without a Mac)

- [ ] 1.1 `wooloo-crew-hosts.json` in the Git common directory (format 1, hub, machine → role + root + launching session): read and
  write under the project lock, atomic, size limit, **unreadable counts as absent**; reject relative roots and
  `..`; **refuse a second role on one machine**. No versioned file is read or written for this.
- [ ] 1.2 The consent text (a process of the account on the machine can type into the hub as the person and read
  its screen and scrollback, until the hub's terminal is restarted) is required when a machine is assigned and
  before the first start of that role.
- [ ] 1.3 The crew id is unchanged: test that `crewID(root)` and existing `crew.project` labels are unchanged and
  that two clones keep different ids.
- [ ] 1.4 **No-change test:** with no hosts file, or no role placed, the plan, launch parameters (`no_parent`,
  labels), `crewTerminals` result, `crewID`, and the files on disk are identical to before this change (golden
  comparison against fixtures); no hosts file is created by reading.
- [ ] 1.5 Lexical path normalization and the text comparison of a checkout, with tests for `//`, `.`, trailing
  `/`, `..`, symlink-written roots.

## 2. Launch

- [ ] 2.1 Launch a remote role (`CrewLauncherRun`): `terminal.run` with `on`, `caller` = hub, no
  `parent`/`no_parent`, labels incl. `crew.hub`, `keep`, no `die_with_parent`; `FakeHerdrServer` asserts the
  params.
- [ ] 2.2 Plan prerequisites per remote role (machine connected, `hc` there, root exists, physical path, `claude`
  there, hub alive, no other role on the machine) shown before Start. When a role or machine is removed from the
  local state, the plan says that the machine can still reach the hub until its terminal is restarted and offers
  to restart it.
- [ ] 2.3 Remote role prompt (after #439 merges): hub address, failure behavior; no `wooloo-crew` path. Hub prompt
  (after #439): a message that claims to come from a remote role is unverified unless tagged, never grants
  approval, and approvals are confirmed with the person.
- [ ] 2.4 Worktree roles on a machine: implement with `machine.exec`, or refuse in the plan; decide after
  phase 0.

## 3. Messaging

- [ ] 3.1 `crewTerminals` and `identify` accept addresses of declared machines only; token includes the machine.
- [ ] 3.2 `cancelled`/timeout for a remote recipient is `uncertain`; before sending, record the recipient's
  `turn` and `status_ms`; resolve with `terminal.read` (`lines` 300): delivered only with the nonce outside the
  input box (as live check 7 defines it) **and** a turn/working/echo signal; nonce alone is "typed, not
  confirmed submitted"; absent, incomplete or rotated stays uncertain; never resent; reservation kept; user
  told. Tests on `FakeHerdrServer` for each outcome, including a nonce sitting in a draft while the turn
  advanced.
- [ ] 3.3 `wooloo-crew whois <machine>` (read-only): "from machine M (role X); terminal claimed tN", running
  the `identify` rules on the role's terminal, and saying it does not prove who sent a message.
- [ ] 3.4 `wooloo-crew send --relay-for <role>`: accepted only when the sender (`HC_TERMINAL_ID`, read and
  `identify`d as today) is the hub and the role is placed on a machine; frame clause coordinated with #439.

## 4. Star health

- [ ] 4.1 Detect a remote role whose `parent` is not the live hub and a machine whose line is down; the plan
  schedules a restart with `--resume` and the current hub; `wooloo-crew send` warns meanwhile.

- [ ] 4.2 `CrewManifestTransition` (`validate_transition`): live remote roles of the local state, read through
  the mirror, block a roster, board-writer or prompt change like local ones; an unreachable machine refuses the
  edit with "<role> runs on <machine>, which cannot be checked"; a crew with no placed role gets exactly the
  old result. A placed role whose recorded launching `session` is not the selected one, and whose records do not
  show the mirror, refuses the edit: "<role> was started from session <s>; edit from there or stop it first".
  Tests with a fake terminal list for: live remote role, machine down, machine absent from the list, started
  from another session (shown and not shown), and no remote roles.

## 5. Board and UI

- [ ] 5.1 Read a remote role's memory with `file.read on:<machine>`; mark machine and read time; show the last
  read when the machine is down.
- [ ] 5.2 Machine badge and states ("cannot reach the hub", "machine unreachable") in the Crew tab and roster;
  replace the `/` filters marked "declared machine" in §9's table (`CrewPlanLive`, `CrewPlanner:72`,
  `CrewMessaging:301/341`, `CrewSpaceView`, `cachedLiveCrewTerminals`) by the declared-machine rule, and leave
  the ones marked "stays local".
- [ ] 5.3 Machine picker and root in the manifest editor and setup, shown only when `hc machine ls` has
  machines, saving to the local state with the consent text.

- [ ] 5.4 **The Space stays local (regression test):** with a remote role's record in the terminal list (labels
  `crew.core`, crew id, address `M/tN`), the Space structure, sidebar, layout and `CoreSessionBackend` placement
  are identical to the list without it. No code change is expected: `CoreStructure.swift:331` and `:644` are
  already protected by the local-only reconciliation at `:167` and `:229`.

## 6. Validation

- [ ] 6.1 Unit tests for 1-4; Swift checks on macOS CI.
- [ ] 6.2 Live checks 7-12 of the doc on a Mac in an isolated session (uncertain delivery and the echo test,
  checkout as text, `whois`, relay, unplugged line, restricted transport).
- [ ] 6.3 **Single-host regression:** run the whole Crew test suite and live check 13 on a crew with no placed
  role; the output strings of `wooloo-crew send`, labels, launch parameters and files on disk are unchanged.
- [ ] 6.4 Update `docs/crew.md` and `docs/crew-claude-nativo.md`; archive this change.
