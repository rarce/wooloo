## Why

Issue #439: the roles of a wooloo crew talk to each other with `wooloo-crew wooloo-send` even when Claude Code's own messaging (`ListAgents` / `SendMessage`) is available. In herdr-crew, which wooloo's Crew ports, the channel a Claude role prefers for a Claude peer is its native one, and the CLI is the fallback for when the native one is missing or does not deliver. Seen on 2026-12-20, in this repository's own crew: `ListAgents` listed each peer exactly once, and the lead still sent both assignments with `wooloo-send`; both replies came back through the CLI too.

The prompt and the skill push the roles that way. They already say "Use SendMessage only when …", but the discovery step hands back a token that is ready for `wooloo-send`, so the CLI is the least effort; the peer list gives only a role and a directory; and `SendMessage` is a deferred tool that must be loaded with `ToolSearch` before it can be called, while Bash is already there.

## What Changes

- **`SendMessage` is the channel and the CLI the fallback; discovery stays first.** `wooloo-peer ROLE` stays the mandatory first step, because `ListAgents` shows neither the checkout nor the core: a session of another project or crew with the same name (a herdr-crew of this same repository whose roles are also called `wooloo-dev`) would pass an "exactly once" check on the name alone. Its verified `nativeName` is what the role looks for in `ListAgents`. When that name appears exactly once, the role sends with `SendMessage`. `wooloo-send ROLE TOKEN` is used only when the name appears zero or several times, `SendMessage` is not available, or delivery was not confirmed before anything was sent. The prompt says in the imperative that `SendMessage` is preferred, and why (native delivery, no typed text).
- **One line per Claude peer, with the native name only when it is known:** `- wooloo-dev in <dir>: SendMessage to @wooloo-dev after wooloo-peer confirms it; if not delivered: <cli> wooloo-send wooloo-dev TOKEN`. The `@name` is given only for a peer whose conversation is named after its role (`plan.readableNames`); any other peer's line says its nativeName comes from `wooloo-peer`.
- **A note that `SendMessage` and `ListAgents` may be deferred**, loaded together with `ToolSearch` (`select:SendMessage,ListAgents`), with "Missing tools alone may indicate a permission denial" next to it: a tool that does not appear is not permission to use the CLI when the cause is a denial.
- **The stop rules keep their meaning in either order:** a refusal, a permission denial, a pending dialog or a held message stops delivery and is never sent around through the other channel; after a timeout or uncertain submission the role verifies receipt before repeating over any channel.
- **The header of a message `wooloo-crew` delivers says `wooloo-crew send`**, not `herdr-crew send`: a deliberate divergence from the herdr-crew golden, recorded as one.
- **The skill's text changes**, so its revision changes, and a project that has the previous copy installed is offered the new one for reinstall. That is expected.
- **New and resumed conversations get the new block** through the prompt file the plan writes before each start and resume. Conversations that Claude recorded earlier may keep the prompt they recorded; the plan's "Start a new conversation" moves one over. The prompt digest covers the manifest's text only, so the change raises no "earlier prompt" warning.
- **Docs:** `docs/crew-claude-nativo.md` and `docs/crew.md` describe the order.

## Capabilities

### New Capabilities

- `crew-messaging`: how a crew's roles message each other (discovery, channel order, the peer lines, the deferred tools, the stop rules, the frame header, when a conversation gets the block). `crew-panels` is about the sheets and the roster, not messaging, so nothing there is modified.
