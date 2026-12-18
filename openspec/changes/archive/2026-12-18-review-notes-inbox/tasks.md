## 1. Model, anchoring and message (Foundation only)

- [x] 1.1 `ReviewNoteAnchors.swift`: `ReviewNote` (with `scope: ReviewScope`), `Anchor`, `QuotedLine`, `ReviewNoteResolution` (`located`, `outdated`, `pending`, `unchecked`), `ReviewNote.make` from a selection or a hunk of a `ParsedDiff` (line, range, hunk; each end on its own side; quotation cut at 40 lines and 300 characters), `locate` with the two tiers of design 2 written over the file's hunks (#386's `DiffAnchor.resolve` untouched), and `resolve(_:in:loadedPaths:)`.
- [x] 1.2 `ReviewNoteFormat.swift`: `message(for:worktree:resolutions:)` as in design 4: the place text per scope and side, the mixed-range form, the outdated and unchecked wordings, the 20-line quote cap.
- [x] 1.3 `ReviewNoteModel.swift`: `ReviewNotesFile` (`standard` beside `review-viewed.json`, `load`, `saveLater`, `flush`, `save`, 0600, atomic, coalesced; an undecodable file moved to `review-notes.json.unreadable-<UTC>` before the first write over it, three kept, logged; a newer version not overwritten), `ReviewNoteInbox` (`@MainActor ObservableObject`: add, edit, remove, remove exactly the sent ids, limits, the order, the last sent batch and its restore) and `ReviewNoteInboxes.shared` (the process-wide registry, one inbox per worktree key).
- [x] 1.4 `ReviewNoteTargets.choose` (design 5) with `Inputs` built from a `HerdrSnapshot`, the Space id, the worktree root, the Space's other roots, the crew's roles and live terminals (`crew.tab`, `wooloo.space`) and the focus history; `candidates` for the menu; and its reason text for the tray.
- [x] 1.5 `HerdrConnection.swift`: `paneFocusHistory` per Space (most recent first, 8 at most, pruned to panes in the snapshot), recorded in the `selectedPaneID` setter and from a snapshot's `focusedPaneID` only when it changes, cleared when the snapshot is lost (the event stream's failure path, which a server restart goes through) and on a connection to another session; not on `stop()` (the core layout restart uses it on the same server) and not on a `bootID` change, which herdr-core makes on every tab switch.

## 2. Surface

- [x] 2.1 `ReviewSession.notes` (the registry's inbox for the worktree), resolution against the shown diff only when its scope is the note's and whitespace is not ignored, `beginNote(_:)` for lines and for a hunk (refused under Ignore Whitespace with `DiffOptions.hunkActionsOffReason`), `requestReveal` for a located note; `ReviewNoteActions` implementing `DiffActions` for `.addNote` only.
- [x] 2.2 The send-time resolution: for each distinct scope among the notes, the session's own read of that scope and `reviewPatches` of the noted paths with the default options, in one blocking call; a failed scope is `unchecked`.
- [x] 2.3 `ReviewNoteTray.swift`: the composer, the tray (the state or "Written in <scope>", the target and its menu, Send, Copy, Restore Last Sent, Delete All), single-flight Send, the count button in the header, and one modifier for the surface; the three commands available as in design 7.
- [x] 2.4 `ContentView` / `ContentCommands`: what the review needs from the window (the target's inputs without blocking the main thread, "show the terminal, then deliver", the outcome in the window's notice).

## 3. Tests (CI, macOS; the pure ones also on Linux)

- [x] 3.1 Anchors: line, range, hunk; moved, edited, removed; **a note on a `}` whose line is removed while other `}` remain is outdated**; range with an edited inside; renamed file; no hunks; pending versus outdated; both sides; the quotation unchanged; a mixed-side range.
- [x] 3.2 Place text and message: each scope's two sides, the mixed range, golden messages (line, range, hunk, outdated, unchecked, several, over the cap, multi-line text, `ESC[201~` and a bidirectional control after the sanitiser); **a note written in Unstaged and sent with Staged shown** is located in Unstaged, numbered as the index and the work tree, and not called gone.
- [x] 3.3 File and inbox: round trip, storage root, two worktrees apart, the same path on two machines, coalesced writes, 0600, flush, limits, order; an unreadable file moved aside once before the first write (0600, three kept); a newer version not overwritten; **two sessions on one worktree each add a note and both survive**, across a save and a reload.
- [x] 3.4 Target rules as a table with the crew terminals of `woolooTests/Fixtures/Crew/worktree/terminals-after-start.json`: rule 1 by `crew.tab` and a pane of the Space; a role with two terminals or none, and a classic backend, fall to rule 2; an agent named like the role on another pane does not win; each rule alone, the order, the innermost worktree, blocked, several in one worktree, a pane gone, no agent. With `FakeHerdrServer`, a real `HerdrStore` feeds the rules and the chosen pane is the one `ReviewNoteDelivery` receives. Focus history: `select` records; the same `focusedPaneID` repeated does not reorder; a changed one records once; a lost snapshot and a connection to another session clear it, and a `FakeHerdrServer` stopped and restarted leaves it empty; two selection paths both record.
- [x] 3.5 Send with a fake destination: pasted removes exactly the ids of the message (a note added during the send stays) and leaves the clipboard; each fallback keeps the notes and writes the clipboard once; no Enter, Escape, key or text event; Copy touches no destination; a second Send during one does nothing and edits are refused; Restore Last Sent; nothing is sent by adding, editing, resolving or saving; Add Note refused while whitespace is ignored.
- [x] 3.6 Session on a sandbox repository: a note on a selection, found again after the file is edited, "Not in this diff" after the lines are reverted, "Written in Unstaged" in another scope, and the send-time read of the note's own scope.
- [x] 3.7 After #392 is in the epic and merged here: `DiffActions` of the review forwards `.addNote` to `ReviewNoteActions` (the hunk header, context menu and action bar), and the count button is placed with #392's header buttons; a test that a hunk target opens the composer with the hunk's quotation. If #392 has not landed by the time the code is written, this task waits and the rest does not.

## 4. Checks on a Mac (not done here: recorded on the epic's list, #397)

- [ ] 4.1 Send notes to a real Claude Code that is a crew role (its worktree), with a draft in its input, a quotation with `ESC[201~` and a multi-line note: the draft is kept, the notes arrive after it, nothing is submitted.
- [ ] 4.2 The same to a Claude Code in a Space with no crew, in the checkout and in a plain worktree.
- [ ] 4.3 Send with the agent waiting for an answer, with a shell pane as the only pane, and with the window in the background: each ends on the clipboard with its reason and the notes stay.
- [ ] 4.4 An agent edits the noted lines while the review is open: the note moves with them, then becomes "Not in this diff" when they are reverted, and still sends with its quotation. Stage a noted hunk and send from Staged: the message names the index and the work tree.
- [ ] 4.5 Quit and reopen: the inbox is as it was; notes in two worktrees stay apart; with two windows on one worktree both notes are kept.
- [ ] 4.6 After Send, press Esc in the agent's input, then Restore Last Sent: the notes are back.
- [ ] 4.7 With two windows on one herdr-core session, focus an agent in the other window and send with no agent in the worktree: record which agent the last-focused rule picks.

## 5. Docs and archive

- [x] 5.1 `docs/`: a short note on notes (anchor, scope, outdated, the inbox file, the target order, the paste) in the review documentation.
- [x] 5.2 Archive this change and merge the delta into `openspec/specs/review-notes/spec.md`.
