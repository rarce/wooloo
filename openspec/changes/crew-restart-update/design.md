## What exists

- A role starts as `claude --session-id|--resume <id> -n <name> --append-system-prompt-file <prompt> …args`
  (`CrewLauncherRun.launchLine`). `startAgent` and `resumeAgent` label the terminal first (`crew.agent`, `crew.kind`,
  `crew.session`), type the line with `terminal.send`, and `launch` polls `terminal.get` until the agent reports or the shell
  comes back (`Facts.shellInFront`: foreground pid is the shell's pid).
- Bring Up plans a role whose tab has no agent as `.resume(session)` (`CrewPlanner.stoppedTab`, `resumeSteps`:
  `writePrompt` + `resumeAgent`), from the terminal's `crew.session`, else the record kept beyond it (`CrewPlanSessions`).
- `CrewClaudeAvailability.Store` caches one `Report` (path, `Version`, login, flags) for the app run. `forPreview`
  re-probes only a problem older than 60 s; the version is never looked at again. `Version` is `Comparable`.
- Messages (`wooloo-crew send`) are refused for a terminal whose foreground process is not a Claude of the role
  (`CrewMessaging.identify`: `pid != shell pid`, `status.app == claude-code`, `-n`, `--resume`), so nothing a role sends in
  the gap of a restart can reach the shell.
- Core exposes **no draft**: not `terminal.get`, not the result of `terminal.send` (`docs/crew-claude-nativo.md`, "Borrador
  sin enviar"). Core knows a draft only from the keys of a viewer, and holds a send until Enter, or 60 s since the last key,
  after which it types **after** the draft. `CrewMessaging` copes with this by cancelling a send held past `draftBudget`
  (15 s, `$/cancelRequest`; core answers `cancelled` and typed nothing).

## Decisions

### 1. Where the launch version is recorded: two terminal labels

`crew.claude_version` (e.g. `2.1.70`) and `crew.claude_pid` (the foreground pid `launch` saw), written with the same
`label(…)` call family as `crew.session`, **after** the launch reports, in `startAgent` and `resumeAgent` (and in the
resumed-anew path of the latter). The version is read once per `Run` by a fresh `claude --version` just before the first
launch line, not per role.

- *Which survives what* (phase 0 of #440, check 5a). A core restart (`hc server restart`) and `kill -9` of the core keep the
  same program, with the same pid, in the kept terminal: the labels are still right. Only a core stop and start brings the
  terminal back as a shell: then the foreground pid is the shell's, not the recorded one, and the role is not running
  Claude. A resume (restart or Bring Up) writes both labels again. A person who restarts Claude by hand (`claude -r …`)
  leaves old labels on a new process.
- *The roster trusts the version only if the process is the one launched:* the foreground pid equals `crew.claude_pid` **and**
  the `--session-id`/`--resume` value of the foreground `argv` equals `crew.session` (the second guards against pid reuse
  after a stop and start). Otherwise the role has no recorded version. So a stale label can only hide a notice, never invent
  one.
- *Not the session record* (`CrewPlanSessions`): it is the conversation kept beyond the terminal; the version describes a
  process. It would add a field to a frozen format for nothing.
- Race: an update that lands between the probe and the exec leaves the label older than the process; the notice is then
  false once, and a restart is harmless. Accepted.
- *Limitation (the `claude` of the probe).* The installed version is read from the `claude` wooloo finds
  (`CrewClaudeAvailability`), and the launch line types `claude`, which the role's shell resolves with its own `PATH`. When
  the two differ (an npm install beside the native one), the notice may never clear after a restart (the role starts on the
  shell's `claude`, older than the probe's) or clear too early. The launch line is not changed. It is documented in
  `docs/crew.md` and checked on the Mac (npm vs native install).
- Rejected: reading the version from the process (`argv`, path): the native install has it in the path, an npm install does
  not.

### 2. Reading the installed version

`CrewClaudeAvailability.Store` gets `installedVersion(maxAge: 300)`: a version-only probe (`claude --version`, the
5 s `limits.version`, in `BlockingWork`) with its own `checkedAt`, shared by callers that arrive meanwhile (the `running`
task pattern). The roster asks when it appears and at most once per 5 minutes while visible; a restart action and "Check
Again" ask for a fresh one; roster refreshes from core events never do. The path is the one the report found (a changed
path forces a full probe). No login check. A failure leaves the last known version and shows no notice.

### 3. When a role may be restarted

A pure `CrewRestart.Verdict.make(…)` over what one `terminal.get` says plus the draft reading:

| Fact | Result |
|---|---|
| no live terminal | not running (nothing to do) |
| shell in front, or `status.app` not `claude-code`, or foreground pid not a Claude of the role | refused: "Claude is not in front" |
| state `working` | busy: "working" |
| `needsYou` (root `blocked`, or a child record: `AgentStatusRules`) | refused: "asks a question" |
| state `error`, unknown | refused: "state unknown" |
| state `idle` or `done` and no draft | **ready** |
| draft text typed | refused: "has a draft" |

*Draft.* Core cannot be asked, so two guards, both conservative:
1. Core's own hold: the `/exit` is sent with `terminal.send` and cancelled when core does not answer within
   `CrewMessaging.draftBudget`, exactly as a crew message is. Cancelled means nothing was typed: outcome "has a draft".
   This covers a draft typed in the last 60 s through a viewer.
2. A draft older than 60 s no longer holds a send: core would type `/exit` after it and submit both as one prompt. So
   before sending, the screen is read (`terminal.read`) and `PromptDraft` (pure) looks for Claude's input box: `.empty`
   (nothing, or only the dim placeholder), `.text`, or `.unknown` (no box found). `.text` and `.unknown` both refuse
   ("has a draft" / "can't tell whether a draft is typed"). An unknown screen refuses rather than risks a message.
   This parser is the weakest piece: it is tested on captured screens, and the Mac check (4.1) is what decides whether it
   reads the current Claude. **Decided with the lead: refuse when it does not know**, never fall back to core's hold alone.
   The reason says so in these words: "can't tell whether something is typed in its prompt; exit it by hand and press
   Bring Up", so the manual way stays obvious. The Mac check must show that the parser recognizes an empty prompt in the
   normal case (a fresh idle role, one just finished, the lead); if it cannot, the feature would be useless and this
   decision is reopened.

*Busy roles are not queued.* The issue allows "waits until it finishes". We do not: a deferred restart acts later, when the
person may have started typing, so each of these rules would have to hold again at a moment nobody asked for. A busy role
shows its reason and the person asks again. "Restart Idle Roles" takes the roles that are `ready` at the click and lists the
rest. The verdict is read again immediately before the `/exit` (a role can start working in between); the `if` of the
`terminal.send` (`idle`; none for `done`, as `CrewMessaging` does) makes core check it atomically, and `status_mismatch` or
`blocked` means "left alone, it changed". Core's `if` accepts only `idle` or `working` (`docs/crew-claude-nativo.md`), so a
role that is `done` gets the `/exit` without `if`; core still refuses a `blocked` program there. The one gap: a `done`
role that went `working` between the verdict and the send gets `/exit` as a prompt Claude queues for after its turn. It
then exits at the end of the turn, or, if it does not within the 20 s wait, the timeout case applies (not resumed, nothing
more typed) and the person uses Bring Up after it exits.

### 4. How to exit

`terminal.send {terminal, text: "/exit", if: "idle"}` with `CrewMessaging.draftBudget` and cancel. Core pastes the text and
presses Enter, as for the launch line. Then poll `terminal.get` every 0.25 s until `shellInFront`, at most **20 s**
(`Timing.exitWait`; Claude saves and stops its MCP servers, normally 1–3 s).

- *Slash-command autocomplete.* Typing `/exit` opens Claude's command menu; Enter accepts the highlighted entry, which for the
  full text `exit` is `/exit` itself (to be confirmed on the Mac; the paste may not open the menu at all). If it does not
  run, the shell never returns, and the timeout case applies.
- *Timeout.* The role is **not** resumed (that would be a second Claude in the same terminal) and nothing more is typed: no
  second Enter, no Ctrl-C, no Ctrl-D. The roster says "did not exit within 20 s; check its tab", and the person sees what is
  there (a menu, a left-over `/exit`).
- *Nothing is lost on exit:* the conversation is saved as it goes; resume reads it.
- Rejected: `Ctrl-D` twice (keys bypass core's draft hold, and with text typed it deletes characters); `SIGTERM` to the
  foreground pid (cannot be gated by a draft, ends a turn's state abruptly); `terminal.kill` (ends the terminal, its labels
  and tab).

### 5. The resume is Bring Up's

`CrewLauncher.restart(roles:, …)` does what `start` does (lock, load, read terminals, `CrewPlanner.preview`) after the exit,
with the plan **restricted** to the chosen roles by a pure `CrewPlan.restricted(to:)` (their `writePrompt` and `resumeAgent`
steps and their warnings). Then `Run.execute` runs the steps, so `resumeAgent` is the one launch path: same arguments
(`agentArguments`, the options of `.herdr/wooloo-crew.toml`), same label writing, same `claude --resume` fallback, same
`remember`.

- *Never new.* The verdict of each chosen role must be `.resume(session)` with the session the terminal had before the
  exit. Anything else (`.new`, `.noAgent`, `.occupied`) leaves the role stopped, says why, and points to Bring Up.
  `Run.resumeAgent` itself has two ways to a new conversation: an unusable id leads to `startAgent`, and a `--resume` that
  exits is run again with `--session-id`. Bring Up wants both; a restart must have neither, because a new binary that
  cannot read the session would replace the role's context with an empty one. So the restart calls a variant,
  `restartAgent`, that shares the label writing, the line (`launchLine(resume: true)`) and `remember` with `resumeAgent`
  but has no fallback: on `.exited` the role stays stopped and says "claude could not resume <id>; see its tab", and
  `CrewPlanSessions.validSession(<id>)` is checked **before** the `/exit`, so an unusable id refuses up front and the role
  keeps running.
- *Which conversation.* The one the role was **launched** with (`crew.session`). A `/clear` or a `/resume` inside Claude
  makes another conversation current, and a restart does not follow it: it resumes the launch's. No heuristic (no
  transcript check) tries to guess otherwise. The caption's help text and `docs/crew.md` say so, so a person who changed
  conversation inside the role knows to resume it by hand.
- *Options.* A restart has no preview token, so `authorize` (which wants one whenever any option exists) cannot run as is.
  `CrewClaudeAcceptance.authorizeRestart` takes its place: options that set nothing sensitive restart as they are (and
  forget nothing), and sensitive ones must be the accepted fingerprint; otherwise "Press Bring Up and confirm them". It is
  checked before `/exit`, and **again after it**: the options file may change during the wait (a pull, an edit, a branch
  switch), so the plan made after the exit must have the fingerprint the first check saw and still be accepted; if not,
  the role stays stopped ("its Claude options changed during the restart; press Bring Up to confirm them").
- *Whatever goes wrong after the exit* (a cancel, a changed file, an error) leaves the role stopped, and says so as
  `.stopped`: "<role> exited but was not resumed (<why>); press Bring Up to resume it". It is never reported as "left
  alone" or as a failure of a role that is still running.
- *Today's prompt.* As in the manual workaround, the resumed role gets the prompt file as the manifest renders it now; the
  plan's "prompt changed" warning shows in the result.
- *Lock.* Each role holds the project lock for its own exit, wait and resume, like a start, so a Bring Up and a restart
  never interleave. In "Restart Idle Roles" the lock is **released between roles**: a `wooloo-crew send` waits for it with a
  budget, and must not wait for the whole crew. Roles go one at a time, in manifest order, and each is judged again when its
  turn comes.
- *Cancel.* After the current role finishes its step. A role cancelled between the exit and the resume stays stopped and
  Bring Up resumes it ("resume dev").

### 6. The roster

- A role whose recorded version is older than the installed one shows a caption "Claude 2.1.70 installed · restart to
  apply" and, in its context menu and as a small button on the caption, **Restart to Apply Update**.
- A role with no usable recorded version shows nothing, and its menu has **Restart Claude** (same action).
- A role that cannot be restarted shows the reason in the caption in place of the button ("working", "asks a question", "has a
  draft", "Claude not in front") and the menu item is disabled with the same words.
- The **⋯** menu has **Restart Idle Roles (N)** while at least one role is older and ready; its confirmation line lists the
  roles and the ones left alone. Restart of a single role needs no confirmation: the person clicked the role.
- Progress and result use the existing start progress in the Crew tab ("Restarting dev…", "dev restarted on Claude 2.1.70",
  "dev left alone: has a draft"), announced to VoiceOver like a start.
- Roster order and marks do not change (#500 keeps the manifest's order).

## Risks

- The draft reading (decision 3) cannot be validated without a Mac and a real Claude; the Mac checks decide it.
- Remote roles (#440) are out of scope: crew terminals with `/` in their address are dropped here as in messaging.
- A restart of the lead while it is running a tool call is refused by the state rule (`working`); a lead that is idle but
  has another role waiting on a message from it loses nothing (messages to a stopped tab are rejected by `identify`).

## Open questions

None. (The prompt box that cannot be read refuses, decided with the lead; `CrewSpaceView` is this change's.)
