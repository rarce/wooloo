## 1. Evidence

- [ ] 1.1 Keep the evidence table of `design.md` current while implementing (code references checked against the merged tree)

## 2. Delivery function

- [ ] 2.1 `ReviewNoteDelivery.sanitize`: drop C0, DEL and C1 controls but `\n` and `\t`; CR and CRLF become `\n`
- [ ] 2.2 `ReviewNoteDelivery.liveAgent`: a pane with an agent entry, not blocked, in a tab of the snapshot
- [ ] 2.3 `ReviewNoteDelivery.deliver`: select the Space, tab and pane, wait for a live surface that shows the pane, paste, report the outcome; copy only when it does not paste
- [ ] 2.4 `HerdrStore.pasteThroughEndpoint(_:to:)` and the destination adapter; no use of the JSON queue
- [ ] 2.5 Add `ReviewNoteDelivery.swift` and its tests to the Xcode project with the id #386 reserved (after #386 is on `epic/diff-review`: merge, do not rebase)

## 3. Tests

- [ ] 3.1 Sanitiser table: `ESC[201~`, a split `ESC[2` + `ESC[201~` + `01~`, 8-bit CSI as U+009B, NUL, BEL, DEL, CR, CRLF, tab and newline kept, emoji and combining marks kept
- [ ] 3.2 Eligibility table: live agent, shell pane, blocked agent, pane gone, pane in another Space, no target, empty note
- [ ] 3.3 Order and wait with a fake destination: select, then wait, then one paste; time out without a paste; no keys and no Enter ever
- [ ] 3.4 `FakeCoreServer`: the data frame is exactly `ESC[200~` + the sanitised note + `ESC[201~`, with no ESC or CR inside; a terminal without status receives no data frame
- [ ] 3.5 `FakeHerdrServer` (classic backend, no client endpoint): an agent pane gets no `pane.send_input`, a shell pane gets none, both fall back to the clipboard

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
- [ ] 4.5 The window in the background: no paste arrives when it becomes active again
- [ ] 4.6 The quote with `ESC[201~` shows as literal text and the line after it is not run as keys
- [ ] 4.7 A program that did not enable bracketed paste (a plain `cat` in a pane the test marks as an agent): record whether a multi-line note submits lines; see Risks in `design.md`
