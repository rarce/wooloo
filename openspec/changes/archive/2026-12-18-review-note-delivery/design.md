## Context

A review note is text the person wrote plus a quotation of the changed lines, so it contains bytes the person did not type. It has to reach an agent's input box as if pasted, and it must never be submitted. wooloo has two backends (classic Herdr and herdr-core), each local or reached over SSH, and a pane can be in the tab on screen or in any other tab or Space. Epic decision: D9.

## Evidence

What happens to a paste, by path. "Code" is this repository at the epic tip (7a52137). "Herdr" is the Herdr 0.9.5 source (tag v0.9.5, the version of the installed binary) and its `herdr api schema --json`; "core" is the herdr-core 0.1.23 source. Items that need a real Mac are in the Mac checks of `tasks.md`.

| Path | What it does | Source |
|---|---|---|
| `HerdrStore.sendPaste` | Queues `.paste` through `enqueueInput`. With a ready surface stream it goes to the stream; otherwise, on the classic backend, it is sent as JSON `pane.send_input` with `text` (`.text` and `.paste` share one branch). On the classic backend the queue (`pendingInput`, drained by `inputTask`) keeps order with earlier typed input; a core store sends straight to the stream. | `HerdrConnection.swift` `sendPaste`, `enqueueInput` |
| Client socket, classic: encoding | `ClientShellPaneInput` with a `Paste` event reaches `Pane::paste_payload`: `ESC[200~` + text + `ESC[201~` when the pane's program enabled mode 2004, **otherwise the text unchanged**. No filtering of any kind: not even the exact terminator is removed, and newlines are not converted. A full pane channel drops the paste and only logs it (`targeted pane paste failed`). | `src/pane.rs` `paste_payload`, `try_send_paste`; `src/server/pane_input.rs` |
| Client socket, classic: size | A paste over `MAX_INPUT_PAYLOAD` = 1 MiB (1,048,576 bytes) is **rejected**: `ClientPasteRejected`, a `ClientShellError` frame ("Paste rejected: Input message is N bytes; Herdr's limit is 1048576 bytes") or a toast `Notify` frame. wooloo's stream dispatch ignores every tag it does not know (`default: break`), so the rejection is **invisible to wooloo**. Input mixed with a large paste in one batch closes the connection instead. | `src/server/client_transport.rs` `pane_input_event_limit`; `HerdrSurface.swift` read loop |
| Client socket, classic: newline | A paste with a newline and no bracketed mode is **not** refused. It is written raw, so the program sees LF keys. (libghostty's own `UnsafePaste` check exists in the vendored library; Herdr's pane path does not call it.) | `src/pane.rs` `paste_payload`; `crates/ghostty-vt` bindings |
| Client socket, over SSH | The same frames through the private socket of `HerdrRemoteBridge` (`remote-client-bridge`). A destination that is not the visible one has no terminal endpoint at all and sends no input. | `HerdrRemoteBridge`, `docs/remote-hosts.md` |
| Names classic reports | `agent_label`: `claude`, `codex`, `pi` for the three the allowlist names (and `agy`, `omp`, `gemini`, … for others). Herdr's own `lookup_agent` folds `claude-code` into `claude`; `codex` and `pi` have no other spelling. A program that reports itself (core: OSC 7501 `status.app`) can still say `claude-code` or `codex-cli`. | Herdr 0.9.5 `src/detect/mod.rs` (`agent_label`, `lookup_agent`); `AgentProvider.canonicalKind` |
| Classic surface state | The surface's input state carries `bracketed_paste`, but wooloo does not decode it. A follow-up issue (opened by the lead) decodes it to replace the agent allowlist below. | `HerdrSurface.swift`; Herdr binary strings |
| herdr-core | wooloo is the terminal emulator. `.paste` becomes `emulator.encodePaste(text)` (`ghostty_paste_encode`): bracketed when the pane's own parsed mode 2004 is on, plain text with newlines converted to CR otherwise. A paste for a pane that is not attached yet, not yet sure of its modes, or while the window is not active waits in `pendingInputByPane` and is written later: "queued" is not "sent". The wire frame limit is 16 MiB (`wire::MAX_PAYLOAD`), wooloo's stream write limit 32 MiB; a write that does not fit makes `sendInput` return false, so a rejection is visible. | `CoreTerminalPresentation.sendInput` (`attachments[paneID]`, `observing`, `initialModesReady`, `windowFocused`, `isTerminalPanelVisible`, `barrierSeq`), `VTTerminal.encodePaste`, `HerdrSurface.swift` `send`; `herdr-core` `wire.rs`; `HerdrStoreCoreTests.testPasteTextAndKeyWaitForSplitInitialPaintTrailer` |
| herdr-core, JSON fallback | `CoreSessionBackend.sendInput(text:)` attaches a short stream and writes the text as raw data: no `ESC[200~`, and a newline reaches the program as a key. | `CoreSessionBackend.sendInput` |
| Classic JSON `pane.send_input` | `text` and `keys` only; Herdr documents `pane send-text` as "send literal text to a pane". It is not a bracketed paste. | `herdr api schema --json` (`PaneSendInputParams`); Herdr CLI help |
| `agent.prompt` (classic) | Honours the pane's live bracketed-paste mode, but always follows the text with Enter and takes no option to omit it. Not usable. | Herdr agent docs, `AgentPromptParams` |
| core `terminal.send` | Pastes and presses Enter, after waiting for a person's draft (up to 60 s). Not usable for a note. | `herdr-core` `api.rs`, `input.rs` |
| core's own sanitising | `input::paste` removes only the exact text `ESC[201~`, once; `ESC[2` + `ESC[201~` + `01~` becomes a working terminator again. | `herdr-core` `input.rs` `paste` |
| Pane not in the selected tab | Core: no attachment, so the event waits in `pendingInputByPane` and is delivered when the pane is attached, possibly much later and over a different draft. Classic: the endpoint streams the selected tab; behaviour for another tab's pane is not documented (the server resolves the pane by id). | `CoreTerminalPresentation.sendInput` (`attachments[paneID]` guard); Mac check 4.1 |

