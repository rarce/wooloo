## Context

#447 made a note anchorable to the work-tree file: `ReviewNote.anchoring == .workTree`, found again in the file's text by `ReviewNoteWorkTree`, kept in the same per-worktree inbox as every note, shown by Review's tray and sent by Review. It gave the editor an API, `ReviewNoteWorkTree.make(path:firstLine:lastLine:in:text:)` and `ReviewNoteInbox.add`, and no interface. This change is the interface: where the command is, what it reads from the editor, when it is refused, what the composer shows, and how the person gets to the tray.

What the pieces already do, and this change keeps:

- `ReviewCommand.addNote` is "Add Note…", ⌥⌘N, in the Review menu and the palette (`Review: Add Note…`). A menu item and a palette entry are enabled by `WoolooCommandAvailability.reviewActions`, which `ContentCommands.availability` fills from `window.review.isAvailable`; they run through `window.review.perform`. `window.review` is a `PaletteCommandTarget<ReviewCommand>` that the view with the keyboard registers, and only one owner is registered at a time.
- `ReviewNoteComposer` is a plain view of a draft, a place, a message and two closures.
- A document's `location` carries the machine and session, from which `ReviewNoteInboxes` builds the inbox key together with the worktree root.
- #442 gave `EditorHostActions` (the window's closures as one value with defaults) and the status bar's leading items.

## Decisions

### 1. One command, not two: the editor registers `addNote` on the review target

"Add Note…" with ⌥⌘N is Review's command. The editor, while it has the keyboard, registers on `window.review` for `.addNote` only (its availability closure answers true for no other command), as the review view does for its own. The menu item, the palette entry, the shortcut, `reviewActions` and `ContentCommands.perform` need no change: when an editor is focused the review view is not, so the target has one owner, and the command's availability is "an editor can note its selection now". The editor un-registers when it loses focus.

- No `EditorCommand` is added, so the palette does not list "Editor: Add Note…" beside "Review: Add Note…", and `HerdrShortcuts`' use of `EditorCommand` is untouched.
- ⌥⌘N is Review's key and stays it. The editor does not handle the key itself: the menu does. (A Mac check, #455, confirms the editor does not type a character for it.)
- **The key is the editor's only while its text view has the keyboard.** The panel the person clicked last (`isFocused`) is not that: the explorer's tree, which has its own ⌥⌘N (New Folder), or a sidebar field may have the keyboard while the editor is still the panel, and two commands on one key must not both apply. `EditorKeyboardFocus`, a text-view coordinator, says whether the text view is first responder in a key window (`TextView.onFirstResponderChange`, a vendor hook on become/resign, recorded in `Vendor/PATCHES.md`); the registration's availability is `appliesToKeys(hasKeyboard:)`, and a change of the signal calls `invalidate()`, as Review's `tableHasKeyboard` does for the diff table. The context menu does not need it: it opens on the editor. #445 reuses the same signal for its keys.
- `restoreFocus`, which the palette calls after a review command to put the keyboard back in the table, is replaced by the editor's own while the editor is registered (a stale closure of a review tab that is not shown would otherwise take the keyboard).
- The availability the menu reads is a snapshot, so the editor calls `invalidate()` when what the answer depends on changes: the buffer becoming dirty or clean, the worktree being resolved, the source being shown or hidden. The caret moving does not change it (the answer does not depend on the selection, only on there being text).

### 2. What the command reads, and which lines

The command reads the document at the moment it runs: its path (relative to the Space root), its location, its `savedText`, whether it is dirty or untitled, whether its source is shown, and the selection.

- **The lines** (`EditorNoteSelection.lines`, pure): the selection's first range of the editor's cursors (the primary one; with several cursors the first). A caret with no selection notes its own line. A selection that ends at the very start of a line does not include that line (so a whole-line selection, which ends after its "\n", notes only the lines it covers). Lines are counted as `ReviewNoteWorkTree.lines(of:)` counts them (split at "\n"), from UTF-16 offsets; a range beyond the text is cut to its last line. An empty file has no lines to note.
- **The text** the note is made from is `savedText`, which equals the buffer because a dirty buffer is refused (3).
- `ReviewNoteWorkTree.make` returns nil for a line over 4 KiB; the command then says so ("A line of the selection is too long to note") rather than doing nothing.

