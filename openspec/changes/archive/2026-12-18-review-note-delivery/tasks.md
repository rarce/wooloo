## 1. Evidence

- [x] 1.1 Keep the evidence table of `design.md` current while implementing (code references checked against the merged tree)

## 2. Implementation

- [x] 2.1 `ReviewNoteSanitizer.sanitize` in `ReviewNoteSanitizer.swift` (Foundation only): CR, CRLF and NEL become `\n`; C0, DEL and C1 controls but `\n` and `\t` are dropped; U+202A–202E and U+2066–2069 become visible `\u{…}` text
- [x] 2.2 `ReviewNoteDelivery.liveAgent`, `isMultiline` and the multi-line rule (core: mode 2004 known on; classic: agent in `claude`, `codex`, `pi`)
- [x] 2.3 `TerminalSurfaceConnection.pasteNow(_:to:)` for the classic stream and for the core presentation: sends only when it can be written in that call, returns `sent`, `notReady` or `notBracketed`, queues nothing. Core uses `InputGate`, the same value `sendInput` consults to hold typed input (one list of conditions, not two)
- [x] 2.4 `HerdrStore: ReviewNoteDestination` (additive, in `HerdrConnection.swift`): snapshot, `select(workspaceID:tabID:paneID:)`, "a live surface shows the pane", `pasteNow`; classic refuses while `pendingInput` is not empty or `inputTask` runs; never uses the JSON queue
- [x] 2.5 `ReviewNoteDelivery.deliver`: wait (50 ms steps, 3 s), check again against the newest snapshot, cap at 64 KiB, paste or return the reason; copy only when it does not paste
- [x] 2.6 `project.pbxproj`: the stubs of #386 were used with their reserved ids (`ReviewNoteSanitizer.swift` D12D/D1AD, `ReviewNoteDelivery.swift` D125/D1A5, `ReviewNoteDeliveryTests.swift` D15F/D1DF); `ReviewNoteSanitizerTests.swift` and `ReviewNoteStoreTests.swift` got new ids in the merge of the epic (`CA00000000000000000000A1`/`A2` for the file references, `B1`/`B2` for the build files)

## 3. Tests

- [x] 3.1 Sanitiser table: `ESC[201~`, the split `ESC[2` + `ESC[201~` + `01~`, U+009B, NUL, BEL, DEL, CR, CRLF, NEL, tab and newline kept, bidi controls shown as `\u{202E}` etc., emoji and combining marks kept
- [x] 3.2 Eligibility table: live agent, shell pane, blocked agent, pane gone, pane in another Space, no target, empty note, over the cap (exactly at and one byte over)
- [x] 3.3 Multi-line rule table: single line on both backends; multi-line on core with mode 2004 on and off; multi-line on classic with `claude`, `codex`, `pi`, `aider`, no agent name
- [x] 3.4 Order and wait with a fake destination: select, wait, then one `pasteNow`; time out without a paste; no key, text or Enter ever
- [x] 3.5 Fake destination: busy (typed input waiting) gives the clipboard; the pane stops being a live agent, becomes blocked, or is no longer the one shown after the wait gives the clipboard; the presentation turns inactive after the wait gives the clipboard and no paste
- [x] 3.6a `InputGate`: every condition false in turn stops a paste; the three conditions outside the typed-input test do too
- [x] 3.6 `FakeCoreServer`: the data frame is exactly `ESC[200~` + the sanitised note + `ESC[201~`, with no ESC or CR inside; a terminal without status receives no data frame; with the window unfocused or the panel hidden `pasteNow` is false and no data frame is ever sent, also after the window becomes active; a multi-line note with mode 2004 off sends no frame
- [x] 3.7 `FakeHerdrServer` (classic backend, no client endpoint): an agent pane gets no `pane.send_input`, a shell pane gets none, both fall back to the clipboard; with `pendingInput` not empty the paste is refused

## 4. Mac checks (recorded on the epic's list; cannot run on Linux or in CI)

Delivery matrix. Every cell with a real Claude Code that has a half-written draft, then a three-line note, then a quote with `ESC[201~`. In each: the note appears in the input box once (Claude Code shows it as one pasted block), the draft is still there, and nothing is submitted.

| Backend | Where | Pane in the selected tab | Pane in another tab |
|---|---|---|---|
| Herdr classic | local | [ ] | [ ] |
| Herdr classic | over SSH | [ ] | [ ] |
| herdr-core | local | [ ] | [ ] |
| herdr-core | over SSH (relay) | [ ] | [ ] |

- [ ] 4.1 The whole matrix above
- [ ] 4.2 A pane in another Space: wooloo switches to it, then pastes
- [ ] 4.3 A shell pane and an agent waiting for an answer: nothing is sent, the note is on the clipboard and the person is told why
- [ ] 4.4 The client endpoint down (kill the SSH bridge, or stop the surface stream) with an agent pane: nothing is typed, clipboard only
- [ ] 4.5 The window in the background, or losing focus right after Deliver: no paste arrives when it becomes active again
- [ ] 4.6 The quote with `ESC[201~` shows as literal text and the line after it is not run as keys
- [ ] 4.7 A multi-line note to a pane whose program has not enabled bracketed paste (a `cat` in a pane marked as an agent with `pane.report_agent`): on core it goes to the clipboard with "Multi-line notes need bracketed paste"; on classic record what the allowlist does for a `claude`-marked pane running `cat`, the case the allowlist cannot see
- [ ] 4.8 A note just over the 64 KiB cap goes to the clipboard with its reason; one just under pastes.
- [ ] 4.9 Typed keys still waiting in classic (type fast, press Deliver): the note goes to the clipboard, the keys arrive, and nothing is reordered
- [ ] 4.10 `scripts/terminal-e2e.sh` once on this branch and on the epic tip, typing-latency probe compared with the baseline: `sendInput` now asks `InputGate`
