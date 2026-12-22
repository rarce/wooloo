## 1. Instructions (Foundation only, tested on Linux)

- [x] 1.1 `CrewLauncherPrompt.render`/`peers` take `readable:` (the plan's `readableNames`, passed by `CrewLauncherRun`): the paragraph of design 1 (peer first, prefer `SendMessage`, a local entry, the three results of `SendMessage`, deferred tools), one line per Claude peer in its two forms (design 2) and the line about the fallback; the closing paragraph unchanged. _Tests: CrewLauncherTests._
- [x] 1.2 `CrewNativeSkill.template`: steps 3 and 4 in the same order, with the deferred-tools sentence; its revision changes, which makes an installed copy of the old text show as needing a reinstall. _Tests: CrewNativeTests._
- [x] 1.3 `CrewMessaging.frame` says `delivered by wooloo-crew send` (design 4). _Tests: CrewMessagingTests._

## 2. Tests

- [x] 2.1 `testThePromptsAreTheOnesTheHelperWrites` and the worktree prompt test follow the new paragraph and peer line; the rest of the golden prompt stays equal.
- [x] 2.2 New prompt tests: native first, one line per peer, extra instances, the sentence for the deferred tools, the unchanged closing paragraph, no Claude peer, non-Claude role.
- [x] 2.3 Skill tests: the order, the refusal rules, the commands still named.
- [x] 2.4 The frame test compares with the golden, tells its header apart, and a unit test of `frame`; `Fixtures/Crew/README.md` records the one-phrase divergence (the golden is not edited).
- [x] 2.5 A resumed role's prompt file is written again with the current block; a block-only change raises no prompt-changed warning (the digest is of the manifest's text).
- [x] 2.6 Run the pure ones in swift:6.2 Docker; `swiftc -parse` of every changed Swift file; `scripts/tests` Python unchanged.

## 3. Docs

- [x] 3.1 `docs/crew-claude-nativo.md` and `docs/crew.md`: the order (native first, the CLI as the fallback, and when).

## 4. Checks on a Mac

- [ ] 4.1 (a Mac check, kept open for the user) Live check with a crew of three roles (lead, dev, reviewer) started by this build, on the user's Mac: (a) the lead starts with `wooloo-peer`, then sends an assignment to the dev and the dev's acknowledgment comes back, both through `SendMessage`, with no `[crew message …]` header on either; (b) start a second session with the same name as a role (a duplicate in `ListAgents`): the role that has to write to it runs `wooloo-peer` and `wooloo-send`, and the text typed carries the header `delivered by wooloo-crew send`; (c) with `SendMessage` removed from a role's options the role uses the CLI, and with it denied at the permission prompt the role stops and does not send the same message with the CLI; (c2) a Remote Control or cloud session with the peer's name while the local peer is not there: the CLI, never `SendMessage`; (c3) what `SendMessage` returns for a message in the inbox is taken as submitted: the role waits for the acknowledgment and does not resend; (d) a conversation recorded before this build, resumed: whether it has the new block or the old one (design 5), and if the old one, that "Start a new conversation" gives the new one.

## 5. Archive

- [x] 5.1 Archive this change and merge the delta into `openspec/specs/crew-messaging/spec.md`.
