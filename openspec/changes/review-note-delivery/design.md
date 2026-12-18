## Context

A review note is text the person wrote plus a quotation of the changed lines, so it contains bytes the person did not type. It has to reach an agent's input box as if pasted, and it must never be submitted. wooloo has two backends (classic Herdr and herdr-core), each local or reached over SSH, and a pane can be in the tab on screen or in any other tab or Space. Epic decision: D9.

## Evidence

What happens to a paste, by path. "Code" lines are in this repository at the epic tip (7a52137); "Herdr" lines come from the schema and the embedded strings and docs of the installed Herdr binary (`herdr api schema --json`; no classic source is available here), "core" lines from the herdr-core 0.1.23 source. Items that need a real Mac are in the Mac checks of `tasks.md`.

| Path | What it does | Source |
|---|---|---|
| `HerdrStore.sendPaste` | Queues `.paste` through `enqueueInput`. With a ready surface stream it goes to the stream; otherwise, on the classic backend, the same event is sent as JSON `pane.send_input` with `text` (the `.paste` and `.text` cases share one branch). | `HerdrConnection.swift` `sendPaste`, `enqueueInput` (`case .text(let value), .paste(let value)`) |
| Client socket, classic | A pane input frame (tag 13, pane id, event 3 = paste) with the text. Herdr's client endpoint has a separate paste path for a targeted pane ("targeted pane paste failed", "oversized targeted pane paste, rejecting"), and the surface's input state carries `bracketed_paste`. The binary does not show the encoding itself, so that a classic paste is bracketed is a Mac check. | `SurfaceWriter.paneInput`; strings of the Herdr binary |
| Client socket, over SSH | The same frames through the private socket of `HerdrRemoteBridge` (`remote-client-bridge`). A destination that is not the visible one has no terminal endpoint at all. | `HerdrRemoteBridge`, `docs/remote-hosts.md` |
| herdr-core | wooloo is the terminal emulator. `.paste` becomes `emulator.encodePaste(text)`: bracketed when the pane's own parsed mode 2004 is on, plain text otherwise. A paste for a pane that is not attached yet waits in `pendingInputByPane` until the attach is active and its initial modes are known, so the mode is never guessed. Text events (`.text`) are raw bytes. | `CoreTerminalPresentation.sendInput` (`case .paste`), `VTTerminal.encodePaste`; `HerdrStoreCoreTests.testPasteTextAndKeyWaitForSplitInitialPaintTrailer` records `ESC[200~abc ESC[201~` |
| herdr-core, JSON fallback | `CoreSessionBackend.sendInput(text:)` attaches a short stream and writes the text as raw data: no `ESC[200~`, and a newline reaches the program as a key. | `CoreSessionBackend.sendInput` |
| Classic JSON `pane.send_input` | `text` and `keys` only. Herdr documents `pane send-text` as "send literal text to a pane". Nothing in the schema or the binary says it brackets. | `herdr api schema --json` (`PaneSendInputParams`); strings of the Herdr binary |
| `agent.prompt` (classic) | Honours the pane's live bracketed-paste mode, but always follows the text with Enter and takes no option to omit it. Not usable. | Herdr binary (agent docs), `AgentPromptParams` |
| core `terminal.send` | Pastes and presses Enter, after waiting for a person's draft (up to 60 s). Not usable for a note. | `herdr-core` `api.rs`, `input.rs` |
| core's own sanitising | `input::paste` removes only the exact text `ESC[201~`, once; `ESC[2` + `ESC[201~` + `01~` becomes a working terminator again. Nothing else is filtered. | `herdr-core` `input.rs` `paste` |
| Pane not in the selected tab | Core: no attachment, so the event waits in `pendingInputByPane` and is delivered when the pane is attached, which can be much later, possibly over a different draft. Classic: the endpoint streams the selected tab; behaviour for another tab's pane is not documented. | `CoreTerminalPresentation.sendInput` (`attachments[paneID]` guard); Mac check |
| Window not active | Core holds typed events (a paste is one) until the window is focused and the terminal panel is visible. | `CoreTerminalPresentation.sendInput` (`windowFocused`, `isTerminalPanelVisible`) |

Conclusions:

