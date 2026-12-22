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
  scope: ReviewScope           the scope it was written in (its raw key: unstaged, staged, all, branch)
  kind: line | range | hunk
  start, end: Anchor           side (old|new), line, text, before: [String]  (the fields of DiffAnchor, no file key)
  quote: [QuotedLine]          mark (" ", "+", "-") and text of the lines, in patch order
```

The file's key (`DiffFileKey`, made of the exact path bytes) is not stored: a note names its file by `path`, and resolving takes the key of the file of that path in the diff at hand. One selected line is `kind: line` with `start == end`. A selection of several lines of one file is `range`; each end is anchored on its own side (a removed line on the old side, an added or context line on the new side), so a range can be **mixed** (see 4). A hunk is the range from its first to its last changed line, quoted with its context lines too, and says "hunk" in the message. The quotation is **what the person saw**: it is never rewritten when the code moves, so a note sent after the lines have changed still says what it was about. Context revealed from a gap (a `.revealed` line id) cannot be selected, as for every other action.

**What a number refers to depends on the scope.** The two sides of a diff are not the same thing in each scope:

| Scope | Old side | New side |
|---|---|---|
| Unstaged | the index | the work tree |
| Staged | HEAD | the index ("the staged version") |
| All | HEAD | the work tree |
| Branch | the branch point (the merge base) | the work tree |

The note stores the scope, so every number it holds, and the message, can say which version a number is about.

### 2. Finding the lines again

`ReviewNoteAnchors.locate(_ anchor, in diff)` finds a line of the file of the note's path in a diff, with **two tiers only**: (1) a line on the same side with the same number and the same text; (2) failing that, the nearest line on that side with the same text **and the same lines before it** (the up to two the anchor kept). Anything else is not found. #386's `DiffAnchor.resolve(in:)` has a third tier (the nearest line with the same text, whatever is around it), which suits scrolling (a nearby `}` is a fine place to be) but not a note: a note on a `}` whose line was removed would land on another `}` and the agent would be told to fix the wrong line. The tiers are written in `ReviewNoteAnchors.swift` over the file's hunks (the candidate helper of `DiffAnchors.swift` is file-private, and its semantics stay as they are); a test pins that a note on a `}` whose line is removed, with other `}` lines still in the file, is outdated.

`resolve(note, in diff, loadedPaths:)` returns `.located(start: DiffLineID, end: DiffLineID)`, `.outdated` or `.pending`. A note is located when both ends are found and the end is not before the start in patch order, and outdated when not, or when the file's patch is loaded and has no hunks. A range whose inner lines changed but whose ends are found is located: the ends are what it points at, and the quotation stays the original. A note is **pending** when the diff has not loaded its file's patch yet. The session also uses `.unchecked` for a note it could not check (a read failed, the scope's base is unavailable): nothing is claimed about it.

**A note is resolved only against a diff of its own scope.** In the tray:

- The scope shown is the note's: the note is resolved against the shown diff after every rebuild (a refresh, a lazy patch load, a scope change) and shows located or "Not in this diff".
- The scope shown is another: the note shows "Written in Unstaged" (its scope's title) and nothing about its lines. Staging a hunk therefore does not make a note "outdated" in the Staged view: it was written in Unstaged, and the Unstaged view says whether the lines are still there.
- While Ignore Whitespace is on, the shown diff is a `-w` diff, whose context is not the file's: notes are not resolved against it (they show as written, no state).

**At send time every note is resolved again against its own scope**, not against what happens to be shown (design 6): that is what the message is based on.

### 3. The inbox

`review-notes.json` sits beside `review-viewed.json`, in `WOOLOO_SESSION_STORAGE_ROOT` when it is set (so a check never touches the real notes): `{ "version": 1, "worktrees": { "<key>": [ReviewNote] } }`, with the key the machine's context (or `local`) and the worktree root, so two machines' `/home/x/repo` do not share an inbox. The file is written exactly as the viewed marks are (#390 m7, m8): the inbox of one worktree is saved by `saveLater` on one process-wide serial queue (label `dev.wooloo.review-notes`, utility QoS), writes waiting for the queue are coalesced by file and worktree (the last value wins), each write reads the file, replaces only its own worktree's list and renames a temporary file with mode 0600 over it, and `flush()` waits for the queue (tests, a quit).

**One inbox per worktree per process.** `ReviewNoteInboxes.shared` (a `@MainActor` registry, keyed like the file) hands out the one `ReviewNoteInbox` of a worktree to every `ReviewSession` that asks, whichever window it is in; it is created on the first request, loads the file then, and is kept for the process. A second window's session therefore adds to the same list instead of saving a copy that overwrites the first one's notes on the next write. Two sessions on one worktree, each adding a note, leave both notes. Windows are not separate processes, so the file has one writer.

A file that does not decode is treated as empty, and **before the first write over it** it is moved to `review-notes.json.unreadable-<UTC time>` (mode 0600, the three newest kept, one line logged), so a damaged file is never silently destroyed. A file whose `version` is newer than this app's is read as empty and never written over: saving is skipped (the inbox works in memory and says that notes are not being saved).

### 4. The message

`ReviewNoteFormat.message(for notes, worktree: label, resolutions:)` (Foundation only) makes the text; the sanitiser runs afterwards, inside delivery and the Copy path, so the format never needs to defend against the content. It is built from the notes' **resolutions at send time against their own scope** (design 6), and says only what that resolution shows:

```
Review notes on <worktree label> (<branch>), 2 notes:
```

Each note is numbered in the inbox's order and has a place line, a quotation and the person's text:

```
1. src/greet.swift, lines 12-14 of the staged version
> +    let name = user.name
>      print(name)
> +    greet(name)
Rename this to `displayName`.

