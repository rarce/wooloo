## 1. Model, anchoring and message (Foundation only)

- [ ] 1.1 `ReviewNoteAnchors.swift`: `ReviewNote`, `Anchor`, `QuotedLine`, `ReviewNoteResolution` (`located`, `outdated`, `pending`), `ReviewNote.make` from a selection or a hunk of a `ParsedDiff` (line, range, hunk; each end on its own side; quotation cut at 40 lines and 300 characters), and `resolve(_:in:loadedPaths:)` through `DiffAnchor.resolve(in:)`.
- [ ] 1.2 `ReviewNoteFormat.swift`: `message(for:worktree:resolutions:)` as in design 4, the 20-line quote cap, the outdated wording.
- [ ] 1.3 `ReviewNoteModel.swift`: `ReviewNotesFile` (`standard` beside `review-viewed.json`, `load`, `saveLater`, `flush`, `save`, 0600, atomic, coalesced, newer version not overwritten, undecodable is empty) and `ReviewNoteInbox` (`@MainActor ObservableObject`: add, edit, remove, remove sent, limits, the resolutions, saves after each change).
- [ ] 1.4 `ReviewNoteTargets.choose` (design 5) with `Inputs` built from a `HerdrSnapshot`, the Space id, the worktree root, the Space's other roots, the crew roles and the focus history; `candidates` for the menu; and its reason text for the tray.
- [ ] 1.5 `HerdrConnection.swift`: `paneFocusHistory` per Space (most recent first, 8 at most, pruned to panes in the snapshot), updated where `selectedPaneID` is set and from a snapshot's `focusedPaneID`.

## 2. Surface

- [ ] 2.1 `ReviewSession.notes` (an inbox for the worktree), resolution after every rebuild, `beginNote(_:)` for lines and for a hunk, `requestReveal` for a located note; `ReviewNoteActions` implementing `DiffActions` for `.addNote` only.
- [ ] 2.2 `ReviewNoteTray.swift`: the composer, the tray with the target and its menu, Send, Copy, Delete All, the count button in the header, and one modifier for the surface; the three commands available as in design 7.
- [ ] 2.3 `ContentView` / `ContentCommands`: what the review needs from the window (the target's inputs without blocking the main thread, "show the terminal, then deliver", the outcome in the window's notice).

## 3. Tests (CI, macOS; the pure ones also on Linux)

- [ ] 3.1 Anchors: line, range, hunk; moved, edited, removed, range with an edited inside, renamed file, no hunks, pending versus outdated, both sides; the quotation unchanged.
- [ ] 3.2 Format: golden messages (line, range, hunk, outdated, several, over the cap, multi-line text, `ESC[201~` and a bidirectional control after the sanitiser).
- [ ] 3.3 File and inbox: round trip, storage root, two worktrees apart, the same path on two machines, coalesced writes, 0600, flush, undecodable, newer version, limits, order.
- [ ] 3.4 Target rules as a table, and with `FakeHerdrServer` a real `HerdrStore` whose snapshot has a crew worktree, the checkout and a second Space: the store feeds the rules, `paneFocusHistory` follows `select`, and the pane chosen is the pane `ReviewNoteDelivery` receives.
- [ ] 3.5 Send with a fake destination: pasted removes the sent notes and leaves the clipboard; each fallback keeps them and writes the clipboard once; no Enter, Escape, key or text event; Copy touches no destination; nothing is sent by adding, editing, resolving or saving.
- [ ] 3.6 Session on a sandbox repository: a note on a selection, found again after the file is edited, outdated when the lines are reverted, kept across a scope change.

## 4. Checks on a Mac (recorded on the epic's list, #397)

- [ ] 4.1 Send notes to a real Claude Code that is a crew role (its worktree), with a draft in its input, a quotation with `ESC[201~` and a multi-line note: the draft is kept, the notes arrive after it, nothing is submitted.
- [ ] 4.2 The same to a Claude Code in a Space with no crew, in the checkout and in a plain worktree.
- [ ] 4.3 Send with the agent waiting for an answer, with a shell pane as the only pane, and with the window in the background: each ends on the clipboard with its reason and the notes stay.
- [ ] 4.4 An agent edits the noted lines while the review is open: the note moves with them, then becomes "Not in this diff" when they are reverted, and still sends with its quotation.
- [ ] 4.5 Quit and reopen: the inbox is as it was; notes in two worktrees stay apart.

## 5. Docs and archive

- [ ] 5.1 `docs/`: a short note on notes (anchor, outdated, the inbox file, the target order, the paste) in the review documentation.
- [ ] 5.2 Archive this change and merge the delta into `openspec/specs/review-notes/spec.md`.