### 3. When it is unavailable, and why it says so

`EditorNoteAvailability.of(source, worktree:)` (pure) answers `.available(.inbox)`, `.available(.copy)` or `.unavailable(reason)`:

| State | Answer |
|---|---|
| not a file document, an image or PDF, a binary, a document still loading | unavailable, no reason (the command is not about it) |
| the source is not shown (a Markdown preview) | unavailable, no reason: there is no selection |
| untitled, or not on disk yet | unavailable, "Save first: the agent reads the file on disk" |
| unsaved edits (`isDirty`) | unavailable, "Save first: the agent reads the file on disk" |
| the file changed on disk since the editor read it | refused when the command runs, "Reload first: the file changed on disk" |
| an empty file | unavailable, no reason |
| in a Git worktree, or not yet resolved | available, into the inbox |
| outside a Git repository | available, as Copy as Note |

The reason is shown where an item can carry one: the tooltip of the right-click menu's disabled item, and the status line of the document ("Unsaved changes") already says the rest. A menu bar item and a palette entry that are unavailable show no reason, as every command does; the person who presses ⌥⌘N on a dirty buffer gets the menu's beep and the status bar's "Unsaved changes" in view. (The wording is the issue's, in English.)

**A file that changed on disk** is not known by the menu (it would need a read), so the command checks when it runs: it compares the document's version (the Git blob hash it was read or saved at) with the file's hash read now, off the main thread (`WorkspaceFiles.diskVersions`, over SSH too), and a file that differs, or is gone, makes no note and says "Reload first: the file changed on disk", in the style of "Save first". The note quotes `savedText`, and the agent reads the file: they must be the same. A file whose state cannot be read is noted. This does not depend on the editor noticing the change by itself (#444).

"Not yet resolved" is optimistic on purpose: the menu cannot wait for a Git process. When the command runs it resolves the worktree and decides (4).

### 4. Finding the worktree and the inbox

The editor asks the window for the worktree of its file through one `EditorHostActions` field, `worktreeOfFile: (String) async -> EditorWorktree.Resolved?`, whose default answers nil (no Git, as in a window with no Space). `ContentView` fills it with #443's `EditorWorktree.worktree(ofFile:at:)` and nothing else: it is a blocking Git read on the Space's machine queue that returns the worktree root in the Space's own spelling (`/tmp` and `/private/tmp` and symlinked checkouts match through `WorkspaceFileWatcher.canonicalPath`, the same strings `ContentCommands.reviewWorktreeEntries` yields) and the file's path relative to it, or nil outside a repository. This change uses `EditorWorktree.Resolved` as it is and does not match, canonicalise or spell paths itself, so the inbox root cannot drift from Review's; the field exists only so that tests can answer without Git.

A Space whose root is a subfolder of the worktree is the case this exists for: the worktree is the Git top level, the note's `path` is relative to it (`sub/dir/a.swift`, not `a.swift`), and the root is the one Review opens for that worktree, so the note is in the inbox of the Review tab and a send finds the file. The editor uses `EditorWorktree`'s root and path and no other (its own tests, #443, assert this against `ContentCommands.reviewWorktreeEntries`).

The result is cached for the document while its path is unchanged and refreshed when the document is opened or the window's Space changes (a failure is not cached). The inbox is `ReviewNoteInboxes.shared.inbox(context: location.machine?.contextID(session: location.session), root: ReviewWorktrees.normalized(root))`, the call `ReviewSession` makes, so a note written here is in the inbox the Review tab of that worktree observes, whatever the spelling of the path the editor was opened with.

### 5. The composer, and what happens when it is confirmed

The command builds the note with `ReviewNoteWorkTree.make(path: relative path, firstLine:, lastLine:, in: savedText)` and shows Review's `ReviewNoteComposer` in a sheet of the editor, with its place ("src/a.swift, lines 40-44") and its quotation. Its button is "Add Note", or "Copy" when the file is outside Git (`addTitle`, a parameter with the old title as its default).

- **In a worktree**: confirming adds the note to the inbox (`ReviewNoteInbox.add`), which refuses a full inbox or a text over 8 KiB with the message the composer already shows. The editor announces to VoiceOver "Note added, line 42 of src/a.swift" (the status bar's count changing is the visible answer). Cancelling adds nothing.
- **Outside Git**: confirming copies `ReviewNoteFormat.message(for: [note], worktree: label, resolutions: [id: .inFile(...)])`, sanitised as a send is, to the clipboard, with the Space's name as the label and the path relative to the Space root, and announces "Copied the note to the clipboard". Nothing is stored. It is the text a send would have pasted, so it can be pasted into any agent.
- A buffer that became dirty while the composer was open does not matter: the note was made from the saved text, and the person is already writing it.

### 6. The count in the status bar, and the tray

A **leading item** (`notesItem`, in an extension of `EditorStatusBar` in the file of the feature, one line in `leadingItems`) shows "3 notes" (a button with the `note.text` symbol) when the file's worktree inbox has notes, hidden with none, truncating and never hiding as leading items do. It counts the notes of the worktree, as Review's header button does, not only those on this file, because what it reminds the person of is what waits to be sent. It observes the inbox through a small view of its own (`EditorNotesItem`, an `@ObservedObject`), because the status bar's items are methods of a struct that does not own state.

Pressing it calls `onOpenNotes(root)`, an `EditorHostActions` field that is nil where no review can open: `ContentCommands.openReview(root:showingNotes:)` opens, or shows, the review tab of that worktree (a tab per worktree: the same one) and asks its session to show the tray. `ReviewSession.showsNotesOnAppear` is set; the surface presents the tray when it appears and when the flag is raised on a visible one, then clears the flag. Nothing is sent from the editor.

### 7. The right-click menu

The vendored text view builds its context menu with three items, and only for a right click. Four small patches to it (`Vendor/PATCHES.md`, `Vendor/README.md`), all in `TextView+Menu.swift` and `TextView+Mouse.swift`:

- `TextView.additionalMenuItems: ((NSEvent) -> [NSMenuItem])?` is appended to them after a divider. An `EditorNotesMenuCoordinator`, a text-view coordinator like the editor's others, sets it: "Add Note…" (or "Copy as Note…" outside Git), disabled with the reason as its tooltip when the command is unavailable. Its action runs the same command as ⌥⌘N.
- **A right click outside the selection moves the caret to the pointer** before the menu opens, as NSTextView and Xcode do, because the text view has no `rightMouseDown` of its own and the command acts on the selection: right-clicking line 80 with the caret on line 12 must note line 80. A click inside the selection (or at a caret) leaves it.
- **A control-click opens the menu**: `menu(for:)` also accepts a left click with Control alone, and `mouseDown` leaves such a click to AppKit instead of treating it as a plain click.
- **Copy and Paste ran `undo(_:)`**, so right-click Copy undid the last edit and lost data. They run `copy(_:)` and `paste(_:)`. This is a fix of an existing bug, recorded as one.

## Risks and limits

- **The right-click patch** is checked on a Mac only (#455): a caret move and a menu are not testable without a window.
- **The shortcut in the editor** is the menu's, so it works only while the Review menu item is enabled; a Mac check confirms the editor types nothing for ⌥⌘N and that the menu item enables when an editor has the keyboard.
- **One owner of the review target.** An editor registers when it is focused, a review tab when it is: they are never focused together, but a window with a review tab shown and an editor split beside it has two focusable views; the one with focus owns it, as for the editor's own commands.
- **SSH.** The inbox key uses the document's machine and session, so a note on a remote file is in the remote worktree's inbox; the worktree read goes through the Space's machine queue.
- **Dirty-buffer notes** are not allowed; there is no way to note a line that exists only in the buffer. That is the issue's rule: the agent reads the file on disk.
- **Several cursors** note the first selection only.
- **The count is the worktree's.** A person who wants "notes on this file" sees them in the tray; E5 marks them in the margin.