2. src/util.swift, line 7 of HEAD (these lines are not in the diff any more; quoted as they were)
> -    return nil
Why was this removed?
```

- **The place** says what the number refers to, from the table in 1: work tree: `line 12`; the new side of Staged: `line 12 of the staged version`; an old side: `line 7 of HEAD`, `of the index` or `of the branch point`. A range on one side is `lines 12-14` plus that suffix. **A mixed range** (a removed line to an added one) is `lines 12-14 (from old 12 to new 14; old is HEAD, new is the work tree)`, naming what each side is. The numbers are those of the located lines now; when the note is not located they are the original ones.
- **Located:** the place only. **Outdated** (the resolution of its own scope did not find it): the place with the original numbers and "(these lines are not in the diff any more; quoted as they were)". **Unchecked** (the scope could not be read): the place with the original numbers and nothing more. The message never says lines are gone unless its own scope's diff, read now, does not have them.
- The header names the worktree (the crew role or branch the review already shows) and the number of notes. A hunk note says "hunk" in its place and quotes its lines.
- The quotation is the saved lines, one per line, each after `> ` with its mark. At most 20 lines are quoted (the changed lines first, then context); more become `> … 14 more lines`. A quoted line is cut at 300 characters with `…`.
- The person's text follows, as written (line breaks kept), with a blank line after each note.
- No instruction, prompt or command is added: the text is notes, not an order.

A message is built for the notes chosen to send (all by default), so one send can be one note. The message is checked against the 64 KiB cap before anything starts, and a note over it is the `tooLong` fallback of delivery.

### 5. The default target

Pure code, `ReviewNoteTargets.choose(...)`, over inputs the window can give: the live `HerdrSnapshot` (panes with cwd and workspace, agents with kind and status), the Space's id, the worktree root, the other worktree roots of the Space, **the crew's live terminals with their labels**, the crew's roles with their worktree paths, and the store's pane focus history. The order of D9:

1. **The crew role whose worktree is this one.** The role is found by its worktree: `CrewManifest.worktreePath(role.name)` is the reviewed root (the picker keys roles the same way; local Spaces only). Its pane is what the crew itself records for the role: the live terminal of herdr-core whose label `crew.tab` is the role's name and whose address is a pane of this Space in the snapshot (the labels the launcher puts on a role's terminal: `crew.tab`, `crew.agent`, `crew.kind`, `crew.session`, `crew.project`, `crew.core`; `CrewRoster.address(of:terminals:)` reads the same label), and the terminal's `address` is the pane id (`CrewPlanner.state` and `CrewBoardView` use it as the agent's pane). It is not matched by an agent *name*: a Claude started by the crew is named `-n <role>` or `-n <role>-<conversation>` (`CrewConversationNames`), a name Herdr's agent entry need not carry, and nothing in the launcher sets `HerdrAgent.name`. A role with no live terminal, or two terminals claiming it, gives no match (as `CrewMessaging` refuses an ambiguous role) and the next rule applies. The crew exists only on herdr-core, so on the classic backend this rule never matches. The terminals come from the same `terminal.list` call `CrewSpace.liveTerminals` makes, off the main thread.
2. **The agent whose pane is in this worktree.** A pane belongs to the innermost known worktree that holds its cwd (as the picker does), so a pane in `<repo>/.worktrees/x` is x's and not the checkout's. Several: the one that had focus last, else one not blocked, else the first in the snapshot's order. This also finds a crew role's agent if rule 1 had no record, because a role's agent runs in its worktree.
3. **The Space's last focused agent.** `HerdrStore` keeps `paneFocusHistory`: per Space, the panes that had focus most recently first, 8 at most, pruned to panes that exist. The first of them that is a live agent in the snapshot.
4. None: the tray says there is no agent, and Send copies the message (delivery's `noTarget`).

**The focus history** is the store's, not the review's:

- It is recorded where the store records selection: the `selectedPaneID` setter, which every way of selecting a pane in any window using this store goes through, and from the snapshot's `focusedPaneID`, recorded **only when that value changes**, so a snapshot that repeats the same focus never reorders the list.
- It is **cleared when the store's snapshot is lost** (the server stopped or the connection failed: the event stream sets the snapshot to nil and retries inside its own loop, not through `connect`) **and when it connects to another session** (`switchConnection` also drops the snapshot). So pane ids that a restarted server reuses inherit nothing. `stop()` alone does not clear it: the core layout restart calls it and keeps the same server. The surface's `bootID` is not used: on herdr-core `CoreTerminalPresentation` makes a new `core-<tab>-<UUID>` on every tab switch, so it does not identify a server instance.
- A window that has a store of its own for the same session keeps its own history; the snapshot's `focusedPaneID` covers focus that Herdr itself reports. Focus given in another window of herdr-core is not seen by this one (core's focus is per presentation): a Mac check records what the person gets.

The rule runs again at send time against the newest snapshot, not when a note is written, because agents come and go. The tray shows who it is ("To claude (crew role dev)", "To claude in this worktree", "To the last focused agent") and a menu lists the live agents of the Space for this send; a choice lasts until the tray closes or the pane goes. The pane never changes by itself between Send and the paste: `ReviewNoteDelivery` takes the pane id, then checks it against the snapshot at every step. A blocked agent is still chosen by these rules and delivery refuses it with its reason and the clipboard; the tray says "waiting for an answer" beside the target so it is not a surprise.

### 6. Sending: resolve, deliver, and what leaves the inbox

**One send, in order.** Pressing Send takes the chosen notes (their ids are fixed now) and:

1. **Resolves each note against its own scope.** In one blocking call, for each distinct scope among the notes, the session's own read of that scope (the head, the branch base where the scope has one, `reviewListing`) and then `reviewPatches` of the noted paths in that scope with the default options. No new git command is added. A scope whose read fails marks its notes `unchecked`. The shown diff is not used: it may be another scope, or a `-w` diff.
2. Builds the message from those resolutions (design 4).
3. Asks the window to **show the terminal**, then calls `ReviewNoteDelivery.deliver(message, to: paneID, in: store, copy:)`. The review is a document tab and the terminal is shown only when no document is; #387's promoted requirement ("Notes are pasted into a pane that is shown", with its window-inactive and panel-hidden cases) makes a hidden terminal a clipboard fallback, so showing it first is not a choice of this change but what that requirement needs. The cost is that the person leaves the review for the agent's pane, which is where the paste is; coming back is the tab. Delivery selects the pane, waits up to 3 s for its surface, pastes once without Enter and falls back to the clipboard with a reason. This change adds nothing to it and never uses `sendText`, `sendPaste`, `pane.send_input` or any key.
4. Shows the outcome's own `message` ("Pasted into claude's input; check it before sending", or the reason and that the clipboard has it) in the window's notice and in the tray if still open.

**Single flight.** While a send is under way (steps 1 to 4) Send and Copy are disabled and so is every edit of the inbox from the tray (add, edit, delete, delete all, restore), until the outcome arrives; a second press cannot start a second send. On `.pasted` the inbox removes **exactly the ids that were in the message**, whatever else changed meanwhile (a note another window added during the send stays).

- **Pasted:** the sent notes leave the inbox (D9: until sent or deleted) and the clipboard is untouched. The agent's own input box now holds them, which is where the person checks them; wooloo cannot know that the program drew the paste (#387), so the wording stays "pasted". **The last sent batch is kept in memory** (the process-wide inbox keeps it, not the file) and the tray offers **Restore Last Sent**, which puts those notes back in their original order and clears the batch: cheap insurance against an Esc in the agent's input. A later pasted send replaces the batch; quitting drops it, deliberately, because notes kept after being sent would defeat "sent".
- **Clipboard (any reason):** the notes **stay** in the inbox, the clipboard has the sanitised text, and the reason says why.
- **Copy** is a separate explicit command: it resolves and builds as Send does, puts the sanitised message on the clipboard and keeps the notes. It does not touch any terminal.
- A note never leaves the inbox by itself: not by being outdated, not by a refresh, not when a file is committed.

### 7. The surface

**Where a note starts.** `ReviewCommand.addNote` (menu, palette, shortcut as #386 defined them) is available when the table has a selection of hunk lines in one file and **whitespace is not ignored**: under `-w` a patch's context is not the file's, so the quotation would not be what the file says. Add Note is refused then with `DiffOptions.hunkActionsOffReason` (#391), the same reason the hunk and line actions give. A hunk note starts from `DiffAction.addNote` with `DiffTarget.hunk`, which #392's hunk header buttons, context menu and action bar ask for. So there are two doors to one function, `ReviewSession.beginNote(for:)`: the command passes `.lines(selection)`, and `DiffActions` of the review forwards `.addNote` to it. This change does **not** edit `DiffActionBar`, the table's context menu or the hunk header: `ReviewNoteActions` (in `ReviewNoteModel.swift`) implements `availability(of: .addNote, for:)` and `perform(.addNote, on:)`, and #392's composition of `DiffActions` forwards that one action to it. #392 is in its final CI and may land first: if it has, a task of this change (3.7) adds the forwarding and the header count button once it is in the epic; if not, the command is the only door until it does.

**The entry point (the contract #394 binds ⌥⌘N to, and #392 composes).** `DiffActions` is `Sendable` with non-isolated requirements, and `ReviewSession` is `@MainActor`, so the entry is a value that carries what the answer needs and a main-actor closure for the effect:

```swift
// ReviewNoteModel.swift
struct ReviewNoteActions: DiffActions {
    /// Taken when the session builds it (it is rebuilt when the options change), so `availability` is pure.
    init(options: DiffOptions,
         begin: @escaping @MainActor @Sendable (DiffTarget) -> Void)
    func availability(of action: DiffAction, for target: DiffTarget) -> DiffActionAvailability   // .addNote only; any other action: .unavailable(reason: nil)
    func perform(_ action: DiffAction, on target: DiffTarget) async throws                      // .addNote: await begin(target)
}