1. Only the client endpoint (`surfaceStream.sendInput(.paste)`) keeps paste semantics. The JSON path never does, on either backend.
2. `HerdrStore.sendPaste` is not safe for this on its own: when the stream is not ready it silently becomes literal text.
3. Neither Herdr nor the emulator can be trusted to neutralise a quoted terminator, so wooloo strips before sending.
4. A pane that is not on screen must be shown first; sending to it directly either waits for an unpredictable time (core) or is undocumented (classic).

## Goals / Non-Goals

**Goals:** a delivery function that cannot submit, cannot inject keys, and cannot paste outside a live agent's input box; an answer for every backend; checks for the Mac.

**Non-Goals:** the notes interface, the tray, anchoring and choosing the target agent (#393); sending Enter; sending to an agent in a destination other than the visible one; reading the pane back to confirm arrival.

## Decisions

**Sanitising.** `ReviewNoteDelivery.sanitize(_:)` keeps `\n` and `\t`. CR and CRLF become `\n` first (a line break stays a line break). Every other scalar in U+0000–U+001F, U+007F (DEL) and U+0080–U+009F is removed, ESC included. C1 matters because a UTF-8 terminal may read U+009B as a CSI. The result is used for the paste and for the clipboard, so a quote never carries controls anywhere. Because ESC is gone, `[201~` survives as visible text and cannot end a paste, including the split form that defeats core's own filter. Bidirectional-override and other format characters are not controls and are left alone.

**Only a live agent.** The target must be a pane with an entry in the snapshot's `agents` (an `agent` name and a status Herdr or core reported), whose pane is in a tab of the snapshot, and whose status is not `blocked`. A blocked agent is showing a question or an approval dialog, where pasted text could answer it; its note goes to the clipboard. `unknown` is accepted only when the entry has an agent name (an agent that has not reported a state yet). A plain shell has no agent entry. Both backends fill `agents` the same way: classic from Herdr's snapshot, core from terminals that reported a status.

**Show the pane, then paste.** Delivery selects the pane's Space, tab and pane (`select(workspaceID:tabID:paneID:)`, which also focuses the tab and pane in Herdr), then waits, polling every 50 ms for up to 3 s, until the destination says a live surface shows that pane: presentation active and established, the pane in the live surface, and for classic a ready stream. On timeout nothing is sent. The wait also requires the terminal presentation to be active, so core cannot hold the paste for later.

**Endpoint only.** `HerdrStore.pasteThroughEndpoint(_:to:)` sends `.paste` to the surface stream and returns whether the stream accepted it. It refuses while a popup blocks pane input and never touches the JSON queue, so a stream that drops between the check and the paste means clipboard, not literal text. `sendPaste` and the terminal view are unchanged.

**No Enter, no keys.** The function sends one paste event and nothing else. A test asserts that no key, text event or Enter reaches the stream.

**Clipboard.** The pasteboard is touched only in the fallback, and the caller learns why (`ReviewNoteDelivery.Reason`) to show a message. A successful paste leaves the person's clipboard alone.

**Testable seams.** `deliver` takes a `ReviewNoteDestination` (snapshot, select, "shows the pane", paste), a `copy` closure and a sleeping clock, so ordering, the wait and the timeout run without a Mac. `HerdrStore` conforms; tests on macOS use it against `FakeCoreServer` (bytes of the frame) and `FakeHerdrServer` (no `pane.send_input`).

## Risks / Trade-offs

- **A program without bracketed paste.** If the pane's program has not enabled mode 2004, core's `encodePaste` returns plain text and a line break in the note reaches it as a key, which can submit. wooloo does not decode the classic surface's `bracketed_paste` flag today. The agents the epic targets (Claude Code, Codex, pi) enable it. Mac check 4.7 measures it. If it fails, a follow-up refuses multi-line notes, or sends them as one line, when the flag is known to be off.
- **Arrival is not confirmed.** `pasteThroughEndpoint` reports acceptance, not that the program drew the text. The Mac checks cover arrival.
- **The view changes.** Selecting the pane moves the person's window to it. That is the intended D9 behaviour.
- **Stream drop mid-call.** Covered by "endpoint only": the paste is lost and reported, never typed.
- **`HerdrConnection.swift` is touched** (one additive method). It is small and apart from the surface code; merge conflicts with other epic work are possible but trivial.
