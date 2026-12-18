## Why

Issue S (#387) of the diff-review epic (#385, decision D9). Notes on a diff (#393) go back to the agent that wrote the change, and the way in is the agent's own terminal pane. That is the riskiest step of the review flow: a quoted line can carry terminal control sequences (a closing `ESC[201~` ends a bracketed paste and lets the rest run as typed keys), a newline can submit a half-written note, and a paste sent to a pane that is not on screen can go to the wrong place or arrive much later. The notes UI should not be built before there is a delivery function that is known to be safe and an answer for every backend.

## What Changes

- Document, with evidence from wooloo's code and from the Herdr and herdr-core sources, whether `HerdrStore.sendPaste` (client socket) and the JSON `pane.send_input` keep bracketed-paste semantics, in classic Herdr and herdr-core, local and over SSH, and for a pane that is not in the selected tab (`design.md`).
- Add `ReviewNoteDelivery`: it strips every C0 and C1 control but `\n` and `\t` (ESC included), accepts only a pane Herdr reports as a live agent, selects the pane's Space and tab, waits until a live surface shows the pane, and pastes through the client endpoint without Enter. In every other case it hands the sanitised note back for the clipboard and says why.
- Add one small method to `HerdrStore` that pastes only through the client endpoint, so a paste can never turn into literal JSON `pane.send_input` text.
- No notes interface, tray, anchoring or target choice: those are #393.

## Capabilities

### New Capabilities

- `review-notes`: how a review note reaches an agent (this change); #393 adds the notes themselves.

## Impact

New `wooloo/ReviewNoteDelivery.swift` and tests; an additive method in `HerdrConnection.swift`. The Xcode project id for the new file is reserved by #386 (1a): this change merges after it and uses that entry. Behaviour of `sendText`, `sendPaste` and the terminal view does not change. The Mac delivery matrix is a list of Mac checks in `tasks.md`.
