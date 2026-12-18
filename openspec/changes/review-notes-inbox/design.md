## Context

D9 of the epic fixes the idea: a note is anchored to the worktree, the path, the quoted content and its context; it is found again on every refresh; it lives in a per-worktree inbox until sent or deleted; it goes by default to the worktree's agent; and it is only ever pasted into a live agent's input, never submitted. #387 built and specified the last part. This change builds the rest on what the epic already has:

- `DiffAnchor` (`DiffAnchors.swift`, #386) names a hunk line by side, line number, text and the up to two lines before it, and `resolve(in:)` finds it again in a later diff (same number and text; else the nearest with the same text and the same lines before; else the nearest with the same text).
- `DiffSelection` and `DiffLineIndex` (#388) give the selected lines, in one file, in patch order; `ParsedDiff.line(_:)` gives a line from its id.
- `ReviewCommand.addNote`, `.sendNotes` and `.showNotes` exist (#386) and are unavailable; `DiffAction.addNote` and `DiffTarget` exist for the table's context menu and action bar (#392).
- `ReviewSession.requestReveal(path:line:)` scrolls to a line; `ReviewViewedFile` is the model for a file next to the session's (#390).
- `ReviewNoteSanitizer` and `ReviewNoteDelivery` (#387).

## Decisions

### 1. A note

```
ReviewNote: Codable, Identifiable, Equatable, Sendable
  id: UUID, created: Date
  text: String                 what the person wrote
  path: String                 the file's path in the diff (its new path)
  scope: String                the scope it was written in (a label, not a key)
  kind: line | range | hunk
  start, end: Anchor           side (old|new), line, text, before: [String]  (a Codable mirror of DiffAnchor, no file key)
  quote: [QuotedLine]          mark (" ", "+", "-") and text of the lines, in patch order
```

The file's key (`DiffFileKey`, made of the exact path bytes) is not stored: a note names its file by `path`, and resolving takes the key of the file of that path in the diff at hand. One selected line is `kind: line` with `start == end`. A selection of several lines of one file is `range`; each end is anchored on its own side (a removed line on the old side, an added or context line on the new side). A hunk is the range from its first to its last changed line, quoted with its context lines too, and says "hunk" in the message. The quotation is **what the person saw**: it is never rewritten when the code moves, so a note sent after the lines have changed still says what it was about. Context revealed from a gap (a `.revealed` line id) cannot be selected, as for every other action.

### 2. Finding the lines again

`ReviewNoteAnchors.resolve(note, in diff)` returns `.located(start: DiffLineID, end: DiffLineID, startLine: Int)` or `.outdated`. The start and the end are each resolved with `DiffAnchor.resolve(in:)` on the file of the note's path; a note is located when both resolve and the end is not before the start in patch order, and outdated otherwise (also when the file has no hunks to resolve in). A range whose inner lines changed but whose ends are found is still located: the ends are what it points at, and the quotation stays the original. A note that cannot be placed in a diff that has not loaded the file's patch yet is **pending**, not outdated: only a diff whose patch for that path is loaded, or a file list read that no longer lists the path, can say outdated.

The session resolves the inbox against the diff it shows after every rebuild (a refresh, a lazy patch load, a scope change, Ignore Whitespace), publishing `[UUID: Resolution]`. It is a pure function of the notes and the diff, cheap, and run on the main actor where the diff is built. Because a diff is the diff of one scope, **outdated means "not in the diff shown"**: a note written on an unstaged line is not found in the Staged view, nor after the hunk is staged and the Unstaged view is shown again. The tray's wording says so ("Not in this diff" with a tooltip that the change may be staged, committed, edited or reverted), and a note in that state is sent like any other with its original quotation. A note is never deleted because it was not found.

### 3. The inbox

`review-notes.json` sits beside `review-viewed.json`, in `WOOLOO_SESSION_STORAGE_ROOT` when it is set (so a check never touches the real notes): `{ "version": 1, "worktrees": { "<key>": [ReviewNote] } }`, with the key the machine's context (or `local`) and the worktree root, so two machines' `/home/x/repo` do not share an inbox. The file is written exactly as the viewed marks are (#390 m7, m8): the inbox of one worktree is saved by `saveLater` on one process-wide serial queue (label `dev.wooloo.review-notes`, utility QoS), writes waiting for the queue are coalesced by file and worktree (the last value wins), each write reads the file, replaces only its own worktree's list and renames a temporary file with mode 0600 over it, and `flush()` waits for the queue (tests, a quit). The inbox object is `@MainActor`, loads on creation and saves after every change; the window's `ReviewSessions` keeps one per worktree through the session (`ReviewSession.notes`), so two review tabs of one worktree, even in two windows, show one list (a second window reads the file when it opens; live sync between windows is not attempted, as for the viewed marks).

A file that does not decode is treated as empty and left alone until the next write replaces it. Unknown `version` is read as empty and never written over (a newer app's notes are not destroyed by an older one): saving is skipped when the file says a newer version.

### 4. The message

`ReviewNoteFormat.message(for notes, worktree: label, resolutions:)` (Foundation only) makes the text; the sanitiser runs afterwards, inside delivery and the Copy path, so the format never needs to defend against the content.

```
Review notes on <worktree label> (<branch>), 2 notes:

1. src/greet.swift:12-14, new side
> +    let name = user.name
>      print(name)
> -    log(name)
Rename this to `displayName` and drop the log.

2. src/util.swift:7, old side (these lines are not in the diff any more; quoted as they were)
> -    return nil
Why was this removed?
```

- The header names the worktree (the crew role or branch the review already shows) and the number of notes. Notes are numbered in the inbox's order (creation).
- The place is `path:line` or `path:first-last`, with the line numbers of the located lines now; an outdated note keeps its original numbers and says so. The side is named only for the old side. A hunk note says "hunk" and quotes its lines.
- The quotation is the saved lines, one per line, each after `> ` with its mark. At most 20 lines are quoted (the hunk's changed lines first, then context); more become `> … 14 more lines`. A quoted line is cut at 300 characters with `…`.
- The person's text follows, as written (line breaks kept), with a blank line after each note.
- No instruction, prompt or command is added: the text is notes, not an order, and ends with the last note.

A message is built for the notes chosen to send (all by default), so one send can be one note. The message is checked against the 64 KiB cap before anything starts, and a note over it is the `tooLong` fallback of delivery.

### 5. The default target

Pure code, `ReviewNoteTargets.choose(...)`, over inputs the window can give without any process: the live `HerdrSnapshot` (panes with cwd and workspace, agents with name, kind and status), the Space's id, the worktree root, the other worktree roots of the Space, the crew's roles with their worktree paths, and the Space's pane focus history. The order of D9:

1. **The crew role whose worktree is this one.** The role's agent is the agent in the Space whose name is the role's name (the picker keys a role's worktree by that name, `CrewManifest.worktreePath(role.name)`, and a crew's agents are started with it). Roles come from the Space's crew manifest, read like the review's worktree picker reads them, local Spaces only.
2. **The agent whose pane is in this worktree.** A pane belongs to the innermost known worktree that holds its cwd (as the picker does), so a pane in `<repo>/.worktrees/x` is x's and not the checkout's. Several: the one that had focus last, else one not blocked, else the first in the snapshot's order.
3. **The Space's last focused agent.** `HerdrStore` keeps, per Space, the panes that had focus most recently first (a few lines in the pane selection setter, capped at 8, pruned to panes that exist). The first of them that is a live agent in the snapshot.
4. None: the tray says there is no agent, and Send copies the note (delivery's `noTarget`).

The rule runs again at send time against the newest snapshot, not when a note is written, because agents come and go. The tray shows who it is ("To claude (crew role dev)", "To claude in this worktree", "To the last focused agent") and a menu lists the live agents of the Space for this send; a choice lasts until the tray closes or the pane goes. Which pane the notes go to never changes by itself between the person pressing Send and the paste: `ReviewNoteDelivery` takes the pane id, then checks it against the snapshot at every step.

A blocked agent (waiting for an answer) is still chosen by these rules and delivery refuses it with its reason and the clipboard; the tray says "waiting for an answer" beside the target so it is not a surprise.

### 6. Delivery and what leaves the inbox

Send builds the message, asks the window to **show the terminal** (the review is a document tab and the terminal is shown only when no document is; `showTerminal` is the window's existing path), then calls `ReviewNoteDelivery.deliver(message, to: paneID, in: store, copy:)`. That function selects the pane, waits up to 3 s for its surface, pastes once without Enter and falls back to the clipboard with a reason; this change adds nothing to it and never uses `sendText`, `sendPaste`, `pane.send_input` or any key. The outcome's `message` is shown as it is ("Pasted into claude's input; check it before sending", or the reason and that the clipboard has it) in the window's notice and in the tray if it is still open.

- **Pasted:** the sent notes leave the inbox (D9: until sent or deleted) and the clipboard is untouched. The agent's own input box now holds them, which is where the person checks them; wooloo cannot know that the program drew the paste (#387), so the wording stays "pasted". A person who wants them back writes them again or uses Copy before sending.
- **Clipboard (any reason):** the notes **stay** in the inbox, the clipboard has the sanitised text, and the reason says why.
- **Copy** is a separate explicit command: it puts the sanitised message on the clipboard and keeps the notes. It does not touch any terminal.
- A note never leaves the inbox by itself: not by being outdated, not by a refresh, not when a file is committed.

### 7. The surface

**Where a note starts.** `ReviewCommand.addNote` (menu, palette, shortcut as #386 defined them) is available when the table has a selection of hunk lines in one file: it opens the composer for that line or range. A hunk note starts from `DiffAction.addNote` with `DiffTarget.hunk`, which #392's hunk header buttons, context menu and action bar ask for. So there are two doors to one function, `ReviewSession.beginNote(_ target: DiffTarget)`: the command passes `.lines(selection)`, and `DiffActions` of the review forwards `.addNote` to it. This change does **not** edit `DiffActionBar`, the table's context menu or the hunk header: `ReviewNoteActions` (in `ReviewNoteModel.swift`) implements `availability(of: .addNote, for:)` and `perform(.addNote, on:)` and #392's composition of `DiffActions` forwards that one action to it. Until #392 lands the command is the only door, and it is tested through the session. The lead coordinates the one line in #392's `DiffActions` (see Open points).

**The composer** is a small sheet over the review (`ReviewNoteTray.swift`): the quotation, read-only, with its place; a multi-line text field with focus; Add (⌘↩) and Cancel (⎋). Add with empty text is disabled. Cancel and Add never send. A note about a line that vanishes while the sheet is open is still added (the quotation is already taken).

**The tray** opens from `ReviewCommand.showNotes` and from a count button in the review header (shown when the inbox is not empty, next to the Ignore Whitespace toggle): a list of the notes with their place, the state (located lines are a button that reveals them with `requestReveal`; "Not in this diff" otherwise), the first line of the text and a delete button; selecting rows narrows Send and Copy to them; the target line with its menu; Send, Copy and Delete All (confirmed). `ReviewCommand.sendNotes` opens the tray with Send focused: sending is always an explicit press in the tray, never a keystroke from the table. VoiceOver reads each row as "note N, path, line, state". The Send button names the target, so what it does is on the button.

Nothing in this change draws on the lines inside the table: a gutter marker needs a decoration kind in the rows, which belongs to the row builder and the table (#388, #392). The tray's reveal covers finding a note; a marker is a follow-up.

### 8. Limits

A note's text is at most 8 KiB (the composer stops accepting more and says so), its quotation 40 lines of 300 characters, an inbox 200 notes (Add says the inbox is full). With 200 notes of that size the file is under 3 MiB, saved off the main thread; a message over 64 KiB goes to the clipboard with delivery's own reason. An inbox with a note whose file is gone from every scope keeps it: the person deletes it.

### 9. Privacy

The inbox holds the person's words and lines of their code in a file in Application Support (mode 0600, like the viewed marks). Nothing is sent anywhere but the paste the person asked for, to a pane of their own session; the clipboard is written only in the fallback cases and for Copy.

### 10. Files

`ReviewNoteAnchors.swift`: `ReviewNote`, `Anchor`, `QuotedLine`, `ReviewNoteResolution`, `resolve`, and `ReviewNote.make(from selection, in diff, scope:)`. `ReviewNoteFormat.swift`: `message(...)`. `ReviewNoteModel.swift`: `ReviewNotesFile` (storage), `ReviewNoteInbox` (`@MainActor ObservableObject`), `ReviewNoteTargets` (choice) and `ReviewNoteActions`. `ReviewNoteTray.swift`: composer, tray, header button, and the modifier the surface uses. `ReviewNotesTests.swift`. All five are the files #386 reserved in the project, so `project.pbxproj` does not change.

## Risks and open points

- **Outdated depends on the scope shown** (2). It is the honest reading of "not in this diff"; the alternative, resolving against the union of scopes, would need reading all of them on every refresh. A note is never lost to it.
- **The terminal is shown when sending** (6): the person leaves the review for the agent's pane, which is where the paste is; coming back is the tab. A paste that falls back to the clipboard has still moved the person there. If this is wrong for the review's flow it is one call to change, and delivery works the same when the terminal is already visible.
- **`HerdrStore.paneFocusHistory`** (5) records only focus the person gave in this window; focus changed from another Herdr client is not seen until a snapshot says `focusedPaneID`, which the history also reads when a snapshot arrives for the selected Space.
- **#392's `DiffActions`** has to forward `.addNote`. If #392 does not compose it, `addNote` on a hunk has no door but a selection of the hunk's lines.
- **Crew roles are local only** (5), like the worktree picker; on an SSH Space rules 2 and 3 apply.
- The agent's name for a role is taken to be the role's name. If a crew's agents are named differently, rule 1 does not match and rule 2 finds the same pane by its cwd, because a role's agent runs in its worktree.

## Tests

Pure, on any OS: anchor and resolve (a line moved, edited, a range with an edited inside, removed, a file with no hunks, pending versus outdated, old and new side, a renamed file), the message (golden text for a line, a range, a hunk, an outdated note, several notes, over the quote cap, a quoted line with `ESC[201~` or a bidirectional control, a multi-line note text), the inbox (add, edit, delete, limits, the order), the file (round trip, `WOOLOO_SESSION_STORAGE_ROOT`, a corrupt file, a newer version, two worktrees do not overwrite each other, coalesced writes, 0600, flush) and the target rules as a table (each rule alone, the order, the innermost worktree, blocked, several in one worktree, a pane gone, no agent). With `FakeHerdrServer`: a `HerdrStore` connected to a fake Herdr whose snapshot has two Spaces, a crew worktree and the checkout, shows that the real store feeds the rules (the snapshot's panes, cwd and agents, and `paneFocusHistory` after `select`) and that the chosen pane is the one `ReviewNoteDelivery` is given. With a fake `ReviewNoteDestination`: Send pastes once and the notes leave the inbox, every fallback keeps them and writes the clipboard once, a send never produces Enter, Escape or a key event, Copy touches no destination. Session tests on a sandbox repository: a note on a selection, re-resolved after the file changes, outdated after the lines are reverted, kept after a scope change.
