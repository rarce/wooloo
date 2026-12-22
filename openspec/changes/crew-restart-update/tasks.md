## 1. Pure rules

- [x] 1.1 `CrewRestart`: `Notice.make(recorded:pid:foregroundPid:installed:)`; `Verdict.make(terminal facts, draft)` with
  `.ready`, `.busy(reason)`, `.refused(reason)`; the steps (`exit`, `waitForShell`, `resume`) and their outcomes
  (`CrewRestart.Outcome`). Tests: version comparison (`Version` already), the notice (older / same / newer / unknown / foreign
  pid), the verdict (state × question × draft × foreground), the outcomes.
- [x] 1.2 `PromptDraft` (pure): reads a screen text and says `.empty`, `.text` or `.unknown`; `.unknown` refuses with "can't
  tell whether something is typed in its prompt; exit it by hand and press Bring Up". Tests with real captures.

## 2. Launch and plan

- [x] 2.1 `CrewLauncherRun`: write `crew.claude_version` and `crew.claude_pid` after a launch that reports (start and resume),
  from a version read once per run. Tests with `FakeCoreServer`.
- [x] 2.2 `CrewPlan.restricted(to:)` and `CrewLauncher.restart(roles:)`: the plan Bring Up makes, kept to the chosen roles, each
  of which must be a resume. Tests: only those roles' steps; a role that would start new is refused; options not confirmed
  are refused as in Bring Up; the lock is released between roles.
- [x] 2.2b `Run.restartAgent`: `resumeAgent` without its two fallbacks. `FakeHerdrServer` tests: `--resume` that exits leaves the
  role stopped with "claude could not resume <id>; see its tab" and types no `--session-id` line; an invalid id refuses
  before `/exit`; the restart resumes `crew.session`, not another conversation.
- [x] 2.3 The exit: `terminal.send` of `/exit` with core's draft hold and its cancel; the wait for the shell. Tests: sent text,
  `if`, cancel on the budget, the 20 s timeout, nothing sent after `/exit`.

## 3. UI and docs

- [x] 3.1 `CrewClaudeAvailability`: the installed version with its own age (5 min), shared by concurrent callers. Tests.
- [x] 3.2 Roster: the notice, the per-role action and its reasons, **Restart Idle Roles** in the ⋯ menu, progress and result
  through the existing start progress. VoiceOver labels and announcement.
- [x] 3.3 `docs/crew.md`: the action, what it needs, the manual workaround, that it resumes the launch's conversation
  (not one changed by `/clear` or `/resume`), and the `claude`/`PATH` limitation.

## 4. Checks

- [ ] 4.1 CI green. On the Mac: capture a real `terminal.read {lines: 0}` screen of an empty prompt and of a draft, and add
  them as fixtures of `PromptDraft` (the ones in the tests are written by hand); also: `/exit` ends cleanly with an empty prompt and with the slash menu open; `--resume` on the new
  binary keeps the conversation and the prompt; the parser recognizes an empty prompt in the normal case (fresh idle role, one just finished, the lead; if not, reopen
  the draft decision); with a draft (just typed, and one older than 60 s) the restart is refused;
  the same for the lead; a role in a worktree; the notice with an npm and a native install (the probe's `claude` against the
  role's `PATH`: it may not clear, or clear early); core `restart` and `kill -9` keep the notice right (same pid); after a
  stop and start the terminal is a shell, so there is no Claude in front, no version is used and no notice shows. Archive the change.