Conclusions:

1. Only the client endpoint keeps paste semantics. The JSON path never does, on either backend.
2. `HerdrStore.sendPaste` is not safe for this on its own: when the stream is not ready it becomes literal text, and when core holds the event it is sent at a time wooloo does not control.
3. Neither Herdr nor the emulator neutralises a quoted terminator, so wooloo strips before sending. Classic does not filter at all.
4. Classic does not tell wooloo when it refuses a paste, so wooloo must stay under its limit before sending; core's limits are far larger.
5. Classic pastes a multi-line note unbracketed, as keys, when the program did not enable mode 2004, and wooloo cannot see that mode on classic today.
6. A pane that is not on screen must be shown first.

## Goals / Non-Goals

**Goals:** a delivery function that cannot submit, cannot inject keys, cannot paste outside a live agent's input box, never leaves a paste waiting to arrive later, and has an answer for every backend; checks for the Mac.

**Non-Goals:** the notes interface, the tray, anchoring and choosing the target agent (#393); sending Enter; sending to an agent in a destination other than the visible one; reading the pane back to confirm arrival; decoding classic's `bracketed_paste` flag (follow-up).

## Decisions

**Sanitising (`ReviewNoteSanitizer.sanitize`, Foundation only).**
- CR, CRLF and NEL (U+0085) become `\n` first, so a line break stays a line break.
- `\n` and `\t` are kept. Every other scalar in U+0000–U+001F, U+007F and U+0080–U+009F is removed, ESC included. C1 matters because a UTF-8 terminal may read U+009B as a CSI.
- The bidirectional controls U+202A–202E and U+2066–2069 are shown as the visible text `\u{202E}` and so on instead of being dropped or passed on: a quotation that hides code with them (Trojan Source) stays visible to the agent and to the person. Other format characters are left alone.
- U+2028 and U+2029 are not controls and are left alone.
- The result is used for the paste and for the clipboard, so a quote never carries controls anywhere. Because ESC is gone, `[201~` survives as visible text and cannot end a paste, including the split form that defeats core's own filter.

**Only a live agent.** The target must be a pane with an entry in the snapshot's `agents` (an `agent` name and a status Herdr or core reported), whose pane is in a tab of the snapshot, and whose status is not `blocked`. A blocked agent shows a question or an approval dialog, where pasted text could answer it; its note goes to the clipboard. A plain shell has no agent entry. Both backends fill `agents` the same way: classic from Herdr's snapshot, core from terminals that reported a status.

**Size.** A sanitised note over 64 KiB of UTF-8 goes to the clipboard with the reason `tooLong`, before anything is selected or sent. 64 KiB is far below classic's 1 MiB limit (the smaller one) and core's 16 MiB frame, and far above a note, which is a few quoted lines.

**One line, or known bracketed paste.** A note with no `\n` is delivered on both backends. A note with a line break is delivered only if the paste will be bracketed:
- on core, only when the pane's parsed mode 2004 is known to be on (`pasteNow` reports `notBracketed` otherwise);
- on classic, only when Herdr's reported agent for the pane is one of `claude`, `codex`, `pi`, as a stand-in for the flag wooloo cannot read; the follow-up decodes the flag and removes the allowlist. The name is normalised first with `AgentProvider.canonicalKind` (as `CoreNaming` and `AgentQuota` do: trimmed, lower case, a path reduced to its last part, `claude-code` to `claude`, `codex-cli` to `codex`) and then compared exactly with that set, so `claudette` or `pip` do not match;
- otherwise the clipboard, with the reason `multilineNeedsBracketedPaste` and the text "Multi-line notes need bracketed paste".

**Show the pane, then paste.** Delivery selects the pane's Space, tab and pane (`select(workspaceID:tabID:paneID:)`, which also focuses the tab and pane in Herdr), then waits, in 50 ms steps for up to 3 s, until the destination says a live surface shows that pane: presentation active and established, the pane in the live surface, and for classic a ready stream. On timeout nothing is sent. Right after the wait it checks again against the **newest** snapshot: the pane is still a live agent, not blocked, still the one shown, and the multi-line rule still holds for its current agent name. A change gives the clipboard.

**Accepted means written in that call.** `pasteNow(_:to:)` (new on `TerminalSurfaceConnection`) returns:
- `sent` only when the paste was handed to the connection in that call;
- `notReady`, with nothing queued, otherwise;
- `notBracketed`, with nothing queued, when asked to refuse an unbracketed paste.

For core, one value decides: `CoreTerminalPresentation.InputGate`, built under the presentation's lock from the pane's attachment. `sendInput` holds typed input back on `gate.typedInputWaits` (the pane is observing, its initial modes are not ready, the window is not focused, the panel is hidden, another tab is wanted, the attachment is behind an event, or input for the pane is already held), and `pasteNow` writes only on `gate.writesImmediately`, which is `!typedInputWaits` plus the three conditions `sendInput` handles at other points (initial paint aborted, draining held input, closed by the core). The first list is written once, so a condition added to typing is a condition for pasting, and a test sets every condition false in turn. The mode (2004) is read under the same lock. For classic it needs a ready stream, and the stream's ordered writer, which never replays an accepted frame after a reconnect, takes it. The window losing focus between the wait and the paste, or at any time before the call, therefore gives `notReady` and nothing waits to be typed later.

**Order on classic.** `HerdrStore.pasteNow` (through `hasTypedInputWaiting`) refuses while `pendingInput` is not empty or `inputTask` is running, so a note cannot overtake keys the person just typed. `deliver` waits for them within its three seconds and pastes after them, or copies the note if they are still waiting when the time runs out; the keys go on as typed. It never uses the JSON queue. `sendPaste` and the terminal view are unchanged.

**No Enter, no keys.** The function sends one paste event and nothing else. A test asserts that no key, text event or Enter reaches the stream.

**Wording.** The notes interface (#393) says "Pasted into <agent>'s input; check it before sending" for `pasted`, and never "delivered": the paste is accepted by the connection, not seen in the program. `Outcome.message` and `Reason.message` carry the wording.

**Clipboard.** The pasteboard is touched only in the fallback, and the caller learns why (`ReviewNoteDelivery.Reason`: `emptyNote`, `noTarget`, `notAnAgent`, `agentBlocked`, `paneGone`, `tooLong`, `multilineNeedsBracketedPaste`, `surfaceUnavailable`, `notReady`) to show a message. A successful paste leaves the person's clipboard alone.

**Files and seams.** `ReviewNoteSanitizer.swift` is Foundation only. `ReviewNoteDelivery.swift` holds the eligibility rules, the `ReviewNoteDestination` protocol (snapshot, select, "shows the pane", `pasteNow`) and `deliver`, which takes the destination, a `copy` closure and a sleeping clock, so ordering, the wait, the timeout and every rule run in tests without a Mac. The `HerdrStore: ReviewNoteDestination` conformance sits in `HerdrConnection.swift` (it needs private state). Tests on macOS run the store against `FakeCoreServer` (bytes of the frame) and `FakeHerdrServer` (no `pane.send_input`). The project ids come from #386; this change adds no project lines.

## Risks / Trade-offs

- **The classic allowlist is a stand-in.** A `claude` pane whose program has not enabled bracketed paste still gets a multi-line note as keys. Mac check 4.7 measures it; the follow-up decodes the flag.
- **Arrival is not confirmed.** `sent` means handed to the connection, not drawn by the program. The Mac checks cover arrival. A classic server can still drop a paste on a full pane channel.
- **A refused paste on classic is silent**, which is why the cap is client-side and conservative.
- **The view changes.** Selecting the pane moves the person's window to it. That is the intended D9 behaviour.
- **Stream drop or focus loss mid-call.** The paste is lost and reported, never typed and never held.
- **The typing path is touched.** `sendInput` now asks the shared gate instead of its own list of conditions. Same conditions, same order; a Mac check runs `scripts/terminal-e2e.sh` once against the baseline for the typing-latency probe.
- **Wider touch than first proposed.** `pasteNow` adds a method to both terminal connections (`TerminalSurfaceConnection.swift`, `HerdrSurface.swift`, `CoreTerminalPresentation.swift`) plus the store conformance. All additive, and apart from the typing path.