// ReviewSurfaceView.swift (extension, @MainActor)
extension ReviewSession {
    /// Whether Add Note applies to `target` now: `.available`, or `.unavailable(reason:)` with
    /// `DiffOptions.hunkActionsOffReason` while whitespace is ignored, `nil` for an empty selection, a
    /// `.file` target, or revealed context (cannot be noted).
    func canAddNote(for target: DiffTarget) -> DiffActionAvailability
    /// Opens the composer for `target` (`.lines` or `.hunk`) with its quotation taken now. A no-op when `canAddNote` is not available.
    func beginNote(for target: DiffTarget)
    /// What #392 composes into the review's `DiffActions`, and what the `ReviewCommand.addNote` menu item uses.
    var noteActions: ReviewNoteActions { get }
}
```

The ⌥⌘N command is `session.beginNote(for: .lines(selection.lines))` guarded by `session.canAddNote(for:)`; the hunk header, context menu and action bar reach the same function through `noteActions`.

**The composer** is a small sheet over the review (`ReviewNoteTray.swift`): the quotation, read-only, with its place; a multi-line text field with focus; Add (⌘↩) and Cancel (⎋). Add with empty text is disabled. Cancel and Add never send. A note about a line that vanishes while the sheet is open is still added (the quotation is already taken).

**The tray** opens from `ReviewCommand.showNotes` and from a count button in the review header (shown when the inbox is not empty, next to the Ignore Whitespace toggle): a list of the notes with their place, the state (a located note is a button that reveals its lines with `requestReveal`; "Not in this diff"; or "Written in Unstaged" for a note of another scope), the first line of the text and a delete button; selecting rows narrows Send and Copy to them; the target line with its menu; Send, Copy, Restore Last Sent when there is a batch, and Delete All (confirmed). `ReviewCommand.sendNotes` opens the tray with Send focused: sending is always an explicit press in the tray, never a keystroke from the table. VoiceOver reads each row as "note N, path, line, state". The Send button names the target, so what it does is on the button.

Nothing in this change draws on the lines inside the table: a gutter marker needs a decoration kind in the rows, which belongs to the row builder and the table (#388, #392). The tray's reveal covers finding a note; a marker is a follow-up.

### 8. Limits

A note's text is at most 8 KiB (the composer stops accepting more and says so), its quotation 40 lines of 300 characters, an inbox 200 notes (Add says the inbox is full). With 200 notes of that size the file is under 3 MiB, saved off the main thread; a message over 64 KiB goes to the clipboard with delivery's own reason. An inbox with a note whose file is gone from every scope keeps it: the person deletes it.

### 9. Privacy

The inbox holds the person's words and lines of their code in a file in Application Support (mode 0600, like the viewed marks), and the last sent batch only in memory. Nothing is sent anywhere but the paste the person asked for, to a pane of their own session; the clipboard is written only in the fallback cases and for Copy.

### 10. Files

`ReviewNoteAnchors.swift`: `ReviewNote`, `Anchor`, `QuotedLine`, `ReviewNoteResolution`, `locate`, `resolve`, and `ReviewNote.make(from selection, in diff, scope:)`. `ReviewNoteFormat.swift`: `message(...)` and the place text. `ReviewNoteModel.swift`: `ReviewNotesFile` (storage), `ReviewNoteInbox` (`@MainActor ObservableObject`), `ReviewNoteInboxes` (the process-wide registry), `ReviewNoteTargets` (choice) and `ReviewNoteActions`. `ReviewNoteTray.swift`: composer, tray, header button, and the modifier the surface uses. `ReviewNotesTests.swift`. All five are the files #386 reserved in the project, so `project.pbxproj` does not change.

## Risks and open points

- **"Not in this diff" is relative to a scope** (2). The note says which scope it was written in and is judged only there, and at send time only in that scope; the cost is one read of each noted scope per send, and none per refresh. A note is never lost to being outdated.
- **Send shows the terminal** (6), as #387's promoted requirement needs. A paste that falls back to the clipboard has still moved the person there.
- **The focus history** (5) sees only focus given through this store and what Herdr reports as `focusedPaneID`; focus given in another window of herdr-core is not seen. Rule 3 is the last resort, and a wrong guess shows in the tray before Send.
- **Rule 1 reads the crew's terminal labels**, which exist on herdr-core only; classic Herdr has no crew in wooloo, so rules 2 and 3 apply there. An SSH Space has no crew either.
- **#392's `DiffActions`** has to forward `.addNote` (task 3.7). Until then a hunk note has no door but a selection of the hunk's lines.

## Tests

Pure, on any OS:

- **Anchors:** line, range (inner line changed), hunk; moved, edited, removed; a note on a `}` whose line is removed while other `}` lines remain is outdated (tier 3 is not used); a renamed file; a file with no hunks; pending versus outdated; both sides; the quotation unchanged; mixed-side range.
- **Place text:** each scope's two sides ("line 12", "of the staged version", "of the index", "of HEAD", "of the branch point") and a mixed range. A note written in Unstaged and sent from a Staged view: the message resolves it in Unstaged, says nothing false about the lines, and its numbers refer to the index and the work tree.
- **Message:** golden text for a line, a range, a hunk, outdated, unchecked, several notes, over the quote cap, a multi-line note text, `ESC[201~` and a bidirectional control after the sanitiser.
- **File and inbox:** round trip, `WOOLOO_SESSION_STORAGE_ROOT`, two worktrees apart, the same path on two machines, coalesced writes, 0600, flush, limits, order; an undecodable file is moved to `review-notes.json.unreadable-<UTC>` before the first write (0600, three kept) and not before; a newer version is not overwritten. **Two sessions on one worktree each add a note and both survive** (the registry), including across a save and a reload.
- **Single flight:** a second Send while one is under way does nothing; edits are refused during it; on `.pasted` exactly the ids of the message are removed, and a note added meanwhile stays; Restore Last Sent returns them in order and clears the batch; a later pasted send replaces it.
- **Target rules** as a table (each rule alone, the order, the innermost worktree, blocked, several in one worktree, a pane gone, no agent), with the crew terminals of `woolooTests/Fixtures/Crew/worktree/terminals-after-start.json` (a real herdr-core terminal list after a crew started roles in worktrees: `crew.tab`, `crew.agent`, `crew.kind`, `crew.session`, `crew.project`, `crew.core`, `wooloo.space`): rule 1 finds a role's terminal by `crew.tab`; a role with two terminals or none falls to rule 2; an agent name equal to the role on another pane does not win over the recorded terminal.
- **With `FakeHerdrServer`:** a `HerdrStore` connected to a fake Herdr whose snapshot has two Spaces, a crew worktree and the checkout shows that the real store feeds the rules (the snapshot's panes, cwd and agents) and that the chosen pane is the one `ReviewNoteDelivery` is given. **Focus history:** `select` records; a snapshot that repeats the same `focusedPaneID` does not reorder; a changed `focusedPaneID` records once; a lost snapshot and a connection to another session clear it, and a `FakeHerdrServer` that is stopped and restarted leaves the history empty; two selections through two paths both record.
- **With a fake `ReviewNoteDestination`:** Send pastes once and the notes leave the inbox, every fallback keeps them and writes the clipboard once, a send never produces Enter, Escape or a key event, Copy touches no destination, and Add Note is refused with `DiffOptions.hunkActionsOffReason` while whitespace is ignored.
- **Session tests on a sandbox repository:** a note on a selection, found again after the file changes, "Not in this diff" after the lines are reverted, "Written in Unstaged" in another scope, and a send-time resolution that reads the note's own scope.
