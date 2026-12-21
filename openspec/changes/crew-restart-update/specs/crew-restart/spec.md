## ADDED Requirements

### Requirement: A role's started version is known

Every launch of a Claude role (start or resume) SHALL record, on the role's terminal, the version of the `claude` it ran and
the pid of that process. The roster SHALL compare the recorded version only while the terminal's foreground process is that
pid and its `--session-id`/`--resume` argument is the terminal's `crew.session`.

#### Scenario: A role started on an older version
- **WHEN** a role's terminal says it started on 2.1.69 and the installed `claude` is 2.1.70
- **THEN** the roster shows "Claude 2.1.70 installed · restart to apply" on that role.

#### Scenario: A role Claude was restarted by hand
- **WHEN** the foreground pid is not the recorded one, or its session argument is not `crew.session`
- **THEN** the recorded version is not used: the role shows no notice, and its menu still offers the restart.

#### Scenario: A role from before this feature
- **WHEN** the terminal has no recorded version
- **THEN** the roster shows no notice, and the role's menu offers the restart.

### Requirement: A role may be restarted only when it is safe

A role SHALL be restartable only when all hold: its terminal is live, the foreground process is the Claude of the role,
its state is idle or done, no question is open (its own or a child record's), and no draft is typed in its prompt. Any
other role SHALL be left alone and the roster SHALL say why: working, asks a question, has a draft, Claude not in front,
not running. A role that is busy SHALL NOT be queued: the person asks again when it is free.

#### Scenario: Working
- **WHEN** a role is working
- **THEN** its restart is unavailable and says "working".

#### Scenario: A draft
- **WHEN** a person has typed in the role's prompt and not sent it
- **THEN** the restart is refused ("has a draft") and nothing is typed into the terminal.

#### Scenario: The prompt cannot be read
- **WHEN** the screen shows no prompt box that can be recognized
- **THEN** the restart is refused with "can't tell whether something is typed in its prompt; exit it by hand and press Bring Up", and nothing is typed.

#### Scenario: Restart Idle Roles
- **WHEN** the person restarts the idle roles of a crew where two roles are idle, one works and one asks
- **THEN** the two idle roles restart and the others are listed as left alone, with why.

### Requirement: A restart exits, waits and resumes the same conversation

A restart SHALL send `/exit` to the role's Claude, wait until the shell is in the foreground (at most 20 s), and then resume
the conversation the role was launched with (`crew.session`) with the arguments Bring Up uses. It SHALL NOT start a new
conversation, whatever happens: a role whose plan is not a resume, or whose resume fails, is left stopped with that said.
It SHALL check that the conversation id is usable before sending `/exit`. It SHALL NOT send anything else to the terminal
after `/exit`. It SHALL NOT follow a `/clear` or a `/resume` made inside Claude: the launch's conversation is the one it
resumes, and the restart's help and `docs/crew.md` SHALL say so.

#### Scenario: A clean restart
- **WHEN** an idle role restarts
- **THEN** its tab shows the same conversation on the new binary with the role's prompt, and the recorded version is the new one.

#### Scenario: A resume that fails
- **WHEN** `claude --resume` exits as soon as it starts (the new binary cannot read the session)
- **THEN** the role stays stopped, no `--session-id` line is typed, and the roster says "claude could not resume <id>; see its tab".

#### Scenario: An unusable conversation id
- **WHEN** the role's `crew.session` is not a usable id
- **THEN** the restart is refused before `/exit` is sent and the role keeps running.

#### Scenario: A conversation changed inside Claude
- **WHEN** the person ran `/clear` or `/resume` in the role
- **THEN** the restart resumes the conversation the role was launched with, and the help text says that this is what it does.

#### Scenario: Claude does not exit
- **WHEN** the shell is not back in 20 s
- **THEN** the role is not resumed, no second Claude is started, and the roster says "did not exit; check its tab".

#### Scenario: The lead
- **WHEN** the lead is restarted
- **THEN** it behaves as any other role: same conversation, same prompt.

### Requirement: A restart happens only when asked

wooloo SHALL NOT restart a role, exit a Claude or resume a conversation because a newer version is installed. Only the
person's action does.
