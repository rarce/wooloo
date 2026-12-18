## Why

Issue S (#387) of the diff-review epic (#385, decision D9). Notes on a diff (#393) go back to the agent that wrote the change, and the way in is the agent's own terminal pane. That is the riskiest step of the review flow: a quoted line can carry terminal control sequences (a closing `ESC[201~` ends a bracketed paste and lets the rest run as typed keys), a newline can submit a half-written note, a paste to a pane that is not on screen can arrive much later over a different draft, and a paste that is too large is refused by the server without wooloo seeing it. The notes UI should not be built before there is a delivery function that is known to be safe and an answer for every backend.

## What Changes

- Document, with evidence from wooloo's code and from the Herdr 0.9.5 and herdr-core 0.1.23 sources, whether `HerdrStore.sendPaste` (client socket) and the JSON `pane.send_input` keep bracketed-paste semantics, in classic Herdr and herdr-core, local and over SSH, for a pane that is not in the selected tab, and what the size limits and rejections are (`design.md`).
- Add `ReviewNoteSanitizer` (Foundation only): strips every C0 and C1 control but `\n` and `\t`, ESC included, maps CR, CRLF and NEL to `\n`, and shows bidirectional controls as visible escapes.
- Add `ReviewNoteDelivery`: it accepts only a pane Herdr reports as a live agent that is not blocked, selects the pane's Space and tab, waits until a live surface shows the pane, checks the rules again against the newest snapshot, and pastes through the client endpoint without Enter, never queued. A note over the size cap, a multi-line note where bracketed paste is not known to be on, and every other case end on the clipboard with a reason.
- Add to the terminal connections a `pasteNow` that sends a paste only if it can be written in that call, and to `HerdrStore` a `ReviewNoteDestination` conformance that never uses the JSON queue and refuses while typed input is waiting.
- No notes interface, tray, anchoring or target choice: those are #393.

## Capabilities

### New Capabilities

- `review-notes`: how a review note reaches an agent (this change); #393 adds the notes themselves.

## Impact

New `wooloo/ReviewNoteSanitizer.swift`, `wooloo/ReviewNoteDelivery.swift` and tests; additive changes in `HerdrConnection.swift`, `TerminalSurfaceConnection.swift`, `HerdrSurface.swift` and `CoreTerminalPresentation.swift`. The Xcode project ids for the two new files are reserved by #386 (1a): this change merges after it and adds no project lines of its own. Behaviour of `sendText`, `sendPaste` and the terminal view does not change. The Mac delivery matrix is a list of Mac checks in `tasks.md`. A follow-up issue (opened by the lead) decodes classic's `bracketed_paste` flag to replace the agent allowlist.
