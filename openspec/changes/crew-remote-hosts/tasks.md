## 0. Gate: live checks that define the trust model

- [x] 0.1 (the user's decision of 2026-12-21: this Docker evidence replaces the Mac gate for starting code) Live checks 1-6 of `docs/crew-remote-hosts.md` §12, in Docker with two herdr-core instances, on 0.1.22
  and 0.1.23 (harness `scripts/crew-remote-checks/`): launch with `caller` and no `parent`; `hc send` back; from a
  plain shell on the machine, send with no `caller` and with a forged one, read and get of the hub; labels and
  foreground over the link; hub restarts and a closed hub tab; grant lifetime. Results and what they changed are in
  §12; the trust model holds (the machine is the principal).
- [ ] 0.2 **Mac, together with phase 2 (not a gate for it):** repeat what §12 lists as pending (real Claude's TUI with a pasted tagged line and a held draft,
  `--resume` of the lead, `foreground` of a real Claude and its lag, launchd, the core's name for itself, a macOS
  machine's `foreground.cwd`, the `notes` and `draft_wait` settings). Done with the first launch code (phase 2) in an
  isolated session; a result that differs from the Docker one stops the phase and is reported. In the list for a Mac: P3, 4.1, 4.4 and 6.1.
- [x] 0.3 **Precondition to ship:** the pinned herdr-core is at least 0.1.23 (`HerdrCoreInstall.swift` pins 0.1.23 since #507).
  The bump is its own issue, with the Mac check of #497; #440 does not ship before it. The pin does not replace a core
  that is already installed, so task 2.2 also checks the versions that are running.

## 1. Local state and identity (pure, testable without a Mac)

- [x] 1.1 `wooloo-crew-hosts.json` in the Git common directory (format 1, hub, machine → role + root + launching session): read and
  write under the project lock, atomic, size limit, **unreadable counts as absent**; reject relative roots and
  `..`; **refuse a second role on one machine**. No versioned file is read or written for this.
- [x] 1.2 The consent text (a process of the account on the machine can type into the hub as the person and read
  its screen and scrollback and read its record (command line with the conversation's id); it survives restarts of the
  core and of the lead in the same terminal; removing the machine only suspends it; it ends only when the hub's terminal
  is replaced by a new one, which the Revoke button does and which closing the lead's tab does by deleting its record)
  is required when a machine is assigned and before the first start of that role.
- [x] 1.3 The crew id is unchanged: test that `crewID(root)` and existing `crew.project` labels are unchanged and
  that two clones keep different ids.
- [x] 1.4 **No-change test:** with no hosts file, or no role placed, the plan, launch parameters (`no_parent`,
  labels), `crewTerminals` result, `crewID`, and the files on disk are identical to before this change (golden
  comparison against fixtures); no hosts file is created by reading.
  (Done as `CrewHostsNoChangeTests`: the same code compared with itself across the hosts states with the random parts fixed, plus
  the recorded helper fixtures of `CrewPlannerTests`/`CrewLauncherTests`; it needs the Mac and runs in CI.)
- [x] 1.5 Lexical path normalization and the text comparison of a checkout, with tests for `//`, `.`, trailing
  `/`, `..`, symlink-written roots.

## 2. Launch

- [x] 2.1 (phase 2a: `CrewRemoteLaunch`, `CrewLauncherRun`, tests with the fake core's `machine.*`) Launch a remote role (`CrewLauncherRun`): `terminal.run` with `on`, `caller` = hub, no
  `parent`/`no_parent`, labels incl. `crew.hub`, `keep`, **`outlive_parent: true`** (without it the machine ends the
  role with the hub terminal); `FakeHerdrServer` asserts the params. The remote checkout check reads
  `foreground.cwd`, never the top-level `cwd`.
  **The consent dialog is not part of 2.1: it comes with 5.3** (the machine picker, when there is UI to place a role). Until then the
  plan carries the consent (`consents`, `consentsFingerprint`) and `CrewLauncher.start` refuses a start without it ("needs your
  confirmation first"), which is correct: nothing in the UI can place a role on a machine yet.
- [x] 2.2 (**2a: the prerequisites and their warnings, `CrewRemotePlan`, `CrewRemoteFacts`; Revoke is 2b**) Plan prerequisites per remote role (machine connected, `hc` there, root exists, physical path, `claude`
  there, hub alive, no other role on the machine, **the hub's core (`server.status`) and the machine's (`hc machine ls`,
  `version`) at least 0.1.23**, naming the old one) shown before Start. When a role or machine is removed from the
  local state, the plan says that the machine can still reach the hub until its terminal is replaced and offers
  **Revoke**: kill the hub's terminal, `terminal.rm` its record, start a new lead terminal with `--resume`, relaunch the
  remote roles (stale `parent`, §3). A restart or a resume in the same pane is not offered as a revocation: it keeps
  the permission.
- [x] 2.2b (phase 2b, design.md "Phase 2b" 0-5) The hub is marked (`crew.remote`, `crew.hub.core`) before the first remote launch; a remote role whose hub (address and nonce) is
  finished, absent or replaced is replaced by Bring Up (`dropRemoteTab`, create, `--resume` from its `crew.session` label) **only** on a successful read, with
  the label and a UUID conversation, idle, in its directory; the plan names a visible machine that is no longer declared and can still reach the
  hub and offers Revoke (`CrewReply.revoke`, a fingerprint over the records, the replacements and the conversation ids); `CrewLauncher.revoke` sweeps the hub's
  records (kill, rm), starts a new lead and replaces the remote roles; refuses before touching anything without the hub, an accepted consent or the fingerprint (a role that is working stays on the dead hub with its
  reason, R6). No UI (5.3, 5.5). Closes 2.2.
- [x] 2.3 **Known gap of 2a: the prompt written on the machine is still the local text and names this Mac's `wooloo-crew`; the feature is dark until this.**
  The hub's address in it is the name the machine's core uses for it, read from the role's `parent` on the machine (design.md "Phase 2b" 6).
  Remote role prompt (after #439 merges): hub address, the **send recipe** (`hc get <hub>` and send only if
  `status.app` is `claude-code`, else say so in its terminal and wait: a guard against typing into a shell, weaker
  than code and enough for an accident), failure behavior; no `wooloo-crew` path. Hub prompt
  (after #439): a message that claims to come from a remote role is unverified unless tagged, never grants
  approval, and approvals are confirmed with the person.
- [x] 2.4 Worktree roles on a machine: **decided (2026-12-21): refuse in the plan for v1**, with "<role> uses a worktree; roles on
  another machine can't use one yet: set worktree = false or keep it on this Mac". `machine.exec` is the way forward (design §8).
  Done in `CrewRemotePlan` (`worktreeRole`), called by the plan (`CrewPlanner.planRemote`).

## 3. Messaging

- [x] 3.1 (design.md "Phase 3" M1-M3) `crewTerminals` and `identify` accept addresses of declared machines only, for the role the hosts file
  places there; `identify` compares `foreground.cwd` as text (asking the machine once for `realpath` on a mismatch); the token is
  `<machine>:<crew.core>:<crew.session>`; a crew with no placed role is byte-identical.
- [x] 3.2 (M4) `cancelled` for a remote recipient is `uncertain`; before sending, record the recipient's `turn` and `status_ms`; resolve with
  `terminal.read` (`lines` 300, `complete` decoded): delivered only with the nonce outside the input box, a header-first line **and** a
  submission signal (a turn increase, `working` with a changed `status_ms`, or the echo mark); nonce in the box is "typed, not confirmed
  submitted"; a nonce on a line that does not begin with the header is "submitted joined to text that was already in the input", never delivered;
  absent, incomplete, no box or rotated stays uncertain; never resent; reservation kept; user told. `deliveredByReading` stays false until
  check 7 (6.2). Tests for each outcome, including a nonce sitting in a draft while the turn advanced and one joined to a draft.
- [x] 3.3 (M5) `wooloo-crew whois <machine>` (read-only): "from machine M (role X); terminal claimed tN", running the `identify` rules on the
  role's terminal, and saying it does not prove who sent a message.
- [x] 3.4 (M6-M8) `wooloo-crew send --relay-for <role> <target> <token>`: accepted only when the sender (`HC_TERMINAL_ID`, read and `identify`d as
  today) is the hub, the role is placed on a machine and is neither the target nor the sender; the frame signs the hub and names the role as its
  claim; the hub's prompt names the command instead of "relay it yourself".

- [x] 3.5 (#525) Once #513 is in main: replace the copy of `PromptDraft`'s box rule in `CrewRemoteDelivery` with `PromptDraft` itself (one definition of the input box).

## 4. Star health

- [x] 4.1 (design.md "Phase 4" H1-H9) Star health. Each is its own commit with its tests:
  - [x] 4.1a The fake core leaves the terminals of a machine that does not answer out of `terminal.list`, as core 0.1.23 does; `CrewMachines.presence`
    (H1): a placed role that is not listed is created or resumed only when its own machine answers that it has no live terminal of the crew (asked by `crew.project`, not by `crew.tab`), in the plan and in the start.
    "Running" is per role and not per machine, in `CrewLauncher`, `planBundle` and the early return of `CrewRemoteFacts.input`; another role of the crew on the machine leaves the placed one alone.
  - [x] 4.1b `CrewStarHealth` (H2, H3), pure and compiled by the helper: the role's link to the hub, moved out of `CrewRemoteHub.judge` with no new
    condition for a replacement, and the hub's five states (`ended`, `unknown`, `shell`, `agent`, `other`). `Identity`, `Status`, `claimed`, the label names, `claudeArguments` and the choice of the current hub move with it; so that 4.1d and 4.1e can go side by side, it also has the names of the two new labels and `origin` (H5), which nothing uses until then.
  - [x] 4.1c The plan (H4): a hub at a shell is resumed in its terminal and the roles on machines stay; a hub with another program gets a warning only, and no role is started on a machine meanwhile; a hub or a
    role with no `pid` or `foreground` is left alone. Needs #520 in main, with a test that a hub resumed after a core restart can send.
  - [x] 4.1d Sessions (H5, H6): the launching session and the machine's core id are noted before the run, as a precondition, and the run carries the launching core's id, which decides whose role it is (`crew.hub.server`, from the connection's `hello`; without it the run is not sent), and the session, for the texts (`crew.hub.session`); a machine with another core id is
    `unknown`, with its own sentence; a live role of unknown origin is left alone unless its hub is on this core; a role started from another session is
    left alone by the plan and by Revoke until it is released.
  - [x] 4.1e `wooloo-crew` (H7): the `warning` of `peer`, `send` and `whois`, the refusal for a role that another core launched, and what is said when the machine is down or cannot be read;
    a local terminal of a placed role is not a ready recipient, nor a sender, until its machine answers `absent`.
  - [x] 4.1f Between local roles (H8): no call waits for a machine (`events.subscribe` instead of `terminal.list` in a crew with a placed role), and no answer of a machine makes a local role ambiguous or unreachable.
  - [x] 4.1g The delivery path to a role placed on a machine (H8): a send does not hold the project's lock nor the send record's while the machine is asked or typed to; one lock for each placed role orders the sends to it; Revoke waits 5 s at most for a send in progress, and tells once of one that is open or whose outcome is unknown.
    Tests: two sends at once, also with the role moved to another machine in between; a send and a Revoke that cross; a Revoke while a machine hangs and while sends keep coming; a helper that dies after reserving, whose note is told once and not when it is old; a reservation removed by its values; an unrelated save meanwhile, and one that moves the role;
    an uncertain outcome that stays so; the lock files' mode, their removal, and a waiter whose file was removed.
  - [x] 4.1h A Revoke ends the hub from what this Mac knows, before it asks a machine anything, and nothing that a machine or a file says refuses it (H9): `CrewRevokeEnds` (what is confirmed and ended), `CrewRevokeLock`
    (a start stops while a Revoke runs), the second look with the project's lock, one Revoke of a crew at a time, `startsAgain`, and the hub without its mark when its tab is closed. Comes before 4.1g.

- [x] 4.2 (design.md "Phase 4" T1-T4; needs 4.1a and 4.1d) `CrewManifestTransition` (`validate_transition`): a live role on a declared machine blocks a roster, board-writer or
  prompt change like a local one; one whose machine cannot be asked refuses the edit with "The crew places <role> on <machine>, which cannot be checked"; one started from
  another session, and not released, with "<role> was started from session <s>; edit from there or stop it first" (other sessions' records never show a role on a machine, so they
  are not a condition); a hosts file that cannot be read refuses too; a placement with no session asks its machine when it is connected, and refuses when the machine has a terminal of the crew that the list does not show as another role's (`unlisted`, with T2's sentence), or saves with a warning when the machine cannot be asked; a live role of another core refuses with its own sentence. A terminal whose role is not the one placed on its machine never refuses: it warns. The machines are asked at the same time, 10 s in all. A crew with no placed role gets the old result with no call added, plus that warning.
  Tests: every row of T2, released by core id and not by name, an edit that would not block a local role, and no placed role.

**PRs of this phase** (proposed). 1 first and alone; 3 and 4 share no file of the app and can be done side by side after 2; 5 is last. `presence` takes the placement, so 4 gets the check of the core id from 3 with no change of its own,
but not its sentence: **whichever of 3 and 4 lands second adds the helper's text for `anotherMachine` (H7), with its test**; the fake core changes only in 1 and 3 (4 uses what 1 adds).

| PR | Tasks | Needs | Files (each with its tests) |
|---|---|---|---|
| 1 | 4.1a | this spec accepted, #519 in main | `CrewMachines`, `CrewMachinesClient`, `CrewRemoteFacts`, `CrewRemotePlan`, `CrewPlannerRemote`, `CrewPlanner`, and `CrewLauncher`, `CrewLauncherReply`, `CrewLauncherRevoke` for `running` per role; `FakeCoreServer` |
| 2 | 4.1b, 4.1c | 1, #520 in main | new `CrewStarHealth` (app and helper targets, `project.pbxproj`), `CrewRemoteHub`, `CrewRemoteLaunch` (label names), `CrewRemoteFacts`, `CrewRemotePlan` (`hubBusy`), `CrewPlanner`, `CrewPlannerRemote`, `CrewPlanModel` |
| 3 | 4.1d | 1, 2 | `CrewHosts`, `CrewMachines` (the machine's `id`), `CrewRemoteLaunch` (the label), `CrewLauncher`, `CrewLauncherRun`, `CrewLauncherReply`, `CrewLauncherRevoke`, `CrewRemoteFacts`, `CrewPlannerRemote`, `CrewNative`; `FakeCoreServer`; if 4 is in main, `CrewRemoteMessaging` (the `anotherMachine` sentence) |
| 4 | 4.1e, 3.5 | 1, 2, #513 in main (3.5) | `CrewMessaging`, `CrewRemoteMessaging`, `CrewRemoteDelivery`; for 3.5 `PromptDraft` moves out of `CrewRestart` to a file that the helper compiles (`CrewRestart`, `project.pbxproj`). If 3 is in main, also the `anotherMachine` sentence |
| 5 | 4.2 | 1, 3 | `CrewManifestTransition`, `CrewManifestStore` (`Saved.warnings`), `CrewNative`, `CrewSpaceView` (shows them in its message line) |

## 5. Board and UI

**Order (accepted 2026-12-22).** A person can see and cut a machine's access before the app lets them give it, so the picker comes after the roster, the placement model and the Revoke button.

| PR | What | Tasks | After |
|---|---|---|---|
| 0 | `CrewRosterPanel` in its own file, no change in behavior | – | |
| 1 | The roster: where a role runs and whether it reaches the lead | 5.2, 5.4 | 0 |
| 2 | Placing, moving and taking off a role: the model, no UI | 5.3 | 4.1g |
| 3 | A board writer that runs on a machine is said, and can't be chosen | 5.1, closed with a reason | 5 |
| 4 | The Revoke button, and the consent when a crew starts | 5.3, 5.5 | 4.1g |
| 5 | The machine picker | 5.3, 5.8 | 1, 2, 4 |
| 6 | Restarting a role on a machine | 5.7 | 1 |

**Decided:**
- *The Revoke button does not depend on a plan.* It is offered when the hosts file places a role or the hub is marked. A start notes the hub's address and `created_ms` in Application Support, by crew and core; that note is used **only when core's list can't be read**, never against what the list says. Without a note, or with a wrong one, the text gives the `hc` commands. `CrewLauncher.revoke` gets a `reconnect` closure.
- *PR 4 has that* (`CrewHubNotes`, `CrewRevokeModel`, `CrewRevokeSheet`, `CrewRevokeWords`, `CoreSessionBackend.crewGivesAccess`/`crewRevocation`/`revokeCrewAccess`), and the consent in the Crew sheet: each machine's text and one tick, without which Start is off. `ViewSnapshotTests` draws both sheets in each state and attaches the pictures (`testRevokeSheetStates`, `testCrewMachineConsent`); it compares nothing. What is left for a Mac is in the PR.
- *A move asks the old machine first (T2) and starts a new conversation with a new id*, and says so before saving, since the transcript stays on the old machine. It also says that the old machine keeps its access until a Revoke.
- *The old machine doesn't answer, and this session started the role there* (decided by the user, 2026-12-22): nothing is moved yet, and the person sees **Try Again**, **Cancel** and **Move Anyway…**. Moving anyway starts the role on the other machine with a new conversation and a new id. Before confirming, the text says the risk that the user accepted: if the old machine comes back, two copies of the role may be working until one is closed. The rules are in T2 (design.md).
- *Two cases read into that decision by wooloo-lead, which the user can change:* taking a role off to run on this Mac gives the same three choices and the same text; and another machine that answers to the old one's name counts as "doesn't answer", with a sentence of its own, and nothing it says counts as an answer about the old one. T2's advice to take the role off and place it again led nowhere, and is corrected.
- *The warning of two copies is a condition of Move Anyway.* It shows while the new copy runs too, in the plan (PR 2) and in the roster (PR 1), and says how to end the old copy; it stops nothing. When the old machine is no longer in core's list nobody can see the copy, so the text before the confirmation does not promise a warning then.
- *PR 2 has all of that in the model* (`CrewPlacementChange`, `CoreSessionBackend.placeCrewRole`); the roster's part is PR 1's, and the sheet PR 5's. Tests: the old machine back before the new copy starts, and while it runs; the old machine no longer in the list; the name of another machine, whatever it answers; and a start after the move that does not resume the recorded conversation, also when the app died between the save and the start.
- *5.5 is only the text*, in the picker and in the Revoke sheet: wooloo has no screen that removes a machine from core.
- *The checks on a Mac are done together, at the end* (the user, 2026-12-22). No PR of this phase waits for one, the picker included. Each PR lists its own under "To check on a Mac"; the last PR gathers them in `docs/crew-remote-mac-check.md`, for one build and one test session. Roles on other machines are not announced, nor released as ready, before the user has run that list.
- *The first release does not wait for PR 3.* Until then a writer that is placed on a machine leaves the board as it was, with nothing that says why.
- *Before PR 5:* `CrewMachines.inputLine` tells a failed process list from an empty one (#569).
- *No reads of the board on a machine:* there is nothing there to read (5.1).

- [x] 5.1 (closed, PR 3) ~~Read a remote role's memory with `file.read on:<machine>`.~~ There is nothing to read: the prompt of a role on a machine
  says that the shared board stays on this Mac and that what it learns goes in its messages to the lead, so it writes no notes there. What the
  crew needs instead: a board writer that runs on a machine writes nothing, so the plan, the Crew tab and the board say it, a save refuses
  to choose one, and the picker says it before such a role is moved. Nothing changes the writer by itself, and a crew that already has one opens and starts.
- [x] 5.2 (PR 1: `CrewRosterStar`, `crewRosterNow`; `cachedLiveCrewTerminals` stays local, design.md "The roster") Machine badge and states ("cannot reach the hub", "machine unreachable") in the Crew tab and roster;
  replace the `/` filters marked "declared machine" in §9's table (`CrewPlanLive`, `CrewPlanner:72`,
  `CrewMessaging:301/341`, `CrewSpaceView`, `cachedLiveCrewTerminals`) by the declared-machine rule, and leave
  the ones marked "stays local".
- [x] 5.3 (PRs 2, 4 and 5; design.md "The picker". **The setup assistant has no picker, on purpose:** a role can only be placed once it is in the crew's file, which the assistant is there to write, and the Manage Crew sheet that follows it has the Machine page) Machine picker and root in the manifest editor and setup, shown only when `hc machine ls` has
  machines, saving to the local state with the consent text. **Before it takes a role off a machine or moves it, it asks the
  old machine**: a role that still runs there refuses, and one that cannot be checked refuses or warns by the rules of T2
  (design.md). That save does not change the roster, so T1 would not ask; without this, a role that still runs there is
  resumed in its new place with no warning (design.md, "What a machine's row counts for", the accepted limit).
- [x] 5.8 (PR 5; its look is in the list for a Mac) (from 4.2) While a save asks the machines, up to 13 s, the sheet says so ("Checking build-box…"). On a Mac, by hand: the warning after a save shows, wraps at the
  sheet's smallest width, is not taken for "not saved", and goes away with the next action.

- [x] 5.7 (PR 6; design.md "Restarting a role on a machine") Restarting a role on a machine (#504): `/exit` and the resume of its own conversation in its own terminal, so no new
  terminal and no new access. Everything that can refuse it is read before `/exit`. The row's menu says which machine: "Restart Claude on build-box". Also corrected: a launch
  on a machine noted this Mac's version of Claude (`recordVersion`); it notes the machine's, or none.
  - *Deferred, on purpose: saying that a newer Claude is installed on a machine.* The Crew tab asks no machine, so it can't compare, and "Restart Idle Roles" is for this Mac's roles.
    The cost of having it: one command (`claude --version`) on every connected machine with a role, when the tab opens and every 5 minutes. Nothing done here would have to change.

- [ ] 5.9 (from the review of PR 6, a follow-up) **Start the lead before the terminals on the machines.** A start makes every new terminal first, and a role's terminal is what gives
  its machine access to the lead's (`caller`). When the lead's conversation then can't be resumed, the lead is at a shell with that access given. Today the failure of a Revoke's
  start, of Bring Up and of a restart says so and names the machines (`Run.exposedHub`). The order would close it: the lead's tab and Claude, then the terminals on machines.

- [x] 5.5 (`CrewRevokeWords.removing`, in the Revoke sheet, PR 4, and in the picker, PR 5) Remove Machine: the confirmation says that removing a machine **suspends** its access to the hub's terminal,
  that adding it again restores it with no new launch, and that the only revocation is replacing the hub's terminal
  (Revoke, task 2.2), not restarting it.

- [x] 5.6 (phase 2b, design.md "Phase 2b" 4: found by the hub's own `crew.remote` label, `CoreSessionBackend`; the sweep of Revoke) Closing the tab of the hub of a crew with a remote role: after `terminal.kill` is answered, `terminal.rm` of
  its record (`CoreSessionBackend`'s close path). Tests on `FakeHerdrServer`: kill then rm for a hub with remote roles;
  kill alone for any other tab and for a crew with none (the single-host regression, 1.4/6.3, is unchanged); an `rm`
  that fails is reported and does not undo the close. Verify that Bring Up still starts a new lead terminal with
  `--resume` when the record is gone (the session id comes from the crew's recorded state, not the deleted record).

- [x] 5.4 (`CoreStructureTests.testATerminalOfACrewOnAMachineChangesNoSpace`) **The Space stays local (regression test):** with a remote role's record in the terminal list (labels
  `crew.core`, crew id, address `M/tN`), the Space structure, sidebar, layout and `CoreSessionBackend` placement
  are identical to the list without it. No code change is expected: `CoreStructure.swift:331` and `:644` are
  already protected by the local-only reconciliation at `:167` and `:229`.

## 6. Validation

- [ ] 6.1 Unit tests for 1-4; Swift checks on macOS CI.
- [ ] 6.2 Live checks 7-12 and 14 of the doc on a Mac in an isolated session (uncertain delivery and the echo test,
  including a draft held past `draft_wait`; checkout as text; `whois`; relay; unplugged line; restricted transport;
  the hub as a shell and the send recipe).
  Check 7 also has to settle two screens that read as `delivered` today, which is harmless only while `CrewRemoteDelivery.deliveredByReading` is false. Neither may read
  as `delivered` when it is turned on:
  - the message's header quoted in output, on a line that starts with `>` (taken for Claude's echo of a submitted message);
  - a draft that holds the header, then a rule as wide as the box, then a line that starts with `>`: the box is read from the typed rule down, so the message is
    above it and still in the input, not submitted.
  In the list for a Mac (`docs/crew-remote-mac-check.md`): 7 is 4.1 and 4.4-4.6, whose files settle the two screens; 8 is 2.2 and 6.4; 9 is 4.2; 10 is 4.3; 11 is
  4.7; 14 is 6.1 and 6.2; 12 has no step, since the list works with nothing but `ssh` from this Mac.
- [ ] 6.3 **Single-host regression:** run the whole Crew test suite and live check 13 on a crew with no placed
  role; the output strings of `wooloo-crew send`, labels, launch parameters and files on disk are unchanged. The suite runs in CI; live check 13 is section 1 of the list for a Mac.
- [x] 6.4a Update `docs/crew.md` and `docs/crew-claude-nativo.md`.
- [ ] 6.4b Archive this change, once the checks on a Mac (0.2, 6.2, 6.3) are done.
