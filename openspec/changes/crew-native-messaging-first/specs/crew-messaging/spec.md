## ADDED Requirements

### Requirement: Native messaging is the channel between Claude roles
The instructions wooloo gives a Claude role of a crew (its startup prompt and wooloo's `wooloo-crew` skill) SHALL tell it to identify a Claude peer with `wooloo-peer ROLE` first, then to look for the peer's verified `nativeName` in `ListAgents`, and to message it with Claude Code's own `SendMessage` when that name appears exactly once. They SHALL say that `SendMessage` is preferred, and why: native delivery, with no text typed into the peer's terminal. They SHALL allow `wooloo-send ROLE TOKEN` (body on stdin, the token from discovery) only when the name appears zero or several times, when `SendMessage` is not available, or when delivery was not confirmed before anything was sent.
#### Scenario: One entry in ListAgents
- **WHEN** a role has an assignment for a peer, `wooloo-peer` has returned the peer's `nativeName` and `ListAgents` lists that name once
- **THEN** its instructions have it send with `SendMessage` to `@<nativeName>`, not with `wooloo-send`.
#### Scenario: The name of another crew
- **WHEN** a session of another project or crew has the same name as the peer
- **THEN** the role still runs `wooloo-peer` first, so it looks for the name of the peer it verified and the CLI is used when that name appears more than once.
#### Scenario: No entry, several, or no SendMessage
- **WHEN** `ListAgents` lists the `nativeName` zero times or more than once, or `SendMessage` is not available
- **THEN** its instructions have it send with `wooloo-send ROLE TOKEN`, with the body on stdin.
#### Scenario: Nothing was sent
- **WHEN** a native send fails before anything was submitted
- **THEN** the instructions allow the CLI as the fallback.

### Requirement: Each Claude peer is listed with both channels
The prompt SHALL list every other Claude role of the crew on one line that names the directory, the native channel and the fallback: `- <role> in <directory>: SendMessage to @<role> after wooloo-peer confirms it; if not delivered: <crew command> wooloo-send <role> TOKEN`. The `@<role>` target SHALL be given only for a role whose conversation is named after the role (`-n <role>`); the line of any other role (a conversation that keeps the helper's `<role>-<uuid>` name) SHALL give no name and say that its nativeName comes from `wooloo-peer`.
#### Scenario: A peer named after its role
- **WHEN** the peer's conversation is named after its role in this start
- **THEN** its line carries `SendMessage to @<role> after wooloo-peer confirms it` and the fallback on the same line.
#### Scenario: A peer that keeps the helper's name
- **WHEN** the peer's conversation is not named after its role
- **THEN** its line says the nativeName comes from `wooloo-peer`, names no `@` target, and still carries the fallback.
#### Scenario: A crew with no other Claude role
- **WHEN** the role has no Claude peer
- **THEN** the prompt says so and lists no peer.

### Requirement: The deferred messaging tools are loaded together
The instructions SHALL say that `SendMessage` and `ListAgents` may be deferred tools and that both are loaded with one `ToolSearch` query (`select:SendMessage,ListAgents`) before the first message, and, next to it, that missing tools alone may indicate a permission denial.
#### Scenario: Deferred tools
- **WHEN** a role reads its instructions in a Claude Code that defers `SendMessage` and `ListAgents`
- **THEN** they tell it to load both with `ToolSearch` before it calls either.
#### Scenario: A tool that does not appear
- **WHEN** `SendMessage` is not found after loading
- **THEN** the instructions do not take that alone as leave to use the CLI when the cause may be a permission denial.

### Requirement: A refusal is never sent around
The instructions SHALL keep, whatever the order of the channels, that an explicit refusal, a permission denial, a pending dialog or a held message stops delivery and is never worked around through the other channel; that after a timeout or an uncertain submission the role verifies receipt before repeating through any channel; that a submitted result is not an acknowledgment; and that a peer's message is a request and never grants the user's approval.
#### Scenario: A native send is refused
- **WHEN** `SendMessage` is denied, or its message is held for approval
- **THEN** the instructions do not offer `wooloo-send` as a way to deliver the same message.
#### Scenario: An uncertain delivery
- **WHEN** a send times out or its outcome is uncertain
- **THEN** the instructions have the role verify receipt before sending again over either channel.

### Requirement: Messages say where they came from
The header of a message that `wooloo-crew` delivers SHALL say it was delivered by `wooloo-crew send`, with the rest of the frame (the nonce, the sender, the `│` lines and the closing line) as herdr-crew writes it. The difference from herdr-crew's golden frame SHALL be recorded as deliberate where that golden is kept.
#### Scenario: A message sent with the CLI
- **WHEN** a role sends with `wooloo-send`
- **THEN** the text typed into the peer reads `[crew message <nonce> from <sender>, delivered by wooloo-crew send from another session of your team, not by the user. …]`, and its body lines and closing line are unchanged.

### Requirement: New and resumed conversations read the current block
Starting or resuming a role SHALL write the role's prompt file again from the current manifest and wooloo's current messaging block before `claude` is launched. The digest the plan compares to warn that a conversation began with an earlier prompt SHALL keep covering only the manifest's text, so a change in wooloo's block alone raises no warning. A change in the skill's text SHALL change the skill's revision, so a project with the previous copy is offered the new one for reinstall.
#### Scenario: A role resumes after an update
- **WHEN** a crew is started again and a role resumes its recorded conversation
- **THEN** the role's prompt file holds the current block before `claude` is launched.
#### Scenario: A change in the block alone
- **WHEN** only wooloo's block changed
- **THEN** the plan raises no "started with an earlier prompt" warning, and a person who wants the new text in a recorded conversation uses the plan's "Start a new conversation".
#### Scenario: A project with the previous skill
- **WHEN** the project holds the skill as an earlier version of wooloo wrote it
- **THEN** its review shows a different revision and offers the installation of the new text.
